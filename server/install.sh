#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ "${1:-}" == --rollout ]]; then
  shift
  exec "$REPO_ROOT/server/install_rollout.sh" "$@"
fi

# shellcheck source=../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../lib/nginx.sh
source "$REPO_ROOT/lib/nginx.sh"
# shellcheck source=../lib/packages.sh
source "$REPO_ROOT/lib/packages.sh"

export DEBIAN_FRONTEND=noninteractive

INSTALL_BASE=0
INSTALL_POSTGRES=0
INSTALL_MYSQL=0
INSTALL_NGINX=0
INSTALL_APACHE=0
INSTALL_CERTBOT=0
INSTALL_ACME_DNS_CLIENT=0
INSTALL_PODMAN=0
INSTALL_PHP=0
INSTALL_NODE=0
INSTALL_FORGEJO=0
INSTALL_EMAILWIZ=0
EMAILWIZ_ARGS=()
INSTALL_FIREWALL=0
INSTALL_FAIL2BAN=0
INSTALL_FWKNOP=0
INSTALL_ZRAM=0
INSTALL_ZSH=0
INSTALL_SSH=0

MYSQL_ROOT_PASSWORD=""
MYSQL_ROOT_PASSWORD_AGAIN=""
FIREWALL_PACKAGES_READY=0

log() {
  local message="$1"
  local type="${2:-info}"
  local timestamp
  local color
  local endcolor="\033[0m"

  timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
  case "$type" in
    info) color="\033[38;5;79m" ;;
    success) color="\033[1;32m" ;;
    error) color="\033[1;31m" ;;
    *) color="\033[1;34m" ;;
  esac

  echo -e "${color}${timestamp} - ${message}${endcolor}"
}

usage() {
  cat <<EOF
Kullanım: ${SHMAN_USAGE:-sudo $0} SEÇENEK...

  --base             Temel sunucu araçları
  --node             Node.js 20.x
  --postgresql       PostgreSQL 17
  --mysql            MySQL Server
  --php              PHP ve PHP-FPM
  --podman           Podman ve rootless bağımlılıkları
  --nginx            Nginx, varsayılan TLS sertifikası ve TCP/UDP stream yapılandırması
  --apache           Apache
  --certbot          Certbot ve seçili veya kurulu web sunucularının eklentileri
  --acme-dns-client  Certbot için ACME-DNS istemcisi
  --forgejo          Forgejo binary, kullanıcı ve dizinleri
  --emailwiz         Emailwiz posta sunucusu kurulumu ve yapılandırması
  --certbot-authenticator METOT  Emailwiz için http-01 (varsayılan) veya dns-acme
  --firewall         iptables kalıcılık paketleri
  --fail2ban         Fail2ban paketini kurar
  --fwknop           FWKnop server ve firewall bağımlılıkları
  --zram             ZRAM generator ve kernel modülü
  --zsh              ZSH ortamı paketleri
  --ssh              OpenSSH server
  --rollout          Quadlet Rollout kurulumunu çağırır (tek başına, ilk seçenek olarak)
  --all              Standart kurulumlar (Emailwiz, Rollout, Fail2ban ve ACME-DNS istemcisi hariç)
EOF
}

select_all() {
  INSTALL_BASE=1
  INSTALL_POSTGRES=1
  INSTALL_MYSQL=1
  INSTALL_NGINX=1
  INSTALL_APACHE=1
  INSTALL_CERTBOT=1
  INSTALL_PODMAN=1
  INSTALL_PHP=1
  INSTALL_NODE=1
  INSTALL_FORGEJO=1
  INSTALL_FIREWALL=1
  INSTALL_FWKNOP=1
  INSTALL_ZRAM=1
  INSTALL_ZSH=1
  INSTALL_SSH=1
}

