#!/usr/bin/env bash

netfilter_stage_rules() {
  local command="$1" destination="$2" wait_seconds="$3"

  "${command}-save" >"$destination" &&
    chmod 0600 "$destination" &&
    "${command}-restore" --wait "$wait_seconds" --test <"$destination"
}

netfilter_install_rules() {
  local v4_stage="$1" v6_stage="$2"

  mv -fT -- "$v4_stage" /etc/iptables/rules.v4 || return 1
  if [[ -n "$v6_stage" ]]; then
    mv -fT -- "$v6_stage" /etc/iptables/rules.v6
  else
    rm -f -- /etc/iptables/rules.v6
  fi
}
