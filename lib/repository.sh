#!/usr/bin/env bash
# Callers supply a fixed repository, entry point and default revision.
run_repository_installer() (
  local project=$1 ref=$2 script=$3 bootstrap=$4
  shift 4
  local repository="https://github.com/syntaxbender/$project.git" checkout revision
  require_commands mktemp rm
  if ! command -v git >/dev/null || [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    [[ "$bootstrap" == yes ]] || die "Git ve CA sertifikaları eksik. Denetim veya önizleme sırasında paket kurulmaz."
    require_root
    require_command apt-get
    apt_update
    apt_install git ca-certificates
  fi
  require_command git

  checkout="$(mktemp -d /tmp/shman-${project}.XXXXXXXX)"
  trap 'rm -rf -- "$checkout"' EXIT

  info "$project deposu klonlanıyor."
  git clone --quiet --no-checkout -- "$repository" "$checkout"
  if ! revision="$(git -C "$checkout" rev-parse --verify --quiet --end-of-options "$ref^{commit}")"; then
    revision="$(git -C "$checkout" rev-parse --verify --quiet --end-of-options "refs/remotes/origin/$ref^{commit}")" ||
      die "Git referansı bulunamadı: $ref"
  fi

  git -C "$checkout" -c core.hooksPath=/dev/null checkout --quiet --detach "$revision"
  [[ -f "$checkout/$script" && ! -L "$checkout/$script" ]] || die "$project içinde $script bulunamadı."
  info "$project kurulumu (${revision:0:12})"
  # Rollout expects its checkout as cwd. Emailwiz resolves output paths from the caller.
  if [[ "$project" == quadlet-rollout ]]; then cd -- "$checkout" || exit 1; fi
  bash "$checkout/$script" "$@"
)
