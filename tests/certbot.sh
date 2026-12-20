#!/usr/bin/env bash
set -euo pipefail

set --
source "$(dirname -- "${BASH_SOURCE[0]}")/../server/install.sh"

# Test the install plan without root, APT calls or changes to /etc.
package_is_installed() { [[ " $installed " == *" $1 "* ]]; }
apt_install() { plan="$*"; }
nginx_prepare_tls_files() { plan+=" +tls"; }
run_needrestart() { :; }
log() { :; }

check_plan() (
  local installed="$1" expected="$2" plan=""
  shift 2
  parse_arguments "$@"
  install_certbot
  if [[ "$plan" != "$expected" ]]; then
    printf 'FAIL installed=[%s] args=[%s] expected=[%s] actual=[%s]\n' \
      "$installed" "$*" "$expected" "$plan" >&2
    exit 1
  fi
)

check_plan '' 'certbot' --certbot
check_plan '' '' --nginx
check_plan '' '' --apache
check_plan '' 'certbot python3-certbot-nginx +tls' --nginx --certbot
check_plan '' 'certbot python3-certbot-apache' --certbot --apache
check_plan 'certbot' 'python3-certbot-nginx +tls' --nginx
check_plan 'certbot' 'python3-certbot-apache' --apache
check_plan 'nginx' 'certbot python3-certbot-nginx +tls' --certbot
check_plan 'apache2' 'certbot python3-certbot-apache' --certbot
check_plan 'nginx apache2' 'certbot python3-certbot-nginx python3-certbot-apache +tls' --certbot
check_plan 'apache2' 'certbot python3-certbot-nginx +tls' --certbot --nginx
check_plan 'nginx' 'certbot python3-certbot-apache' --apache --certbot
check_plan 'nginx certbot' '' --ssh
check_plan '' 'certbot python3-certbot-nginx python3-certbot-apache +tls' --all
echo 'Certbot package selection tests passed.'
