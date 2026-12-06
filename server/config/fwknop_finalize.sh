#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/gpg.sh
source "$REPO_ROOT/lib/gpg.sh"
# shellcheck source=../../lib/netfilter.sh
source "$REPO_ROOT/lib/netfilter.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

upsert_conf_line() {
  local conf_file="$1"
  local key="$2"
  local line="$3"

  upsert_config_line "$conf_file" "^[[:space:]]*${key}[[:space:]]+" "$line"
}

PROFILE=""
SERVER_USER=""
SSH_PORT=""
PCAP_INTF=""
SPA_PORT=""
SERVER_GPG_PASS=""
ROOT_GPG_HOME="/root/.gnupg"
SERVER_HOME=""
CLIENT_PUB=""
HMAC_FILE=""
SERVER_GPG_EMAIL=""
SERVER_KEY_ID=""
CLIENT_KEY_ID=""
CLIENT_KEY_FPR=""
CLIENT_FPR_CSV=""
SERVER_GPG_PW_CFG=""
HMAC_KEY=""
FWKNOPD_CONF="/etc/fwknop/fwknopd.conf"
FWKNOPD_CONF_STAGE=""
SSH_V4_RULE=""
SSH_V6_RULE=""
XTABLES_WAIT_SECONDS=10

collect_inputs() {
  read -rp "Profile adı, örn mail-prod: " PROFILE
  [[ -n "$PROFILE" ]] || die "Profile boş olamaz."

  read -rp "Server SSH kullanıcısı [${SUDO_USER:-ubuntu}]: " SERVER_USER
  SERVER_USER="${SERVER_USER:-${SUDO_USER:-ubuntu}}"
  user_is_valid_name "$SERVER_USER" || die "Geçersiz kullanıcı adı: $SERVER_USER"

  read -rp "Açılıp kapatılacak olan SSH portu [22]: " SSH_PORT
  SSH_PORT="${SSH_PORT:-22}"
  is_valid_port "$SSH_PORT" || die "Geçersiz SSH portu: $SSH_PORT"
  SSH_PORT="$((10#$SSH_PORT))"

  read -rp "Network interface for fwknopd.conf [ens0]: " PCAP_INTF
  PCAP_INTF="${PCAP_INTF:-ens0}"
  [[ "$PCAP_INTF" =~ ^[a-zA-Z0-9_.:-]{1,15}$ && -d "/sys/class/net/$PCAP_INTF" ]] ||
    die "Geçersiz yerel ağ arayüzü: $PCAP_INTF"

  read -rp "fwknop UDP port [62201]: " SPA_PORT
  SPA_PORT="${SPA_PORT:-62201}"
  is_valid_port "$SPA_PORT" || die "Geçersiz SPA portu: $SPA_PORT"
  SPA_PORT="$((10#$SPA_PORT))"

  read -rsp "Server GPG passphrase (boş olabilir): " SERVER_GPG_PASS
  echo
}

derive_paths() {
  SERVER_HOME="$(user_get_home "$SERVER_USER")"
  CLIENT_PUB="$SERVER_HOME/fwknop-${PROFILE}-client-pub.asc"
  HMAC_FILE="$SERVER_HOME/fwknop-${PROFILE}-hmac.key"
  SERVER_GPG_EMAIL="server-${PROFILE}@fwknop.local"
}

print_derived_values() {
  info "Türetilen değerler:"
  echo "  Client public key: $CLIENT_PUB"
  echo "  HMAC key: $HMAC_FILE"
  echo "  Server GPG UID: $SERVER_GPG_EMAIL"
  echo "  fwknopd interface: $PCAP_INTF"
  echo "  fwknop UDP port: $SPA_PORT"
}

validate_exchange_files() {
  [[ -f "$CLIENT_PUB" ]] || die "Client public key bulunamadı: $CLIENT_PUB"
  [[ -f "$HMAC_FILE" ]] || die "HMAC key bulunamadı: $HMAC_FILE"
}

prepare_root_gpg_home() {
  mkdir -p "$ROOT_GPG_HOME"
  chmod 700 "$ROOT_GPG_HOME"
}

