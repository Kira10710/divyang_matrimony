# shellcheck shell=bash
# HTTP helpers for healthcheck.sh and smoke-test.sh. Source after lib.sh.
# Requests go to this host. In https mode the real host name is used, so the certificate is
# verified exactly as a browser would. Set DIVYANG_CA_FILE to trust a private test CA.
NGINX_MODE="$(env_get NGINX_MODE)"
SERVER_NAME="$(env_get SERVER_NAME)"
HTTP_PORT="$(env_get HTTP_PORT 80)"
HTTPS_PORT="$(env_get HTTPS_PORT 443)"

curl_args=(--silent --show-error --max-time 20)
if [ "$NGINX_MODE" = "https" ]; then
  BASE_URL="https://$SERVER_NAME:$HTTPS_PORT"
  curl_args+=(--resolve "$SERVER_NAME:$HTTPS_PORT:127.0.0.1" --resolve "$SERVER_NAME:$HTTP_PORT:127.0.0.1")
  [ -z "${DIVYANG_CA_FILE:-}" ] || curl_args+=(--cacert "$DIVYANG_CA_FILE")
else
  # shellcheck disable=SC2034  # used by the scripts that source this file
  BASE_URL="http://127.0.0.1:$HTTP_PORT"
fi

# http_code PATH [curl options]: prints the status code, or 000 when there was no response.
http_code() {
  local path="$1"
  shift
  curl "${curl_args[@]}" -o /dev/null -w '%{http_code}' "$@" "$BASE_URL$path" 2>/dev/null || true
}

# http_headers URL: prints the response headers in lower case.
http_headers() {
  curl "${curl_args[@]}" -o /dev/null -D - "$1" 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr -d '\r' || true
}
