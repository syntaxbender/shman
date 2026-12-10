#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../lib/common.sh
source "$REPO_ROOT/lib/common.sh"

repository=https://github.com/syntaxbender/quadlet-rollout.git
ref=b0aebf672d78771d884e991d97ceaa371bb30ef5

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
require_commands git mktemp rm

checkout="$(mktemp -d /tmp/shman-rollout.XXXXXXXX)"
trap 'rm -rf -- "$checkout"' EXIT

info 'Quadlet Rollout deposu klonlanıyor.'
git clone --quiet --no-checkout -- "$repository" "$checkout"
if ! revision="$(git -C "$checkout" rev-parse --verify --quiet --end-of-options "$ref^{commit}")"; then
  revision="$(git -C "$checkout" rev-parse --verify --quiet --end-of-options "refs/remotes/origin/$ref^{commit}")" ||
    die "Rollout referansı bulunamadı: $ref"
fi

git -C "$checkout" -c core.hooksPath=/dev/null checkout --quiet --detach "$revision"
cd -- "$checkout"
[[ -f install.sh ]] || die "Seçilen rollout sürümünde install.sh bulunamadı."
info "Quadlet Rollout kurulumu çalıştırılıyor (${revision:0:12})."
bash ./install.sh "$@"
