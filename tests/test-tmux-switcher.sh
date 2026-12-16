#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/tmux/.tmux/scripts/tmux-switcher.sh"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/tmux-switcher-test.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  local expected=$1
  local actual=$2
  local msg=${3:-"values differ"}
  if [[ $actual != "$expected" ]]; then
    fail "$msg: expected '$expected', got '$actual'"
  fi
}

# 1. Syntax check
bash -n "$script"

# Helper to initialize a git repo with an initial commit on branch `main`
init_repo() {
  local dir=$1
  mkdir -p "$dir"
  git -C "$dir" init -b main >/dev/null 2>&1
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test User"
  printf 'hello\n' > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -m "initial" >/dev/null 2>&1
}

# Set up fake Projects layout
projects_dir="$tmp_root/Projects"
dotfiles_dir="$tmp_root/dotfiles-cfg"
mkdir -p "$projects_dir" "$dotfiles_dir/tmux/.tmux" "$tmp_root/bin"

cat > "$dotfiles_dir/tmux/.tmux/session-names.conf" <<'CONF'
nested-api=custom-api-session
CONF

# Fake tmux binary reporting active sessions: `flat-repo`, `custom-api-session`, `standalone`
cat > "$tmp_root/bin/tmux" <<'FAKE_TMUX'
#!/usr/bin/env bash
set -Eeuo pipefail
case "${1:-}" in
  list-sessions)
    printf 'flat-repo\ncustom-api-session\nstandalone\n'
    [[ -z ${FAKE_TMUX_EXTRA_SESSION:-} ]] || printf '%s\n' "$FAKE_TMUX_EXTRA_SESSION"
    ;;
  list-windows|show-options)
    exit 0
    ;;
  has-session)
    [[ ${FAKE_TMUX_ACTIVE_SESSION:-} == "${3#=}" ]]
    ;;
  new-session|switch-client)
    printf '%s\n' "$*" >> "$TMUX_SWITCHER_TEST_LOG"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
FAKE_TMUX
chmod +x "$tmp_root/bin/tmux"

# 2. Flat single-repo project + flat <repo>.wt Grove alias worktree
init_repo "$projects_dir/flat-repo"
mkdir -p "$projects_dir/flat-repo.wt"
git -C "$projects_dir/flat-repo" worktree add -b feat/flat-wt "$projects_dir/flat-repo.wt/flat-alias" >/dev/null 2>&1

# 3. Multi-repo project workspace: <project>/repos/<repo> + <project>/repos/<repo>.wt
mkdir -p "$projects_dir/acme/docs"
init_repo "$projects_dir/acme/repos/nested-api"
mkdir -p "$projects_dir/acme/repos/nested-api.wt"
git -C "$projects_dir/acme/repos/nested-api" worktree add -b feat/api-wt "$projects_dir/acme/repos/nested-api.wt/api-alias" >/dev/null 2>&1

init_repo "$projects_dir/acme/repos/nested-web"
mkdir -p "$projects_dir/acme/repos/nested-web.wt"

# A repo can share its basename with the project; their sessions must not collide.
init_repo "$projects_dir/acme/repos/acme"
git -C "$projects_dir/acme/repos/nested-web" worktree add -b feat/web-wt "$projects_dir/acme/repos/nested-web.wt/web-alias" >/dev/null 2>&1

# 4. Legacy flat symlink pointing to a nested repo (must deduplicate and prefer repos/ entry)
ln -s "$projects_dir/acme/repos/nested-api" "$projects_dir/nested-api"

# Non-repo directory that must be ignored
mkdir -p "$projects_dir/plain-notes"

# Source tmux-switcher.sh with mocked PATH and directories
export PATH="$tmp_root/bin:$PATH"
export TMUX_SWITCHER_PROJECTS_DIR="$projects_dir"
export TMUX_SWITCHER_DOTFILES_DIR="$dotfiles_dir"
export TMUX_SWITCHER_TEST_LOG="$tmp_root/tmux.log"

