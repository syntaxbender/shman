#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/nginx.sh
source "$REPO_ROOT/lib/nginx.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

domain=
listen_ip=
zone=
nsname=
nsadmin=
stream_file=/etc/nginx/stream-conf.d/acme-dns.conf

parse_arguments() {
  while (( $# )); do
    [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 için değer gerekli."
    case "$1" in
      --domain) domain=$2 ;;
      --listen-ip) listen_ip=$2 ;;
      --zone) zone=$2 ;;
      --nsname) nsname=$2 ;;
      --nsadmin) nsadmin=$2 ;;
      *) die "Bilinmeyen seçenek: $1" ;;
    esac
    shift 2
  done
  [[ -n "$domain" && -n "$listen_ip" ]] ||
    die "Kullanım: ${SHMAN_USAGE:-$0} --domain example.com --listen-ip IPV4"

  zone=${zone:-auth.$domain}
  nsname=${nsname:-ns-acme.$domain}
  nsadmin=${nsadmin:-postmaster.$domain}
  local name label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
  for name in "$domain" "$zone" "$nsname" "$nsadmin"; do
    [[ ${#name} -le 253 && "$name" =~ ^($label\.)+$label$ ]] || die "Geçersiz DNS adı: $name"
  done
  [[ "$listen_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "Geçersiz IPv4 adresi: $listen_ip"
  ip -o -4 address show | awk -v ip="$listen_ip" '
    { split($4, address, "/"); if (address[1] == ip) found = 1 }
    END { exit !found }
  ' || die "--listen-ip için sunucunun ağ arayüzüne atanmış bir IPv4 adresi gir."
}

prepare_stream_config() {
  local revision=7758dfc60e146947675348149b44cf129d9fc53e
  local checksum=a364f347da65dcadfa05d030e89f9426eef81feb5d9ffab3ea3931517f672c32
  curl -fsSL --retry 3 --max-time 30 -o "$stage/template" \
    "https://raw.githubusercontent.com/syntaxbender/quadlet-services/$revision/nginx/stream/acme-dns.conf.example"
  printf '%s  %s\n' "$checksum" "$stage/template" | sha256sum --check --status ||
    die "ACME-DNS şablonu doğrulanamadı."
  sed "s/WAN_IPV4_ADDRESS/$listen_ip/g" "$stage/template" > "$stage/stream.conf"
}

# Servis hesabının ev dizinindeki bütün yazma işlemlerini o hesap yapar.
configure_container() {
  runuser -u acme-dns -- bash -eu -s -- "$account_home" "$zone" "$nsname" "$nsadmin" 9>&- >"$stage/env-update" <<'SCRIPT'
    umask 077
    dir="$1/containers/acme-dns"
    env_file="$dir/acme-dns.env"
    mkdir -p -- "$dir"
    candidate=$(mktemp "$dir/.acme-dns.env.XXXXXXXX")
    trap 'rm -f -- "$candidate"' EXIT
    if [[ -f "$env_file" ]]; then
      awk '!/^[[:space:]]*ACME_DNS_(DOMAIN|NSNAME|NSADMIN)[[:space:]]*=/' "$env_file" > "$candidate"
    fi
    printf 'ACME_DNS_DOMAIN=%s\nACME_DNS_NSNAME=%s\nACME_DNS_NSADMIN=%s\n' "$2" "$3" "$4" >> "$candidate"
    if ! cmp -s -- "$candidate" "$env_file"; then
      mv -T -- "$candidate" "$env_file"
      echo updated
    fi
SCRIPT
}

wait_for_dns_listeners() {
  # Nginx, dinleme adresini açamasa da reload sinyali başarılı dönebilir.
  local attempt
  systemctl is-active --quiet nginx.service || return 0
  for attempt in {1..15}; do
    if ss -H -lnutp 'sport = :53' | awk -v addr="$listen_ip:53" '
      $5 == addr && /"nginx"/ { seen[$1] = 1 }
      END { exit !(seen["tcp"] && seen["udp"]) }
    '; then
      return 0
    fi
    sleep 0.2
  done
  return 1
}

apply_dns_config() {
  nginx_check_and_reload && wait_for_dns_listeners && configure_container
}

main() {
  require_root
  require_commands ip ss nginx systemctl runuser curl sha256sum flock
  parse_arguments "$@"
  user_require acme-dns
  account_home="$(user_get_home acme-dns)"
  [[ -d "$account_home" && "$(id -u acme-dns)" != 0 ]] || die "acme-dns servis hesabını kontrol et."
  exec 9>/run/shman-acme-dns.lock
  flock 9
  stage="$(mktemp -d)"
  trap 'rm -rf -- "$stage"' EXIT
  prepare_stream_config
  nginx_prepare_stream
  if cmp -s -- "$stage/stream.conf" "$stream_file"; then
    wait_for_dns_listeners || die "Nginx $listen_ip:53 üzerinde TCP ve UDP dinlemiyor."
    configure_container
  elif ! install_config_file "$stage/stream.conf" "$stream_file" 0644 root root \
    /var/backups/shman/nginx apply_dns_config; then
    nginx_check_and_reload || warn "Önceki Nginx yapılandırması yeniden yüklenemedi."
    die "ACME-DNS ayarları uygulanamadı. TCP/UDP 53 dinleyicilerini ve acme-dns hesabını kontrol et."
  fi
  if [[ -f "$account_home/.config/containers/systemd/acme-dns.container" ]]; then
    local action=start
    [[ ! -s "$stage/env-update" ]] || action=restart
    runuser -u acme-dns -- env XDG_RUNTIME_DIR="/run/user/$(id -u acme-dns)" \
      systemctl --user "$action" acme-dns.service 9>&-
  fi
  info "$listen_ip:53 (TCP/UDP) → 127.0.0.1:1053. Ortam dosyası: $account_home/containers/acme-dns/acme-dns.env"
  info "DNS sağlayıcında $nsname için sunucunun genel IPv4 adresine A kaydı, $zone için $nsname hedefine NS kaydı ekle."
}

main "$@"
