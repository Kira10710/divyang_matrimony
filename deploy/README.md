# VPS deployment: staging and production

Runs the backend on one server: Nginx, FastAPI, PostgreSQL and Redis with Docker Compose. Sized for a
Hostinger KVM 1 (1 vCPU, 4 GB RAM, 50 GB disk).

**A running stack is not a launch-ready platform.** Read [What is and is not implemented](#1-what-is-and-is-not-implemented) first.

## 1. What is and is not implemented

| Area | Status |
|---|---|
| API, PostgreSQL, Redis, Nginx on one VPS | Implemented here |
| HTTPS configuration, HSTS, security headers | Implemented; needs your domain and a certificate |
| Explicit migrations with a local dump first | Implemented |
| Health check, smoke test, application rollback | Implemented |
| **Phone login and registration (OTP)** | **Not usable outside development.** No SMS provider is integrated, so `send-otp` answers 503. Needs a provider account, Indian DLT registration and code |
| **Profile photos** | Code uses Firebase Storage and needs a real bucket. Cloudflare R2 is planned and not integrated |
| Push notifications (Firebase Cloud Messaging) | Not implemented |
| Payments | Not implemented; the Razorpay settings are placeholders |
| **Off-server backups (Google Drive)** | **Not implemented.** The pre-migration dumps stay on this server and are not a backup strategy |
| Flutter web app | Not served from here; planned on Firebase Hosting |
| Error tracking, uptime alerts | Not implemented (`SENTRY_DSN` is accepted but unused) |

Until SMS works, staging can exercise infrastructure and admin login, not the user journey.

## 2. Layout

```
Internet -> Nginx :80/:443 -> api:8000 -> db:5432, redis:6379
            [ edge network ]   [ data network: internal, no route out ]
```

| Path | Purpose |
|---|---|
| `docker-compose.prod.yml` | The stack. `backend/docker-compose.yml` remains for development only |
| `.env.example` | Template for `.env` (never committed) |
| `nginx/templates/` | One file per mode: `bootstrap`, `https`, `local` |
| `scripts/deploy.sh` | First deployment and every update |
| `scripts/restart.sh` | Restart, apply changed settings, or roll back with `--tag` |
| `scripts/migrate.sh` | Apply migrations (upgrade only) |
| `scripts/healthcheck.sh`, `smoke-test.sh` | Read-only verification |
| `scripts/reload-nginx.sh` | Certificate renewal hook |

Scripts exit `0` on success, `1` when an operation failed, `2` for a usage or configuration error.

Memory limits: PostgreSQL 1 GB, API 1 GB, Redis 256 MB, Nginx 128 MB. The rest is for the OS and image builds.

## 3. Prepare the server

Use **Ubuntu 24.04 LTS** (tested) from the Hostinger panel. Commands below run on the server.

### 3.1 User and SSH keys

On your computer, if you have no key yet: `ssh-keygen -t ed25519`. Add the **public** key in the Hostinger panel or:

```bash
# as root on the server
adduser deploy && usermod -aG sudo deploy
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
nano /home/deploy/.ssh/authorized_keys        # paste the public key
chown deploy:deploy /home/deploy/.ssh/authorized_keys && chmod 600 /home/deploy/.ssh/authorized_keys
```

**Open a second terminal and confirm `ssh deploy@SERVER_IP` works before continuing**, or you can lock yourself out. Then:

```bash
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' | sudo tee /etc/ssh/sshd_config.d/00-hardening.conf
sudo sshd -t && sudo systemctl restart ssh
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin)'    # both must say "no"
```

### 3.2 Updates, swap, firewall

```bash
sudo apt update && sudo apt -y upgrade
sudo apt -y install git curl ufw unattended-upgrades certbot
sudo dpkg-reconfigure -plow unattended-upgrades

sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab

sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow OpenSSH && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw enable
```

**Ports published by Docker bypass ufw** ([Docker documentation](https://docs.docker.com/engine/install/ubuntu/#firewall-limitations)).
The protection for PostgreSQL and Redis is that this stack never publishes them, which `healthcheck.sh` verifies.
Allow only 22, 80 and 443 in Hostinger's own firewall as a second layer.

### 3.3 Docker

```bash
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
sudo tee /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
sudo apt update
sudo apt -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

Run the scripts with `sudo`. Membership of the `docker` group is equivalent to root, so do not add people to it casually.

## 4. Configure

```bash
sudo git clone https://github.com/Kira10710/divyang_matrimony.git /opt/divyang
cd /opt/divyang
sudo install -m 600 deploy/.env.example deploy/.env
sudo nano deploy/.env
```

Every setting is explained in the template. Generate each secret separately on the server with `openssl rand -hex 32`.

**Firebase service-account key.** Copy it to the server with `scp`, then let only root and the app user (group 10001) read it:

```bash
sudo install -d -m 755 /etc/divyang
sudo install -o root -g 10001 -m 640 key.json /etc/divyang/firebase.json && shred -u key.json
```

**`FIELD_ENCRYPTION_KEY`.** Save a copy in a password manager **before the first deployment**, separately from any database
backup. Losing it makes the encrypted profile columns permanently unreadable. There is no rotation tool: changing it breaks existing data.

**`POSTGRES_PASSWORD`** is applied only when the database volume is first created. Changing it later also needs
`ALTER ROLE ... PASSWORD` in the database.

## 5. First deployment

Point a DNS **A** record for the API (for example `api.your-domain.in`) at the server. Do not add an AAAA record: the stack
publishes on IPv4 only. Set `SERVER_NAME`, and keep `NGINX_MODE=bootstrap` for now.

```bash
sudo mkdir -p /var/www/certbot
sudo deploy/scripts/deploy.sh
```

In `bootstrap` mode only `/health` and certificate challenges are served; the API answers 503 because there is no TLS yet.

### HTTPS

```bash
sudo certbot certonly --webroot -w /var/www/certbot -d api.your-domain.in \
  --deploy-hook /opt/divyang/deploy/scripts/reload-nginx.sh
sudo sed -i 's/^NGINX_MODE=.*/NGINX_MODE=https/' deploy/.env
sudo deploy/scripts/restart.sh
sudo certbot renew --dry-run
```

Ubuntu's certbot package renews automatically (`systemctl list-timers | grep certbot`), and the hook reloads Nginx.
`HSTS_MAX_AGE` starts at one day because browsers remember it; raise it to `31536000` once renewal has worked.

### Create the first admin

```bash
sudo docker exec -it divyang-api-1 python scripts/create_admin.py \
  --email you@your-domain.in --role ADMIN --platform divyang_matrimony
```

It asks for the database name (`divyang_matrimony`) as confirmation, then the password.

### No domain yet?

Use `NGINX_MODE=local`, `HTTP_BIND=127.0.0.1`, `HTTPS_BIND=127.0.0.1` and reach it through SSH:
`ssh -L 8080:127.0.0.1:80 deploy@SERVER_IP`, then open `http://127.0.0.1:8080/health`.

## 6. Updates, migrations and rollback

```bash
cd /opt/divyang
sudo git fetch origin && sudo git checkout --detach origin/main
sudo deploy/scripts/deploy.sh
```

`deploy.sh` checks the configuration, builds `divyang-api:<commit>`, applies migrations, replaces the containers, then runs the
health check and smoke test. Expect a few seconds of downtime. Restarting containers never migrates.

**Migrations** run while the old version is still serving, so they must stay compatible with it. When migrations are pending,
`migrate.sh` first writes `deploy/backups/pre-migration-<time>.dump`. Those files contain personal data, stay on this server, and are
never deleted automatically: watch disk usage.

**Roll back the application** to an image that is still on the server:

```bash
sudo docker image ls divyang-api
sudo deploy/scripts/restart.sh --tag <previous tag>      # deploy.sh prints it when a deployment fails
```

**The schema is never downgraded.** An older image can normally run on a newer schema if migrations only add things; the health
check then prints `WARN schema: newer than this image`. If the old version truly cannot use it, restore the dump into a **new**
database, leaving the current one in place. Anything written since the dump will be missing from it:

```bash
sudo docker exec divyang-db-1 createdb -U divyang divyang_restored
sudo cat deploy/backups/<file>.dump | sudo docker exec -i divyang-db-1 pg_restore --no-owner --exit-on-error -U divyang -d divyang_restored
sudo sed -i 's/^POSTGRES_DB=.*/POSTGRES_DB=divyang_restored/' deploy/.env
sudo deploy/scripts/restart.sh --tag <previous tag>
```

## 7. Proxy modes

Nginx **overwrites** `X-Forwarded-For` with the address it saw, so the app sees exactly one entry and `TRUSTED_PROXY_HOPS` is fixed at
`1` in the Compose file. Client-supplied values are discarded. Rate limits and session records depend on this.

| Setup | What to do |
|---|---|
| Clients connect directly to this server (default) | Nothing |
| Another proxy in front, such as Cloudflare | Add the file below. Without it every visitor appears to share the proxy's address and its rate limits |

For Cloudflare, create `deploy/nginx/realip/cloudflare.conf` with one `set_real_ip_from <range>;` line for each current range at
<https://www.cloudflare.com/ips/>, then `real_ip_header CF-Connecting-IP;`, and run `reload-nginx.sh`. List **only** the proxy's ranges:
any address listed there can claim to be any client. Use Cloudflare's "Full (strict)" TLS mode, and limit ports 80 and 443 to those
ranges in Hostinger's firewall so the proxy cannot be bypassed.

## 8. Monitoring

- `sudo deploy/scripts/healthcheck.sh` checks containers, published ports, PostgreSQL, Redis, the schema version and routing.
- Point an external uptime monitor at `https://<SERVER_NAME>/health`. It is a **liveness** check: it stays 200 when the database is down.
  For full coverage also run `healthcheck.sh` from cron and alert on a non-zero exit.
- Docker restarts crashed containers, and the stack returns after a reboot. Docker does not restart a container that is running but unhealthy.
- Logs: `sudo docker logs --tail 100 divyang-api-1` (also `-nginx-1`, `-db-1`, `-redis-1`). Rotated at 5 files of 10 MB per container.
- Capacity: `docker stats --no-stream`, `df -h`, `free -m`.

## 9. Troubleshooting

| Symptom | Likely cause |
|---|---|
| `CONFIG ...` and exit code 2 | A setting is wrong. The message names it; nothing was changed |
| `Firebase key is not readable by the app user` | Ownership: `chown root:10001` and `chmod 640` |
| `nginx -t failed` in https mode | No certificate yet for `SERVER_NAME`. Use `bootstrap` first |
| certbot challenge fails | DNS does not point here, or port 80 is closed in Hostinger's firewall |
| API logs `password authentication failed` | `POSTGRES_PASSWORD` changed after the volume was created |
| `send-otp` returns 503 | Expected: no SMS provider is integrated |
| Browser reports a CORS error | The web app's exact `https://` origin is missing from `CORS_ORIGINS` |
| `schema: migrations are pending` | Run `migrate.sh` |
| Disk is full | Old `divyang-api` images and `deploy/backups/`. Remove specific items you no longer need. **Never run `docker compose down -v` or `docker volume prune`: they delete the database** |

## 10. Before real users

- [ ] SMS provider integrated and DLT approved
- [ ] Photo storage decided, configured and tested
- [ ] Encrypted off-server backups running, and a restore rehearsed
- [ ] `FIELD_ENCRYPTION_KEY` stored outside the server
- [ ] External uptime alert
- [ ] Known gaps in `Architecture.md` section 17.1 reviewed (audit log, general rate limiting)
