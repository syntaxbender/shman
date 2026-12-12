#!/usr/bin/env bash

nginx_check_and_reload() {
  nginx -t || return 1
  if systemctl is-active --quiet nginx.service; then
    systemctl reload nginx.service || return 1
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
