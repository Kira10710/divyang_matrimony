#!/usr/bin/env bash
# Apply pending Alembic migrations. Upgrade only: there is no downgrade option on purpose.
# An already initialised database is dumped to deploy/backups/ first.
#
#   deploy/scripts/migrate.sh                migrate with the deployed image
#   IMAGE_TAG=TAG deploy/scripts/migrate.sh  migrate with a specific image (deploy.sh does this)
#   deploy/scripts/migrate.sh --no-backup    skip the dump (you already have one)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

backup=1
for arg in "$@"; do
  case "$arg" in
    --no-backup) backup=0 ;;
    -h|--help) sed -n '2,7s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) config_error "unknown option: $arg" ;;
  esac
done

preflight
take_lock

IMAGE_TAG="${IMAGE_TAG:-$(current_tag)}"
[ -n "$IMAGE_TAG" ] || config_error "nothing is deployed yet; run deploy.sh first"
image_exists "$IMAGE_TAG" || config_error "image divyang-api:$IMAGE_TAG does not exist on this server"
export IMAGE_TAG

compose up -d --wait --wait-timeout 180 db

if ! current="$(compose run --rm -T migrate alembic current </dev/null 2>/dev/null)"; then
  die "cannot read the schema version. If this is an older image, the database may be ahead of it; nothing was changed"
fi
if grep -q '(head)' <<<"$current"; then
  log "Database schema is up to date"
  exit 0
fi

if [ "$backup" -eq 1 ] && [ -n "$current" ]; then
  mkdir -p "$BACKUP_DIR"
  file="$BACKUP_DIR/pre-migration-$(date -u +%Y%m%dT%H%M%SZ).dump"
  log "Dumping the database to $file"
  # shellcheck disable=SC2016  # expanded inside the container
  compose exec -T db sh -c 'pg_dump -Fc -U "$POSTGRES_USER" -d "$POSTGRES_DB"' > "$file.partial" ||
    die "the pre-migration dump failed; nothing was migrated"
  # pg_restore --list reads the archive's table of contents, so a truncated file is caught here.
  compose exec -T db pg_restore --list < "$file.partial" >/dev/null ||
    die "the pre-migration dump is not readable; nothing was migrated"
  mv "$file.partial" "$file"
fi

log "Applying migrations"
compose run --rm -T migrate </dev/null || die "the migration failed; check the output above"

compose run --rm -T migrate alembic current </dev/null 2>/dev/null | grep -q '(head)' ||
  die "the migration finished but the schema is not at the latest revision"
log "Database schema is up to date"
