#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/bin/.local/bin/agy-acct"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/agy-acct-test.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT

accounts_dir="$tmp_root/accounts"
fake_agy="$tmp_root/fake-agy"

cat > "$fake_agy" <<'FAKE_AGY'
#!/usr/bin/env bash
set -Eeuo pipefail

cli_dir="$HOME/.gemini/antigravity-cli"
printf 'HOME=%s\n' "$HOME"
printf 'AGY_ACCOUNT=%s\n' "${AGY_ACCOUNT:-}"
printf 'DBUS=%s\n' "${DBUS_SESSION_BUS_ADDRESS:-unset}"
printf 'ARGS=%s\n' "$*"
printf 'token-for-%s\n' "${AGY_ACCOUNT:-unknown}" > "$cli_dir/antigravity-oauth-token"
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

# 4. Isolated execution with real $HOME preserved and DBUS unset
probe_marker="$HOME/.gemini/antigravity-cli/agy-acct-test-should-not-exist.$$"
[[ ! -e "$probe_marker" ]]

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

# Verify tokens landed in isolated account directories
[[ "$(cat "$accounts_dir/alpha/antigravity-cli/antigravity-oauth-token")" == "token-for-alpha" ]]
[[ "$(cat "$accounts_dir/beta/antigravity-cli/antigravity-oauth-token")" == "token-for-beta" ]]

# Verify --list reports both authenticated and not signed in accounts
mkdir -p "$accounts_dir/gamma/antigravity-cli"
list_out="$(AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --list)"
grep -Eq '^alpha[[:space:]]+authenticated$' <<< "$list_out"
grep -Eq '^beta[[:space:]]+authenticated$' <<< "$list_out"
grep -Eq '^gamma[[:space:]]+not signed in$' <<< "$list_out"

printf 'PASS: agy-acct isolates ~/.gemini/antigravity-cli while preserving real $HOME\n'
