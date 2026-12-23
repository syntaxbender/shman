#!/usr/bin/env bash
# Explicit administrator action. Do not change unrelated jails or jail.conf.
set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$REPO_ROOT/lib/common.sh"
source "$REPO_ROOT/lib/config.sh"
require_root
require_commands fail2ban-client systemctl
candidate=$(mktemp)
trap 'rm -f -- "$candidate"' EXIT
for jail in postfix postfix-sasl dovecot; do
  printf '[%s]\nenabled = true\nbackend = systemd\n' "$jail" >>"$candidate"
  if [[ -f /etc/emailwiz/owner.conf ]]; then
    printf 'journalmatch = CONTAINER_NAME=emailwiz\n' >>"$candidate"
  fi
done
install_config_file "$candidate" /etc/fail2ban/jail.d/emailwiz.local 0644 root root \
  /var/backups/shman/fail2ban fail2ban-client -t
systemctl enable --now fail2ban
fail2ban-client reload
