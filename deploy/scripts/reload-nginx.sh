#!/usr/bin/env bash
# Reload Nginx so it picks up a renewed certificate, without dropping connections.
# Used as certbot's --deploy-hook.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
IMAGE_TAG="$(current_tag)"
export IMAGE_TAG="${IMAGE_TAG:-unknown}"
compose exec -T nginx nginx -t -q || die "the Nginx configuration is not valid; not reloading"
compose exec -T nginx nginx -s reload
log "Nginx reloaded"
