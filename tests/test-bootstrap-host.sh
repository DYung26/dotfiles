#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
BOOTSTRAP="$REPO_ROOT/scripts/bootstrap-host.sh"

pass=0
fail=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    printf 'PASS: %s\n' "$label"
    pass=$((pass + 1))
  else
    printf 'FAIL: %s (expected=%q actual=%q)\n' "$label" "$expected" "$actual" >&2
    fail=$((fail + 1))
  fi
}

assert_symlink_into_repo() {
  local label="$1" path="$2"
  if [[ -L "$path" ]] && [[ "$(readlink -f "$path")" == "$REPO_ROOT/"* ]]; then
    printf 'PASS: %s\n' "$label"
    pass=$((pass + 1))
  else
    printf 'FAIL: %s (%s is not a symlink into %s)\n' "$label" "$path" "$REPO_ROOT" >&2
    fail=$((fail + 1))
  fi
}

# 1. Syntax checks
bash -n "$BOOTSTRAP"
bash -n "$REPO_ROOT/bin/.local/bin/gpgup"
printf 'PASS: bash -n syntax checks\n'
pass=$((pass + 1))

# 2. Auto-detection check
detect_out="$("$BOOTSTRAP" --detect)"
assert_eq "detect outputs detected_profile" "yes" "$(grep -q '^detected_profile=' <<<"$detect_out" && echo yes || echo no)"

# 3. Profile package listing checks
vps_list="$("$BOOTSTRAP" --profile vps --list-packages)"
assert_eq "vps profile includes bash-droplet" "yes" "$(grep -q 'bash-droplet' <<<"$vps_list" && echo yes || echo no)"
assert_eq "vps profile selects systemd vps" "yes" "$(grep -q 'systemd_device=vps' <<<"$vps_list" && echo yes || echo no)"

omarchy_list="$("$BOOTSTRAP" --profile omarchy --list-packages)"
assert_eq "omarchy profile omits bash-* profiles" "no" "$(grep -q 'bash-' <<<"$omarchy_list" && echo yes || echo no)"

win_list="$("$BOOTSTRAP" --profile windows --list-packages)"
assert_eq "windows profile includes bash-git-bash" "yes" "$(grep -q 'bash-git-bash' <<<"$win_list" && echo yes || echo no)"
assert_eq "windows profile enables windows helpers" "yes" "$(grep -q 'windows_helpers=1' <<<"$win_list" && echo yes || echo no)"
assert_eq "windows profile disables systemd" "yes" "$(grep -q 'systemd_device=none' <<<"$win_list" && echo yes || echo no)"

# 4. Isolated fake-HOME dry-run + live bootstrap with conflict backup + gpgup
TMP_HOME="$(mktemp -d)"
trap 'rm -rf "$TMP_HOME"' EXIT

printf '# pre-existing stock bashrc\n' > "$TMP_HOME/.bashrc"

dry_out="$("$BOOTSTRAP" --profile vps --target "$TMP_HOME" --dry-run --backup-conflicts --only bash-droplet,bin,git,ssh,tmux --enable-services gpg-agent-start.service)"
assert_eq "dry-run leaves pre-existing .bashrc untouched" "yes" "$([[ -f "$TMP_HOME/.bashrc" && ! -L "$TMP_HOME/.bashrc" ]] && echo yes || echo no)"
assert_eq "dry-run previews explicit --enable-services" "yes" "$(grep -q 'Would enable user service: systemctl --user enable --now gpg-agent-start.service' <<<"$dry_out" && echo yes || echo no)"

"$BOOTSTRAP" --profile vps --target "$TMP_HOME" --backup-conflicts --only bash-droplet,bin,git,ssh,tmux >/dev/null
assert_symlink_into_repo "vps .bashrc symlinked into repo" "$TMP_HOME/.bashrc"
assert_symlink_into_repo "vps .local/bin/gpgup symlinked into repo" "$TMP_HOME/.local/bin/gpgup"
assert_symlink_into_repo "vps .gitignore_global symlinked into repo" "$TMP_HOME/.gitignore_global"
assert_symlink_into_repo "vps .ssh/config symlinked into repo" "$TMP_HOME/.ssh/config"
assert_symlink_into_repo "vps .tmux.conf symlinked into repo" "$TMP_HOME/.tmux.conf"
assert_symlink_into_repo "vps systemd.env selected" "$TMP_HOME/.config/dotfiles/systemd/systemd.env"
assert_eq "pre-existing .bashrc was backed up" "yes" "$(find "$TMP_HOME/.dotfiles-backup" -name '.bashrc' | grep -q '.' && echo yes || echo no)"

# 5. Idempotent re-run succeeds
"$BOOTSTRAP" --profile vps --target "$TMP_HOME" --only bash-droplet,bin,git,ssh,tmux >/dev/null
printf 'PASS: idempotent re-run succeeds\n'
pass=$((pass + 1))

printf '\nResults: %d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
