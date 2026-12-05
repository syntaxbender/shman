#!/usr/bin/env bash

die() {
  echo "Hata: $*" >&2
  exit 1
}

info() {
  echo "[INFO] $*"
}

warn() {
  echo "[WARN] $*" >&2
}

require_root() {
  [[ "$EUID" -eq 0 ]] || die "Bu script root olarak çalıştırılmalıdır."
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Gerekli komut bulunamadı: $1"
}

require_commands() {
  local command_name

  for command_name in "$@"; do
    require_command "$command_name"
  done
}

require_command_or_install() {
  local command_name="$1"
  local install_hint="$2"

  command -v "$command_name" >/dev/null 2>&1 ||
    die "Gerekli komut bulunamadı: $command_name. Önce çalıştır: $install_hint"
}

is_valid_domain() {
  local domain="$1"

  [[ "$domain" =~ ^([a-zA-Z0-9-]+\.)+[a-zA-Z0-9-]{2,63}$ ]]
}

is_valid_port() {
  local port="$1"

  [[ "$port" =~ ^[0-9]{1,5}$ ]] &&
    ((10#$port >= 1 && 10#$port <= 65535))
}

ask_default_yes() {
  ask_yes_no "$1 [Y/n]" yes
}

ask_default_no() {
  ask_yes_no "$1 [y/N]" no
}

ask_yes_no() {
  local prompt="$1"
  local default_answer="$2"
  local answer

  while true; do
    read -rp "$prompt: " answer || die "Yanıt okunamadı."
    answer="${answer:-$default_answer}"
    case "${answer,,}" in
      y|yes|e|evet) return 0 ;;
      n|no|h|hayir|hayır) return 1 ;;
      *) echo "Lütfen y veya n gir." ;;
    esac
  done
}

read_port() {
  local prompt="$1"
  local default_port="$2"
  local result_name="$3"
  local answer
  local -n result="$result_name"

  while true; do
    read -rp "$prompt [$default_port]: " answer || die "Port okunamadı."
    answer="${answer:-$default_port}"

    if is_valid_port "$answer"; then
      result="$((10#$answer))"
      return 0
    fi

    echo "Geçerli bir port gir (1-65535)."
  done
}
