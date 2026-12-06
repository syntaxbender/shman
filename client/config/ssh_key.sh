#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

KEY_NAME=""
KEY_DIR="/mnt/shman-ssh"
RAM_HOME=""
PRIVATE_KEY=""
PUBLIC_KEY=""
REMOTE_USER=""
REMOTE_HOST=""
SSH_PORT=""

require_dependencies() {
  require_command_or_install ssh "sudo ./shman.sh --install client --ssh"
  require_command_or_install ssh-keygen "sudo ./shman.sh --install client --ssh"
  require_command_or_install ssh-copy-id "sudo ./shman.sh --install client --ssh"
  require_commands sudo mount findmnt id mkdir chmod
}

harden_process_environment() {
  umask 077
  ulimit -c 0 || die "Core dump limiti kapatılamadı."
}

find_keepass_database() {
  command -v keepassxc-cli >/dev/null 2>&1 || return 0

  local setting config value item
  local list_item='^[[:blank:]]*("([^"\\]|\\.)*"|[^,"]+)[[:blank:]]*(,|$)'
  local -a configs=(
    "${KPXC_CONFIG_LOCAL:-${XDG_STATE_HOME:-$HOME/.local/state}/keepassxc/keepassxc.ini}"
    "${KPXC_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/keepassxc/keepassxc.ini}"
    "${XDG_CACHE_HOME:-$HOME/.cache}/keepassxc/keepassxc.ini"
  )

  for setting in LastActiveDatabase LastOpenedDatabases LastDatabases; do
    for config in "${configs[@]}"; do
      [[ -r "$config" && -f "$config" ]] || continue
      while IFS= read -r value; do
        value="${value%$'\r'}"
        while [[ "$value" =~ $list_item ]]; do
          item="${BASH_REMATCH[1]}"
          value="${value:${#BASH_REMATCH[0]}}"
          item="${item%"${item##*[![:blank:]]}"}"
          item="${item#\"}"
          item="${item%\"}"
          item="${item//\\\"/\"}"
          item="${item//\\\\/\\}"
          [[ "$item" == /* && "${item,,}" == *.kdbx && -f "$item" ]] || continue
          realpath -e -- "$item" && return 0
        done
      done < <(sed -n "s/^$setting=//p" "$config")
    done
  done
  return 0
}

read_key_name() {
  while true; do
    read -rp "SSH anahtar adı: " KEY_NAME

    if [[ "$KEY_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
      return 0
    fi

    echo "Anahtar adı yalnızca harf, rakam, nokta, alt çizgi ve tire içerebilir."
  done
}

prepare_ram_key_directory() {
  local current_filesystem=""
  local mount_options=""
  local user_id
  local group_id

  user_id="$(id -u)"
  group_id="$(id -g)"

  sudo mkdir -p "$KEY_DIR"

  if current_filesystem="$(findmnt -rn -M "$KEY_DIR" -o FSTYPE 2>/dev/null)"; then
    [[ "$current_filesystem" == "tmpfs" ]] ||
      die "$KEY_DIR başka bir dosya sistemi tarafından kullanılıyor."
    echo "Mevcut tmpfs kullanılacak: $KEY_DIR"
  else
    sudo mount -t tmpfs \
      -o "size=1M,noswap,mode=700,uid=$user_id,gid=$group_id" \
      tmpfs "$KEY_DIR" ||
      die "tmpfs bağlanamadı. Kernel noswap seçeneğini desteklemiyor olabilir."
  fi

  mount_options="$(findmnt -rn -M "$KEY_DIR" -o OPTIONS)"
  case ",$mount_options," in
    *,noswap,*) ;;
    *) die "$KEY_DIR tmpfs mount'unda noswap seçeneği etkin değil." ;;
  esac

  findmnt -no TARGET,FSTYPE,OPTIONS "$KEY_DIR"

  RAM_HOME="$KEY_DIR/client-home"
  mkdir -p "$RAM_HOME/.ssh"
  chmod 0700 "$RAM_HOME" "$RAM_HOME/.ssh"

  PRIVATE_KEY="$KEY_DIR/$KEY_NAME"
  PUBLIC_KEY="$PRIVATE_KEY.pub"

  if [[ -e "$PRIVATE_KEY" || -e "$PUBLIC_KEY" ]]; then
    die "Aynı isimde bir SSH anahtarı zaten var: $PRIVATE_KEY"
  fi
}

read_remote_user() {
  local answer

  while true; do
    read -rp "Uzak sunucudaki kullanıcı [$KEY_NAME]: " answer
    REMOTE_USER="${answer:-$KEY_NAME}"

    if user_is_valid_name "$REMOTE_USER"; then
      return 0
    fi

    echo "Geçerli bir Linux kullanıcı adı gir."
  done
}

read_remote_host() {
  while [[ -z "$REMOTE_HOST" ]]; do
    read -rp "Uzak sunucu IP adresi veya hostname: " REMOTE_HOST
  done
}

generate_ssh_key() {
  echo
  echo "Ed25519 anahtarı oluşturuluyor: $PRIVATE_KEY"
  echo "ssh-keygen parola sorarsa isteğe bağlı bir key parolası girebilirsin."

  ssh-keygen -t ed25519 -a 100 -C "$KEY_NAME" -f "$PRIVATE_KEY" || return 1
  chmod 0400 "$PRIVATE_KEY" || return 1
  chmod 0644 "$PUBLIC_KEY"
}

save_key_to_keepass() (
  set +x
  local database="$1"
  local entry="SSH $KEY_NAME"
  local db_password key_file lock_fd
  local key_passphrase=""

  printf 'KeePassXC veritabanı: %s\n' "$database"
  export -n db_password key_passphrase
  if ! IFS= read -rsp "KeePassXC ana parolası: " db_password; then
    warn "KeePassXC ana parolası okunamadı."
    return 1
  fi
  printf '\n'

  if ! ssh-keygen -y -P '' -f "$PRIVATE_KEY" >/dev/null 2>&1; then
    if ! IFS= read -rsp "SSH anahtarına verdiğin parolayı KeePassXC için tekrar gir: " key_passphrase ||
      [[ -z "$key_passphrase" ]]; then
      warn "Otomatik yükleme için SSH anahtar parolasını KeePassXC kaydına girmen gerekir."
    fi
    printf '\n'
  fi

  # Coordinate Shman invocations that write to the same database directory.
  if ! { exec {lock_fd}<"${database%/*}/" && flock -n "$lock_fd"; }; then
    warn "KeePassXC kayıt kilidi alınamadı."
    return 1
  fi

  if ! builtin printf '%s\n' "$db_password" "$key_passphrase" | keepassxc-cli add --quiet --password-prompt \
    --username "$REMOTE_USER" --url "ssh://$REMOTE_HOST:$SSH_PORT" "$database" "$entry"; then
    warn "KeePassXC kaydı oluşturulamadı. Dosya ekleme adımı atlandı."
    return 1
  fi
  info "KeePassXC kaydı oluşturuldu: $entry"

  for key_file in "$PRIVATE_KEY" "$PUBLIC_KEY"; do
    if ! builtin printf '%s\n' "$db_password" | keepassxc-cli attachment-import --quiet \
      "$database" "$entry" "${key_file##*/}" "$key_file"; then
      warn "KeePassXC dosya eki eklenemedi: ${key_file##*/}"
      return 1
    fi
    info "KeePassXC dosya eki eklendi: ${key_file##*/}"
  done

  # KeePassXC stores per-entry SSH Agent settings as an XML attachment.
  if builtin printf '%s\n' "$db_password" | keepassxc-cli attachment-import --quiet \
    "$database" "$entry" KeeAgent.settings <(cat <<EOF
<EntrySettings>
  <AllowUseOfSshKey>true</AllowUseOfSshKey>
  <AddAtDatabaseOpen>true</AddAtDatabaseOpen>
  <RemoveAtDatabaseClose>true</RemoveAtDatabaseClose>
  <Location>
    <SelectedType>attachment</SelectedType>
    <AttachmentName>${PRIVATE_KEY##*/}</AttachmentName>
  </Location>
</EntrySettings>
EOF
  ); then
    info "KeePassXC SSH Agent ayarı kaydedildi."
  else
    warn "Anahtarlar KeePassXC'ye kaydedildi. SSH Agent ayarı eklenemedi."
  fi
)

copy_public_key() {
  echo
  echo "Public key $REMOTE_USER@$REMOTE_HOST hesabına kopyalanıyor."
  echo "Hedef kullanıcının mevcut parolası veya çalışan bir SSH erişimi gerekebilir."

  if ! HOME="$RAM_HOME" ssh-copy-id \
    -o "UserKnownHostsFile=$KEY_DIR/known_hosts" \
    -i "$PUBLIC_KEY" -p "$SSH_PORT" \
    "$REMOTE_USER@$REMOTE_HOST"; then
    echo "Anahtar dosyaları tmpfs üzerinde duruyor." >&2
    echo "Tekrar denemek için:" >&2
    echo "  HOME=$RAM_HOME ssh-copy-id -o UserKnownHostsFile=$KEY_DIR/known_hosts -i $PUBLIC_KEY -p $SSH_PORT $REMOTE_USER@$REMOTE_HOST" >&2
    die "Public key kopyalanamadı. Hedef kullanıcının SSH erişimini kontrol et."
  fi
}

print_completion_summary() {
  local keepass_database="$1"

  echo
  echo "SSH anahtarı oluşturuldu ve kopyalandı:"
  echo "  Private key : $PRIVATE_KEY"
  echo "  Public key  : $PUBLIC_KEY"
  echo "  Comment     : $KEY_NAME"
  echo "  Uzak hesap  : $REMOTE_USER@$REMOTE_HOST"
  echo "  SSH portu   : $SSH_PORT"
  echo "  Depolama    : tmpfs (noswap)"
  if [[ -n "$keepass_database" ]]; then
    echo "  KeePassXC   : $keepass_database"
    echo "  Kayıt adı   : SSH $KEY_NAME"
  fi
  echo
  echo "Yeniden başlatma veya unmount sonrası RAM'deki dosyalar silinir."
  if [[ -z "$keepass_database" ]]; then
    echo "Anahtar çiftinin KeePassXC kaydı tamamlanmadı."
  fi
  echo
  echo "Bağlantı testi:"
  echo "  ssh -o UserKnownHostsFile=$KEY_DIR/known_hosts -i $PRIVATE_KEY -p $SSH_PORT $REMOTE_USER@$REMOTE_HOST"
  echo
  echo "RAM'deki anahtar dosyalarını kaldırmak için:"
  echo "  sudo umount $KEY_DIR"
}

main() {
  local database saved_database=""

  harden_process_environment
  require_dependencies
  read_key_name
  prepare_ram_key_directory
  read_remote_user
  read_remote_host
  read_port "Uzak SSH portu" 22 SSH_PORT
  generate_ssh_key
  database="$(find_keepass_database)"
  if [[ -n "$database" ]] && save_key_to_keepass "$database"; then
    saved_database="$database"
  fi
  copy_public_key
  print_completion_summary "$saved_database"
}

main "$@"
