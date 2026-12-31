
. "$HOME/.local/bin/env"


# Added by Antigravity CLI installer
export AGY_CLI_DISABLE_AUTO_UPDATE=true
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) export PATH="$HOME/.local/bin:$PATH" ;;
esac
case ":$PATH:" in
  *":$HOME/bin:"*) ;;
  *) export PATH="$HOME/bin:$PATH" ;;
esac

# Initialize completion before loading Vite+ shell completions.
if (( ! $+functions[compdef] )); then
  autoload -Uz compinit && compinit
fi

# Load Vite+ CLI and package-manager environment when installed.
__vp_config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
if [[ -f "$__vp_config_home/vite-plus/env" ]]; then
  . "$__vp_config_home/vite-plus/env"
fi
unset __vp_config_home
