#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/netfilter.sh
source "$REPO_ROOT/lib/netfilter.sh"
# shellcheck source=../../lib/packages.sh
source "$REPO_ROOT/lib/packages.sh"

# ==========================
# Interactive iptables setup
# ==========================

is_valid_interface() {
  local interface_name="$1"

  [[ "$interface_name" =~ ^[a-zA-Z0-9_.:-]{1,15}$ ]] && \
    [[ -d "/sys/class/net/$interface_name" ]]
}

collect_default_route_interfaces() {
  local family="$1"
  local result_name="$2"
  local line
  local interface_name
  local candidate
  local found
  local index
  local words=()
  local -n result="$result_name"

  result=()
  while IFS= read -r line; do
    words=()
    read -ra words <<<"$line"

    for ((index = 0; index < ${#words[@]}; index += 1)); do
      if [[ "${words[$index]}" == dev && $((index + 1)) -lt ${#words[@]} ]]; then
        interface_name="${words[$((index + 1))]}"
        found=0
        for candidate in "${result[@]}"; do
          if [[ "$candidate" == "$interface_name" ]]; then
            found=1
            break
          fi
        done
        [[ "$found" -eq 1 ]] || result+=("$interface_name")
      fi
    done
  done < <(ip "-$family" route show default)
}

select_wan_interface() {
  local family_label="$1"
  local result_name="$2"
  local candidates_name="$3"
  local fallback="${4:-}"
  local answer
  local suggested=""
  local -n result="$result_name"
  local -n candidates="$candidates_name"

  if [[ "${#candidates[@]}" -gt 0 ]]; then
    suggested="${candidates[0]}"
    echo "$family_label default route arayüzleri: ${candidates[*]}"
  elif [[ -n "$fallback" ]]; then
    suggested="$fallback"
    echo "$family_label default route bulunamadı; önerilen arayüz: $suggested"
  else
    echo "$family_label default route bulunamadı."
  fi

  while true; do
    if [[ -n "$suggested" ]]; then
      read -rp "$family_label WAN interface [$suggested]: " answer
      answer="${answer:-$suggested}"
    else
      read -rp "$family_label WAN interface: " answer
    fi

    if is_valid_interface "$answer"; then
      result="$answer"
      return 0
    fi

    echo "Geçerli bir yerel ağ arayüzü gir."
  done
}

add_tcp_port() {
  local port="$1"
  local label="$2"

  TCP_PORTS+=("$port")
  echo "✓ TCP $port seçildi ($label)"
}

add_udp_port() {
  local port="$1"
  local label="$2"

  UDP_PORTS+=("$port")
  echo "✓ UDP $port seçildi ($label)"
}

detect_ssh_port() {
  local detected_port=""

  if command -v sshd >/dev/null 2>&1; then
    detected_port="$(sshd -T 2>/dev/null | awk '$1 == "port" { print $2; exit }' || true)"
  fi

  if is_valid_port "$detected_port"; then
    printf '%s\n' "$((10#$detected_port))"
  else
    printf '%s\n' 22
  fi
}

emit_wan_rule() {
  local role="$1" target="$2"
  shift 2

  printf '%s\n' "-A $NETFILTER_WAN_CHAIN ${*:+$* }-m comment --comment $NETFILTER_WAN_TAG:$role -j $target"
}

emit_wan_service_rules() {
  local port role

  if [[ -n "$SSH_PORT" ]]; then
    emit_wan_rule ssh ACCEPT -p tcp --dport "$SSH_PORT" -m conntrack --ctstate NEW
  fi
  for port in "${TCP_PORTS[@]}"; do
    emit_wan_rule service ACCEPT -p tcp --dport "$port" -m conntrack --ctstate NEW
  done

  for port in "${UDP_PORTS[@]}"; do
    role=service
    [[ "$port" != "$FWKNOP_PORT" ]] || role=spa
    emit_wan_rule "$role" ACCEPT -p udp --dport "$port" -m conntrack --ctstate NEW
  done

  emit_wan_rule drop DROP
}

emit_ipv4_wan_rules() {
  printf '%s\n' "-A INPUT -i $IPV4_WAN_INTERFACE -j $NETFILTER_WAN_CHAIN"
  emit_wan_rule established ACCEPT -m conntrack --ctstate ESTABLISHED,RELATED

  if [[ "$PING_ENABLED" -eq 1 ]]; then
    emit_wan_rule icmp ACCEPT -p icmp
  fi

  emit_wan_service_rules
}

emit_ipv6_wan_rules() {
  local icmpv6_type

  printf '%s\n' "-A INPUT -i $IPV6_WAN_INTERFACE -j $NETFILTER_WAN_CHAIN"
  if [[ "$IPV6_ENABLED" -eq 0 ]]; then
    emit_wan_rule drop DROP
    return 0
  fi

  emit_wan_rule established ACCEPT -m conntrack --ctstate ESTABLISHED,RELATED

  # ICMPv6 yalnızca ping değildir. Bu tipler IPv6 hata bildirimi,
  # Path MTU Discovery, multicast ve Neighbor Discovery için gereklidir.
  for icmpv6_type in 1 2 3 4 130 131 132 133 134 135 136 143; do
    emit_wan_rule icmp ACCEPT -p ipv6-icmp --icmpv6-type "$icmpv6_type"
  done

  if [[ "$PING_ENABLED" -eq 1 ]]; then
    emit_wan_rule icmp ACCEPT -p ipv6-icmp --icmpv6-type 128
  fi

  emit_wan_service_rules
}

build_filter_ruleset() {
  local family="$1"
  local save_command="$2"
  local destination="$3"
  local current_rules
  local line
  local wan_rules_emitted=0
  local emit_wan_rules=emit_ipv4_wan_rules
  [[ "$family" != ipv6 ]] || emit_wan_rules=emit_ipv6_wan_rules

  current_rules="$(mktemp /tmp/iptables-setup-current.XXXXXX)"
  TEMP_FILES+=("$current_rules")
  "$save_command" -t filter >"$current_rules"

  : >"$destination"
  while IFS= read -r line; do
    if netfilter_is_temporary_spa_rule "$line"; then
      die "Geçici FWKnop izni hâlâ açık. Süresi dolduktan sonra tekrar dene."
    elif [[ -n $MAIL_PROXY_UID && $line == "-A OUTPUT "* && $line == *"shman-mail-proxy"* ]]; then
      continue
    elif [[ "$line" == ":$NETFILTER_WAN_CHAIN "* || "$line" == "-A $NETFILTER_WAN_CHAIN "* ]] ||
      netfilter_wan_jump_interface "$line" >/dev/null; then
      continue
    elif netfilter_wan_rule_role "$line" >/dev/null; then
      # Remove managed rules from the previous direct-INPUT layout.
      continue
    elif [[ "$line" == :FORWARD\ * && "$RESET_FORWARD" -eq 1 ]]; then
      printf '%s\n' ':FORWARD DROP [0:0]' >>"$destination"
      continue
    elif [[ "$line" == :OUTPUT\ * && "$RESET_OUTPUT" -eq 1 ]]; then
      printf '%s\n' ':OUTPUT ACCEPT [0:0]' >>"$destination"
      continue
    elif [[ "$line" == -A\ FORWARD\ * && "$RESET_FORWARD" -eq 1 ]]; then
      continue
    elif [[ "$line" == -A\ OUTPUT\ * && "$RESET_OUTPUT" -eq 1 ]]; then
      continue
    fi

    if [[ "$wan_rules_emitted" -eq 0 && ( "$line" == -A\ * || "$line" == COMMIT ) ]]; then
      printf ':%s - [0:0]\n' "$NETFILTER_WAN_CHAIN" >>"$destination"
      "$emit_wan_rules" >>"$destination"
      if [[ $family == ipv4 && -n "$MAIL_PROXY_UID" ]]; then
        printf '%s\n' "-A OUTPUT -o lo -d 127.0.0.1/32 -p tcp -m multiport --dports $MAIL_PROXY_PORTS -m owner ! --uid-owner $MAIL_PROXY_UID -m comment --comment shman-mail-proxy -j REJECT" >>"$destination"
      fi
      wan_rules_emitted=1
    fi
    printf '%s\n' "$line" >>"$destination"
  done <"$current_rules"
}

set_ipv6_runtime_state() {
  local disabled="$1"
  local interface_sysctl="/proc/sys/net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6"

  if [[ ! -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
    if [[ "$disabled" -eq 0 ]]; then
      echo "IPv6 bu kernel/önyükleme yapılandırmasında etkinleştirilemiyor." >&2
      exit 1
    fi

    return 0
  fi

  if [[ ! -e "$interface_sysctl" ]]; then
    echo "IPv6 sysctl arayüzü bulunamadı: $IPV6_WAN_INTERFACE" >&2
    return 1
  fi

  IPV6_RUNTIME_TOUCHED=1
  sysctl -q -w "net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6=$disabled"

  if ! verify_ipv6_runtime_state "$disabled"; then
    if [[ "$disabled" -eq 0 ]]; then
      echo "IPv6 WAN arayüzünde etkinleştirilemedi: $IPV6_WAN_INTERFACE" >&2
    else
      echo "IPv6 WAN arayüzünde kapatılamadı: $IPV6_WAN_INTERFACE" >&2
    fi
    return 1
  fi
}

verify_ipv6_runtime_state() {
  local expected="$1"
  local path="/proc/sys/net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6"
  local actual

  if [[ ! -e "$path" ]]; then
    echo "Doğrulanabilecek IPv6 WAN arayüzü bulunamadı: $IPV6_WAN_INTERFACE" >&2
    return 1
  fi

  actual="$(< "$path")"
  if [[ "$actual" -ne "$expected" ]]; then
    echo "IPv6 durum uyuşmazlığı: $IPV6_WAN_INTERFACE disable_ipv6=$actual (beklenen: $expected)" >&2
    return 1
  fi
}

check_external_ipv6_settings() {
  local expected_disabled="$1"
  local file
  local line
  local normalized_line
  local line_number
  local configured_scope
  local configured_value
  local conflict=0
  local kernel_arg
  local kernel_cmdline=""
  local kernel_args=()
  local config_pattern='^[[:space:]]*-?[[:space:]]*net\.ipv6\.conf\.([^=[:space:]]+)\.disable_ipv6[[:space:]]*=[[:space:]]*([01])[[:space:]]*$'
  local candidates=(
    /etc/sysctl.conf
    /etc/sysctl.d/*.conf
    /run/sysctl.d/*.conf
    /usr/local/lib/sysctl.d/*.conf
    /usr/lib/sysctl.d/*.conf
    /lib/sysctl.d/*.conf
  )

  IPV6_BOOT_DISABLED=0
  if [[ -r /proc/cmdline ]]; then
    kernel_cmdline="$(< /proc/cmdline)"
    read -ra kernel_args <<<"$kernel_cmdline"
    for kernel_arg in "${kernel_args[@]}"; do
      if [[ "$kernel_arg" == ipv6.disable=1 ]]; then
        IPV6_BOOT_DISABLED=1
        if [[ "$expected_disabled" -eq 0 ]]; then
          echo "Çakışma: kernel komut satırında ipv6.disable=1 bulunuyor." >&2
          return 1
        fi
      fi
    done
  fi

  for file in "${candidates[@]}"; do
    [[ -f "$file" ]] || continue
    [[ "$file" == "$IPV6_CONFIG" ]] && continue

    line_number=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      ((line_number += 1))
      line="${line%%#*}"
      line="${line%%;*}"
      normalized_line="${line//\//.}"

      if [[ "$normalized_line" =~ $config_pattern ]]; then
        configured_scope="${BASH_REMATCH[1]}"
        configured_value="${BASH_REMATCH[2]}"

        # Docker/VPN/bridge gibi diğer arayüzlerin ayarları bu scriptin
        # kapsamı değildir. Yalnız global veya seçili WAN ayarı çakışabilir.
        if [[ "$configured_scope" != all && "$configured_scope" != "$IPV6_WAN_INTERFACE" ]]; then
          continue
        fi

        if [[ "$configured_value" -ne "$expected_disabled" ]]; then
          echo "Harici IPv6 sysctl çakışması: $file:$line_number" >&2
          echo "  $line" >&2
          conflict=1
        fi
      fi
    done <"$file"
  done

  if [[ "$conflict" -eq 1 ]]; then
    if [[ "$PERSIST_RULES" -eq 1 ]]; then
      echo "Harici sysctl ayarı otomatik değiştirilmedi; WAN IPv6 durumunun kalıcılığı garanti edilemiyor." >&2
      return 1
    fi

    echo "Uyarı: Harici sysctl ayarı yeniden başlatmada farklı bir IPv6 durumu uygulayabilir." >&2
  fi
}

write_ipv6_disable_config() {
  local temp_config

  temp_config="$(mktemp "${IPV6_CONFIG}.XXXXXX")"
  TEMP_FILES+=("$temp_config")

  printf '%s\n' \
    "net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6 = 1" >"$temp_config"

  chmod 0644 "$temp_config"
  mv -fT -- "$temp_config" "$IPV6_CONFIG"
}

show_chain() {
  local command_name="$1"
  local family_label="$2"
  local chain="$3"

  echo
  echo "$family_label $chain kuralları:"
  "$command_name" --wait "$XTABLES_WAIT_SECONDS" -L "$chain" -n -v --line-numbers
}

capture_transaction_state() {
  local path

  ORIGINAL_V4_RULESET="$(mktemp /tmp/iptables-setup-original-v4.XXXXXX)"
  TEMP_FILES+=("$ORIGINAL_V4_RULESET")
  iptables-save >"$ORIGINAL_V4_RULESET"

  if [[ -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
    ORIGINAL_V6_RULESET="$(mktemp /tmp/iptables-setup-original-v6.XXXXXX)"
    TEMP_FILES+=("$ORIGINAL_V6_RULESET")
    ip6tables-save >"$ORIGINAL_V6_RULESET"
  fi

  path="/proc/sys/net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6"
  if [[ -e "$path" ]]; then
    IPV6_ORIGINAL_VALUE="$(< "$path")"
  fi

  for path in "$IPV6_CONFIG" "$RULES_V4" "$RULES_V6"; do
    [[ -e "$path" || -L "$path" ]] || continue
    FILE_BACKUPS[$path]="$(mktemp /tmp/iptables-setup-backup.XXXXXX)"
    TEMP_FILES+=("${FILE_BACKUPS[$path]}")
    cp -pP -- "$path" "${FILE_BACKUPS[$path]}"
  done

  if command -v ufw >/dev/null 2>&1; then
    UFW_PRESENT=1
    if ! UFW_STATUS_OUTPUT="$(LC_ALL=C ufw status 2>&1)"; then
      echo "UFW durumu okunamadı:" >&2
      echo "$UFW_STATUS_OUTPUT" >&2
      return 1
    fi

    case "$UFW_STATUS_OUTPUT" in
      *"Status: active"*) UFW_WAS_ACTIVE=1 ;;
      *"Status: inactive"*) UFW_WAS_ACTIVE=0 ;;
      *)
        echo "UFW durumu anlaşılamadı:" >&2
        echo "$UFW_STATUS_OUTPUT" >&2
        return 1
        ;;
    esac
  fi
}

stage_persistent_rules() {
  mkdir -p /etc/iptables

  PERSIST_V4_STAGE="$(mktemp /etc/iptables/.rules.v4.new.XXXXXX)"
  TEMP_FILES+=("$PERSIST_V4_STAGE")
  netfilter_stage_rules iptables "$PERSIST_V4_STAGE" "$XTABLES_WAIT_SECONDS"

  if [[ -n "$V6_RULESET" ]]; then
    PERSIST_V6_STAGE="$(mktemp /etc/iptables/.rules.v6.new.XXXXXX)"
    TEMP_FILES+=("$PERSIST_V6_STAGE")
    netfilter_stage_rules ip6tables "$PERSIST_V6_STAGE" "$XTABLES_WAIT_SECONDS"
  fi
}

restore_managed_file() {
  local path="$1"
  local backup="${FILE_BACKUPS[$path]:-}"

  if [[ -n "$backup" ]]; then
    mkdir -p -- "${path%/*}" && cp -pP --remove-destination -- "$backup" "$path"
  else
    rm -f -- "$path"
  fi
}

restore_ipv6_runtime_state() {
  local path="/proc/sys/net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6"

  [[ "$IPV6_RUNTIME_TOUCHED" -eq 1 && -n "$IPV6_ORIGINAL_VALUE" && -e "$path" ]] || return 0
  printf '%s\n' "$IPV6_ORIGINAL_VALUE" >"$path" ||
    warn "Rollback sırasında IPv6 durumu geri yüklenemedi: $path"
}

rollback_transaction() {
  echo >&2
  echo "Hata/kesinti algılandı; önceki firewall durumu geri yükleniyor..." >&2
  set +e

  if [[ "$SYSCTL_CONFIG_TOUCHED" -eq 1 ]]; then
    restore_managed_file "$IPV6_CONFIG" || warn "Geri yüklenemedi: $IPV6_CONFIG"
  fi
  if [[ "$PERSISTENCE_FILES_TOUCHED" -eq 1 ]]; then
    restore_managed_file "$RULES_V4" || warn "Geri yüklenemedi: $RULES_V4"
    restore_managed_file "$RULES_V6" || warn "Geri yüklenemedi: $RULES_V6"
  fi
  restore_ipv6_runtime_state

  if [[ "$NETFILTER_ENABLE_TOUCHED" -eq 1 ]]; then
    if [[ "$NETFILTER_WAS_ENABLED" -eq 1 ]]; then
      systemctl enable netfilter-persistent >/dev/null 2>&1
    else
      systemctl disable --now netfilter-persistent >/dev/null 2>&1
    fi
  fi

  if [[ "$UFW_PRESENT" -eq 1 && "$UFW_WAS_ACTIVE" -eq 1 ]]; then
    ufw --force enable >/dev/null 2>&1
  fi

  if [[ -n "$ORIGINAL_V4_RULESET" ]]; then
    iptables-restore --wait "$XTABLES_WAIT_SECONDS" <"$ORIGINAL_V4_RULESET" || \
      echo "Uyarı: Önceki IPv4 kuralları geri yüklenemedi." >&2
  fi

  if [[ -n "$ORIGINAL_V6_RULESET" ]]; then
    ip6tables-restore --wait "$XTABLES_WAIT_SECONDS" <"$ORIGINAL_V6_RULESET" || \
      echo "Uyarı: Önceki IPv6 kuralları geri yüklenemedi." >&2
  fi

  echo "Rollback tamamlandı." >&2
}

TEMP_FILES=()
TCP_PORTS=()
UDP_PORTS=()
DNS_ENABLED=0
MAIL_PROXY_UID=""
MAIL_PROXY_PORTS=""
IPV4_WAN_CANDIDATES=()
IPV6_WAN_CANDIDATES=()
declare -A FILE_BACKUPS=()
IPV6_CONFIG=/etc/sysctl.d/99-disable-ipv6.conf
RULES_V4=/etc/iptables/rules.v4
RULES_V6=/etc/iptables/rules.v6
XTABLES_WAIT_SECONDS=10
IPV4_WAN_INTERFACE=""
IPV6_WAN_INTERFACE=""
PING_ENABLED=0
IPV6_ENABLED=1
RESET_FORWARD=0
RESET_OUTPUT=0
PERSIST_RULES=1
FWKNOP_PORT=""
SSH_PORT=""
SSH_PORT_DEFAULT=22
IPV6_BOOT_DISABLED=0
IPV6_RUNTIME_TOUCHED=0
IPV6_ORIGINAL_VALUE=""
UFW_PRESENT=0
UFW_WAS_ACTIVE=0
UFW_STATUS_OUTPUT=""
ORIGINAL_V4_RULESET=""
ORIGINAL_V6_RULESET=""
SYSCTL_CONFIG_TOUCHED=0
PERSISTENCE_FILES_TOUCHED=0
NETFILTER_WAS_ENABLED=0
NETFILTER_ENABLE_TOUCHED=0
PERSIST_V4_STAGE=""
PERSIST_V6_STAGE=""
TRANSACTION_ACTIVE=0
DESIRED_IPV6_DISABLED=0
V4_RULESET=""
V6_RULESET=""

cleanup() {
  local path

  for path in "${TEMP_FILES[@]}"; do
    [[ -n "$path" ]] && rm -f -- "$path"
  done
}

on_exit() {
  local status=$?

  trap - EXIT INT TERM
  set +e

  if [[ "$status" -ne 0 && "$TRANSACTION_ACTIVE" -eq 1 ]]; then
    rollback_transaction
  fi

  cleanup
  exit "$status"
}

on_interrupt() {
  local signal_name="$1"

  echo >&2
  echo "$signal_name sinyali alındı." >&2
  if [[ "$signal_name" == INT ]]; then
    exit 130
  fi
  exit 143
}

print_banner() {
echo "========================================="
echo "   Interactive iptables setup"
echo "========================================="
echo
echo "Default profile:"
echo
echo "AÇIK:"
echo "  - SSH            (port çalışma sırasında sorulur)"
echo "  - HTTP           (80)"
echo "  - HTTPS          (443)"
echo "  - SMTP inbound   (25)"
echo "  - SMTP TLS       (465)"
echo "  - SMTP STARTTLS  (587)"
echo "  - IMAPS          (993)"
echo
echo "KAPALI:"
echo "  - POP3S          (995)"
echo "  - ICMP/Ping"
echo "  - IPv6'yı kapatma"
echo
echo "INPUT, seçilen WAN arayüzünü $NETFILTER_WAN_CHAIN zincirine yönlendirecek."
echo "Diğer INPUT arayüzleri korunacak; FORWARD ve OUTPUT için ayrıca onay alınacak."
echo
}

confirm_execution() {
if ! ask_default_yes "Devam edilsin mi?"; then
  echo "İptal edildi."
  exit 0
fi
}

require_initial_dependencies() {
# Salt okunur gösterim için gereken IPv4 araçlarını önce doğrula.
require_command_or_install iptables "sudo ./shman.sh --install server --firewall"
require_command_or_install iptables-save "sudo ./shman.sh --install server --firewall"
require_command_or_install iptables-restore "sudo ./shman.sh --install server --firewall"
require_command_or_install ip "sudo ./shman.sh --install server --firewall"
require_command awk
}

collect_wan_settings() {
collect_default_route_interfaces 4 IPV4_WAN_CANDIDATES
collect_default_route_interfaces 6 IPV6_WAN_CANDIDATES

echo
echo "=== WAN INTERFACE ==="
echo "IPv4 default route:"
ip -4 route show default || true
echo "IPv6 default route:"
ip -6 route show default || true
echo

select_wan_interface IPv4 IPV4_WAN_INTERFACE IPV4_WAN_CANDIDATES

echo
if ask_default_no "IPv6 WAN arayüzünde kapatılsın mı?"; then
  IPV6_ENABLED=0
fi

select_wan_interface IPv6 IPV6_WAN_INTERFACE IPV6_WAN_CANDIDATES "$IPV4_WAN_INTERFACE"

echo
echo "Seçilen IPv4 WAN interface: $IPV4_WAN_INTERFACE"
echo "Seçilen IPv6 WAN interface: $IPV6_WAN_INTERFACE"
}

collect_chain_reset_preferences() {
echo
echo "=== MEVCUT FORWARD / OUTPUT ==="
show_chain iptables IPv4 FORWARD
show_chain iptables IPv4 OUTPUT

if command -v ip6tables >/dev/null 2>&1; then
  if ! show_chain ip6tables IPv6 FORWARD; then
    echo "IPv6 FORWARD kuralları okunamadı."
  fi
  if ! show_chain ip6tables IPv6 OUTPUT; then
    echo "IPv6 OUTPUT kuralları okunamadı."
  fi
else
  echo
  echo "ip6tables bulunamadığı için mevcut IPv6 kuralları gösterilemedi."
fi

echo
if ask_default_no "IPv4 ve IPv6 FORWARD kuralları sıfırlansın mı?"; then
  RESET_FORWARD=1
fi

if ask_default_no "IPv4 ve IPv6 OUTPUT kuralları sıfırlansın mı?"; then
  RESET_OUTPUT=1
fi
}

collect_mail_preferences() {
  local offset worker port
  echo "=== MAIL ==="
  if ask_default_yes "Sunucular arası SMTP açılsın mı? (25)"; then add_tcp_port 25 "SMTP"; fi
  if ask_default_yes "SMTP TLS açılsın mı? (465)"; then add_tcp_port 465 "SMTP TLS"; fi
  if ask_default_yes "SMTP zorunlu STARTTLS açılsın mı? (587)"; then add_tcp_port 587 "Submission"; fi
  if ask_default_yes "IMAPS açılsın mı? (993)"; then add_tcp_port 993 "IMAPS"; fi
  if ask_default_no "POP3S açılsın mı? (995)"; then add_tcp_port 995 "POP3S"; fi

  # Bind the trusted PROXY protocol entry points to the Nginx worker UID.
  if ask_default_no "Emailwiz Quadlet için yerel proxy portlarına yalnız Nginx erişsin mi? (IPv4 OUTPUT)"; then
    read_port "Emailwiz port ofseti" 10000 offset
    (( offset >= 1024 && offset <= 64540 )) || die "Geçersiz Emailwiz port ofseti."
    read -rp "Nginx worker kullanıcısı [www-data]: " worker
    worker=${worker:-www-data}
    [[ "$worker" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Geçersiz kullanıcı."
    MAIL_PROXY_UID=$(id -u "$worker") || die "Nginx worker kullanıcısı bulunamadı."
    for port in 25 465 587 993; do MAIL_PROXY_PORTS+="${MAIL_PROXY_PORTS:+,}$((offset + port))"; done
    if [[ " ${TCP_PORTS[*]} " == *" 995 "* ]]; then MAIL_PROXY_PORTS+=",$((offset + 995))"; fi
  fi
}

collect_service_preferences() {
echo
echo "=== ICMP ==="
if ask_default_no "Ping açık olsun mu?"; then
  PING_ENABLED=1
fi

echo
echo "=== SSH ==="
if ask_default_yes "SSH portu WAN'da açılsın mı?"; then
  SSH_PORT_DEFAULT="$(detect_ssh_port)"
  read_port "SSH TCP portu" "$SSH_PORT_DEFAULT" SSH_PORT
  echo "✓ TCP $SSH_PORT seçildi (SSH)"
fi

echo
echo "=== WEB ==="
if ask_default_yes "HTTP/HTTPS açılsın mı? (80,443)"; then
  add_tcp_port 80 "HTTP"
  add_tcp_port 443 "HTTPS"
fi

echo
collect_mail_preferences

echo
echo "=== YETKİLİ DNS ==="
if ask_default_no "Yetkili DNS için TCP ve UDP 53 açılsın mı?"; then
  [[ "$SSH_PORT" != 53 ]] || die "Yetkili DNS için TCP 53 gerekiyor. SSH için farklı bir port seç."
  DNS_ENABLED=1
  add_tcp_port 53 "Yetkili DNS"
  add_udp_port 53 "Yetkili DNS"
fi

echo
echo "=== FWKNOP ==="
if ask_default_no "fwknop UDP portu eklensin mi?"; then
  while true; do
    read -rp "fwknop UDP port: " FWKNOP_PORT
    if is_valid_port "$FWKNOP_PORT"; then
      FWKNOP_PORT="$((10#$FWKNOP_PORT))"
      if [[ "$DNS_ENABLED" -eq 1 && "$FWKNOP_PORT" == 53 ]]; then
        echo "UDP 53 yetkili DNS için seçildi. FWKnop için farklı bir port gir."
        continue
      fi
      break
    fi
    echo "Geçerli bir port gir (1-65535)."
  done
  add_udp_port "$FWKNOP_PORT" "fwknop"
fi
}

collect_persistence_preference() {
echo
if ask_default_yes "IPv4 ve IPv6 durumu yeniden başlatmalarda kalıcı olsun mu?"; then
  PERSIST_RULES=1
else
  PERSIST_RULES=0
  echo "Uyarı: Eski rules.v4/rules.v6 silinecek; bu ayarlar yalnızca mevcut oturumda geçerli olacak."
fi
}

run_preflight_checks() {
# Bütün sorular yanıtlandı. Bundan sonra ön kontrol ve uygulama yapılır.
require_commands sysctl mktemp chmod mv rm mkdir cp

DESIRED_IPV6_DISABLED=0
if [[ "$IPV6_ENABLED" -eq 0 ]]; then
  DESIRED_IPV6_DISABLED=1
fi

if ! check_external_ipv6_settings "$DESIRED_IPV6_DISABLED"; then
  exit 1
fi

if [[ -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
  require_command_or_install ip6tables "sudo ./shman.sh --install server --firewall"
  require_command_or_install ip6tables-save "sudo ./shman.sh --install server --firewall"
  require_command_or_install ip6tables-restore "sudo ./shman.sh --install server --firewall"

  if [[ ! -e "/proc/sys/net/ipv6/conf/$IPV6_WAN_INTERFACE/disable_ipv6" ]]; then
    echo "Seçilen WAN arayüzünün IPv6 sysctl kaydı bulunamadı: $IPV6_WAN_INTERFACE" >&2
    exit 1
  fi
elif [[ "$IPV6_ENABLED" -eq 1 ]]; then
  echo "IPv6 kernel/önyükleme seviyesinde kapalı; bu scriptle etkinleştirilemiyor." >&2
  exit 1
fi

if [[ "$PERSIST_RULES" -eq 1 ]]; then
  require_command systemctl

  if ! packages_are_installed iptables-persistent netfilter-persistent; then
    echo "Kalıcılık paketleri kurulu değil." >&2
    echo "Önce çalıştır: sudo ./shman.sh --install server --firewall" >&2
    exit 1
  fi

  if systemctl is-enabled --quiet netfilter-persistent; then
    NETFILTER_WAS_ENABLED=1
  fi
fi
}

prepare_rulesets() {
V4_RULESET="$(mktemp /tmp/iptables-setup-v4.XXXXXX)"
TEMP_FILES+=("$V4_RULESET")
build_filter_ruleset ipv4 iptables-save "$V4_RULESET"
iptables-restore --wait "$XTABLES_WAIT_SECONDS" --test <"$V4_RULESET"

V6_RULESET=""
if [[ -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
  V6_RULESET="$(mktemp /tmp/iptables-setup-v6.XXXXXX)"
  TEMP_FILES+=("$V6_RULESET")
  build_filter_ruleset ipv6 ip6tables-save "$V6_RULESET"
  ip6tables-restore --wait "$XTABLES_WAIT_SECONDS" --test <"$V6_RULESET"
fi
}

apply_firewall_configuration() {
capture_transaction_state
TRANSACTION_ACTIVE=1

echo
echo "Firewall kuralları uygulanıyor..."
if [[ "$UFW_PRESENT" -eq 1 && "$UFW_WAS_ACTIVE" -eq 1 ]]; then
  echo "UFW disable ediliyor..."
  if ! ufw --force disable; then
    echo "UFW kapatılamadı; işlem geri alınacak." >&2
    exit 1
  fi
elif [[ "$UFW_PRESENT" -eq 1 ]]; then
  echo "UFW zaten kapalı."
fi

# Sorular artık tamamlandığı için ACCEPT politikasıyla uzun bir açık pencere oluşmaz.
iptables-restore --wait "$XTABLES_WAIT_SECONDS" <"$V4_RULESET"

if [[ -n "$V6_RULESET" ]]; then
  ip6tables-restore --wait "$XTABLES_WAIT_SECONDS" <"$V6_RULESET"
fi

SYSCTL_CONFIG_TOUCHED=1
if [[ "$IPV6_ENABLED" -eq 1 ]]; then
  set_ipv6_runtime_state 0
  rm -f -- "$IPV6_CONFIG"
  echo "✓ IPv6 WAN arayüzünde etkin: $IPV6_WAN_INTERFACE"
else
  set_ipv6_runtime_state 1
  if [[ "$PERSIST_RULES" -eq 1 ]]; then
    write_ipv6_disable_config
    if [[ "$IPV6_BOOT_DISABLED" -eq 1 ]]; then
      echo "✓ IPv6 kernel boot parametresiyle sistem genelinde kapalı; WAN sysctl ayarı da kaydedildi"
    else
      echo "✓ IPv6 WAN arayüzünde kalıcı olarak kapatıldı: $IPV6_WAN_INTERFACE"
    fi
  else
    rm -f -- "$IPV6_CONFIG"
    if [[ "$IPV6_BOOT_DISABLED" -eq 1 || ! -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
      echo "✓ IPv6 kernel/önyükleme seviyesinde sistem genelinde zaten kapalı; harici kalıcı ayar değiştirilmedi"
    else
      echo "✓ IPv6 WAN arayüzünde yalnızca mevcut oturum için kapatıldı: $IPV6_WAN_INTERFACE"
    fi
  fi
fi

if [[ "$PERSIST_RULES" -eq 1 ]]; then
  # Her iki aile de başarıyla hazırlanmadıkça kalıcı dosyalara dokunma.
  stage_persistent_rules

  PERSISTENCE_FILES_TOUCHED=1
  netfilter_install_rules "$PERSIST_V4_STAGE" "$PERSIST_V6_STAGE"

  NETFILTER_ENABLE_TOUCHED=1
  systemctl enable netfilter-persistent
  echo "✓ Kalıcı durum kaydedildi"
else
  PERSISTENCE_FILES_TOUCHED=1
  rm -f -- "$RULES_V4" "$RULES_V6"
  echo "✓ Eski kalıcı IPv4/IPv6 kural dosyaları silindi"
fi
}

print_final_status() {
echo
echo "Final IPv4 rules:"
iptables --wait "$XTABLES_WAIT_SECONDS" -L INPUT -n -v --line-numbers
iptables --wait "$XTABLES_WAIT_SECONDS" -L "$NETFILTER_WAN_CHAIN" -n -v --line-numbers
iptables --wait "$XTABLES_WAIT_SECONDS" -L FORWARD -n -v --line-numbers
iptables --wait "$XTABLES_WAIT_SECONDS" -L OUTPUT -n -v --line-numbers

if [[ -n "$V6_RULESET" ]]; then
  echo
  echo "Final IPv6 rules:"
  ip6tables --wait "$XTABLES_WAIT_SECONDS" -L INPUT -n -v --line-numbers
  ip6tables --wait "$XTABLES_WAIT_SECONDS" -L "$NETFILTER_WAN_CHAIN" -n -v --line-numbers
  ip6tables --wait "$XTABLES_WAIT_SECONDS" -L FORWARD -n -v --line-numbers
  ip6tables --wait "$XTABLES_WAIT_SECONDS" -L OUTPUT -n -v --line-numbers
else
  echo
  echo "IPv6 firewall tablosu kullanılamıyor (kernel/önyükleme seviyesinde kapalı)."
fi

if [[ "$IPV6_ENABLED" -eq 1 ]]; then
  echo "IPv6 WAN durumu: etkin ($IPV6_WAN_INTERFACE)"
elif [[ "$IPV6_BOOT_DISABLED" -eq 1 || ! -e /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
  echo "IPv6 durumu: sistem genelinde kernel/önyükleme seviyesinde kapalı"
else
  echo "IPv6 WAN durumu: kapalı ($IPV6_WAN_INTERFACE)"
fi
}

main() {
  require_root

  trap on_exit EXIT
  trap 'on_interrupt INT' INT
  trap 'on_interrupt TERM' TERM

  print_banner
  confirm_execution
  require_initial_dependencies
  collect_wan_settings
  collect_chain_reset_preferences
  collect_service_preferences
  collect_persistence_preference
  run_preflight_checks
  prepare_rulesets
  apply_firewall_configuration
  print_final_status

  TRANSACTION_ACTIVE=0

  echo
  echo "Tamamlandı."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
