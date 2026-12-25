#!/usr/bin/env bash
# Is the stack healthy right now? Read-only. Suitable for cron or a monitoring agent.
# Checks container health, that only Nginx publishes ports, PostgreSQL, Redis, the schema
# version, and /health through Nginx. Exit 0 when everything passes.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
[ "$#" -eq 0 ] || config_error "healthcheck.sh takes no arguments"
. "$DEPLOY_DIR/scripts/http.sh"

preflight
IMAGE_TAG="${IMAGE_TAG:-$(current_tag)}"
export IMAGE_TAG="${IMAGE_TAG:-unknown}"

failures=0
pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; failures=$((failures + 1)); }

for service in db redis api nginx; do
  id="$(compose ps -q "$service")"
  if [ -z "$id" ]; then
    fail "$service: not running"
    continue
  fi
  state="$(docker inspect -f '{{.State.Health.Status}}' "$id")"
  if [ "$state" = "healthy" ]; then pass "$service: healthy"; else fail "$service: $state"; fi
  if [ "$service" != "nginx" ] && [ -n "$(docker port "$id")" ]; then
    fail "$service: publishes a port on the host"
  fi
done

if ! compose exec -T api python - < "$DEPLOY_DIR/scripts/container_check.py"; then
  failures=$((failures + 1))
fi

code="$(http_code /health)"
if [ "$code" = "200" ]; then pass "GET /health through Nginx: 200"; else fail "GET /health through Nginx: $code"; fi

[ "$failures" -eq 0 ] || die "$failures health check(s) failed"
log "Healthy"
