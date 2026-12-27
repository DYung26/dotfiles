#!/usr/bin/env bash
set -euo pipefail

SRC_REPO_ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
TMP_WORK="$(mktemp -d)"
TMP_HOME="$TMP_WORK/home"
REPO_ROOT="$TMP_WORK/repo"
mkdir -p "$TMP_HOME" "$REPO_ROOT"
trap 'rm -rf "$TMP_WORK"' EXIT

# Run against a disposable repository copy so select-device-config and systemd
# selector mutations never touch the live checkout on the host.
tar -C "$SRC_REPO_ROOT" --exclude='./.git' -cf - . | tar -C "$REPO_ROOT" -xf -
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
printf '# pre-existing stock bashrc\n' > "$TMP_HOME/.bashrc"

# Also verify ancestor directory symlink is backed up without mutating external checkout
EXT_NVIM="$TMP_WORK/external-nvim"
mkdir -p "$EXT_NVIM" "$TMP_HOME/.config"
printf -- '-- external nvim config\n' > "$EXT_NVIM/init.lua"
ln -s "$EXT_NVIM" "$TMP_HOME/.config/nvim"

# Also verify .stow-local-ignore excluded target files are left untouched
mkdir -p "$TMP_HOME/.local/bin"
printf '#!/usr/bin/env bash\necho keep-me\n' > "$TMP_HOME/.local/bin/agy-acct"

dry_out="$("$BOOTSTRAP" --profile vps --target "$TMP_HOME" --dry-run --backup-conflicts --only bash-droplet,bin,git,ssh,tmux,nvim --enable-services gpg-agent-start.service)"
assert_eq "dry-run leaves pre-existing .bashrc untouched" "yes" "$([[ -f "$TMP_HOME/.bashrc" && ! -L "$TMP_HOME/.bashrc" ]] && echo yes || echo no)"
assert_eq "dry-run previews explicit --enable-services" "yes" "$(grep -q 'Would enable user service: systemctl --user enable --now gpg-agent-start.service' <<<"$dry_out" && echo yes || echo no)"
assert_eq "dry-run previews external directory symlink backup" "yes" "$(grep -q 'Would back up external directory symlink' <<<"$dry_out" && echo yes || echo no)"

"$BOOTSTRAP" --profile vps --target "$TMP_HOME" --backup-conflicts --only bash-droplet,bin,git,ssh,tmux,nvim >/dev/null
assert_symlink_into_repo "vps .bashrc symlinked into repo" "$TMP_HOME/.bashrc"
assert_symlink_into_repo "vps .local/bin/gpgup symlinked into repo" "$TMP_HOME/.local/bin/gpgup"
assert_eq "vps .local/bin/gpgup is executable" "yes" "$([[ -x "$TMP_HOME/.local/bin/gpgup" ]] && echo yes || echo no)"
assert_eq "stow-ignored .local/bin/agy-acct remains untouched" "yes" "$([[ -f "$TMP_HOME/.local/bin/agy-acct" && ! -L "$TMP_HOME/.local/bin/agy-acct" ]] && echo yes || echo no)"
assert_symlink_into_repo "vps .gitignore_global symlinked into repo" "$TMP_HOME/.gitignore_global"
assert_symlink_into_repo "vps .ssh/config symlinked into repo" "$TMP_HOME/.ssh/config"
assert_symlink_into_repo "vps .tmux.conf symlinked into repo" "$TMP_HOME/.tmux.conf"
assert_symlink_into_repo "vps systemd.env selected" "$TMP_HOME/.config/dotfiles/systemd/systemd.env"
assert_eq "pre-existing .bashrc was backed up" "yes" "$(find "$TMP_HOME/.dotfiles-backup" -name '.bashrc' | grep -q '.' && echo yes || echo no)"
assert_eq "external nvim checkout init.lua remains untouched" "yes" "$([[ -f "$EXT_NVIM/init.lua" ]] && echo yes || echo no)"
assert_eq "external nvim directory symlink was backed up" "yes" "$(find "$TMP_HOME/.dotfiles-backup" -type l -name 'nvim' | grep -q '.' && echo yes || echo no)"

# 5. Repo-owned directory symlink preserves repository source files under --backup-conflicts
TMP_HOME_FOLDED="$TMP_WORK/home-folded"
mkdir -p "$TMP_HOME_FOLDED/.config"
ln -s "../../repo/nvim/.config/nvim" "$TMP_HOME_FOLDED/.config/nvim"
"$BOOTSTRAP" --profile vps --target "$TMP_HOME_FOLDED" --backup-conflicts --only nvim >/dev/null
assert_eq "repo-owned nvim init.lua preserved after --backup-conflicts" "yes" "$([[ -f "$REPO_ROOT/nvim/.config/nvim/init.lua" ]] && echo yes || echo no)"

# 6. Idempotent re-run succeeds
"$BOOTSTRAP" --profile vps --target "$TMP_HOME" --only bash-droplet,bin,git,ssh,tmux,nvim >/dev/null
printf 'PASS: idempotent re-run succeeds\n'
pass=$((pass + 1))

printf '\nResults: %d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
