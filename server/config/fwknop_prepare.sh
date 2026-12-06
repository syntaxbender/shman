#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/gpg.sh
source "$REPO_ROOT/lib/gpg.sh"
# shellcheck source=../../lib/packages.sh
source "$REPO_ROOT/lib/packages.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

PROFILE=""
SERVER_USER=""
SERVER_GPG_PASS=""
ROOT_GPG_HOME="/root/.gnupg"
SERVER_HOME=""
SERVER_GPG_NAME=""
SERVER_GPG_EMAIL=""
SERVER_PUB_OUT=""
HMAC_FILE=""
EXISTING_SERVER_KEY_FPR=""
SERVER_KEY_ID=""

collect_inputs() {
  read -rp "Profile adı, örn mail-prod: " PROFILE
  [[ -n "$PROFILE" ]] || die "Profile boş olamaz."

  read -rp "Server SSH kullanıcısı [${SUDO_USER:-ubuntu}]: " SERVER_USER
  SERVER_USER="${SERVER_USER:-${SUDO_USER:-ubuntu}}"
  user_is_valid_name "$SERVER_USER" || die "Geçersiz kullanıcı adı: $SERVER_USER"

  read -rsp "Server GPG passphrase (boş olabilir): " SERVER_GPG_PASS
  echo
}

derive_paths() {
  SERVER_HOME="$(user_get_home "$SERVER_USER")"
  [[ -d "$SERVER_HOME" ]] || die "Kullanıcı home dizini bulunamadı: $SERVER_HOME"

  SERVER_GPG_NAME="server-${PROFILE}"
  SERVER_GPG_EMAIL="server-${PROFILE}@fwknop.local"
  SERVER_PUB_OUT="$SERVER_HOME/fwknop-${PROFILE}-server-pub.asc"
  HMAC_FILE="$SERVER_HOME/fwknop-${PROFILE}-hmac.key"
}

print_derived_values() {
  info "Türetilen değerler:"
  echo "  Server GPG UID: $SERVER_GPG_NAME <$SERVER_GPG_EMAIL>"
  echo "  Server public key: $SERVER_PUB_OUT"
  echo "  HMAC key: $HMAC_FILE"
}

prepare_gpg_home() {
  mkdir -p "$ROOT_GPG_HOME"
  chmod 700 "$ROOT_GPG_HOME"
}

remove_existing_artifacts() {
  local have_public_key=0 have_hmac=0

  EXISTING_SERVER_KEY_FPR="$(gpg_secret_key_fingerprint "$ROOT_GPG_HOME" "$SERVER_GPG_EMAIL" || true)"
  [[ ! -e "$SERVER_PUB_OUT" && ! -L "$SERVER_PUB_OUT" ]] || have_public_key=1
  [[ ! -e "$HMAC_FILE" && ! -L "$HMAC_FILE" ]] || have_hmac=1
  if [[ -z "$EXISTING_SERVER_KEY_FPR" ]] && (( !have_public_key && !have_hmac )); then
    return 0
  fi

  warn "Bu profile ait mevcut key/dosyalar bulundu."
  [[ -n "$EXISTING_SERVER_KEY_FPR" ]] && echo "  - Server secret key: $SERVER_GPG_EMAIL"
  (( have_public_key )) && echo "  - Server public key dosyası: $SERVER_PUB_OUT"
  (( have_hmac )) && echo "  - HMAC dosyası: $HMAC_FILE"
  echo

  ask_default_no "Overwrite edilsin mi?" ||
    die "Kullanıcı iptal etti. Overwrite yapılmadı."

  if [[ -n "$EXISTING_SERVER_KEY_FPR" ]]; then
    gpg_delete_key "$ROOT_GPG_HOME" "$EXISTING_SERVER_KEY_FPR"
  fi
  (( !have_public_key )) || rm -f -- "$SERVER_PUB_OUT"
  (( !have_hmac )) || rm -f -- "$HMAC_FILE"
}

validate_dependencies() {
  require_commands gpg openssl awk cut tr chown chmod rm
  require_packages \
    "sudo ./shman.sh --install server --fwknop" \
    fwknop-server fwknop-client gnupg iptables-persistent netfilter-persistent openssl
}

disable_ufw() {
  if command -v ufw >/dev/null 2>&1; then
    info "UFW kapatılıyor..."
    ufw disable || true
  else
    info "UFW kurulu değil; kapatma adımı atlandı."
  fi

  info "iptables/IPv6 yönetimi yapılmıyor."
  info "Firewall kuralları bu script tarafından oluşturulmaz."
}

create_server_gpg_key() {
  info "Server GPG key root keyring altında oluşturuluyor (RSA/RSA 2048, 1y)."
  gpg_generate_rsa_key \
    "$ROOT_GPG_HOME" "$SERVER_GPG_NAME" "$SERVER_GPG_EMAIL" "$SERVER_GPG_PASS"
  SERVER_KEY_ID="$(gpg_secret_key_id "$ROOT_GPG_HOME" "$SERVER_GPG_EMAIL")" || die "Server GPG key ID bulunamadı."
}

export_server_public_key() {
  info "Server public key export ediliyor..."
  gpg --homedir "$ROOT_GPG_HOME" --armor --export "$SERVER_KEY_ID" >"$SERVER_PUB_OUT"
  chown "$SERVER_USER:$SERVER_USER" "$SERVER_PUB_OUT"
  chmod 644 "$SERVER_PUB_OUT"
}

create_hmac_key() {
  local hmac_key

  info "Profile bazlı HMAC key üretiliyor..."
  hmac_key="$(openssl rand -base64 64 | tr -d '\r\n')"
  [[ -n "$hmac_key" ]] || die "HMAC key üretilemedi."
  printf '%s' "$hmac_key" >"$HMAC_FILE"
  chown "$SERVER_USER:$SERVER_USER" "$HMAC_FILE"
  chmod 600 "$HMAC_FILE"
}

print_completion_summary() {
  cat <<EOF

========================================
SERVER PREPARE OK
========================================

Profile:
  $PROFILE

Server GPG UID:
  $SERVER_GPG_EMAIL

Server GPG key ID:
  $SERVER_KEY_ID

Server public key:
  $SERVER_PUB_OUT

HMAC key:
  $HMAC_FILE

Sonraki adım client tarafında:
  ./shman.sh --config client fwknop-exchange

Client exchange sırasında aynı profile adını kullan.
Server finalize adımında interface ve SPA port bilgisi istenecek.

EOF
}

main() {
  require_root
  validate_dependencies
  collect_inputs
  derive_paths
  print_derived_values
  prepare_gpg_home
  remove_existing_artifacts
  disable_ufw
  create_server_gpg_key
  export_server_public_key
  create_hmac_key
  print_completion_summary
}

main "$@"
