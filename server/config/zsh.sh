#!/usr/bin/env bash
set -Eeuo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/config.sh
source "$REPO_ROOT/lib/config.sh"
# shellcheck source=../../lib/packages.sh
source "$REPO_ROOT/lib/packages.sh"
# shellcheck source=../../lib/user.sh
source "$REPO_ROOT/lib/user.sh"

TARGET_USER="${TARGET_USER:-${SUDO_USER:-ubuntu}}"
TARGET_HOME=""
TARGET_GROUP=""
P10K_DIR=""
ZSHRC=""
ZSH_BIN=""
ZSHRC_STAGE=""

load_target_user() {
  TARGET_HOME="$(user_get_home "$TARGET_USER")"
  TARGET_GROUP="$(user_get_group "$TARGET_USER")"
  P10K_DIR="$TARGET_HOME/.local/share/powerlevel10k"
  ZSHRC="$TARGET_HOME/.zshrc"

  echo "Target user: $TARGET_USER"
  echo "Target home: $TARGET_HOME"
}

validate_dependencies() {
  require_commands id getent cut install runuser git cp grep usermod zsh mktemp rm stat
  require_packages \
    "sudo ./shman.sh --install server --zsh" \
    zsh git fzf zsh-autosuggestions zsh-syntax-highlighting
}

install_powerlevel10k() {
  install -d \
    -o "$TARGET_USER" \
    -g "$TARGET_GROUP" \
    "$TARGET_HOME/.local/share"

  if [[ -d "$P10K_DIR/.git" ]]; then
    echo "Powerlevel10k already installed."
    return 0
  fi

  echo "Installing Powerlevel10k..."
  runuser -u "$TARGET_USER" -- \
    env HOME="$TARGET_HOME" \
    git clone --depth=1 \
    https://github.com/romkatv/powerlevel10k.git \
    "$P10K_DIR"
}

configure_zshrc() {
  local mode=0644

  if [[ -f "$ZSHRC" ]] && grep -qF '### OCI-ZSH-BEGIN ###' "$ZSHRC"; then
    return 0
  fi

  ZSHRC_STAGE="$(mktemp)"
  if [[ -f "$ZSHRC" ]]; then
    mode="$(stat -Lc '%a' -- "$ZSHRC")"
    cp -- "$ZSHRC" "$ZSHRC_STAGE"
  fi
  cat >>"$ZSHRC_STAGE" <<'EOF'

### OCI-ZSH-BEGIN ###

# History
HISTFILE="$HOME/.zsh_history"
HISTSIZE=10000
SAVEHIST=10000

setopt HIST_IGNORE_DUPS
setopt SHARE_HISTORY

# Completion
autoload -Uz compinit
compinit

# Powerlevel10k
source "$HOME/.local/share/powerlevel10k/powerlevel10k.zsh-theme"

# fzf
[[ -f /usr/share/doc/fzf/examples/completion.zsh ]] && \
    source /usr/share/doc/fzf/examples/completion.zsh

[[ -f /usr/share/doc/fzf/examples/key-bindings.zsh ]] && \
    source /usr/share/doc/fzf/examples/key-bindings.zsh

# Autosuggestions
[[ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && \
    source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh

# Powerlevel10k configuration
[[ -f "$HOME/.p10k.zsh" ]] && \
    source "$HOME/.p10k.zsh"

# Syntax highlighting should be loaded last
[[ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && \
    source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

### OCI-ZSH-END ###
EOF

  install_config_file \
    "$ZSHRC_STAGE" "$ZSHRC" "$mode" "$TARGET_USER" "$TARGET_GROUP" \
    /var/backups/shman/zsh
}

set_default_shell() {
  ZSH_BIN="$(command -v zsh)"
  if [[ "$(user_get_shell "$TARGET_USER")" == "$ZSH_BIN" ]]; then
    return 0
  fi

  echo "Setting ZSH as default shell..."
  usermod -s "$ZSH_BIN" "$TARGET_USER"
}

print_completion_summary() {
  echo
  echo "=== DONE ==="
  echo "Default shell:"
  user_get_shell "$TARGET_USER"

  echo
  echo "Reconnect via SSH."
  echo "Then run:"
  echo "  p10k configure"
}

cleanup() {
  [[ -z "$ZSHRC_STAGE" ]] || rm -f -- "$ZSHRC_STAGE"
}

main() {
  require_root
  validate_dependencies
  load_target_user
  install_powerlevel10k
  configure_zshrc
  set_default_shell
  print_completion_summary
}

trap cleanup EXIT
main "$@"