parse_arguments() {
  [[ $# -gt 0 ]] || {
    usage >&2
    exit 1
  }

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -dep|--dependencies|--base) INSTALL_BASE=1 ;;
      -psql|--postgresql) INSTALL_POSTGRES=1 ;;
      --mysql) INSTALL_MYSQL=1 ;;
      --nginx) INSTALL_NGINX=1 ;;
      --apache) INSTALL_APACHE=1 ;;
      --certbot) INSTALL_CERTBOT=1 ;;
      --acme-dns-client) INSTALL_ACME_DNS_CLIENT=1 ;;
      --podman) INSTALL_PODMAN=1 ;;
      --php) INSTALL_PHP=1 ;;
      --node) INSTALL_NODE=1 ;;
      --forgejo) INSTALL_FORGEJO=1 ;;
      --emailwiz) INSTALL_EMAILWIZ=1 ;;
      --certbot-authenticator)
        case "${2:-}" in
          http-01|dns-acme) EMAILWIZ_ARGS=(--certbot-authenticator "$2") ;;
          *) die "--certbot-authenticator için http-01 veya dns-acme seç." ;;
        esac
        shift
        ;;
      --firewall) INSTALL_FIREWALL=1 ;;
      --fail2ban) INSTALL_FAIL2BAN=1 ;;
      --fwknop) INSTALL_FWKNOP=1 ;;
      --zram) INSTALL_ZRAM=1 ;;
      --zsh) INSTALL_ZSH=1 ;;
      --ssh) INSTALL_SSH=1 ;;
      --all) select_all ;;
      -h|--help)
        usage
        exit 0
        ;;
      *) die "Bilinmeyen seçenek: $1" ;;
    esac
    shift
  done
  (( INSTALL_EMAILWIZ || ${#EMAILWIZ_ARGS[@]} == 0 )) ||
    die "--certbot-authenticator yalnızca --emailwiz ile kullanılabilir."
}

prepare_install_dependencies() {
  local -a missing=()

  command -v date >/dev/null || missing+=(coreutils)
  command -v needrestart >/dev/null || missing+=(needrestart)
  if (( INSTALL_MYSQL )) && ! command -v debconf-set-selections >/dev/null; then
    missing+=(debconf)
  fi

  if (( ${#missing[@]} )); then
    info "Eksik kurulum bağımlılıkları yükleniyor: ${missing[*]}"
    apt_install "${missing[@]}"
  fi
  require_commands date needrestart
}

run_needrestart() {
  needrestart -r a
}

collect_mysql_password() {
  [[ "$INSTALL_MYSQL" -eq 1 ]] || return 0

  require_command debconf-set-selections
  log "MySQL root parolası hazırlanıyor."

  read -rsp "MySQL root şifresini girin: " MYSQL_ROOT_PASSWORD
  echo
  read -rsp "MySQL root şifresini tekrar girin: " MYSQL_ROOT_PASSWORD_AGAIN
  echo

  [[ "$MYSQL_ROOT_PASSWORD" == "$MYSQL_ROOT_PASSWORD_AGAIN" ]] ||
    die "MySQL şifreleri uyuşmuyor."

  printf '%s\n' "mysql-server mysql-server/root_password password $MYSQL_ROOT_PASSWORD" |
    debconf-set-selections
  printf '%s\n' "mysql-server mysql-server/root_password_again password $MYSQL_ROOT_PASSWORD" |
    debconf-set-selections
}

install_base() {
  [[ "$INSTALL_BASE" -eq 1 ]] || return 0

  log "Temel sunucu araçları kuruluyor."
  apt-get upgrade --with-new-pkgs -y
  apt_install \
    curl wget gnupg gnupg2 net-tools dnsutils debconf-utils build-essential \
    git nano vim git-lfs lsb-release ca-certificates software-properties-common \
    openssl uuid-runtime iproute2 iputils-ping netcat-openbsd lsof htop unzip \
    traceroute tcpdump jq tree zip tar rsync gettext-base \
    unattended-upgrades
  run_needrestart
  log "Temel sunucu araçları kuruldu." "success"
}

install_node() {
  local setup_script

  [[ "$INSTALL_NODE" -eq 1 ]] || return 0

  log "Node.js 20.x kuruluyor."
  apt_install wget ca-certificates gnupg gettext-base
  require_commands wget mktemp chmod bash rm
  setup_script="$(mktemp /tmp/nodesource.XXXXXX.sh)"
  wget -q https://deb.nodesource.com/setup_20.x -O "$setup_script"
  chmod 0700 "$setup_script"
  bash "$setup_script"
  rm -f -- "$setup_script"
  apt_update
  apt_install nodejs
  run_needrestart
  log "Node.js 20.x kuruldu." "success"
}

install_postgresql() {
  [[ "$INSTALL_POSTGRES" -eq 1 ]] || return 0

  log "PostgreSQL 17 kuruluyor."
  apt_install curl ca-certificates
  require_commands curl install mktemp rm
  install -d /usr/share/postgresql-common/pgdg
  curl -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc \
    --fail https://www.postgresql.org/media/keys/ACCC4CF8.asc
  # shellcheck source=/etc/os-release
  source /etc/os-release
  write_config_file /etc/apt/sources.list.d/pgdg.list 0644 /var/backups/shman/apt <<EOF
deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt $VERSION_CODENAME-pgdg main
EOF
  apt_update
  apt_install postgresql-contrib-17 postgresql-17
  run_needrestart
  log "PostgreSQL 17 kuruldu." "success"
}

install_mysql() {
  local mysql_version
  local package_file

  [[ "$INSTALL_MYSQL" -eq 1 ]] || return 0

  log "MySQL kuruluyor."
  apt_install curl wget ca-certificates gnupg
  require_commands curl sed sort tail wget dpkg mktemp rm
  mysql_version="$(
    curl -fsSL https://dev.mysql.com/downloads/repo/apt/ |
      sed -n 's/.*mysql-apt-config_\([0-9][0-9.-]*\)_all\.deb.*/\1/p' |
      sort -Vu |
      tail -n 1
  )"
  [[ -n "$mysql_version" ]] || die "MySQL APT paket sürümü belirlenemedi."

  package_file="$(mktemp /tmp/mysql-apt-config.XXXXXX.deb)"
  wget -O "$package_file" \
    "https://dev.mysql.com/get/mysql-apt-config_${mysql_version}_all.deb"
  dpkg -i "$package_file"
  rm -f -- "$package_file"
  apt_update
  apt_install mysql-server
  run_needrestart
  log "MySQL kuruldu." "success"
}

install_php() {
  [[ "$INSTALL_PHP" -eq 1 ]] || return 0

  log "PHP kuruluyor."
  apt_install curl php php-mysql php-curl php-mbstring php-fpm
  run_needrestart
  log "PHP kuruldu." "success"
}

install_podman() {
  [[ "$INSTALL_PODMAN" -eq 1 ]] || return 0

  log "Podman kuruluyor."
  apt_install podman uidmap slirp4netns fuse-overlayfs apparmor apparmor-utils

  if apt-cache show passt >/dev/null 2>&1; then
    apt_install passt
  else
    log "passt paketi depoda bulunamadı; atlanıyor."
  fi

  run_needrestart
  log "Podman kuruldu." "success"
}

install_nginx() {
  [[ "$INSTALL_NGINX" -eq 1 ]] || return 0
  local fresh_install=0
  if ! package_is_installed nginx-common &&
    [[ ! -e /etc/nginx/sites-enabled/default && ! -L /etc/nginx/sites-enabled/default ]]; then
    fresh_install=1
  fi

  log "Nginx kuruluyor."
  apt_install nginx libnginx-mod-stream gettext-base curl wget openssl
  nginx_prepare_fallback_certificate
  if ((fresh_install)); then
    nginx_disable_packaged_default || die "Nginx paketinin varsayılan sitesi devre dışı bırakılamadı."
  fi
  nginx_prepare_stream
  run_needrestart
  log "Nginx ve TCP/UDP stream desteği kuruldu." "success"
}

install_apache() {
  [[ "$INSTALL_APACHE" -eq 1 ]] || return 0

  log "Apache kuruluyor."
  apt_install apache2
  run_needrestart
  log "Apache kuruldu." "success"
}

install_certbot() {
  local with_nginx=$INSTALL_NGINX with_apache=$INSTALL_APACHE
  local -a packages=()

  # Web sunucusu seçilmemişse --certbot mevcut APT kurulumlarını kullanır.
  if (( !with_nginx && !with_apache )); then
    (( INSTALL_CERTBOT )) || return 0
    package_is_installed nginx && with_nginx=1
    package_is_installed apache2 && with_apache=1
  fi

  if (( INSTALL_CERTBOT )); then
    packages+=(certbot)
  elif ! package_is_installed certbot; then
    return 0
  fi

  (( with_nginx )) && packages+=(python3-certbot-nginx)
  (( with_apache )) && packages+=(python3-certbot-apache)
  log "Kurulacak paketler: ${packages[*]}"
  apt_install "${packages[@]}"
  if (( with_nginx )); then
    nginx_prepare_tls_files || die "Certbot'un Nginx için sağladığı TLS dosyaları hazırlanamadı."
  fi
  run_needrestart
  log "Certbot paketleri hazır." "success"
}

install_acme_dns_client() (
  [[ "$INSTALL_ACME_DNS_CLIENT" -eq 1 ]] || return 0

  local version=0.3
  local bin_dir=/usr/local/bin
  local arch release_arch checksum archive staging

  arch="$(dpkg --print-architecture)"
  # SHA-256 değerleri acme-dns-client v0.3 yayınının checksum dosyasından.
  case "$arch" in
    amd64)
      release_arch=amd64
      checksum=f7b1892ee9ce2eb22d9d3b5bd8d03d01e2660661d7d461da512f60cca64ae3ef
      ;;
    arm64)
      release_arch=arm64
      checksum=e07a3d698d82ef7aa5ee70c00e49117cd184290cb1788f2b34ec36c204070dd1
      ;;
    i386)
      release_arch=386
      checksum=82ce727533fd0c280b1cdcaec30ecbb0e6d8591de6cb0e7d21c56189373895be
      ;;
    armhf)
      release_arch=armv6
      checksum=b57fe1cfcebf945be3d7ba6131699932009dc90b8ef2848bd48eb4dc83527207
      ;;
    *) die "acme-dns-client için desteklenmeyen mimari: $arch" ;;
  esac

  log "ACME-DNS istemcisi v$version kuruluyor."
  apt_install curl ca-certificates
  require_commands curl mkdir mktemp sha256sum tar chmod mv rm
  mkdir -p -- "$bin_dir"
  staging="$(mktemp -d "$bin_dir/.shman-acme-dns-client.XXXXXX")"
  trap 'rm -rf -- "$staging"' EXIT
  archive="acme-dns-client_${version}_linux_${release_arch}.tar.gz"

  curl -fsSL --retry 3 --output "$staging/$archive" \
    "https://github.com/acme-dns/acme-dns-client/releases/download/v$version/$archive" ||
    die "acme-dns-client arşivi indirilemedi."
  printf '%s  %s\n' "$checksum" "$staging/$archive" | sha256sum --check --status ||
    die "acme-dns-client arşivinin SHA-256 doğrulaması başarısız oldu."

  tar -xOzf "$staging/$archive" -- acme-dns-client > "$staging/acme-dns-client"
  chmod 0755 "$staging/acme-dns-client"
  mv -fT -- "$staging/acme-dns-client" "$bin_dir/acme-dns-client"
  log "ACME-DNS istemcisi $bin_dir/acme-dns-client yoluna kuruldu." "success"
)