load_server_private_key() {
  info "Root GPG keyring içinde server private key aranıyor..."
  SERVER_KEY_ID="$(gpg_secret_key_id "$ROOT_GPG_HOME" "$SERVER_GPG_EMAIL")" ||
    die "Root keyring içinde server secret key bulunamadı: $SERVER_GPG_EMAIL

Önce sudo ./shman.sh --config server fwknop-prepare adımını çalıştır veya key'i root keyring'e import et."
}

load_client_public_key_id() {
  info "Client public key ID okunuyor..."
  CLIENT_KEY_ID="$(gpg_public_key_id_from_file "$ROOT_GPG_HOME" "$CLIENT_PUB")" ||
    die "Client public key ID bulunamadı."
}

remove_existing_client_key() {
  local existing_client_key_fpr

  if ! existing_client_key_fpr="$(gpg_public_key_fingerprint "$ROOT_GPG_HOME" "$CLIENT_KEY_ID")"; then
    return 0
  fi

  warn "Root GPG keyring içinde bu client public key zaten var: $CLIENT_KEY_ID"
  ask_default_no "Overwrite edilsin mi?" ||
    die "Kullanıcı iptal etti. Client key overwrite edilmedi."

  gpg_delete_key "$ROOT_GPG_HOME" "$existing_client_key_fpr"
}

import_and_sign_client_key() {
  info "Client public key root GPG home'a import ediliyor..."
  gpg --homedir "$ROOT_GPG_HOME" --import "$CLIENT_PUB"

  CLIENT_FPR_CSV="$(
    gpg_in_home "$ROOT_GPG_HOME" --with-colons --show-keys -- "$CLIENT_PUB" |
      awk -F: '$1 == "fpr" && $10 != "" && !seen[$10]++ { print $10 }' |
      paste -sd, -
  )" || die "Client public key fingerprint listesi üretilemedi."
  CLIENT_KEY_FPR="${CLIENT_FPR_CSV%%,*}"
  [[ -n "$CLIENT_KEY_FPR" ]] || die "Client public key fingerprint bulunamadı."

  info "Client public key server private key ile imzalanıyor..."
  gpg_sign_key "$ROOT_GPG_HOME" "$SERVER_KEY_ID" "$CLIENT_KEY_FPR" "$SERVER_GPG_PASS"

  info "Client public key ownertrust seviyesi ayarlanıyor (2 = I do NOT trust)..."
  gpg_set_ownertrust "$ROOT_GPG_HOME" "$CLIENT_KEY_FPR" 2
}

confirm_access_config_overwrite() {
  if [[ ! -f /etc/fwknop/access.conf ]]; then
    return 0
  fi

  warn "/etc/fwknop/access.conf zaten var."
  ask_default_no "Overwrite edilsin mi?" || die "access.conf overwrite edilmedi."
}

load_access_secrets() {
  HMAC_KEY="$(tr -d '\r\n' <"$HMAC_FILE")"
  [[ -n "$HMAC_KEY" ]] || die "HMAC key okunamadı."

  if [[ -n "$SERVER_GPG_PASS" ]]; then
    SERVER_GPG_PW_CFG="GPG_DECRYPT_PW              $SERVER_GPG_PASS"
  else
    SERVER_GPG_PW_CFG="GPG_ALLOW_NO_PW             Y"
  fi
}

write_access_config() {
  info "/etc/fwknop/access.conf yazılıyor..."
  write_config_file /etc/fwknop/access.conf 0600 /var/backups/shman/fwknop <<EOF
SOURCE                      ANY
OPEN_PORTS                  tcp/$SSH_PORT
REQUIRE_SOURCE_ADDRESS      Y

GPG_HOME_DIR                /root/.gnupg
GPG_DECRYPT_ID              $SERVER_KEY_ID
$SERVER_GPG_PW_CFG
GPG_REQUIRE_SIG             Y
GPG_IGNORE_SIG_VERIFY_ERROR N
GPG_FINGERPRINT_ID          $CLIENT_FPR_CSV

HMAC_KEY_BASE64             $HMAC_KEY
HMAC_DIGEST_TYPE            sha512

CMD_CYCLE_OPEN              /usr/sbin/iptables --wait $XTABLES_WAIT_SECONDS -I $NETFILTER_WAN_CHAIN -i $PCAP_INTF -s \$SRC -p tcp --dport $SSH_PORT -m comment --comment $NETFILTER_SPA_TAG -j ACCEPT
CMD_CYCLE_CLOSE             /usr/sbin/iptables --wait $XTABLES_WAIT_SECONDS -D $NETFILTER_WAN_CHAIN -i $PCAP_INTF -s \$SRC -p tcp --dport $SSH_PORT -m comment --comment $NETFILTER_SPA_TAG -j ACCEPT
CMD_CYCLE_TIMER             60
EOF
}

