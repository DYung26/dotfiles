#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/bin/.local/bin/agy-acct"
unit="$repo_root/systemd/.config/systemd/user/agy-remote-control@.service"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/agy-acct-test.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT

test_home="$tmp_root/home"
accounts_dir="$tmp_root/accounts"
fake_agy="$tmp_root/fake-agy"
fake_bin="$tmp_root/bin"
mkdir -p "$fake_bin" "$test_home/.gemini/antigravity-cli" \
  "$test_home/.gemini/config/plugins" "$test_home/.gemini/config/projects"
printf 'shared-plugin\n' > "$test_home/.gemini/config/plugins/test-plugin.txt"
printf 'shared-project\n' > "$test_home/.gemini/config/projects/test-project.txt"
printf '{"mcpServers":{}}\n' > "$test_home/.gemini/config/mcp_config.json"

cat > "$fake_agy" <<'FAKE_AGY'
#!/usr/bin/env bash
set -Eeuo pipefail

cli_dir="$HOME/.gemini/antigravity-cli"
cfg_dir="$HOME/.gemini/config"
printf 'HOME=%s\n' "$HOME"
printf 'AGY_ACCOUNT=%s\n' "${AGY_ACCOUNT:-}"
printf 'AGY_ACCOUNT_ID=%s\n' "${AGY_ACCOUNT_ID:-}"
printf 'AGY_ACCOUNT_PROFILE_DIR=%s\n' "${AGY_ACCOUNT_PROFILE_DIR:-}"
printf 'DBUS=%s\n' "${DBUS_SESSION_BUS_ADDRESS:-unset}"
printf 'ARGS=%s\n' "$*"

if [[ "$*" == "remote-control status" ]]; then
  printf 'Daemon status: inactive\n'
  printf 'Check logs with: journalctl --user -u antigravity-cli-daemon.service -n 50\n'
  printf 'Instance name: fake-instance\n'
  printf 'Signed in as: fake@example.com\n'
  exit 0
fi

if [[ "${AGY_ACCOUNT:-}" != "default" ]]; then
  token_name=antigravity-oauth-token
  [[ "${AGY_ACCOUNT:-}" != "alpha" ]] || token_name=antigravity-oauth-token-unified
  if [[ ! -s "$cli_dir/$token_name" ]]; then
    account_email="${AGY_ACCOUNT:-unknown}@example.com"
    [[ "${AGY_ACCOUNT:-}" != *"@"* ]] || account_email="${AGY_ACCOUNT:-unknown}"
    printf '{"id_token_email":"%s","token":{"access_token":"test"}}\n' "$account_email" > "$cli_dir/$token_name"
  fi
  printf '{"account":"%s"}\n' "${AGY_ACCOUNT:-unknown}" > "$cfg_dir/config.json.tmp"
  mv "$cfg_dir/config.json.tmp" "$cfg_dir/config.json"
  if [[ -f "$cfg_dir/mcp_config.json" ]]; then
    printf 'MCP_CONFIG=present\n'
  fi
  if [[ -f "$cfg_dir/plugins/test-plugin.txt" ]]; then
    printf 'PLUGIN=%s\n' "$(cat "$cfg_dir/plugins/test-plugin.txt")"
  fi
  if [[ -f "$cfg_dir/projects/test-project.txt" ]]; then
    printf 'PROJECT=%s\n' "$(cat "$cfg_dir/projects/test-project.txt")"
  fi
fi
FAKE_AGY
chmod +x "$fake_agy"

cat > "$fake_bin/systemd-escape" <<'FAKE_SYSTEMD_ESCAPE'
#!/usr/bin/env python3
import sys
if len(sys.argv) != 3 or sys.argv[1] != "--template=agy-remote-control@.service":
    raise SystemExit(2)
instance = sys.argv[2].replace("-", r"\x2d").replace("@", r"\x40").replace("+", r"\x2b")
print(f"agy-remote-control@{instance}.service")
FAKE_SYSTEMD_ESCAPE
chmod +x "$fake_bin/systemd-escape"

