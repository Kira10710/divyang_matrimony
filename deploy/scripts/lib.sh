# shellcheck shell=bash
# Shared by the deploy scripts. Source it; do not run it.
#
# Exit codes used by every script: 0 success, 1 the operation failed, 2 usage or configuration error.
# Rules: never print a secret value, never source or eval the env file, never remove a volume,
# never downgrade the database.
set -Eeuo pipefail
umask 077

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(dirname "$DEPLOY_DIR")"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.prod.yml"
STATE_DIR="$DEPLOY_DIR/.state"
BACKUP_DIR="$DEPLOY_DIR/backups"
export DIVYANG_ENV_FILE="${DIVYANG_ENV_FILE:-$DEPLOY_DIR/.env}"
PROJECT="${DIVYANG_PROJECT:-divyang}"

log()  { printf '%s\n' "==> $*"; }
warn() { printf '%s\n' "WARN $*" >&2; }
die()  { printf '%s\n' "ERROR $*" >&2; exit 1; }
config_error() { printf '%s\n' "CONFIG $*" >&2; exit 2; }

compose() {
  docker compose --project-name "$PROJECT" --env-file "$DIVYANG_ENV_FILE" -f "$COMPOSE_FILE" "$@"
}

# env_get KEY [DEFAULT]: read one value from the env file without executing it.
# Follows Compose's rules for the forms used here: last assignment wins, '...' and "..." are
# unwrapped, and " #" starts a comment in an unquoted value.
env_get() {
  local key="$1" default="${2:-}" line value
  line="$(grep -E "^${key}=" "$DIVYANG_ENV_FILE" | tail -n 1 || true)"
  value="${line#*=}"
  value="${value%$'\r'}"
  case "$value" in
    \'*) value="${value#\'}"; value="${value%%\'*}" ;;
    \"*) value="${value#\"}"; value="${value%%\"*}" ;;
    \#*) value="" ;;
    *)   value="${value%% \#*}"; value="${value%"${value##*[![:space:]]}"}" ;;
  esac
  printf '%s' "${value:-$default}"
}

# Checks everything that can be checked before touching a container. Reports every problem at once,
# by setting name only.
preflight() {
  command -v docker >/dev/null || config_error "docker is not installed"
  docker compose version >/dev/null 2>&1 || config_error "the docker compose plugin is not installed"
  docker info >/dev/null 2>&1 || config_error "cannot talk to the Docker daemon (use sudo?)"
  [ -f "$DIVYANG_ENV_FILE" ] || config_error "env file not found: $DIVYANG_ENV_FILE (copy deploy/.env.example)"

  local problems=() key value mode
  mode="$(stat -c %a "$DIVYANG_ENV_FILE")"
  [ "${mode: -2}" = "00" ] || problems+=("$DIVYANG_ENV_FILE must not be readable by others: chmod 600")

  for key in ENVIRONMENT POSTGRES_PASSWORD REDIS_PASSWORD JWT_SECRET_KEY FIELD_ENCRYPTION_KEY \
             FIREBASE_CREDENTIALS_FILE FIREBASE_STORAGE_BUCKET CORS_ORIGINS NGINX_MODE \
             RAZORPAY_KEY_ID RAZORPAY_KEY_SECRET RAZORPAY_WEBHOOK_SECRET; do
    [ -n "$(env_get "$key")" ] || problems+=("$key is not set")
  done

  case "$(env_get ENVIRONMENT)" in
    staging|production|"") ;;
    *) problems+=("ENVIRONMENT must be staging or production") ;;
  esac

  # Both are placed inside a URL, so only URL-safe characters are allowed.
  for key in POSTGRES_PASSWORD REDIS_PASSWORD; do
    value="$(env_get "$key")"
    [ -z "$value" ] || [[ "$value" =~ ^[A-Za-z0-9_-]{32,}$ ]] ||
      problems+=("$key must be 32+ characters from A-Z a-z 0-9 _ - (use: openssl rand -hex 32)")
  done
  for key in POSTGRES_USER POSTGRES_DB; do
    [[ "$(env_get "$key" divyang)" =~ ^[a-z_][a-z0-9_]*$ ]] || problems+=("$key must be a plain lower-case identifier")
  done
  if [ -n "$(env_get JWT_SECRET_KEY)" ] && [ "$(env_get JWT_SECRET_KEY)" = "$(env_get FIELD_ENCRYPTION_KEY)" ]; then
    problems+=("JWT_SECRET_KEY and FIELD_ENCRYPTION_KEY must be different")
  fi
  case "$(env_get CORS_ORIGINS)" in
    *your-project*) problems+=("CORS_ORIGINS still has the template value") ;;
  esac

  value="$(env_get FIREBASE_CREDENTIALS_FILE)"
  if [ -n "$value" ]; then
    if [ ! -f "$value" ]; then
      problems+=("FIREBASE_CREDENTIALS_FILE does not point to an existing file")
    else
      mode="$(stat -c %a "$value")"
      [ "${mode: -1}" = "0" ] || problems+=("the FIREBASE_CREDENTIALS_FILE must not be world-readable: chmod 640")
    fi
  fi

  local server_name http_bind
  server_name="$(env_get SERVER_NAME)"
  http_bind="$(env_get HTTP_BIND 127.0.0.1)"
  case "$(env_get NGINX_MODE)" in
    https)
      if [[ ! "$server_name" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || [[ "$server_name" == *your-domain* ]]; then
        problems+=("SERVER_NAME must be the real DNS name of the API for NGINX_MODE=https")
      fi ;;
    bootstrap|"") ;;
    local)
      [ "$http_bind" = "127.0.0.1" ] ||
        problems+=("NGINX_MODE=local serves the API without TLS, so HTTP_BIND must be 127.0.0.1") ;;
    *) problems+=("NGINX_MODE must be https, bootstrap or local") ;;
  esac
  [[ "$(env_get HSTS_MAX_AGE 86400)" =~ ^[0-9]+$ ]] || problems+=("HSTS_MAX_AGE must be a number of seconds")

  if [ "${#problems[@]}" -gt 0 ]; then
    printf 'CONFIG %s\n' "${problems[@]}" >&2
    exit 2
  fi
}

