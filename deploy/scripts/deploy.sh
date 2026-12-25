#!/usr/bin/env bash
# First deployment, and every later update: check, build, migrate, start, verify.
# Safe to re-run. Never removes data and never downgrades the database.
#
#   deploy/scripts/deploy.sh              build the checked-out commit (reuses its image if already built)
#   deploy/scripts/deploy.sh --rebuild    build again even if an image for this commit exists
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

rebuild=0
for arg in "$@"; do
  case "$arg" in
    --rebuild) rebuild=1 ;;
    -h|--help) sed -n '2,7s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) config_error "unknown option: $arg" ;;
  esac
done

preflight
take_lock

if [ -z "${IMAGE_TAG:-}" ]; then
  IMAGE_TAG="$(git -C "$REPO_DIR" rev-parse --short=12 HEAD)" ||
    config_error "cannot read the git commit; set IMAGE_TAG explicitly"
  if [ -n "$(git -C "$REPO_DIR" status --porcelain -- backend)" ]; then
    warn "backend/ has uncommitted changes; tagging the image as -dirty and rebuilding it"
    IMAGE_TAG="$IMAGE_TAG-dirty"
    rebuild=1
  fi
fi
export IMAGE_TAG
previous="$(current_tag)"

if [ "$rebuild" -eq 1 ] || ! image_exists "$IMAGE_TAG"; then
  log "Building divyang-api:$IMAGE_TAG"
  compose build api
else
  log "Using the existing image divyang-api:$IMAGE_TAG"
fi

# Everything that can be rejected is rejected here, before the running stack is touched.
validate_app_config
validate_nginx_config

log "Starting PostgreSQL and Redis"
compose up -d --wait --wait-timeout 180 db redis

"$DEPLOY_DIR/scripts/migrate.sh"

on_failure() {
  warn "The new version did not become healthy. Recent API log:"
  compose logs --no-color --tail 30 api >&2 || true
  if [ -n "$previous" ] && [ "$previous" != "$IMAGE_TAG" ]; then
    warn "To go back to the previous version: deploy/scripts/restart.sh --tag $previous"
  fi
  exit 1
}

log "Starting the API and Nginx"
compose up -d --no-build --wait --wait-timeout 180 api || on_failure
compose up -d --no-build --no-deps --force-recreate --wait --wait-timeout 60 nginx || on_failure

"$DEPLOY_DIR/scripts/healthcheck.sh" || on_failure
"$DEPLOY_DIR/scripts/smoke-test.sh" || on_failure

record_tag "$IMAGE_TAG"
log "Deployed divyang-api:$IMAGE_TAG"
