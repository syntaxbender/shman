#!/usr/bin/env bash

NETFILTER_WAN_CHAIN=SHMAN_WAN_IN
NETFILTER_WAN_TAG=shman-wan
NETFILTER_SPA_TAG=shman-fwknop-temporary

netfilter_wan_jump_interface() {
  local rule="$1"
  local pattern="^-A INPUT -i ([a-zA-Z0-9_.:-]{1,15}) -j ${NETFILTER_WAN_CHAIN}$"

  [[ "$rule" =~ $pattern ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

netfilter_wan_rule_role() {
  local rule="$1"
  local pattern="^-A (INPUT|${NETFILTER_WAN_CHAIN})( .*)? -m comment --comment \"?${NETFILTER_WAN_TAG}:([a-z-]+)\"? -j (ACCEPT|DROP)$"

  [[ "$rule" =~ $pattern ]] || return 1
  printf '%s\n' "${BASH_REMATCH[3]}"
}

netfilter_is_temporary_spa_rule() {
  local rule="$1"
  local pattern="^-A (INPUT|${NETFILTER_WAN_CHAIN}) .* -m comment --comment \"?${NETFILTER_SPA_TAG}\"? -j ACCEPT$"

  [[ "$rule" =~ $pattern ]]
}

netfilter_stage_rules() {
  local command="$1" destination="$2" wait_seconds="$3"
  local rules line

  rules="$("${command}-save")" || return 1
  while IFS= read -r line; do
    netfilter_is_temporary_spa_rule "$line" && continue
    printf '%s\n' "$line" || return 1
  done <<<"$rules" >"$destination" || return 1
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