cat > "$fake_bin/systemctl" <<'FAKE_SYSTEMCTL'
#!/usr/bin/env bash
[[ "$1" == "--user" && "$2" == "is-active" && "$3" == "--quiet" ]] || exit 2
case "$4" in
  agy-remote-control@uncertain.service) exit 1 ;;
  agy-remote-control@default.service|agy-remote-control@alpha.service|agy-remote-control@beta.service|agy-remote-control@active-legacy.service|agy-remote-control@legacy-hyphen.service|agy-remote-control@escaped\\x2dlegacy.service|agy-remote-control@secondary.service|agy-remote-control@daniel\\x40dyung.me.service) exit 0 ;;
  *) exit 3 ;;
esac
FAKE_SYSTEMCTL
chmod +x "$fake_bin/systemctl"

run_agy() {
  env \
    HOME="$test_home" \
    PATH="$fake_bin:$PATH" \
    AGY_ACCOUNTS_DIR="$accounts_dir" \
    AGY_BIN="$fake_agy" \
    "$script" "$@"
}

# Help and registry management commands are available without launching agy.
help_out="$(HOME="$test_home" "$script" --help)"
grep -Fq 'AGY_ACCOUNT_ID' <<<"$help_out"
grep -Fq -- '--resolve' <<<"$help_out"

# Invalid aliases are rejected before a profile can be created.
for bad in '../escape' '/abs' '-dash' 'a/b' 'accounts' 'archive' 'registry.json' ''; do
  if HOME="$test_home" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" "$bad" >/dev/null 2>&1; then
    printf 'FAIL: expected invalid account name %q to be rejected\n' "$bad" >&2
    exit 1
  fi
done

# An empty account registry lists cleanly.
empty_list="$(HOME="$test_home" AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --list)"
grep -Fq 'No accounts found' <<<"$empty_list"
unknown_root="$tmp_root/unknown-accounts"
for unknown_alias in missing default; do
  if HOME="$test_home" AGY_ACCOUNTS_DIR="$unknown_root" "$script" --resolve "$unknown_alias" >/dev/null 2>&1; then
    printf 'FAIL: resolving unknown or reserved alias %s should fail\n' "$unknown_alias" >&2
    exit 1
  fi
done
[[ ! -e "$unknown_root" ]]

# Default account execution remains unisolated and keeps the caller's DBUS value.
default_out="$(
  HOME="$test_home" \
  DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake-dbus" \
  AGY_ACCOUNTS_DIR="$accounts_dir" \
  AGY_BIN="$fake_agy" \
  "$script" default remote-control serve
)"
grep -Fxq "HOME=$test_home" <<<"$default_out"
grep -Fxq 'AGY_ACCOUNT=default' <<<"$default_out"
grep -Fxq 'AGY_ACCOUNT_ID=default' <<<"$default_out"
grep -Fxq "AGY_ACCOUNT_PROFILE_DIR=$test_home/.gemini/antigravity-cli" <<<"$default_out"
grep -Fxq 'DBUS=unix:path=/tmp/fake-dbus' <<<"$default_out"
grep -Fxq 'ARGS=remote-control serve' <<<"$default_out"

