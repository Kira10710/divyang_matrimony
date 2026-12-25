#!/usr/bin/env bash
# Recreate the API and Nginx containers. Never builds and never runs migrations.
#
#   deploy/scripts/restart.sh             restart the deployed version (also applies env or Nginx changes)
#   deploy/scripts/restart.sh --tag TAG   switch to an image that already exists (application rollback)
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tag=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --tag) tag="${2:-}"; [ -n "$tag" ] || config_error "--tag needs a value"; shift 2 ;;
    -h|--help) sed -n '2,5s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) config_error "unknown option: $1" ;;
  esac
done

preflight
take_lock

IMAGE_TAG="${tag:-$(current_tag)}"
[ -n "$IMAGE_TAG" ] || config_error "nothing is deployed yet; run deploy.sh first"
image_exists "$IMAGE_TAG" || config_error "image divyang-api:$IMAGE_TAG does not exist on this server"
export IMAGE_TAG

validate_app_config
validate_nginx_config

log "Restarting with divyang-api:$IMAGE_TAG"
compose up -d --wait --wait-timeout 180 db redis
compose up -d --no-build --no-deps --force-recreate --wait --wait-timeout 180 api ||
  { compose logs --no-color --tail 30 api >&2 || true; die "the API did not become healthy"; }
compose up -d --no-build --no-deps --force-recreate --wait --wait-timeout 60 nginx || die "Nginx did not become healthy"

"$DEPLOY_DIR/scripts/healthcheck.sh"
"$DEPLOY_DIR/scripts/smoke-test.sh"
record_tag "$IMAGE_TAG"
log "Running divyang-api:$IMAGE_TAG"