update_fwknopd_config() {
  info "/etc/fwknop/fwknopd.conf append/upsert modunda güncelleniyor (overwrite yok)..."
  FWKNOPD_CONF_STAGE="$(mktemp)"
  [[ ! -f "$FWKNOPD_CONF" ]] || cp -p -- "$FWKNOPD_CONF" "$FWKNOPD_CONF_STAGE"
  upsert_conf_line "$FWKNOPD_CONF_STAGE" "PCAP_INTF" "PCAP_INTF                   $PCAP_INTF;"
  upsert_conf_line "$FWKNOPD_CONF_STAGE" "PCAP_FILTER" "PCAP_FILTER                 udp port $SPA_PORT;"
  upsert_conf_line "$FWKNOPD_CONF_STAGE" "UDPSERV_PORT" "UDPSERV_PORT                $SPA_PORT;"
  upsert_conf_line "$FWKNOPD_CONF_STAGE" "ENABLE_SPA_PACKET_AGING" "ENABLE_SPA_PACKET_AGING      Y;"
  upsert_conf_line "$FWKNOPD_CONF_STAGE" "MAX_SPA_PACKET_AGE" "MAX_SPA_PACKET_AGE           60;"
  install_config_file \
    "$FWKNOPD_CONF_STAGE" "$FWKNOPD_CONF" 0644 root root \
    /var/backups/shman/fwknop
}

restart_fwknop_server() {
  info "fwknop-server başlatılıyor/restart ediliyor..."
  fwknopd --exit-parse-config >/dev/null 2>&1 ||
    die "FWKnop config doğrulaması başarısız. WAN SSH kuralları değiştirilmedi."
  systemctl restart fwknop-server
  systemctl is-active --quiet fwknop-server ||
    die "FWKnop servisi aktif değil. WAN SSH kuralları değiştirilmedi."
  systemctl enable fwknop-server
}

require_firewall_dependencies() {
  info "iptables ortamı kontrol ediliyor..."
  require_command_or_install iptables "sudo ./shman.sh --install server --fwknop"
  require_command_or_install netfilter-persistent "sudo ./shman.sh --install server --fwknop"
  require_commands iptables-save iptables-restore
  if ipv6_firewall_available; then
    require_commands ip6tables ip6tables-save ip6tables-restore
  fi
}

validate_dependencies() {
  require_command_or_install fwknopd "sudo ./shman.sh --install server --fwknop"
  require_commands gpg systemctl awk cut grep tr paste mkdir rmdir chmod mktemp cp install rm mv
}

