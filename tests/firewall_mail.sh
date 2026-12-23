#!/usr/bin/env bash
# No system or package changes, no Podman daemon or network needed.
set -euo pipefail
set --
source "$(dirname -- "${BASH_SOURCE[0]}")/../server/install.sh"
testdir=$(mktemp -d)
trap 'rm -rf -- "$testdir"' EXIT
(
  source "$REPO_ROOT/server/config/firewall.sh"
  ask_default_yes() { return 0; }
  ask_default_no() { return 1; }
  collect_mail_preferences
  [[ ${TCP_PORTS[*]} == "25 465 587 993" ]]
  TCP_PORTS=()
  ask_default_no() { return 0; }
  collect_mail_preferences < <(printf '\n\n')
  [[ ${TCP_PORTS[*]} == "25 465 587 993 995" ]]
  [[ $MAIL_PROXY_PORTS == 10025,10465,10587,10993,10995 ]]
  fake_save() { printf '%s\n' '*filter' ':INPUT ACCEPT [0:0]' ':OUTPUT ACCEPT [0:0]' COMMIT; }
  build_filter_ruleset ipv4 fake_save "$testdir/filter"
  grep -E '^-A OUTPUT .*shman-mail-proxy -j REJECT$' "$testdir/filter"
  ! grep -Eq -- '--dport (110|143) ' "$testdir/filter"
  rm -f -- "${TEMP_FILES[@]}"
)
echo "Mail firewall tests passed."
