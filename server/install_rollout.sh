#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../lib/packages.sh
source "$REPO_ROOT/lib/packages.sh"

source "$REPO_ROOT/lib/repository.sh"
ref=eddadbff29af5e3d0f659e66d6b8c7d89b1effd2

usage() {
  cat <<'HELP'
Kullanım
  sudo ./shman.sh --install server --rollout [--rollout-ref REF] --domain ALAN_ADI --email EPOSTA KULLANICI [KULLANICI ...]

--rollout-ref, kurulum betiğinin alınacağı dalı, etiketi veya commit'i seçer.
Diğer parametreler doğrudan quadlet-rollout/install.sh betiğine iletilir.
HELP
}

if [[ "${1:-}" == --rollout-ref ]]; then
  [[ -n "${2:-}" && "$2" != -* ]] || die 'Geçerli bir --rollout-ref değeri bekleniyor.'
  ref=$2
  shift 2
fi
case "${1:-}" in
  ""|-h|--help) usage; exit 0 ;;
esac

require_root
run_repository_installer quadlet-rollout "$ref" install.sh yes "$@"