install_forgejo() {
  local forgejo_version

  [[ "$INSTALL_FORGEJO" -eq 1 ]] || return 0

  log "Forgejo binary ve sistem kullanıcısı kuruluyor."
  apt_install curl wget ca-certificates openssl gettext-base
  require_commands curl grep sort tail wget chmod install
  forgejo_version="$(
    curl -fsSL https://codeberg.org/forgejo/forgejo/releases |
      grep -oP 'forgejo/releases/download/v\K[0-9.]+' |
      sort -Vu |
      tail -n 1
  )"
  [[ -n "$forgejo_version" ]] || die "Forgejo sürümü belirlenemedi."

  wget -O /usr/local/bin/forgejo \
    "https://codeberg.org/forgejo/forgejo/releases/download/v${forgejo_version}/forgejo-${forgejo_version}-linux-amd64"
  chmod 0755 /usr/local/bin/forgejo

  "$REPO_ROOT/server/config/user.sh" \
    --user git \
    --system \
    --home /home/git \
    --shell /bin/bash \
    --gecos "Git Version Control"

  install -d -m 0750 -o git -g git /var/lib/forgejo
  install -d -m 0750 -o root -g git /etc/forgejo
  log "Forgejo kuruldu; uygulama yapılandırması yazılmadı." "success"
}