# Named aliases resolve to stable UUID profile paths while AGY_ACCOUNT remains the alias.
alpha_out="$(
  HOME="$test_home" \
  DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake-dbus" \
  AGY_ACCOUNTS_DIR="$accounts_dir" \
  AGY_BIN="$fake_agy" \
  "$script" alpha --model gemini -p "hello world"
)"
grep -Fxq "HOME=$test_home" <<<"$alpha_out"
grep -Fxq 'AGY_ACCOUNT=alpha' <<<"$alpha_out"
grep -Eq '^AGY_ACCOUNT_ID=[0-9a-f-]{36}$' <<<"$alpha_out"
grep -Fq "AGY_ACCOUNT_PROFILE_DIR=$accounts_dir/accounts/" <<<"$alpha_out"
grep -Fxq 'DBUS=unset' <<<"$alpha_out"
grep -Fxq 'ARGS=--model gemini -p hello world' <<<"$alpha_out"
grep -Fxq 'MCP_CONFIG=present' <<<"$alpha_out"
grep -Fxq 'PLUGIN=shared-plugin' <<<"$alpha_out"
grep -Fxq 'PROJECT=shared-project' <<<"$alpha_out"
alpha_id="$(sed -n 's/^AGY_ACCOUNT_ID=//p' <<<"$alpha_out")"
trailing_slash_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir/" AGY_BIN="$fake_agy" "$script" alpha --version)"
grep -Fxq "AGY_ACCOUNT_ID=$alpha_id" <<<"$trailing_slash_out"
[[ -L "$accounts_dir/alpha" ]]
[[ "$(stat -c '%a' "$accounts_dir/registry.json")" == 600 ]]
[[ "$(stat -c '%a' "$accounts_dir/accounts/$alpha_id")" == 700 ]]
[[ -f "$accounts_dir/accounts/$alpha_id/antigravity-cli/antigravity-oauth-token-unified" ]]
[[ "$(cat "$accounts_dir/accounts/$alpha_id/config/config.json")" == '{"account":"alpha"}' ]]

beta_out="$(run_agy beta -c)"
grep -Fxq 'AGY_ACCOUNT=beta' <<<"$beta_out"
grep -Eq '^AGY_ACCOUNT_ID=[0-9a-f-]{36}$' <<<"$beta_out"
grep -Fxq 'DBUS=unset' <<<"$beta_out"
grep -Fxq 'ARGS=-c' <<<"$beta_out"
beta_id="$(sed -n 's/^AGY_ACCOUNT_ID=//p' <<<"$beta_out")"
[[ "$alpha_id" != "$beta_id" ]]
email_alias_out="$(run_agy 'daniel@dyung.me' --version)"
grep -Fxq 'AGY_ACCOUNT=daniel@dyung.me' <<<"$email_alias_out"
grep -Fq 'daniel@dyung.me' "$accounts_dir/registry.json"
escaped_email_out="$(run_agy 'daniel\x40dyung.me' --version)"
grep -Fxq 'AGY_ACCOUNT=daniel@dyung.me' <<<"$escaped_email_out"
[[ "$(sed -n 's/^AGY_ACCOUNT_ID=//p' <<<"$escaped_email_out")" == "$(sed -n 's/^AGY_ACCOUNT_ID=//p' <<<"$email_alias_out")" ]]
email_status="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" 'daniel@dyung.me' remote-control status)"
grep -Fq 'Daemon status: active (systemd: agy-remote-control@daniel\x40dyung.me.service)' <<<"$email_status"
hyphen_out="$(run_agy legacy-hyphen --version)"
hyphen_status="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" legacy-hyphen remote-control status)"
grep -Fq 'Daemon status: active (systemd: agy-remote-control@legacy-hyphen.service)' <<<"$hyphen_status"
escaped_hyphen_out="$(run_agy escaped-legacy --version)"
escaped_hyphen_status="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" escaped-legacy remote-control status)"
grep -Fq 'Daemon status: active (systemd: agy-remote-control@escaped\x2dlegacy.service)' <<<"$escaped_hyphen_status"
[[ -L "$accounts_dir/beta" ]]
[[ "$(cat "$accounts_dir/accounts/$beta_id/antigravity-cli/antigravity-oauth-token")" == *'beta@example.com'* ]]
[[ "$(cat "$accounts_dir/accounts/$beta_id/config/config.json")" == '{"account":"beta"}' ]]

