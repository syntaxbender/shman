#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/gpg.sh
source "$REPO_ROOT/lib/gpg.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

profile_exists_in_fwknoprc() {
  local profile="$1"
  [[ -f "$HOME/.fwknoprc" ]] || return 1
  grep -Fxq "[$profile]" "$HOME/.fwknoprc"
}

PROFILE=""
SERVER_HOST=""
SERVER_USER=""
SERVER_SSH_PORT=""
SSH_KEY_FILE=""
SPA_PORT=""
SSH_ACCESS_PORT=""
CLIENT_GPG_PASS=""
CLIENT_GPG_NAME=""
CLIENT_GPG_EMAIL=""
SERVER_PUB_BASENAME=""
HMAC_BASENAME=""
CLIENT_PUB_BASENAME=""
EXISTING_CLIENT_KEY_FPR=""
LOCAL_TMP=""
REMOTE_HOME=""
SERVER_PUB_REMOTE=""
HMAC_REMOTE=""
CLIENT_PUB_REMOTE=""
CLIENT_KEY_ID=""
CLIENT_KEY_FPR=""
SERVER_KEY_ID=""
SERVER_KEY_FPR=""
SSH_OPTS=()
SCP_OPTS=()

collect_inputs() {
  read -rp "Profile adı, örn mail-prod: " PROFILE
  [[ -n "$PROFILE" ]] || die "Profile boş olamaz."

  read -rp "Server host/domain/IP: " SERVER_HOST
  [[ -n "$SERVER_HOST" ]] || die "Server host boş olamaz."

  read -rp "Server SSH user [ubuntu]: " SERVER_USER
  SERVER_USER="${SERVER_USER:-ubuntu}"
  user_is_valid_name "$SERVER_USER" || die "Geçersiz kullanıcı adı: $SERVER_USER"

  read -rp "Server SSH port for scp [22]: " SERVER_SSH_PORT
  SERVER_SSH_PORT="${SERVER_SSH_PORT:-22}"
  is_valid_port "$SERVER_SSH_PORT" || die "Geçersiz SSH portu: $SERVER_SSH_PORT"
  SERVER_SSH_PORT="$((10#$SERVER_SSH_PORT))"

  read -rp "SSH private key path (boşsa default ssh config): " SSH_KEY_FILE

  read -rp "SPA UDP port for this server: " SPA_PORT
  is_valid_port "$SPA_PORT" || die "Geçersiz SPA portu: $SPA_PORT"
  SPA_PORT="$((10#$SPA_PORT))"

  read -rp "SSH access port to open via fwknop [22]: " SSH_ACCESS_PORT
  SSH_ACCESS_PORT="${SSH_ACCESS_PORT:-22}"
  is_valid_port "$SSH_ACCESS_PORT" || die "Geçersiz SSH access portu: $SSH_ACCESS_PORT"
  SSH_ACCESS_PORT="$((10#$SSH_ACCESS_PORT))"

  read -rsp "Client GPG passphrase for this profile (boş olabilir): " CLIENT_GPG_PASS
  echo
}

derive_profile_values() {
  CLIENT_GPG_NAME="client-${PROFILE}"
  CLIENT_GPG_EMAIL="client-${PROFILE}@fwknop.local"
  SERVER_PUB_BASENAME="fwknop-${PROFILE}-server-pub.asc"
  HMAC_BASENAME="fwknop-${PROFILE}-hmac.key"
  CLIENT_PUB_BASENAME="fwknop-${PROFILE}-client-pub.asc"
}

confirm_profile_replacement() {
  local profile_exists=0

  EXISTING_CLIENT_KEY_FPR="$(gpg_secret_key_fingerprint "" "$CLIENT_GPG_EMAIL" || true)"
  if profile_exists_in_fwknoprc "$PROFILE"; then profile_exists=1; fi
  if (( !profile_exists )) && [[ -z "$EXISTING_CLIENT_KEY_FPR" ]]; then
    return 0
  fi

  warn "Bu profile ait mevcut kayıtlar bulundu."
  (( profile_exists )) && echo "  - ~/.fwknoprc içinde profile bloğu: [$PROFILE]"
  [[ -n "$EXISTING_CLIENT_KEY_FPR" ]] && echo "  - Client secret key: $CLIENT_GPG_EMAIL"
  echo

  ask_default_no "Overwrite edilsin mi?" ||
    die "Kullanıcı iptal etti. Overwrite yapılmadı."
}

