#!/usr/bin/env bash
# Use a local Git remote. No network, host configuration or package changes.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
git init -q -b main source
cat >source/emailwiz.sh <<'ENTRY'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$0" >"$RESULT/entry"
printf '%s\0' "$@" >"$RESULT/args"
pwd >"$RESULT/pwd"
exit "${STATUS:-0}"
ENTRY
git -C source add emailwiz.sh
git -C source -c user.name=Test -c user.email=test@example.org commit -qm fixture
commit=$(git -C source rev-parse HEAD)
git -C source tag v1
git -C source branch feature/mail
export RESULT="$work" GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.file://$work/source.insteadOf"
export GIT_CONFIG_VALUE_0=https://github.com/syntaxbender/emailwiz.git
args=(--mode quadlet --user emailwiz --render-dir 'output with spaces' --custom-option '*' --literal '')
printf '%s\0' "${args[@]}" >expected
for ref in "$commit" v1 feature/mail; do
  "$root/shman.sh" --install server --emailwiz --emailwiz-ref "$ref" "${args[@]}"
  cmp expected args
  [[ $(cat pwd) == "$work" && ! -e $(dirname "$(cat entry)") ]]
done
status=0
STATUS=17 "$root/shman.sh" --install server --emailwiz --emailwiz-ref v1 --check || status=$?
[[ $status == 17 && ! -e $(dirname "$(cat entry)") ]]
if "$root/shman.sh" --install server --emailwiz --emailwiz-ref invalid --check; then exit 1; fi
# Rollout still resolves paths relative to its own checkout.
source "$root/lib/common.sh"
source "$root/lib/repository.sh"
export GIT_CONFIG_VALUE_0=https://github.com/syntaxbender/quadlet-rollout.git
run_repository_installer quadlet-rollout "$commit" emailwiz.sh no --domain example.com
[[ $(cat pwd) == "$(dirname "$(cat entry)")" && ! -e $(cat pwd) ]]
echo 'Repository selection, forwarding, exit status and cleanup passed'