# The read-only resolver exposes the canonical path and verified alias mapping.
resolve_out="$(HOME="$test_home" AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --resolve alpha)"
python3 - "$resolve_out" "$accounts_dir" "$alpha_id" <<'PY'
import json, sys
value = json.loads(sys.argv[1])
root, account_id = sys.argv[2:]
assert value["alias"] == "alpha"
assert value["account_id"] == account_id
assert value["account_id_type"] == "local_uuid"
assert value["email"] == "alpha@example.com"
assert value["primary_alias"] == "alpha"
assert value["profile_dir"] == f"{root}/accounts/{account_id}"
assert value["authenticated"] is True
PY

# --list reports registered aliases and leaves unregistered legacy directories visible.
mkdir -p "$accounts_dir/gamma/antigravity-cli"
list_out="$(HOME="$test_home" AGY_ACCOUNTS_DIR="$accounts_dir" "$script" --list)"
grep -Eq "^alpha[[:space:]]+$alpha_id[[:space:]]+alpha@example.com[[:space:]]+authenticated primary$" <<<"$list_out"
grep -Eq '^gamma[[:space:]]+legacy/unregistered[[:space:]]+email unknown[[:space:]]+not signed in$' <<<"$list_out"

# --migrate defaults to a dry run and preserves unique legacy profile contents when applied.
migration_root="$tmp_root/migration-accounts"
mkdir -p "$migration_root/legacy/antigravity-cli/brain/conversation/.system_generated/logs"
mkdir -p "$migration_root/active-legacy/antigravity-cli/brain/active/.system_generated/logs"
mkdir -p "$migration_root/escaped-legacy/antigravity-cli/brain/escaped/.system_generated/logs"
printf '{"id_token_email":"legacy@example.com"}\n' > "$migration_root/legacy/antigravity-cli/antigravity-oauth-token"
printf '{"id_token_email":"active@example.com"}\n' > "$migration_root/active-legacy/antigravity-cli/antigravity-oauth-token"
printf '{"id_token_email":"escaped@example.com"}\n' > "$migration_root/escaped-legacy/antigravity-cli/antigravity-oauth-token"
printf 'original transcript\n' > "$migration_root/legacy/antigravity-cli/brain/conversation/.system_generated/logs/transcript.jsonl"
dry_run="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$migration_root" "$script" --migrate)"
grep -Fq 'legacy@example.com' <<<"$dry_run"
python3 - "$dry_run" <<'PY_DRY_RUN'
import json, sys
result = json.loads(sys.argv[1])
assert "active-legacy" not in {item["alias"] for item in result["would_migrate"]}
assert any(item["alias"] == "active-legacy" and "service is active" in item["reason"] for item in result["skipped"])
assert "escaped-legacy" not in {item["alias"] for item in result["would_migrate"]}
assert any(item["alias"] == "escaped-legacy" and "service is active" in item["reason"] for item in result["skipped"])
PY_DRY_RUN
[[ -d "$migration_root/legacy" && ! -L "$migration_root/legacy" ]]
apply_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$migration_root" "$script" --migrate --apply)"
migrated_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["migrated"][0]["account_id"])' <<<"$apply_out")"
[[ -L "$migration_root/legacy" ]]
[[ -d "$migration_root/active-legacy" && ! -L "$migration_root/active-legacy" ]]
grep -Fq 'remote-control service is active' <<<"$apply_out"
if HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$migration_root" AGY_BIN="$fake_agy" "$script" active-legacy --version >/dev/null 2>&1; then
  printf 'FAIL: direct account startup must not migrate a profile while its service is active\n' >&2
  exit 1
fi
[[ -d "$migration_root/active-legacy" && ! -L "$migration_root/active-legacy" ]]
grep -Fxq 'original transcript' "$migration_root/accounts/$migrated_id/antigravity-cli/brain/conversation/.system_generated/logs/transcript.jsonl"
second_apply="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$migration_root" "$script" --migrate --apply)"
python3 - "$second_apply" <<'PY_IDEMPOTENT'
import json, sys
assert json.loads(sys.argv[1])["migrated"] == []
PY_IDEMPOTENT

