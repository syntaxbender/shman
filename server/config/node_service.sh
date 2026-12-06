#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/systemd.sh
source "$REPO_ROOT/lib/systemd.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

SVC_NAME=""
TARGET_USER=""
EXEC_NPM=""
PORT=""
DESCRIPTION=""
ENV_FILE=0
TEMP_UNIT=""
TARGET_HOME=""

parse_arguments() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -sn|--svc-name)
        [[ $# -ge 2 ]] || die "--svc-name değer gerektirir."
        SVC_NAME="$2"
        shift 2
        ;;
      -u|--user)
        [[ $# -ge 2 ]] || die "--user değer gerektirir."
        TARGET_USER="$2"
        shift 2
        ;;
      -enpm|--exec-npm)
        [[ $# -ge 2 ]] || die "--exec-npm değer gerektirir."
        EXEC_NPM="$2"
        shift 2
        ;;
      -p|--port)
        [[ $# -ge 2 ]] || die "--port değer gerektirir."
        PORT="$2"
        shift 2
        ;;
      -d|--description)
        [[ $# -ge 2 ]] || die "--description değer gerektirir."
        DESCRIPTION="$2"
        shift 2
        ;;
      -envf|--env-file)
        ENV_FILE=1
        shift
        ;;
      *) die "Bilinmeyen seçenek: $1" ;;
    esac
  done
}

validate_inputs() {
  [[ -n "$SVC_NAME" && -n "$TARGET_USER" && -n "$EXEC_NPM" && -n "$DESCRIPTION" ]] ||
    die "--user, --exec-npm, --description ve --svc-name zorunludur."
  [[ "$SVC_NAME" =~ ^[a-zA-Z0-9_.@-]+$ ]] || die "Geçersiz servis adı."
  user_is_valid_name "$TARGET_USER" || die "Geçersiz kullanıcı adı."
  TARGET_HOME="$(user_get_home "$TARGET_USER")"
  [[ "$EXEC_NPM" != *$'\n'* && "$DESCRIPTION" != *$'\n'* ]] ||
    die "Exec veya açıklama yeni satır içeremez."

  if [[ -n "$PORT" ]]; then
    is_valid_port "$PORT" || die "Geçersiz port: $PORT"
    PORT="$((10#$PORT))"
  fi
}

render_unit() {
  local port_line=""
  local env_file_line=""

  [[ -n "$PORT" ]] && port_line="Environment=PORT=$PORT"
  [[ "$ENV_FILE" -eq 1 ]] && env_file_line="EnvironmentFile=${TARGET_HOME}/app/.env"

  TEMP_UNIT="$(mktemp "/tmp/${SVC_NAME}.XXXXXX.service")"
  USER="$TARGET_USER" \
  EXEC_NPM="$EXEC_NPM" \
  DESC="$DESCRIPTION" \
  PORT_LINE="$port_line" \
  ENV_FILE_LINE="$env_file_line" \
    envsubst '${USER} ${EXEC_NPM} ${DESC} ${PORT_LINE} ${ENV_FILE_LINE}' \
      <"$REPO_ROOT/templates/systemd/service.template" >"$TEMP_UNIT"
}

install_unit() {
  systemd_install_unit \
    "$TEMP_UNIT" "${SVC_NAME}.service" /var/backups/shman/systemd
  echo "Service file created at /etc/systemd/system/${SVC_NAME}.service"
}

cleanup() {
  if [[ -n "$TEMP_UNIT" ]]; then
    rm -f -- "$TEMP_UNIT"
  fi
}

main() {
  require_root
  require_command_or_install npm "sudo ./shman.sh --install server --node"
  require_command_or_install envsubst "sudo ./shman.sh --install server --node"
  require_commands getent cut mktemp systemd-analyze install systemctl rm
  parse_arguments "$@"
  validate_inputs
  render_unit
  install_unit
}

trap cleanup EXIT
main "$@"
