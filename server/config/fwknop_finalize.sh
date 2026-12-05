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

rule_matches_ssh_port() {
  local rule="$1"
  local port="$2"
  local dports token start end
  local -a _ports=()

  if [[ "$rule" =~ [[:space:]]--dport[[:space:]]${port}([[:space:]]|$) ]]; then
    return 0
  fi

  if [[ "$rule" =~ [[:space:]]--dports[[:space:]] ]]; then
    dports="${rule#* --dports }"
    dports="${dports%% *}"
    IFS=',' read -r -a _ports <<< "$dports"
    for token in "${_ports[@]}"; do
      if [[ "$token" == "$port" ]]; then
        return 0
      fi
      if [[ "$token" == *:* ]]; then
        start="${token%%:*}"
        end="${token##*:}"
        if [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] && (( port >= start && port <= end )); then
          return 0
        fi
      fi
    done
  fi

  return 1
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
INPUT_POLICY=""
SPA_RULE_FOUND=""
SSH_RULE_SPECS=()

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

Önce ./server/config/fwknop_prepare.sh adımını çalıştır veya key'i root keyring'e import et."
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

CMD_CYCLE_OPEN              /usr/sbin/iptables -I INPUT -p tcp -s \$SRC --dport \$PORT -j ACCEPT
CMD_CYCLE_CLOSE             /usr/sbin/iptables -D INPUT -p tcp -s \$SRC --dport \$PORT -j ACCEPT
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
  systemctl enable --now fwknop-server
  systemctl restart fwknop-server
}

require_firewall_dependencies() {
  info "iptables ortamı kontrol ediliyor..."
  require_command_or_install iptables "sudo ./server/install.sh --fwknop"
  require_command_or_install netfilter-persistent "sudo ./server/install.sh --fwknop"
  require_commands iptables-save iptables-restore
  if ipv6_firewall_available; then
    require_commands ip6tables-save ip6tables-restore
  fi
}

validate_dependencies() {
  require_command_or_install fwknopd "sudo ./server/install.sh --fwknop"
  require_commands gpg systemctl awk cut grep tr paste mkdir rmdir chmod mktemp cp install rm mv
}

ipv6_firewall_available() {
  [[ -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]
}

verify_firewall_baseline() {
  info "iptables backend:"
  iptables --version || true

  info "Mevcut INPUT kuralları:"
  iptables -L INPUT -n -v --line-numbers

  INPUT_POLICY="$(iptables -S INPUT | awk '/^-P INPUT/ {print $3}')"
  if [[ "$INPUT_POLICY" != "DROP" ]]; then
    die "INPUT policy DROP değil: $INPUT_POLICY

Bu script sıfırdan iptables yönetimi yapmaz."
  fi

  if iptables -S INPUT | grep -Eq -- '(-m conntrack .*--ctstate (RELATED,ESTABLISHED|ESTABLISHED,RELATED)|-m state .*--state (RELATED,ESTABLISHED|ESTABLISHED,RELATED))'; then
    info "ESTABLISHED,RELATED kuralı mevcut."
  else
    die "ESTABLISHED,RELATED ACCEPT kuralı bulunamadı."
  fi

  info "SPA UDP portu kontrol ediliyor..."
  if iptables -S INPUT | grep -Eq -- "^-A INPUT .* -p udp .*--dport ${SPA_PORT} .* -j ACCEPT|^-A INPUT .*--dport ${SPA_PORT} .* -p udp .* -j ACCEPT"; then
    SPA_RULE_FOUND="yes"
  fi

  if [[ -z "$SPA_RULE_FOUND" ]] && iptables -L INPUT -n | grep -Eq "udp dpt:${SPA_PORT}"; then
    SPA_RULE_FOUND="yes"
  fi

  if [[ -z "$SPA_RULE_FOUND" ]]; then
    die "SPA UDP portu ($SPA_PORT) için ACCEPT kuralı bulunamadı.

Önce bunu manuel ekle:
  sudo iptables -A INPUT -p udp --dport $SPA_PORT -j ACCEPT"
  fi
}

collect_ssh_rules() {
  local rule

  info "INPUT zincirinde SSH portunu açan tüm tcp kurallar aranıyor..."
  SSH_RULE_SPECS=()
  while IFS= read -r rule; do
    [[ "$rule" == "-A INPUT "* ]] || continue
    [[ "$rule" =~ [[:space:]]-p[[:space:]]tcp([[:space:]]|$) ]] || continue
    if rule_matches_ssh_port "$rule" "$SSH_PORT"; then
      SSH_RULE_SPECS+=("${rule#-A INPUT }")
    fi
  done < <(iptables -S INPUT)
}

remove_ssh_rules() {
  local rule_spec
  local -a rule_parts=()

  if [[ ${#SSH_RULE_SPECS[@]} -eq 0 ]]; then
    warn "INPUT içinde port $SSH_PORT için tcp kuralı bulunamadı."
    info "Devam ediliyor..."
    return 0
  fi

  echo
  warn "Kaldırılacak INPUT tcp/$SSH_PORT kural(lar)ı:"
  for rule_spec in "${SSH_RULE_SPECS[@]}"; do
    echo "  - $rule_spec"
  done
  echo

  ask_default_no "Bu SSH kural(lar)ını kaldırmak istiyor musun?" ||
    die "Kullanıcı iptal etti. SSH kuralları kaldırılmadı."

  for rule_spec in "${SSH_RULE_SPECS[@]}"; do
    read -r -a rule_parts <<<"$rule_spec"
    iptables -D INPUT "${rule_parts[@]}"
  done
}

persist_firewall_rules() (
  local stage_dir v6_stage=""

  info "Güncel INPUT kuralları:"
  iptables -L INPUT -n -v --line-numbers

  info "Mevcut iptables kuralları kalıcılaştırılıyor..."
  mkdir -p /etc/iptables
  stage_dir="$(mktemp -d /etc/iptables/.shman-rules.XXXXXX)"
  trap 'rm -f -- "$stage_dir/rules.v4" "$stage_dir/rules.v6"; rmdir -- "$stage_dir"' EXIT
  netfilter_stage_rules iptables "$stage_dir/rules.v4" 10
  if ipv6_firewall_available; then
    v6_stage="$stage_dir/rules.v6"
    netfilter_stage_rules ip6tables "$v6_stage" 10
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
  ssh -p $SSH_PORT $SERVER_USER@SERVER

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
  prepare_root_gpg_home
  load_server_private_key
  load_client_public_key_id
  remove_existing_client_key
  import_and_sign_client_key
  confirm_access_config_overwrite
  load_access_secrets
  write_access_config
  update_fwknopd_config
  restart_fwknop_server
  verify_firewall_baseline
  collect_ssh_rules
  remove_ssh_rules
  persist_firewall_rules
  print_completion_summary
}

trap cleanup EXIT
main "$@"