uncertain_root="$tmp_root/uncertain-accounts"
for alias in safe-legacy uncertain; do
  mkdir -p "$uncertain_root/$alias/antigravity-cli/brain/$alias"
  printf '{"id_token_email":"%s@example.com"}\n' "$alias" > "$uncertain_root/$alias/antigravity-cli/antigravity-oauth-token"
done
if HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$uncertain_root" "$script" --migrate >/dev/null 2>&1; then
  printf 'FAIL: dry-run must fail closed when a service state cannot be determined\n' >&2
  exit 1
fi
if HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$uncertain_root" "$script" --migrate --apply >/dev/null 2>&1; then
  printf 'FAIL: migration must abort before moving profiles when any service state is unknown\n' >&2
  exit 1
fi
[[ -d "$uncertain_root/safe-legacy" && ! -L "$uncertain_root/safe-legacy" ]]
[[ -d "$uncertain_root/uncertain" && ! -L "$uncertain_root/uncertain" ]]
[[ ! -e "$uncertain_root/accounts" ]]

# An explicit legacy rename moves the original profile and archives the destination without merging.
legacy_rename_root="$tmp_root/legacy-rename-accounts"
mkdir -p "$legacy_rename_root/edu-gmail.com/antigravity-cli/brain/original/.system_generated/logs"
mkdir -p "$legacy_rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/brain/copied/.system_generated/logs"
printf '{"id_token_email":"same@example.com"}\n' > "$legacy_rename_root/edu-gmail.com/antigravity-cli/antigravity-oauth-token"
printf '{"id_token_email":"same@example.com"}\n' > "$legacy_rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/antigravity-oauth-token-unified"
printf 'original history\n' > "$legacy_rename_root/edu-gmail.com/antigravity-cli/brain/original/.system_generated/logs/transcript.jsonl"
printf 'copied history\n' > "$legacy_rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/brain/copied/.system_generated/logs/transcript.jsonl"
legacy_rename_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$legacy_rename_root" "$script" --rename edu-gmail.com oyekunle-daniel-oluwaseun --quarantine-existing)"
legacy_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["account_id"])' <<<"$legacy_rename_out")"
legacy_archive="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["quarantined_profile"])' <<<"$legacy_rename_out")"
[[ ! -e "$legacy_rename_root/edu-gmail.com" ]]
[[ -L "$legacy_rename_root/oyekunle-daniel-oluwaseun" ]]
grep -Fxq 'original history' "$legacy_rename_root/accounts/$legacy_id/antigravity-cli/brain/original/.system_generated/logs/transcript.jsonl"
grep -Fxq 'copied history' "$legacy_archive/antigravity-cli/brain/copied/.system_generated/logs/transcript.jsonl"
legacy_old_resolution="$(HOME="$test_home" AGY_ACCOUNTS_DIR="$legacy_rename_root" "$script" --resolve edu-gmail.com)"
legacy_new_resolution="$(HOME="$test_home" AGY_ACCOUNTS_DIR="$legacy_rename_root" "$script" --resolve oyekunle-daniel-oluwaseun)"
python3 - "$legacy_old_resolution" "$legacy_new_resolution" "$legacy_id" <<'PY_RESOLVE'
import json, sys
old, new = (json.loads(value) for value in sys.argv[1:3])
account_id = sys.argv[3]
assert old["account_id"] == new["account_id"] == account_id
assert old["primary_alias"] == new["primary_alias"] == "oyekunle-daniel-oluwaseun"
assert set(old["aliases"]) == {"edu-gmail.com", "oyekunle-daniel-oluwaseun"}
PY_RESOLVE
legacy_old_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$legacy_rename_root" AGY_BIN="$fake_agy" "$script" edu-gmail.com --version)"
grep -Fxq "AGY_ACCOUNT_ID=$legacy_id" <<<"$legacy_old_out"
legacy_rename_repeat="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$legacy_rename_root" "$script" --rename edu-gmail.com oyekunle-daniel-oluwaseun --quarantine-existing)"
[[ "$(python3 -c 'import json,sys; print(json.load(sys.stdin)["account_id"])' <<<"$legacy_rename_repeat")" == "$legacy_id" ]]
[[ "$(python3 -c 'import json,sys; print(json.load(sys.stdin)["quarantined_profile"])' <<<"$legacy_rename_repeat")" == "None" ]]

