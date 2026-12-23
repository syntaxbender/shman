#!/usr/bin/env bash
set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$REPO_ROOT/lib/common.sh"
source "$REPO_ROOT/lib/packages.sh"
source "$REPO_ROOT/lib/repository.sh"

ref=4a0b6f555bb118930a7364dbe7b75896c213a466
if [[ ${1:-} == --emailwiz-ref ]]; then
  [[ -n ${2:-} && $2 != -* ]] || die "--emailwiz-ref için dal, etiket veya commit belirt."
  ref=$2
  shift 2
fi
# The selected Emailwiz revision owns all installation options and validation.
bootstrap=yes
for arg in "$@"; do
  case "$arg" in
    --help|-h|--check|--render-dir) bootstrap=no ;;
  esac
done
if [[ $bootstrap == yes ]]; then require_root; fi
run_repository_installer emailwiz "$ref" emailwiz.sh "$bootstrap" "$@"