# shellcheck source=/dev/null
source "$script"
load_session_name_overrides
build_level1

# Verify exact level 1 entries (sorted by label):
#   0: acme (new)            (project root, inactive)
#   1: acme/acme (new)      (repo, same basename as project)
#   2: acme/nested-api       (repo, active via session-names.conf override `custom-api-session`)
#   3: acme/nested-web (new) (repo, inactive)
#   4: flat-repo             (repo, active)
#   5: standalone            (session, unclaimed active tmux session)
assert_eq "6" "${#LEVEL1_KINDS[@]}" "level1 entry count (project root + repos + standalone)"

assert_eq "project" "${LEVEL1_KINDS[0]}" "entry 0 kind"
assert_eq "acme" "${LEVEL1_VALUES[0]}" "entry 0 project value"
assert_eq "acme (new)" "${LEVEL1_LABELS[0]}" "entry 0 project label"
assert_eq "$projects_dir/acme" "${LEVEL1_PATHS[0]}" "entry 0 project root path"

assert_eq "repo" "${LEVEL1_KINDS[1]}" "entry 1 kind"
assert_eq "acme" "${LEVEL1_VALUES[1]}" "entry 1 repo value"
assert_eq "acme/acme (new)" "${LEVEL1_LABELS[1]}" "entry 1 label"
assert_eq "$projects_dir/acme/repos/acme" "${LEVEL1_PATHS[1]}" "entry 1 canonical repos/ path"

assert_eq "repo" "${LEVEL1_KINDS[2]}" "entry 2 kind"
assert_eq "nested-api" "${LEVEL1_VALUES[2]}" "entry 2 repo value"
assert_eq "acme/nested-api" "${LEVEL1_LABELS[2]}" "entry 2 label"
assert_eq "$projects_dir/acme/repos/nested-api" "${LEVEL1_PATHS[2]}" "entry 2 canonical repos/ path"

assert_eq "repo" "${LEVEL1_KINDS[3]}" "entry 3 kind"
assert_eq "nested-web" "${LEVEL1_VALUES[3]}" "entry 3 repo value"
assert_eq "acme/nested-web (new)" "${LEVEL1_LABELS[3]}" "entry 3 label"
assert_eq "$projects_dir/acme/repos/nested-web" "${LEVEL1_PATHS[3]}" "entry 3 canonical repos/ path"

assert_eq "repo" "${LEVEL1_KINDS[4]}" "entry 4 kind"
assert_eq "flat-repo" "${LEVEL1_VALUES[4]}" "entry 4 repo value"
assert_eq "flat-repo" "${LEVEL1_LABELS[4]}" "entry 4 label"
assert_eq "$projects_dir/flat-repo" "${LEVEL1_PATHS[4]}" "entry 4 flat path"

assert_eq "session" "${LEVEL1_KINDS[5]}" "entry 5 kind"
assert_eq "standalone" "${LEVEL1_VALUES[5]}" "entry 5 value"
assert_eq "standalone" "${LEVEL1_LABELS[5]}" "entry 5 label"
assert_eq "" "${LEVEL1_PATHS[5]}" "entry 5 empty path"

# Opening a project root creates a shell session rooted at that directory.
project_session=$(project_session_name "$projects_dir/acme")
assert_eq "project-${project_session#project-}" "$project_session" "project session namespace"
[[ $project_session != "$(session_name_for_repo acme)" ]] || fail "project and same-named repo sessions must be distinct"
switch_to_project acme "$projects_dir/acme"
assert_eq "new-session -d -s $project_session -c $projects_dir/acme" "$(sed -n '1p' "$TMUX_SWITCHER_TEST_LOG")" "project session creation"
assert_eq "switch-client -t =$project_session" "$(sed -n '2p' "$TMUX_SWITCHER_TEST_LOG")" "project session switch"