validate_dependencies() {
  require_command_or_install fwknop "sudo ./shman.sh --install client --fwknop"
  require_command_or_install gpg "sudo ./shman.sh --install client --fwknop"
  require_command_or_install ssh "sudo ./shman.sh --install client --fwknop"
  require_command_or_install scp "sudo ./shman.sh --install client --fwknop"
  require_commands awk grep mktemp chmod mv rm mkdir tr install cp
}

configure_ssh_options() {
  SSH_OPTS=(-p "$SERVER_SSH_PORT")
  SCP_OPTS=(-P "$SERVER_SSH_PORT")

  if [[ -z "$SSH_KEY_FILE" ]]; then
    return 0
  fi

  [[ -f "$SSH_KEY_FILE" ]] || die "SSH private key bulunamadı: $SSH_KEY_FILE"
  SSH_OPTS+=(-i "$SSH_KEY_FILE" -o IdentitiesOnly=yes)
  SCP_OPTS+=(-i "$SSH_KEY_FILE" -o IdentitiesOnly=yes)
}

discover_remote_paths() {
  info "Server kullanıcısının home dizini uzaktan okunuyor..."
  REMOTE_HOME="$(ssh "${SSH_OPTS[@]}" "$SERVER_USER@$SERVER_HOST" 'printf %s "$HOME"')"
  [[ -n "$REMOTE_HOME" ]] || die "Remote home dizini okunamadı: $SERVER_USER@$SERVER_HOST"

  SERVER_PUB_REMOTE="$REMOTE_HOME/$SERVER_PUB_BASENAME"
  HMAC_REMOTE="$REMOTE_HOME/$HMAC_BASENAME"
  CLIENT_PUB_REMOTE="$REMOTE_HOME/$CLIENT_PUB_BASENAME"
}

print_derived_values() {
  info "Türetilen değerler:"
  echo "  Client GPG UID: $CLIENT_GPG_NAME <$CLIENT_GPG_EMAIL>"
  echo "  Server public key remote: $SERVER_PUB_REMOTE"
  echo "  HMAC remote: $HMAC_REMOTE"
  echo "  Client public key remote output: $CLIENT_PUB_REMOTE"
}

download_server_material() {
  info "Server public key ve profile bazlı HMAC key client'a çekiliyor..."
  scp "${SCP_OPTS[@]}" "$SERVER_USER@$SERVER_HOST:$SERVER_PUB_REMOTE" "$LOCAL_TMP/server-pub.asc"
  scp "${SCP_OPTS[@]}" "$SERVER_USER@$SERVER_HOST:$HMAC_REMOTE" "$LOCAL_TMP/hmac.key"
  chmod 600 "$LOCAL_TMP/hmac.key"
}

create_client_gpg_key() {
  if [[ -n "$EXISTING_CLIENT_KEY_FPR" ]]; then
    gpg_delete_key "" "$EXISTING_CLIENT_KEY_FPR"
  fi
  info "Client GPG key oluşturuluyor (RSA/RSA 2048, 1y)."
  gpg_generate_rsa_key "" "$CLIENT_GPG_NAME" "$CLIENT_GPG_EMAIL" "$CLIENT_GPG_PASS"

  CLIENT_KEY_ID="$(gpg_secret_key_id "" "$CLIENT_GPG_EMAIL")" || die "Client GPG key ID bulunamadı."

  CLIENT_KEY_FPR="$(gpg_secret_key_fingerprint "" "$CLIENT_GPG_EMAIL")" || die "Client GPG key fingerprint bulunamadı."
}

export_client_public_key() {
  info "Client public key export ediliyor..."
  gpg --armor --export "$CLIENT_KEY_ID" >"$LOCAL_TMP/client-pub.asc"
}