# Runs the image's own startup validation, and checks the app user can read the Firebase key.
# Errors name settings, never values.
validate_app_config() {
  log "Validating application settings inside the image"
  compose run --rm --no-deps -T api python - <<'PY' || config_error "the application settings check failed (see above)"
import json
import sys

try:
    import app.core.config  # noqa: F401  (runs the staging/production validator)
except Exception as exc:
    print(f"{type(exc).__name__}: {exc}", file=sys.stderr)
    sys.exit(1)

try:
    with open("/run/secrets/firebase.json", encoding="utf-8") as handle:
        key = json.load(handle)
except PermissionError:
    sys.exit("Firebase key is not readable by the app user: chown root:10001 and chmod 640")
except ValueError:
    sys.exit("Firebase key file is not valid JSON")
if not (isinstance(key, dict) and key.get("type") == "service_account" and key.get("private_key")):
    sys.exit("Firebase key file is not a service-account key")
print("ok   settings and Firebase key file")
PY
}

validate_nginx_config() {
  log "Validating the Nginx configuration"
  local output
  if ! output="$(compose run --rm --no-deps -T nginx nginx -t </dev/null 2>&1)"; then
    printf '%s\n' "$output" | grep -E '\[(emerg|alert|crit|error)\]|rror' >&2 || true
    config_error "nginx -t failed. In https mode the certificate for SERVER_NAME must exist in LETSENCRYPT_DIR"
  fi
}

image_exists() { docker image inspect "divyang-api:$1" >/dev/null 2>&1; }

current_tag() { cat "$STATE_DIR/image_tag" 2>/dev/null || true; }

record_tag() {
  mkdir -p "$STATE_DIR"
  local previous
  previous="$(current_tag)"
  if [ -n "$previous" ] && [ "$previous" != "$1" ]; then
    printf '%s\n' "$previous" > "$STATE_DIR/previous_image_tag"
  fi
  printf '%s\n' "$1" > "$STATE_DIR/image_tag"
}

# One deploy, restart or migration at a time. deploy.sh holds the lock while it runs migrate.sh.
take_lock() {
  [ "${DIVYANG_LOCK_HELD:-}" != "1" ] || return 0
  mkdir -p "$STATE_DIR"
  exec 9>"$STATE_DIR/lock"
  flock -n 9 || die "another deploy, restart or migration is running"
  export DIVYANG_LOCK_HELD=1
}