ipv6_firewall_available() {
  [[ -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]
}

verify_wan_jump() {
  local command="$1" interface="$2" rules line candidate rule_interface
  local wan_interface="" jump_found=0
  local interface_pattern='^-A INPUT -i ([^[:space:]]+) '

  rules="$("$command" --wait "$XTABLES_WAIT_SECONDS" -S INPUT)" ||
    die "$command INPUT kuralları okunamadı."

  while IFS= read -r line; do
    candidate="$(netfilter_wan_jump_interface "$line")" || continue
    [[ -z "$wan_interface" ]] || die "$command için birden fazla WAN yönlendirmesi var."
    wan_interface="$candidate"
  done <<<"$rules"

  [[ -n "$wan_interface" ]] ||
    die "$command için $NETFILTER_WAN_CHAIN yönlendirmesi bulunamadı. Önce sudo ./shman.sh --config server firewall çalıştırılmalı."
  [[ -z "$interface" || "$interface" == "$wan_interface" ]] ||
    die "Seçilen $interface arayüzü, $command WAN yönlendirmesindeki $wan_interface ile uyuşmuyor."
  # IPv6 may use a different WAN interface than IPv4.
  interface="$wan_interface"

  while IFS= read -r line; do
    [[ "$line" == '-A INPUT '* ]] || continue
    if netfilter_is_temporary_spa_rule "$line"; then
      die "INPUT içinde eski bir geçici FWKnop izni var. Süresi dolduktan sonra tekrar dene."
    fi
    if [[ "$line" == "-A INPUT -i $interface -j $NETFILTER_WAN_CHAIN" ]]; then
      jump_found=1
      continue
    fi
    (( !jump_found )) || continue
    if [[ "$line" =~ $interface_pattern ]]; then
      rule_interface="${BASH_REMATCH[1]}"
      if [[ "$rule_interface" == *+ ]]; then
        [[ "$interface" == "${rule_interface%+}"* ]] || continue
      elif [[ "$rule_interface" != "$interface" ]]; then
        continue
      fi
    fi
    die "$command $interface WAN yönlendirmesinden önce başka bir INPUT kuralı var: $line"
  done <<<"$rules"
  printf '%s\n' "$interface"
}

inspect_wan_chain() {
  local command="$1" interface="$2"
  local -n ssh_rule="$3"
  local rules line role match
  local established=0 spa=0 drop=0
  local state_pattern='^-m conntrack --ctstate (RELATED,ESTABLISHED|ESTABLISHED,RELATED)$'
  local port_pattern='^-p (tcp|udp) (-m (tcp|udp) )?--dport ([0-9]+) -m conntrack --ctstate NEW$'

  interface="$(verify_wan_jump "$command" "$interface")" || exit 1
  rules="$("$command" --wait "$XTABLES_WAIT_SECONDS" -S "$NETFILTER_WAN_CHAIN")" ||
    die "$command $NETFILTER_WAN_CHAIN kuralları okunamadı."

  while IFS= read -r line; do
    [[ "$line" == "-A $NETFILTER_WAN_CHAIN "* ]] || continue
    if netfilter_is_temporary_spa_rule "$line"; then
      die "Geçici FWKnop izni hâlâ açık. Süresi dolduktan sonra tekrar dene."
    fi
    (( !drop )) || die "$command $NETFILTER_WAN_CHAIN son DROP kuralından sonra başka bir kural var."
    role="$(netfilter_wan_rule_role "$line")" ||
      die "$command $NETFILTER_WAN_CHAIN içinde yönetilmeyen kural var. Önce sudo ./shman.sh --config server firewall çalıştırılmalı."
    match="${line#-A "$NETFILTER_WAN_CHAIN" }"
    match="${match%%-m comment --comment *}"
    match="${match% }"

    case "$role" in
      drop)
        [[ -z "$match" && "$line" == *' -j DROP' ]] ||
          die "$command $interface için WAN DROP kuralı beklenen biçimde değil."
        drop=1
        ;;
      established)
        [[ "$match" =~ $state_pattern && "$line" == *' -j ACCEPT' ]] ||
          die "$command $interface için mevcut bağlantı kuralı beklenen biçimde değil."
        established=1
        ;;
      ssh|spa|service)
        [[ "$match" =~ $port_pattern && "$line" == *' -j ACCEPT' ]] ||
          die "$command $interface için port kuralı beklenen biçimde değil: $line"
        if [[ "$role" == ssh ]]; then
          [[ "${BASH_REMATCH[1]}" == tcp && "${BASH_REMATCH[4]}" == "$SSH_PORT" && -z "$ssh_rule" ]] ||
            die "$command $interface üzerindeki SSH izni seçilen TCP/$SSH_PORT ile uyuşmuyor."
          ssh_rule="${line#-A "$NETFILTER_WAN_CHAIN" }"
        elif [[ "$role" == spa && "${BASH_REMATCH[1]}" == udp && "${BASH_REMATCH[4]}" == "$SPA_PORT" ]]; then
          spa=1
        elif [[ "${BASH_REMATCH[1]}" == tcp && "${BASH_REMATCH[4]}" == "$SSH_PORT" ]]; then
          die "$command $interface üzerinde TCP/$SSH_PORT ayrıca başka bir servis için açık."
        fi
        ;;
      icmp)
        [[ "$line" == *' -j ACCEPT' ]] &&
          [[ "$match" == '-p icmp'* || "$match" == '-p ipv6-icmp'* ]] ||
          die "$command $interface için ICMP kuralı beklenen biçimde değil."
        ;;
      *) die "$command $interface için tanınmayan Shman kuralı: $line" ;;
    esac
  done <<<"$rules"

  (( drop )) || die "$command $interface için WAN DROP kuralı bulunamadı. Önce sudo ./shman.sh --config server firewall çalıştırılmalı."
  if [[ "$command" == iptables ]]; then
    (( established && spa )) ||
      die "$interface üzerinde mevcut bağlantı veya UDP/$SPA_PORT SPA izni bulunamadı."
  fi
  if [[ -n "$ssh_rule" ]]; then
    (( established )) || die "$command $interface için mevcut bağlantıları koruyan izin bulunamadı."
    info "$command $interface üzerinde kalıcı TCP/$SSH_PORT izni kaldırılacak."
  else
    info "$command $interface üzerinde kalıcı TCP/$SSH_PORT izni bulunmuyor."
  fi
}