# A non-directory destination is rejected without moving either path.
file_destination_root="$tmp_root/file-destination-accounts"
mkdir -p "$file_destination_root/original/antigravity-cli"
printf '{"id_token_email":"file@example.com"}\n' > "$file_destination_root/original/antigravity-cli/antigravity-oauth-token"
printf 'not a profile directory\n' > "$file_destination_root/new-alias"
if HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$file_destination_root" "$script" --rename original new-alias --quarantine-existing >/dev/null 2>&1; then
  printf 'FAIL: rename must reject a non-directory destination\n' >&2
  exit 1
fi
[[ -d "$file_destination_root/original" && -f "$file_destination_root/new-alias" ]]
[[ ! -e "$file_destination_root/registry.json" ]]

# Duplicate emails are not merged; an explicit alias rename quarantines the other profile.
rename_root="$tmp_root/rename-accounts"
mkdir -p "$rename_root/edu-gmail.com/antigravity-cli/brain/original/.system_generated/logs"
mkdir -p "$rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/brain/copied/.system_generated/logs"
printf '{"id_token_email":"same@example.com"}\n' > "$rename_root/edu-gmail.com/antigravity-cli/antigravity-oauth-token"
printf '{"id_token_email":"same@example.com"}\n' > "$rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/antigravity-oauth-token-unified"
printf 'original history\n' > "$rename_root/edu-gmail.com/antigravity-cli/brain/original/.system_generated/logs/transcript.jsonl"
printf 'unrelated copied history\n' > "$rename_root/oyekunle-daniel-oluwaseun/antigravity-cli/brain/copied/.system_generated/logs/transcript.jsonl"
HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" AGY_BIN="$fake_agy" "$script" edu-gmail.com --version >/dev/null
old_id="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["aliases"]["edu-gmail.com"])' "$rename_root/registry.json")"
duplicate_migration="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" "$script" --migrate --apply)"
grep -Fq 'email already belongs to account ID' <<<"$duplicate_migration"
python3 - "$rename_root/registry.json" "$old_id" <<'PY_REGISTRY'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
account_id = sys.argv[2]
registry = json.loads(path.read_text())
registry["aliases"]["secondary"] = account_id
registry["accounts"][account_id]["aliases"].append("secondary")
path.write_text(json.dumps(registry))
PY_REGISTRY
if HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" "$script" --rename edu-gmail.com oyekunle-daniel-oluwaseun --quarantine-existing >/dev/null 2>&1; then
  printf 'FAIL: rename must refuse while any alias service for the account is active\n' >&2
  exit 1
