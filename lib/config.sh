#!/usr/bin/env bash

backup_file() {
  local source_file="$1"
  local backup_directory="$2"
  local backup_file

  [[ -f "$source_file" || -L "$source_file" ]] || return 1

  mkdir -p -m 0700 -- "$backup_directory" || return 1
  backup_file="$(mktemp "$backup_directory/${source_file##*/}.XXXXXX.bak")" || return 1
  if ! cp -pP -- "$source_file" "$backup_file"; then
    rm -f -- "$backup_file"
    return 1
  fi
  printf '%s\n' "$backup_file"
}

# The optional validator runs after the new file becomes visible at its destination.
install_config_file() (
  local candidate_file="$1"
  local destination="$2"
  local mode="$3"
  local owner="$4"
  local group="$5"
  local backup_directory="$6"
  local backup_path="" staged_file
  local -a install_args=(-m "$mode")
  shift 6

  [[ "$owner" == "-" ]] || install_args+=(-o "$owner")
  [[ "$group" == "-" ]] || install_args+=(-g "$group")

  staged_file="$(mktemp "${destination}.XXXXXX")" || return 1
  trap 'rm -f -- "$staged_file"' EXIT
  install "${install_args[@]}" -- "$candidate_file" "$staged_file" || return 1

  if [[ -f "$destination" || -L "$destination" ]]; then
    backup_path="$(backup_file "$destination" "$backup_directory")" || return 1
    info "Yedek oluşturuldu: $backup_path"
  fi

  mv -fT -- "$staged_file" "$destination" || return 1
  if (( $# )) && ! "$@"; then
    if [[ -n "$backup_path" ]]; then
      if ! cp -pP -- "$backup_path" "$staged_file" || ! mv -fT -- "$staged_file" "$destination"; then
        warn "Config geri yüklenemedi. Yedek: $backup_path"
      fi
    else
      rm -f -- "$destination" || warn "Geçersiz config kaldırılamadı: $destination"
    fi
    return 1
  fi
)

# Install small, complete system configs supplied on stdin.
write_config_file() (
  local candidate_file
  candidate_file="$(mktemp)" || return 1
  trap 'rm -f -- "$candidate_file"' EXIT
  cat >"$candidate_file" || return 1
  install_config_file "$candidate_file" "$1" "$2" root root "$3"
)

ensure_config_line() {
  local config_file="$1"
  local line="$2"
  local backup_directory="${3:-}"

  if [[ -f "$config_file" ]] && grep -Fxq -- "$line" "$config_file"; then
    return 0
  fi

  if [[ -n "$backup_directory" && -f "$config_file" ]]; then
    backup_file "$config_file" "$backup_directory" >/dev/null || return 1
  fi

  printf '%s\n' "$line" >>"$config_file"
}

upsert_config_line() {
  local config_file="$1"
  local match_regex="$2"
  local replacement="$3"
  local ignore_case="${4:-0}"

  if [[ "$ignore_case" -eq 1 ]] && grep -Eiq "$match_regex" "$config_file"; then
    sed -Ei "s|${match_regex}.*|${replacement}|I" "$config_file"
  elif grep -Eq "$match_regex" "$config_file"; then
    sed -Ei "s|${match_regex}.*|${replacement}|" "$config_file"
  else
    printf '%s\n' "$replacement" >>"$config_file"
  fi
}
