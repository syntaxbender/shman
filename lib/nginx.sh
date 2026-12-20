#!/usr/bin/env bash

nginx_check_and_reload() {
  nginx -t || return 1
  if systemctl is-active --quiet nginx.service; then
    systemctl reload nginx.service || return 1
  fi
}

nginx_disable_packaged_default() {
  local enabled=/etc/nginx/sites-enabled/default
  local target

  [[ -L "$enabled" ]] || return 0
  [[ "$(readlink -f -- "$enabled")" == /etc/nginx/sites-available/default ]] || return 0
  target="$(readlink -- "$enabled")" || return 1

  rm -- "$enabled" || return 1
  if ! nginx_check_and_reload; then
    ln -s -- "$target" "$enabled" || warn "Symlink geri yüklenemedi: $enabled"
    return 1
  fi
}

nginx_prepare_fallback_certificate() (
  local directory=/etc/nginx/ssl
  local key="$directory/nginx.key" certificate="$directory/nginx.crt"
  local staging

  if [[ -s "$key" && -s "$certificate" ]]; then
    return 0
  fi
  if [[ -e "$key" || -L "$key" || -e "$certificate" || -L "$certificate" ]]; then
    die "$directory içinde eksik veya boş bir nginx.key/nginx.crt çifti var. Mevcut dosyaları kontrol et."
  fi

  mkdir -p -- "$directory"
  umask 077
  staging="$(mktemp -d "$directory/.shman-tls.XXXXXXXX")"
  trap 'rm -rf -- "$staging"' EXIT
  openssl req -x509 -nodes -days 3650 -newkey rsa:2048 -subj /CN=localhost \
    -keyout "$staging/nginx.key" -out "$staging/nginx.crt"
  chmod 0644 "$staging/nginx.crt"

  # Aynı anda çalışan başka bir kurulumun dosyalarını ezme.
  ln -T -- "$staging/nginx.key" "$key"
  if ! ln -T -- "$staging/nginx.crt" "$certificate"; then
    [[ ! "$key" -ef "$staging/nginx.key" ]] || rm -- "$key"
    die "Nginx için varsayılan TLS sertifikası kurulamadı."
  fi
)

nginx_prepare_tls_files() {
  local certbot_dir=/usr/lib/python3/dist-packages
  local config_dir=/etc/letsencrypt
  local backup_dir=/var/backups/shman/certbot
  local options=options-ssl-nginx.conf
  local dhparams=ssl-dhparams.pem

  mkdir -p -- "$config_dir" || return 1
  if [[ ! -e "$config_dir/$options" ]]; then
    install_config_file "$certbot_dir/certbot_nginx/_internal/tls_configs/$options" \
      "$config_dir/$options" 0644 root root "$backup_dir" || return 1
  fi
  if [[ ! -e "$config_dir/$dhparams" ]]; then
    install_config_file "$certbot_dir/certbot/$dhparams" \
      "$config_dir/$dhparams" 0644 root root "$backup_dir" || return 1
  fi
}

nginx_prepare_stream() (
  local config=/etc/nginx/nginx.conf
  local stream_dir=/etc/nginx/stream-conf.d
  local directive="include $stream_dir/*.conf;"
  local active_config candidate

  install -d -m 0755 "$stream_dir"
  active_config="$(nginx -T)" || die "Mevcut Nginx yapılandırması doğrulanamadı."
  if grep -Fxq -- "$directive" <<<"$(sed 's/^[[:space:]]*//' <<<"$active_config")"; then
    return 0
  fi

  candidate="$(mktemp)"
  trap 'rm -f -- "$candidate"' EXIT
  if grep -Eq '^[[:space:]]*stream[[:space:]]*\{' "$config"; then
    sed -E "/^[[:space:]]*stream[[:space:]]*\{/s|\{|{\n    $directive\n|" "$config" >"$candidate"
  else
    cat "$config" >"$candidate"
    printf '\nstream {\n    %s\n}\n' "$directive" >>"$candidate"
  fi

  install_config_file "$candidate" "$config" 0644 root root /var/backups/shman/nginx \
    nginx_check_and_reload ||
    die "Nginx stream ayarı uygulanamadı. Ayrı bir stream bloğun varsa '$directive' satırını o bloğa ekle."
)

nginx_check_site() {
  ln -sfnT -- "$1" "$2" && nginx -t
}

nginx_install_site() {
  local candidate="$1" available="$2" enabled="$3"
  local previous_link=""

  if [[ -L "$enabled" ]]; then
    previous_link="$(readlink -- "$enabled")" || return 1
  elif [[ -e "$enabled" ]]; then
    die "$enabled bir symlink değil, otomatik olarak değiştirilmeyecek."
  fi

  if ! install_config_file "$candidate" "$available" 0644 root root \
    "${available%/*}/deadsites" nginx_check_site "$available" "$enabled"; then
    if [[ -n "$previous_link" ]]; then
      ln -sfnT -- "$previous_link" "$enabled" || warn "Symlink geri yüklenemedi: $enabled"
    elif [[ -L "$enabled" ]]; then
      rm -f -- "$enabled" || warn "Symlink kaldırılamadı: $enabled"
    fi
    die "Nginx site yapılandırması uygulanamadı: $available"
  fi

  systemctl reload-or-restart nginx
}
