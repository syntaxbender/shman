#!/usr/bin/env bash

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