verify_firewall_baseline() {
  SSH_V4_RULE=""
  SSH_V6_RULE=""
  inspect_wan_chain iptables "$PCAP_INTF" SSH_V4_RULE
  if ipv6_firewall_available; then
    inspect_wan_chain ip6tables "" SSH_V6_RULE
    info "FWKnop geçici SSH izni IPv4 için çalışır. IPv6 WAN'da yeni SSH bağlantıları kapalı olacak."
  else
    info "IPv6 firewall tablosu kullanılamıyor. Yalnız IPv4 kontrol edildi."
  fi
  if [[ -n "$SSH_V4_RULE" || -n "$SSH_V6_RULE" ]]; then
    ask_default_no "Shman'ın WAN SSH izinleri kaldırılsın mı?" || die "Kullanıcı iptal etti."
  fi
}

remove_ssh_rule() {
  local command="$1" rule="$2"
  local -a args=()

  [[ -n "$rule" ]] || return 0
  # The preflight has checked the full shape of this managed rule.
  read -r -a args <<<"${rule//\"/}"
  "$command" --wait "$XTABLES_WAIT_SECONDS" -D "$NETFILTER_WAN_CHAIN" "${args[@]}"
}

persist_firewall_rules() (
  local stage_dir v6_stage=""

  info "Güncel IPv4 INPUT ve $NETFILTER_WAN_CHAIN kuralları:"
  iptables -L INPUT -n -v --line-numbers
  iptables -L "$NETFILTER_WAN_CHAIN" -n -v --line-numbers

  info "Mevcut iptables kuralları kalıcılaştırılıyor..."
  mkdir -p /etc/iptables
  stage_dir="$(mktemp -d /etc/iptables/.shman-rules.XXXXXX)"
  trap 'rm -f -- "$stage_dir/rules.v4" "$stage_dir/rules.v6"; rmdir -- "$stage_dir"' EXIT
  netfilter_stage_rules iptables "$stage_dir/rules.v4" "$XTABLES_WAIT_SECONDS"
  if ipv6_firewall_available; then
    v6_stage="$stage_dir/rules.v6"
    netfilter_stage_rules ip6tables "$v6_stage" "$XTABLES_WAIT_SECONDS"
  fi
  netfilter_install_rules "$stage_dir/rules.v4" "$v6_stage"
  systemctl enable netfilter-persistent
)

cleanup() {
  [[ -z "$FWKNOPD_CONF_STAGE" ]] || rm -f -- "$FWKNOPD_CONF_STAGE"
}

print_completion_summary() {
  cat <<EOF

========================================
SERVER FINALIZE OK
========================================

Profile:
  $PROFILE

SPA UDP port:
  $SPA_PORT

SSH protected port:
  $SSH_PORT

Client key ID:
  $CLIENT_KEY_ID

Server key ID:
  $SERVER_KEY_ID

Test:
  fwknop -n $PROFILE -vv
  ssh -4 -p $SSH_PORT $SERVER_USER@SERVER

EOF
}

main() {
  require_root
  validate_dependencies
  require_firewall_dependencies
  collect_inputs
  derive_paths
  print_derived_values
  validate_exchange_files
  verify_firewall_baseline
  confirm_access_config_overwrite
  load_access_secrets
  prepare_root_gpg_home
  load_server_private_key
  load_client_public_key_id
  remove_existing_client_key
  import_and_sign_client_key
  write_access_config
  update_fwknopd_config
  restart_fwknop_server
  remove_ssh_rule ip6tables "$SSH_V6_RULE"
  remove_ssh_rule iptables "$SSH_V4_RULE"
  persist_firewall_rules
  print_completion_summary
}

trap cleanup EXIT
main "$@"