# Existing project sessions are reused and shown without the (new) marker.
: > "$TMUX_SWITCHER_TEST_LOG"
export FAKE_TMUX_EXTRA_SESSION=$project_session
export FAKE_TMUX_ACTIVE_SESSION=$project_session
build_level1
assert_eq "acme" "${LEVEL1_LABELS[0]}" "active project label"
assert_eq "acme/acme (new)" "${LEVEL1_LABELS[1]}" "same-named repo remains independently inactive"
switch_to_project acme "$projects_dir/acme"
assert_eq "switch-client -t =$project_session" "$(cat "$TMUX_SWITCHER_TEST_LOG")" "existing project session reuse"
unset FAKE_TMUX_EXTRA_SESSION FAKE_TMUX_ACTIVE_SESSION

# Verify session naming (1 tmux session per git repo + session-names.conf override)
assert_eq "custom-api-session" "$(session_name_for_repo nested-api)" "overridden nested repo session name"
assert_eq "nested-web" "$(session_name_for_repo nested-web)" "default nested repo session name"
assert_eq "flat-repo" "$(session_name_for_repo flat-repo)" "default flat repo session name"

# Verify default_branch_window_name works for both flat and nested repos (with and without explicit path)
assert_eq "main" "$(default_branch_window_name flat-repo)" "flat repo default branch"
assert_eq "main" "$(default_branch_window_name nested-api)" "nested repo default branch via REPO_PATHS"
assert_eq "main" "$(default_branch_window_name nested-web "$projects_dir/acme/repos/nested-web")" "nested repo default branch via explicit path"

# Verify flat repo worktree discovery + Grove alias from <repo>.wt
load_worktrees "flat-repo"
assert_eq "2" "${#WORKTREE_NAMES[@]}" "flat-repo worktree count"
assert_eq "flat-alias" "${WORKTREE_NAMES[0]}" "flat-repo Grove alias name"
assert_eq "$(realpath -e "$projects_dir/flat-repo.wt/flat-alias")" "${WORKTREE_PATHS[0]}" "flat-repo Grove alias path"
assert_eq "main" "${WORKTREE_NAMES[1]}" "flat-repo primary branch name"
assert_eq "$(realpath -e "$projects_dir/flat-repo")" "${WORKTREE_PATHS[1]}" "flat-repo primary path"

# Verify nested repo worktree discovery + Grove alias from <project>/repos/<repo>.wt
load_worktrees "nested-api"
assert_eq "2" "${#WORKTREE_NAMES[@]}" "nested-api worktree count"
assert_eq "api-alias" "${WORKTREE_NAMES[0]}" "nested-api Grove alias name"
assert_eq "$(realpath -e "$projects_dir/acme/repos/nested-api.wt/api-alias")" "${WORKTREE_PATHS[0]}" "nested-api Grove alias path"
assert_eq "main" "${WORKTREE_NAMES[1]}" "nested-api primary branch name"
assert_eq "$(realpath -e "$projects_dir/acme/repos/nested-api")" "${WORKTREE_PATHS[1]}" "nested-api primary path"

# Verify nested repo worktree discovery also works without prior build_level1 (fresh REPO_PATHS)
REPO_PATHS=()
load_worktrees "nested-web"
assert_eq "2" "${#WORKTREE_NAMES[@]}" "nested-web worktree count without cached REPO_PATHS"
assert_eq "main" "${WORKTREE_NAMES[0]}" "nested-web primary branch name"
assert_eq "$(realpath -e "$projects_dir/acme/repos/nested-web")" "${WORKTREE_PATHS[0]}" "nested-web primary path"
assert_eq "web-alias" "${WORKTREE_NAMES[1]}" "nested-web Grove alias name"
assert_eq "$(realpath -e "$projects_dir/acme/repos/nested-web.wt/web-alias")" "${WORKTREE_PATHS[1]}" "nested-web Grove alias path"

printf 'PASS: tmux-switcher supports project roots, flat repos, multi-repo workspaces, Grove .wt aliases, and symlink deduplication\n'
