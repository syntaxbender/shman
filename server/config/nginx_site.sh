#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/nginx.sh
source "$REPO_ROOT/lib/nginx.sh"

PROXY_PASS=""
DOMAIN=""
WWW_REDIRECT=0
WEBSOCKET_PASS=0
SSL_DISABLED=0

TARGET_CONFIG=""
ENABLED_CONFIG=""
TEMP_CONFIG=""

parse_arguments() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p|--proxy-pass)
        [[ $# -ge 2 && -n "${2:-}" ]] || die "--proxy-pass değer gerektirir."
        PROXY_PASS="$2"
        shift 2
        ;;
      -d|--domain)
        [[ $# -ge 2 && -n "${2:-}" ]] || die "--domain değer gerektirir."
        DOMAIN="$2"
        shift 2
        ;;
      -ws|--websocket)
        WEBSOCKET_PASS=1
        shift
        ;;
      -r|--www-redirect)
        WWW_REDIRECT=1
        shift
        ;;
      -dssl|--disable-ssl)
        SSL_DISABLED=1
        shift
        ;;
      *) die "Bilinmeyen seçenek: $1" ;;
    esac
  done
}

validate_inputs() {
  local proxy_regex='^https?://[^[:space:];]+$'

  [[ -n "$PROXY_PASS" && -n "$DOMAIN" ]] ||
    die "--proxy-pass ve --domain zorunludur."
  is_valid_domain "$DOMAIN" ||
    die "Geçersiz domain: $DOMAIN"
  [[ "$PROXY_PASS" =~ $proxy_regex ]] ||
    die "Geçersiz proxy adresi: $PROXY_PASS"

  TARGET_CONFIG="/etc/nginx/sites-available/${DOMAIN}.conf"
  ENABLED_CONFIG="/etc/nginx/sites-enabled/${DOMAIN}.conf"
}

render_config() {
  local server_name_line
  local websocket_line=""
  local listen_line
  local ssl_lines=""

  if [[ "$WWW_REDIRECT" -eq 1 ]]; then
    server_name_line="server_name www.$DOMAIN;"
  else
    server_name_line="server_name $DOMAIN;"
  fi

  if [[ "$WEBSOCKET_PASS" -eq 1 ]]; then
    websocket_line='proxy_set_header Connection $http_connection;
      proxy_set_header Upgrade $http_upgrade;'
  fi

  if [[ "$SSL_DISABLED" -eq 1 ]]; then
    listen_line="listen 80;"
  else
    listen_line="listen 443 ssl;"
    ssl_lines="ssl_certificate         /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key     /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    include                 /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam             /etc/letsencrypt/ssl-dhparams.pem;
    ssl_trusted_certificate /etc/letsencrypt/live/${DOMAIN}/chain.pem;
    ssl_stapling on;
    ssl_stapling_verify on;"
  fi

  TEMP_CONFIG="$(mktemp /etc/nginx/sites-available/.${DOMAIN}.XXXXXX.conf)"

  PROXY_PASS="$PROXY_PASS" \
  DOMAIN="$DOMAIN" \
  SERVER_NAME_LINE="$server_name_line" \
  WEBSOCKET_LINE="$websocket_line" \
  LISTEN_LINE="$listen_line" \
  SSL_LINES="$ssl_lines" \
    envsubst '${LISTEN_LINE} ${SERVER_NAME_LINE} ${PROXY_PASS} ${WEBSOCKET_LINE} ${SSL_LINES}' \
      <"$REPO_ROOT/templates/nginx/site.template" >"$TEMP_CONFIG"

  if [[ "$WWW_REDIRECT" -eq 1 ]]; then
    DOMAIN="$DOMAIN" LISTEN_LINE="$listen_line" SSL_LINES="$ssl_lines" \
      envsubst '${LISTEN_LINE} ${DOMAIN} ${SSL_LINES}' \
        <"$REPO_ROOT/templates/nginx/site_redirect.template" >>"$TEMP_CONFIG"
  fi
}

cleanup() {
  if [[ -n "$TEMP_CONFIG" ]]; then
    rm -f -- "$TEMP_CONFIG"
  fi
}

main() {
  require_root
  require_command_or_install nginx "sudo ./shman.sh --install server --nginx"
  require_command_or_install envsubst "sudo ./shman.sh --install server --nginx"
  require_commands mktemp install ln systemctl cp mv rm mkdir readlink
  parse_arguments "$@"
  validate_inputs
  render_config
  nginx_install_site "$TEMP_CONFIG" "$TARGET_CONFIG" "$ENABLED_CONFIG"
  echo "Nginx config uygulandı: $TARGET_CONFIG"
}

trap cleanup EXIT
main "$@"
