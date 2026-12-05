#!/usr/bin/env bash

systemd_install_unit() {
  local candidate_file="$1"
  local unit_name="$2"
  local backup_directory="$3"
  local destination="/etc/systemd/system/$unit_name"

  systemd-analyze verify "$candidate_file"
  install_config_file \
    "$candidate_file" "$destination" 0644 root root "$backup_directory"
  systemctl daemon-reload
}