install_emailwiz() (
  [[ "$INSTALL_EMAILWIZ" -eq 1 ]] || return 0

  local checkout
  local repository="https://github.com/syntaxbender/emailwiz.git"

  [[ -s /etc/mailname ]] ||
    die "Emailwiz için ilk posta alan adını /etc/mailname dosyasına yaz."

  apt_install git ca-certificates
  checkout="$(mktemp -d /tmp/shman-emailwiz.XXXXXX)"
  trap 'rm -rf -- "$checkout"' EXIT

  log "Emailwiz deposu klonlanıyor."
  git clone --depth 1 -- "$repository" "$checkout" ||
    die "Emailwiz deposu klonlanamadı."

  cd -- "$checkout"
  log "Emailwiz kuruluyor ($(git rev-parse --short HEAD))."
  sh ./emailwiz.sh "${EMAILWIZ_ARGS[@]}" || die "Emailwiz kurulumu başarısız oldu."
  log "Emailwiz kuruldu. Posta yönetimi için emailwizctl kullan." "success"
)

install_firewall_packages_safely() {
  local rules_v4_backup=""
  local rules_v6_backup=""
  local rules_v4_existed=0
  local rules_v6_existed=0

  [[ "$FIREWALL_PACKAGES_READY" -eq 0 ]] || return 0
  apt_install iproute2 procps
  if packages_are_installed iptables-persistent netfilter-persistent; then
    FIREWALL_PACKAGES_READY=1
    return 0
  fi

  require_commands dpkg-query mktemp cp rm mkdir systemctl
  mkdir -p /etc/iptables
  if [[ -f /etc/iptables/rules.v4 ]]; then
    rules_v4_existed=1
    rules_v4_backup="$(mktemp /tmp/shman-rules-v4.XXXXXX)"
    cp -p -- /etc/iptables/rules.v4 "$rules_v4_backup"
  fi
  if [[ -f /etc/iptables/rules.v6 ]]; then
    rules_v6_existed=1
    rules_v6_backup="$(mktemp /tmp/shman-rules-v6.XXXXXX)"
    cp -p -- /etc/iptables/rules.v6 "$rules_v6_backup"
  fi

  rm -f -- /etc/iptables/rules.v4 /etc/iptables/rules.v6
  if ! apt_install iptables iptables-persistent netfilter-persistent; then
    [[ "$rules_v4_existed" -eq 0 ]] || cp -p -- "$rules_v4_backup" /etc/iptables/rules.v4
    [[ "$rules_v6_existed" -eq 0 ]] || cp -p -- "$rules_v6_backup" /etc/iptables/rules.v6
    [[ -z "$rules_v4_backup" ]] || rm -f -- "$rules_v4_backup"
    [[ -z "$rules_v6_backup" ]] || rm -f -- "$rules_v6_backup"
    die "Firewall kalıcılık paketleri kurulamadı."
  fi

  systemctl disable --now netfilter-persistent >/dev/null 2>&1 || true
  rm -f -- /etc/iptables/rules.v4 /etc/iptables/rules.v6
  [[ "$rules_v4_existed" -eq 0 ]] || cp -p -- "$rules_v4_backup" /etc/iptables/rules.v4
  [[ "$rules_v6_existed" -eq 0 ]] || cp -p -- "$rules_v6_backup" /etc/iptables/rules.v6
  [[ -z "$rules_v4_backup" ]] || rm -f -- "$rules_v4_backup"
  [[ -z "$rules_v6_backup" ]] || rm -f -- "$rules_v6_backup"
  FIREWALL_PACKAGES_READY=1
}