import_and_sign_server_key() {
  info "Server public key import ediliyor..."
  gpg --import "$LOCAL_TMP/server-pub.asc"

  SERVER_KEY_ID="$(gpg_public_key_id_from_file "" "$LOCAL_TMP/server-pub.asc")" || die "Server public key ID bulunamadı."

  SERVER_KEY_FPR="$(gpg_public_key_fingerprint "" "$SERVER_KEY_ID")" || die "Server public key fingerprint bulunamadı."

  info "Server public key client private key ile imzalanıyor..."
  gpg_sign_key "" "$CLIENT_KEY_FPR" "$SERVER_KEY_FPR" "$CLIENT_GPG_PASS"

  info "Server public key ownertrust seviyesi ayarlanıyor (2 = I do NOT trust)..."
  gpg_set_ownertrust "" "$SERVER_KEY_FPR" 2
}

upload_client_public_key() {
  info "Client public key server'a gönderiliyor..."
  scp "${SCP_OPTS[@]}" "$LOCAL_TMP/client-pub.asc" "$SERVER_USER@$SERVER_HOST:$CLIENT_PUB_REMOTE"
}

write_fwknop_profile() {
  local hmac_key
  local client_gpg_pw_cfg=""
  local candidate="$LOCAL_TMP/fwknoprc"

  hmac_key="$(tr -d '\r\n' <"$LOCAL_TMP/hmac.key")"
  [[ -n "$hmac_key" ]] || die "HMAC key okunamadı."

  if [[ -n "$CLIENT_GPG_PASS" ]]; then
    client_gpg_pw_cfg="GPG_SIGNING_PW              $CLIENT_GPG_PASS"
  fi

  info "~/.fwknoprc içine yeni profile ekleniyor..."
  if [[ -f "$HOME/.fwknoprc" ]]; then
    awk -v section="[$PROFILE]" '
      $0 == section { skip=1; next }
      /^\[/ { skip=0 }
      !skip { print }
    ' "$HOME/.fwknoprc" >"$candidate"
  fi
  cat >>"$candidate" <<EOF

[$PROFILE]
ACCESS                      tcp/$SSH_ACCESS_PORT
SPA_SERVER                  $SERVER_HOST
SPA_SERVER_PROTO            udp
SPA_SERVER_PORT             $SPA_PORT
ALLOW_IP                    resolve

USE_GPG                     Y
GPG_RECIPIENT               $SERVER_KEY_ID
GPG_SIGNER                  $CLIENT_KEY_FPR
$client_gpg_pw_cfg

USE_HMAC                    Y
HMAC_KEY_BASE64             $hmac_key
HMAC_DIGEST_TYPE            sha512
EOF
  install_config_file \
    "$candidate" "$HOME/.fwknoprc" 0600 - - \
    "$HOME/.local/state/shman/backups/fwknop"
}

print_completion_summary() {
  cat <<EOF

========================================
CLIENT EXCHANGE OK
========================================

Profile:
  $PROFILE

SPA UDP port:
  $SPA_PORT

SSH access port:
  $SSH_ACCESS_PORT

Client key ID:
  $CLIENT_KEY_ID

Server key ID:
  $SERVER_KEY_ID

Client public key server'a gönderildi:
  $CLIENT_PUB_REMOTE

Sonraki adım server tarafında:
  sudo ./shman.sh --config server fwknop-finalize

Finalize sırasında aynı profile adını ve SPA portunu gir.

Test:
  fwknop -n $PROFILE -vv
  ssh -p $SSH_ACCESS_PORT $SERVER_USER@$SERVER_HOST

EOF
}

cleanup() {
  if [[ -n "$LOCAL_TMP" ]]; then
    rm -rf -- "$LOCAL_TMP"
  fi
}

main() {
  validate_dependencies
  collect_inputs
  derive_profile_values
  confirm_profile_replacement
  LOCAL_TMP="$(mktemp -d)"
  configure_ssh_options
  discover_remote_paths
  print_derived_values
  download_server_material
  create_client_gpg_key
  export_client_public_key
  import_and_sign_server_key
  upload_client_public_key
  write_fwknop_profile
  print_completion_summary
}

trap cleanup EXIT
main "$@"
