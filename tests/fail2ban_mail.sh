#!/usr/bin/env bash
set -euo pipefail
[[ ${EMAILWIZ_DISPOSABLE_STACK:-0} == 1 && -f /.dockerenv ]] || exit 1
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p /etc/emailwiz
touch /etc/emailwiz/owner.conf
systemctl() { :; }
fail2ban-client() {
  [[ $1 == reload ]] && return 0
  command fail2ban-client "$@"
}
(source "$REPO_ROOT/server/config/emailwiz_fail2ban.sh")
command fail2ban-client -d 2>/dev/null | grep 'CONTAINER_NAME=emailwiz'
echo "Fail2ban checks passed."
