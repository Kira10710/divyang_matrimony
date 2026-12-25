#!/usr/bin/env bash
# Checks the public behaviour of a running deployment through Nginx: routing, blocked
# documentation, authentication required, headers, body limit and TLS rules.
# Read-only: it creates no accounts, sends no OTP and attempts no login.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
[ "$#" -eq 0 ] || config_error "smoke-test.sh takes no arguments"
. "$DEPLOY_DIR/scripts/http.sh"

preflight
failures=0
expect() {  # expect DESCRIPTION WANTED ACTUAL
  if [ "$2" = "$3" ]; then
    printf 'ok   %s: %s\n' "$1" "$3"
  else
    printf 'FAIL %s: expected %s, got %s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}
has() { if grep -q "$1" <<<"$headers"; then echo yes; else echo no; fi; }

expect "GET /health" 200 "$(http_code /health)"
headers="$(http_headers "$BASE_URL/health")"

if [ "$NGINX_MODE" = "bootstrap" ]; then
  expect "API is not served without TLS" 503 "$(http_code /api/v1/health)"
else
  expect "GET /api/v1/health" 200 "$(http_code /api/v1/health)"
  expect "GET /api/v1/auth/me without a token" 401 "$(http_code /api/v1/auth/me)"
  expect "admin photo queue without a token" 401 "$(http_code /api/admin/photos/moderation-queue)"
  for path in / /docs /redoc /openapi.json /metrics /.env; do
    expect "GET $path is not exposed" 404 "$(http_code "$path")"
  done
  expect "2 MB request body is refused" 413 \
    "$(head -c 2097152 /dev/zero | http_code /api/v1/auth/login-admin -X POST -H 'Content-Type: application/json' --data-binary @-)"
  expect "X-Content-Type-Options" yes "$(has '^x-content-type-options: nosniff')"
  expect "X-Frame-Options" yes "$(has '^x-frame-options: deny')"
  expect "Content-Security-Policy" yes "$(has '^content-security-policy: ')"
  expect "X-Request-ID" yes "$(has '^x-request-id: ')"
fi
expect "Server header hides the version" no "$(has '^server: .*[0-9]')"

if [ "$NGINX_MODE" = "https" ]; then
  expect "HSTS over HTTPS" yes "$(has '^strict-transport-security: max-age=')"
  headers="$(http_headers "http://$SERVER_NAME:$HTTP_PORT/api/v1/health")"
  expect "HTTP redirects to HTTPS" yes "$(has "^location: https://$(tr '[:upper:]' '[:lower:]' <<<"$SERVER_NAME")/")"
  expect "no HSTS over HTTP" no "$(has '^strict-transport-security')"
else
  expect "no HSTS without HTTPS" no "$(has '^strict-transport-security')"
fi

[ "$failures" -eq 0 ] || die "$failures smoke test(s) failed"
log "Smoke tests passed"