install_firewall() {
  [[ "$INSTALL_FIREWALL" -eq 1 ]] || return 0

  log "Firewall kalıcılık paketleri kuruluyor."
  install_firewall_packages_safely
  run_needrestart
  log "Firewall kalıcılık paketleri kuruldu; servis config uygulanana kadar etkinleştirilmedi." "success"
}

install_fwknop() {
  [[ "$INSTALL_FWKNOP" -eq 1 ]] || return 0

  log "FWKnop server bağımlılıkları kuruluyor."
  apt_install fwknop-server fwknop-client gnupg openssl
  install_firewall_packages_safely
  run_needrestart
  log "FWKnop server bağımlılıkları kuruldu." "success"
}

install_zram() {
  local kernel

  [[ "$INSTALL_ZRAM" -eq 1 ]] || return 0

  apt_install kmod initramfs-tools procps
  require_commands uname modinfo
  kernel="$(uname -r)"
  log "ZRAM generator kuruluyor."
  apt_install systemd-zram-generator

  if ! modinfo zram &>/dev/null; then
    log "zram modülü bulunamadı; linux-modules-extra-$kernel kuruluyor."
    apt_install "linux-modules-extra-$kernel"
  fi

  modinfo zram &>/dev/null || die "zram kernel modülü kurulumdan sonra da bulunamadı."
  run_needrestart
  log "ZRAM bağımlılıkları kuruldu." "success"
}

install_zsh() {
  [[ "$INSTALL_ZSH" -eq 1 ]] || return 0

  log "ZSH ortamı paketleri kuruluyor."
  apt_install zsh git fzf zsh-autosuggestions zsh-syntax-highlighting
  run_needrestart
  log "ZSH ortamı paketleri kuruldu." "success"
}

install_ssh() {
  [[ "$INSTALL_SSH" -eq 1 ]] || return 0

  log "OpenSSH server kuruluyor."
  apt_install openssh-server iproute2
  run_needrestart
  log "OpenSSH server kuruldu; sshd yapılandırması değiştirilmedi." "success"
}

main() {
  parse_arguments "$@"
  require_root
  require_command apt-get
  apt_update
  prepare_install_dependencies
  collect_mysql_password
  install_base
  install_node
  install_postgresql
  install_mysql
  install_php
  install_podman
  install_nginx
  install_apache
  install_certbot
  install_acme_dns_client
  install_forgejo
  install_firewall
  if (( INSTALL_FAIL2BAN )); then apt_install fail2ban python3-systemd; fi
  install_fwknop
  install_zram
  install_zsh
  install_ssh
  install_emailwiz
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
