#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"

SERVER_FEATURES=(
  ssh firewall fwknop-prepare fwknop-finalize
  nginx-site nginx-default acme-dns certificate php-pool node-service
  forgejo swap zram zsh oci
)
CLIENT_FEATURES=(ssh-key fwknop-exchange)

usage() {
  cat <<'EOF'
Kullanım
  ./shman.sh --install server [paket seçenekleri]
  ./shman.sh --install client [paket seçenekleri]
  ./shman.sh --user KULLANICI [seçenekler]
  ./shman.sh --config server ÖZELLİK [seçenekler]
  ./shman.sh --config client ÖZELLİK [seçenekler]

Yardım
  ./shman.sh --install server --help
  ./shman.sh --install client --help
  ./shman.sh --user --help
  ./shman.sh --config server --help
  ./shman.sh --config client --help
  ./shman.sh --config server swap --help
EOF
  printf '\nSunucu özellikleri\n  %s\n' "${SERVER_FEATURES[*]}"
  printf '\nİstemci özellikleri\n  %s\n' "${CLIENT_FEATURES[*]}"
  printf '\nKurulum, kullanıcı ve sunucu yapılandırma komutlarını sudo ile çalıştır.\n'
}

install_packages() {
  local scope="${1:-}"

  case "$scope" in
    ""|-h|--help)
      printf '%s\n' 'Kullanım: ./shman.sh --install server|client [paket seçenekleri | --help]'
      return
      ;;
    server|client) shift ;;
    *) die "Geçersiz kurulum hedefi: $scope. server veya client kullan." ;;
  esac
  if (( $# == 0 )); then set -- --help; fi
  SHMAN_USAGE="./shman.sh --install $scope" exec "$REPO_ROOT/$scope/install.sh" "$@"
}

manage_user() {
  case "${1:-}" in
    ""|-h|--help) set -- --help ;;
    -*) die "Kullanıcı adı bekleniyor. Yardım: ./shman.sh --user --help" ;;
    *) set -- --user "$@" ;;
  esac
  SHMAN_USAGE="./shman.sh --user" exec "$REPO_ROOT/server/config/user.sh" "$@"
}

config_help() {
  local scope="$1" feature="$2"
  local command="./shman.sh --config $scope $feature"
  local options="" description

  case "$feature" in
    ssh) description="SSH portunu, kullanıcıları ve anahtarla giriş ayarlarını yönetir." ;;
    firewall) description="IPv4 ve IPv6 WAN kurallarını SHMAN_WAN_IN zincirinde ayarlar." ;;
    fwknop-prepare) description="Sunucu GPG anahtarını ve profilin HMAC anahtarını hazırlar." ;;
    fwknop-finalize) description="FWKnop servisini ve geçici WAN SSH erişimini yapılandırır." ;;
    nginx-site)
      options='--domain ALAN_ADI --proxy-pass URL [--websocket] [--www-redirect] [--disable-ssl]'
      description="Nginx reverse proxy sitesi oluşturur."
      ;;
    nginx-default) description="Varsayılan Nginx sitesini ve fallback TLS sertifikasını hazırlar." ;;
    acme-dns)
      options='--domain ALAN_ADI --listen-ip IPV4 [--zone DNS_ALANI] [--nsname NS_ADI] [--nsadmin SOA_ADI]'
      description="ACME-DNS Quadlet ortamını ve Nginx TCP/UDP 53 yönlendirmesini hazırlar."
      ;;
    certificate)
      options='--domains ALAN_ADI[,ALAN_ADI...] [--web-server nginx|apache]'
      description="Certbot ile sertifika alır veya yeniler. Varsayılan web sunucusu nginx."
      ;;
    php-pool) description="Seçilen kullanıcı ve PHP sürümü için FPM pool ve Unix socket oluşturur." ;;
    node-service)
      options='--svc-name AD --user KULLANICI --exec-npm KOMUT --description AÇIKLAMA [--port PORT] [--env-file]'
      description="Node.js uygulaması için systemd unit'i oluşturur."
      ;;
    forgejo)
      options='[--domain ALAN_ADI] [--port PORT] [--disable-ssl]'
      description="Forgejo, systemd ve Nginx ayarlarını hazırlar."
      ;;
    swap)
      options='--size MB'
      description="Disk swap dosyasını ve fstab kaydını hazırlar."
      ;;
    zram) description="ZRAM swap ve swappiness ayarlarını yapılandırır." ;;
    zsh)
      description="Oh My Zsh ve Powerlevel10k kurar, .zshrc dosyasını ve varsayılan shell'i yapılandırır. Hedef kullanıcı sudo TARGET_USER=KULLANICI $command ile seçilebilir."
      ;;
    oci) description="VM servislerini ve otomatik güncelleme ayarlarını düzenler." ;;
    ssh-key)
      description="tmpfs üzerinde SSH anahtarı üretir ve public key'i uzak hesaba kopyalar.
KeePassXC CLI ve kayıtlı bir veritabanı varsa anahtar çiftini ve SSH Agent ayarını kaydeder.
Otomatik yükleme için KeePassXC'de SSH Agent entegrasyonu açık olmalıdır."
      ;;
    fwknop-exchange) description="SSH üzerinden FWKnop anahtarlarını değiş tokuş eder ve istemci profilini yazar." ;;
  esac

  printf 'Kullanım: %s%s\n%s\n' "$command" "${options:+ $options}" "$description"
}

configure() {
  local scope="${1:-}" feature="${2:-}" candidate
  local -a features

  case "$scope" in
    ""|-h|--help)
      printf '%s\n' 'Kullanım: ./shman.sh --config server|client ÖZELLİK [seçenekler | --help]'
      return
      ;;
    server) features=("${SERVER_FEATURES[@]}") ;;
    client) features=("${CLIENT_FEATURES[@]}") ;;
    *) die "Geçersiz yapılandırma hedefi: $scope. server veya client kullan." ;;
  esac

  if [[ -z "$feature" || "$feature" == -h || "$feature" == --help ]]; then
    printf 'Kullanım: ./shman.sh --config %s ÖZELLİK [seçenekler]\n' "$scope"
    printf '  %s\n' "${features[@]}"
    return
  fi

  shift 2
  for candidate in "${features[@]}"; do
    if [[ "$feature" == "$candidate" ]]; then
      case "${1:-}" in
        -h|--help) config_help "$scope" "$feature"; return ;;
      esac
      case "$feature" in
        nginx-site|acme-dns|certificate|node-service|forgejo|swap) ;;
        *) (( $# == 0 )) || die "$feature komut satırı seçeneği almıyor. Yardım: ./shman.sh --config $scope $feature --help" ;;
      esac
      SHMAN_USAGE="./shman.sh --config $scope $feature" \
        exec "$REPO_ROOT/$scope/config/${feature//-/_}.sh" "$@"
    fi
  done
  die "Bilinmeyen $scope özelliği: $feature. Yardım: ./shman.sh --config $scope --help"
}

main() {
  case "${1:-}" in
    ""|-h|--help) usage ;;
    --install) shift; install_packages "$@" ;;
    --user) shift; manage_user "$@" ;;
    --config) shift; configure "$@" ;;
    *) die "Bilinmeyen komut: $1. Yardım: ./shman.sh --help" ;;
  esac
}

main "$@"
