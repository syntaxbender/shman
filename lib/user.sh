#!/usr/bin/env bash

user_is_valid_name() {
  local username="$1"

  [[ "$username" =~ ^[a-z_][a-z0-9_-]*\$?$ ]]
}

user_exists() {
  getent passwd "$1" >/dev/null 2>&1
}

user_require() {
  local username="$1"

  user_exists "$username" || die "Kullanıcı bulunamadı: $username"
}

user_passwd_field() {
  local username="$1"
  local field="$2"
  local entry

  entry="$(getent passwd "$username")" || die "Kullanıcı bulunamadı: $username"
  cut -d: -f "$field" <<<"$entry"
}

user_get_home() {
  user_passwd_field "$1" 6
}

user_get_group() {
  id -gn "$1" || die "Kullanıcının birincil grubu bulunamadı: $1"
}

user_get_shell() {
  user_passwd_field "$1" 7
}

user_is_login_shell() {
  [[ "$1" != */nologin && "$1" != */false ]]
}

user_is_member_of_group() {
  local username="$1"
  local group="$2"

  id -nG "$username" | tr ' ' '\n' | grep -Fx -- "$group" >/dev/null
}

user_is_system_account() {
  local username="$1"
  local uid_min=1000
  local user_id

  if [[ -r /etc/login.defs ]]; then
    uid_min="$(awk '$1 == "UID_MIN" { print $2; exit }' /etc/login.defs)"
    [[ "$uid_min" =~ ^[0-9]+$ ]] || uid_min=1000
  fi

  user_id="$(user_passwd_field "$username" 3)" || return 1
  ((user_id < uid_min))
}
