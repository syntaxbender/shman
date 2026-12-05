#!/usr/bin/env bash

package_is_installed() {
  local package="$1"
  local status

  command -v dpkg-query >/dev/null 2>&1 || return 1
  status="$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" || return 1
  [[ "$status" == "install ok installed" ]]
}

packages_are_installed() {
  local package

  for package in "$@"; do
    package_is_installed "$package" || return 1
  done
}

require_packages() {
  local install_hint="$1"
  local package
  shift

  for package in "$@"; do
    package_is_installed "$package" ||
      die "$package kurulu değil. Önce çalıştır: $install_hint"
  done
}

apt_update() {
  apt-get update
}

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}
