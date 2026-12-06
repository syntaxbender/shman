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
OMZ_DIR=""
ZSHRC=""
ZSH_BIN=""
ZSHRC_STAGE=""

load_target_user() {
  TARGET_HOME="$(user_get_home "$TARGET_USER")"
  TARGET_GROUP="$(user_get_group "$TARGET_USER")"
  OMZ_DIR="$TARGET_HOME/.oh-my-zsh"
  ZSHRC="$TARGET_HOME/.zshrc"

  echo "Target user: $TARGET_USER"
  echo "Target home: $TARGET_HOME"
}

validate_dependencies() {
  require_commands id getent cut install runuser git awk cmp ln mkdir usermod zsh mktemp rm stat
  require_packages \
    "sudo ./shman.sh --install server --zsh" \
    zsh git fzf zsh-autosuggestions zsh-syntax-highlighting
}

install_zsh_component() {
  local name="$1" url="$2" directory="$3" entrypoint="$4"

  if [[ -r "$directory/$entrypoint" ]]; then
    echo "$name already installed."
    return 0
  fi

  echo "Installing $name..."
  runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" \
    git clone --depth=1 "$url" "$directory"
}

install_zsh_components() {
  local custom="$OMZ_DIR/custom"
  local theme="$custom/themes/powerlevel10k"
  local legacy_theme="$TARGET_HOME/.local/share/powerlevel10k"
  local plugin directory

  install_zsh_component "Oh My Zsh" https://github.com/ohmyzsh/ohmyzsh.git \
    "$OMZ_DIR" oh-my-zsh.sh
  runuser -u "$TARGET_USER" -- mkdir -p "$custom/themes"
  if [[ ! -e "$theme" && ! -L "$theme" && -r "$legacy_theme/powerlevel10k.zsh-theme" ]]; then
    runuser -u "$TARGET_USER" -- ln -sT "$legacy_theme" "$theme"
  else
    install_zsh_component Powerlevel10k https://github.com/romkatv/powerlevel10k.git \
      "$theme" powerlevel10k.zsh-theme
  fi

  for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
    directory="$custom/plugins/$plugin"
    [[ ! -r "$directory/$plugin.plugin.zsh" ]] || continue
    runuser -u "$TARGET_USER" -- mkdir -p "$directory"
    runuser -u "$TARGET_USER" -- ln -sT "/usr/share/$plugin/$plugin.zsh" \
      "$directory/$plugin.plugin.zsh"
  done
}

configure_zshrc() {
  local mode=0644
  local original=/dev/null

  ZSHRC_STAGE="$(mktemp)"
  if [[ -f "$ZSHRC" ]]; then
    mode="$(stat -Lc '%a' -- "$ZSHRC")"
    original="$ZSHRC"
  fi

  awk '
    function write_block( count, lines, i) {
      count = split(block, lines, ORS)
      for (i = 1; i < count; i++)
        print (plugin_line != "" && lines[i] ~ /^plugins=\(/ ? plugin_line : lines[i])
      written = 1
    }
    FILENAME == "-" { block = block $0 ORS; next }
    $0 == "### OCI-ZSH-BEGIN ###" { inside = 1; next }
    inside && !written && /^plugins=\(/ { plugin_line = $0; next }
    inside && $0 == "### OCI-ZSH-END ###" {
      inside = 0
      if (!written) write_block()
      next
    }
    !inside { print }
    END {
      if (inside) exit 1
      if (!written) write_block()
    }
  ' - "$original" >"$ZSHRC_STAGE" <<'EOF' || die "Could not update the Shman block in $ZSHRC."
### OCI-ZSH-BEGIN ###

# Keep plugins from earlier user configuration.
typeset -a shman_previous_plugins=("${plugins[@]}")
typeset -aU plugins
plugins=("${plugins[@]}" git fzf zsh-autosuggestions zsh-syntax-highlighting)
if (( plugins[(Ie)zsh-syntax-highlighting] )); then
    set -A plugins "${(@)plugins:#zsh-syntax-highlighting}" zsh-syntax-highlighting
fi

if (( ${+functions[omz]} )); then
    # Oh My Zsh was already loaded by the user's .zshrc.
    typeset -a shman_new_plugins=("${(@)plugins:|shman_previous_plugins}")
    (( $#shman_new_plugins == 0 )) || omz plugin load "${shman_new_plugins[@]}"
    (( ${+functions[p10k]} )) || omz theme use powerlevel10k/powerlevel10k
    unset shman_new_plugins
else
    export ZSH="$HOME/.oh-my-zsh"
    ZSH_THEME="powerlevel10k/powerlevel10k"
    source "$ZSH/oh-my-zsh.sh"
fi
unset shman_previous_plugins

# History
HISTFILE="$HOME/.zsh_history"
HISTSIZE=10000
SAVEHIST=10000

setopt HIST_IGNORE_DUPS
setopt SHARE_HISTORY

# Powerlevel10k configuration
[[ -f "$HOME/.p10k.zsh" ]] && \
    source "$HOME/.p10k.zsh"

### OCI-ZSH-END ###
EOF

  if cmp -s -- "$ZSHRC_STAGE" "$original"; then
    return 0
  fi
  zsh -fn "$ZSHRC_STAGE" || die "Invalid Zsh configuration: $ZSHRC"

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
  install_zsh_components
  configure_zshrc
  set_default_shell
  print_completion_summary
}

trap cleanup EXIT
main "$@"