fi
python3 - "$rename_root/registry.json" "$old_id" <<'PY_REGISTRY'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
account_id = sys.argv[2]
registry = json.loads(path.read_text())
registry["aliases"].pop("secondary")
registry["accounts"][account_id]["aliases"].remove("secondary")
path.write_text(json.dumps(registry))
PY_REGISTRY
[[ -L "$rename_root/edu-gmail.com" ]]
[[ -d "$rename_root/oyekunle-daniel-oluwaseun" && ! -L "$rename_root/oyekunle-daniel-oluwaseun" ]]
rename_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" "$script" --rename edu-gmail.com oyekunle-daniel-oluwaseun --quarantine-existing)"
new_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["account_id"])' <<<"$rename_out")"
[[ "$new_id" == "$old_id" ]]
[[ ! -e "$rename_root/edu-gmail.com" ]]
[[ -L "$rename_root/oyekunle-daniel-oluwaseun" ]]
grep -Fxq 'original history' "$rename_root/accounts/$old_id/antigravity-cli/brain/original/.system_generated/logs/transcript.jsonl"
old_alias_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" AGY_BIN="$fake_agy" "$script" edu-gmail.com --version)"
grep -Fxq "AGY_ACCOUNT_ID=$old_id" <<<"$old_alias_out"
[[ ! -e "$rename_root/edu-gmail.com" ]]
[[ -L "$rename_root/oyekunle-daniel-oluwaseun" ]]
quarantined="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["quarantined_profile"])' <<<"$rename_out")"
grep -Fxq 'unrelated copied history' "$quarantined/antigravity-cli/brain/copied/.system_generated/logs/transcript.jsonl"
python3 - "$rename_root/registry.json" "$old_id" <<'PY'
import json, sys
registry = json.load(open(sys.argv[1]))
account_id = sys.argv[2]
assert registry["aliases"]["edu-gmail.com"] == account_id
assert registry["aliases"]["oyekunle-daniel-oluwaseun"] == account_id
assert registry["accounts"][account_id]["primary_alias"] == "oyekunle-daniel-oluwaseun"
PY

# Reassigning an already-registered destination alias archives its former account profile.
HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" AGY_BIN="$fake_agy" "$script" temporary --version >/dev/null
temporary_id="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["aliases"]["temporary"])' "$rename_root/registry.json")"
[[ "$temporary_id" != "$old_id" ]]
mkdir -p "$rename_root/accounts/$temporary_id/antigravity-cli/brain/temp/.system_generated/logs"
printf 'temporary profile data\n' > "$rename_root/accounts/$temporary_id/antigravity-cli/brain/temp/.system_generated/logs/transcript.jsonl"
reassign_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" "$script" --rename oyekunle-daniel-oluwaseun temporary --quarantine-existing)"
reassigned_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["account_id"])' <<<"$reassign_out")"
[[ "$reassigned_id" == "$old_id" ]]
reassigned_archive="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["reassigned_profile_archive"])' <<<"$reassign_out")"
grep -Fxq 'temporary profile data' "$reassigned_archive/antigravity-cli/brain/temp/.system_generated/logs/transcript.jsonl"
[[ -L "$rename_root/temporary" ]]
[[ ! -e "$rename_root/oyekunle-daniel-oluwaseun" ]]
reused_alias_out="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$rename_root" AGY_BIN="$fake_agy" "$script" temporary --version)"
grep -Fxq "AGY_ACCOUNT_ID=$old_id" <<<"$reused_alias_out"

# Status uses the alias-based systemd instance while profile storage remains ID-based.
default_status="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" default remote-control status)"
grep -Fq 'Daemon status: active (systemd: agy-remote-control@default.service)' <<<"$default_status"
! grep -Fq 'antigravity-cli-daemon.service' <<<"$default_status"
alpha_status="$(HOME="$test_home" PATH="$fake_bin:$PATH" AGY_ACCOUNTS_DIR="$accounts_dir" AGY_BIN="$fake_agy" "$script" alpha remote-control status)"
grep -Fq 'Daemon status: active (systemd: agy-remote-control@alpha.service)' <<<"$alpha_status"
! grep -Fq 'antigravity-cli-daemon.service' <<<"$alpha_status"
grep -Fq 'Signed in as: fake@example.com' <<<"$alpha_status"

# The systemd template intentionally retains alias-based instance names while delegating to agentseat.
grep -Fq 'ExecStart=%h/.local/bin/agentseat remote serve agy %i' "$unit"
if command -v systemd-analyze >/dev/null 2>&1; then
  systemd-analyze verify "$unit" >/dev/null
fi

printf 'PASS: agy-acct resolves aliases to stable account IDs, migrates legacy profiles safely, and preserves alias-based service names\n'
