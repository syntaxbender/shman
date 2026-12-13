#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

USERNAME=""
USER_HOME=""
LOGIN_SHELL=""
USER_GECOS=""
ACCOUNT_TYPE="login"
ALLOCATE_SUBIDS=0
ENABLE_LINGER=0
USER_CREATED=0

require_dependencies() {
  require_commands useradd usermod passwd install getent id awk cut tr grep
  if [[ "$ENABLE_LINGER" -eq 1 ]]; then
    require_command loginctl
  fi
}

usage() {
  local command="${SHMAN_USAGE:-sudo $0 --user}"

  cat <<EOF
Kullanım:
  $command KULLANICI [--linger] [--home DİZİN] [--shell SHELL] [--gecos AÇIKLAMA]
  $command KULLANICI --system [--subids] [--linger] [--home DİZİN] [--shell SHELL] [--gecos AÇIKLAMA]

--subids, yeni sistem hesabı için /etc/subuid ve /etc/subgid aralıklarını ayırır.
Mevcut hesapta aralıkların geçerliliğini kontrol eder ve değerlerini korur.
--linger, oturum açılmadan systemd kullanıcı servislerinin çalışabilmesini sağlar.
EOF
}

parse_arguments() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -u|--user)
        [[ $# -ge 2 && -n "${2:-}" ]] || die "--user değer gerektirir."
        USERNAME="$2"
        shift 2
        ;;
      --system)
        ACCOUNT_TYPE="system"
        shift
        ;;
      --subids)
        ALLOCATE_SUBIDS=1
        shift
        ;;
      --linger)
        ENABLE_LINGER=1
        shift
        ;;
      --home)
        [[ $# -ge 2 && -n "${2:-}" ]] || die "--home değer gerektirir."
        USER_HOME="$2"
        shift 2
        ;;
      --shell)
        [[ $# -ge 2 && -n "${2:-}" ]] || die "--shell değer gerektirir."
        LOGIN_SHELL="$2"
        shift 2
        ;;
      --gecos)
        [[ $# -ge 2 ]] || die "--gecos değer gerektirir."
        USER_GECOS="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *) die "Bilinmeyen seçenek: $1" ;;
    esac
  done

  [[ -n "$USERNAME" ]] || {
    usage >&2
    die "--user zorunludur."
  }
  [[ "$ALLOCATE_SUBIDS" -eq 0 || "$ACCOUNT_TYPE" == system ]] ||
    die "--subids yalnızca --system ile kullanılabilir."
}

select_login_shell() {
  [[ -z "$LOGIN_SHELL" ]] || return 0

  if [[ "$ACCOUNT_TYPE" == login ]] && ask_default_no "Bu kullanıcı SSH/shell erişimi alacak mı?"; then
    LOGIN_SHELL="/bin/bash"
  else
    LOGIN_SHELL="/usr/sbin/nologin"
  fi
}

validate_inputs() {
  user_is_valid_name "$USERNAME" || die "Geçersiz Linux kullanıcı adı: $USERNAME"
  [[ "$USERNAME" != "root" ]] || die "root kullanıcısı bu scriptle yönetilemez."

  USER_HOME="${USER_HOME:-/home/$USERNAME}"
  [[ "$USER_HOME" == /* && "$USER_HOME" != *$'\n'* ]] ||
    die "Geçersiz home dizini: $USER_HOME"
  [[ "$LOGIN_SHELL" == /* && -x "$LOGIN_SHELL" ]] ||
    die "Geçerli ve çalıştırılabilir bir login shell girilmelidir: $LOGIN_SHELL"
  [[ "$USER_GECOS" != *$'\n'* ]] || die "GECOS alanı yeni satır içeremez."
}

validate_existing_user() {
  local existing_group
  local existing_home
  local existing_shell

  existing_group="$(user_get_group "$USERNAME")"
  existing_home="$(user_get_home "$USERNAME")"
  existing_shell="$(user_get_shell "$USERNAME")"

  [[ "$existing_group" == "$USERNAME" ]] ||
    die "$USERNAME kullanıcısının birincil grubu beklenenden farklı: $existing_group"
  [[ "$existing_home" == "$USER_HOME" ]] ||
    die "$USERNAME kullanıcısının home dizini beklenenden farklı: $existing_home"
  [[ "$existing_shell" == "$LOGIN_SHELL" ]] ||
    die "$USERNAME kullanıcısının shell değeri beklenenden farklı: $existing_shell"

  if [[ "$ACCOUNT_TYPE" == "system" ]]; then
    user_is_system_account "$USERNAME" ||
      die "$USERNAME mevcut fakat sistem kullanıcısı değil."
  elif user_is_system_account "$USERNAME"; then
    die "$USERNAME mevcut fakat login kullanıcısı yerine sistem kullanıcısı."
  fi

  info "$USERNAME zaten mevcut; yeniden oluşturulmadı."
}

require_subid_allocation() {
  local useradd_help

  useradd_help="$(LC_ALL=C useradd --help)" || die "useradd seçenekleri okunamadı."
  [[ "$useradd_help" == *--add-subids-for-system* ]] ||
    die "Bu useradd sürümü --add-subids-for-system seçeneğini desteklemiyor."
  [[ -f /etc/subuid && -f /etc/subgid ]] ||
    die "Otomatik aralık ayırmak için /etc/subuid ve /etc/subgid dosyaları gerekli."
}

verify_subid_ranges() {
  local uid file

  uid="$(id -u "$USERNAME")"
  for file in /etc/subuid /etc/subgid; do
    if ! awk -F: -v user="$USERNAME" -v uid="$uid" '
      $1 == user || $1 == uid {
        if (NF != 3 || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ ||
            $2 < 1 || $3 < 1 || $2 + $3 > 4294967295) exit 1
        found = 1
      }
      END { if (!found) exit 1 }
    ' "$file"; then
      die "$USERNAME için $file dosyasında geçerli aralık bulunamadı."
    fi
  done
}

user_create_account() {
  local -a options=(-m -d "$USER_HOME" -s "$LOGIN_SHELL" -U -c "$USER_GECOS")

  if user_exists "$USERNAME"; then
    validate_existing_user
    return 0
  fi

  [[ "$ACCOUNT_TYPE" != system ]] || options+=(--system)
  if [[ "$ALLOCATE_SUBIDS" -eq 1 ]]; then
    require_subid_allocation
    options+=(--add-subids-for-system)
  fi
  useradd "${options[@]}" "$USERNAME"
  USER_CREATED=1
}

user_prepare_home() {
  local target_group

  target_group="$(user_get_group "$USERNAME")"
  install -d -m 0750 -o "$USERNAME" -g "$target_group" "$USER_HOME"

  if [[ "$ACCOUNT_TYPE" == "login" ]]; then
    install -d -m 0750 -o "$USERNAME" -g "$target_group" "$USER_HOME/public_html"
  fi
}

user_add_to_group() {
  local member="$1" group="$2"

  user_require "$member"
  user_is_member_of_group "$member" "$group" || usermod -aG "$group" "$member"
}

user_configure_password() {
  if [[ "$USER_CREATED" -eq 0 ]]; then
    info "Mevcut kullanıcının parolası değiştirilmedi."
    return 0
  fi

  echo "$USERNAME için parola belirleniyor:"
  passwd "$USERNAME" || die "$USERNAME parolası belirlenemedi."
}

enable_user_linger() {
  [[ "$ENABLE_LINGER" -eq 1 ]] || return 0

  loginctl enable-linger "$USERNAME" ||
    die "$USERNAME için linger etkinleştirilemedi."
  [[ "$(loginctl show-user "$USERNAME" --property=Linger --value)" == yes ]] ||
    die "$USERNAME için linger durumu doğrulanamadı."
  info "$USERNAME için linger etkin."
}

print_ssh_key_instructions() {
  echo
  echo "Bu kullanıcı SSH/shell erişimi alacak."
  echo "Her SSH kullanıcısına özel public key şu dosyaya kopyalanmalıdır:"
  echo "  $USER_HOME/.ssh/authorized_keys"
  echo "Yerel bilgisayarda ./shman.sh --config client ssh-key çalıştırılmalıdır."
  echo "İlk ssh-copy-id bağlantısında oluşturma sırasında belirlenen parola kullanılır."
  echo "Key kopyalandıktan sonra sudo ./shman.sh --config server ssh ile parola girişi kapatılabilir."
}

print_completion_summary() {
  echo
  if [[ "$USER_CREATED" -eq 1 ]]; then
    echo "Kullanıcı oluşturuldu: $USERNAME"
  else
    echo "Kullanıcı doğrulandı: $USERNAME"
  fi
  echo "  Tür   : $ACCOUNT_TYPE"
  echo "  Home  : $USER_HOME"
  echo "  Shell : $LOGIN_SHELL"
}

main() {
  parse_arguments "$@"
  require_root
  require_dependencies
  select_login_shell
  validate_inputs
  if [[ "$ACCOUNT_TYPE" == login ]] && user_is_login_shell "$LOGIN_SHELL"; then
    print_ssh_key_instructions
  fi
  user_create_account
  if [[ "$ALLOCATE_SUBIDS" -eq 1 ]]; then
    verify_subid_ranges
  fi
  user_prepare_home
  if [[ "$ACCOUNT_TYPE" == login ]]; then
    # Let the web server traverse the user's home to serve public_html.
    user_add_to_group "$USERNAME" www-data
    if user_is_login_shell "$LOGIN_SHELL"; then
      user_configure_password
    fi
  fi
  enable_user_linger
  print_completion_summary
}

main "$@"
