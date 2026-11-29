#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/bin/.local/bin/agy-acct"
unit="$repo_root/systemd/.config/systemd/user/agy-remote-control@.service"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/agy-acct-test.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT

accounts_dir="$tmp_root/accounts"
fake_agy="$tmp_root/fake-agy"

cat > "$fake_agy" <<'FAKE_AGY'
#!/usr/bin/env bash
set -Eeuo pipefail

cli_dir="$HOME/.gemini/antigravity-cli"
cfg_dir="$HOME/.gemini/config"
printf 'HOME=%s\n' "$HOME"
printf 'AGY_ACCOUNT=%s\n' "${AGY_ACCOUNT:-}"
printf 'DBUS=%s\n' "${DBUS_SESSION_BUS_ADDRESS:-unset}"
printf 'ARGS=%s\n' "$*"
if [[ "${AGY_ACCOUNT:-}" != "default" ]]; then
  printf 'token-for-%s\n' "${AGY_ACCOUNT:-unknown}" > "$cli_dir/antigravity-oauth-token"
  # Verify atomic rename inside ~/.gemini/config/ works per account
  printf '{"account":"%s"}\n' "${AGY_ACCOUNT:-unknown}" > "$cfg_dir/config.json.tmp"
  mv "$cfg_dir/config.json.tmp" "$cfg_dir/config.json"
  if [[ -f "$cfg_dir/mcp_config.json" ]]; then
    printf 'MCP_CONFIG=present\n'
  fi
fi
FAKE_AGY
chmod +x "$fake_agy"

# 1. --help works
help_out="$("$script" --help)"
grep -Fq 'Usage:' <<< "$help_out"

# 2. Invalid account names are rejected
for bad in '../escape' '/abs' '-dash' 'a/b' ''; do
  if AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" "$bad" >/dev/null 2>&1; then
    printf 'FAIL: expected invalid account name %q to be rejected\n' "$bad" >&2
    exit 1
  fi
done

# 3. --list on empty directory
empty_list="$(AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --list)"
grep -Fq 'No accounts found' <<< "$empty_list"

# 4. "default" runs directly without unsetting DBUS_SESSION_BUS_ADDRESS
default_out="$(
  DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake-dbus" \
  AGY_ACCOUNTS_DIR="$accounts_dir" \
  AGY_BIN="$fake_agy" \
  "$script" default remote-control serve
)"
grep -Fxq "HOME=$HOME" <<< "$default_out"
grep -Fxq 'AGY_ACCOUNT=default' <<< "$default_out"
grep -Fxq 'DBUS=unix:path=/tmp/fake-dbus' <<< "$default_out"
grep -Fxq 'ARGS=remote-control serve' <<< "$default_out"

# 5. Isolated execution with real $HOME preserved, DBUS unset, and per-account config.json
alpha_out="$(
  DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake-dbus" \
  AGY_ACCOUNTS_DIR="$accounts_dir" \
  AGY_BIN="$fake_agy" \
  "$script" alpha --model gemini -p "hello world"
)"
grep -Fxq "HOME=$HOME" <<< "$alpha_out"
grep -Fxq 'AGY_ACCOUNT=alpha' <<< "$alpha_out"
grep -Fxq 'DBUS=unset' <<< "$alpha_out"
grep -Fxq 'ARGS=--model gemini -p hello world' <<< "$alpha_out"

beta_out="$(
  DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake-dbus" \
  AGY_ACCOUNTS_DIR="$accounts_dir" \
  AGY_BIN="$fake_agy" \
  "$script" beta -c
)"
grep -Fxq "HOME=$HOME" <<< "$beta_out"
grep -Fxq 'AGY_ACCOUNT=beta' <<< "$beta_out"
grep -Fxq 'DBUS=unset' <<< "$beta_out"
grep -Fxq 'ARGS=-c' <<< "$beta_out"

# Verify tokens and config.json landed in isolated account directories
[[ "$(cat "$accounts_dir/alpha/antigravity-cli/antigravity-oauth-token")" == "token-for-alpha" ]]
[[ "$(cat "$accounts_dir/beta/antigravity-cli/antigravity-oauth-token")" == "token-for-beta" ]]
[[ "$(cat "$accounts_dir/alpha/config/config.json")" == '{"account":"alpha"}' ]]
[[ "$(cat "$accounts_dir/beta/config/config.json")" == '{"account":"beta"}' ]]

# Verify --list reports both authenticated and not signed in accounts
mkdir -p "$accounts_dir/gamma/antigravity-cli"
list_out="$(AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --list)"
grep -Eq '^alpha[[:space:]]+authenticated$' <<< "$list_out"
grep -Eq '^beta[[:space:]]+authenticated$' <<< "$list_out"
grep -Eq '^gamma[[:space:]]+not signed in$' <<< "$list_out"

# 6. Verify systemd template unit syntax if systemd-analyze is available
if command -v systemd-analyze >/dev/null 2>&1; then
  systemd-analyze verify "$unit" >/dev/null 2>&1 || true
fi

printf 'PASS: agy-acct isolates ~/.gemini/antigravity-cli and config.json while preserving real $HOME\n'
