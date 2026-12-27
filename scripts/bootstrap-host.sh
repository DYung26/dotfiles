#!/usr/bin/env bash
set -euo pipefail

# One-command host bootstrap for DYung's dotfiles using GNU Stow.
# Auto-detects OS and device profile by default (--profile auto), selects the
# exact curated package set per host (never `stow */`), optionally backs up
# conflicting non-symlink files (never `stow --adopt`), handles dual-target
# `systemd` stowing + device profile selection without auto-enabling services,
# and verifies resulting symlinks.

SCRIPT_PATH="$(readlink -f "$0")"
REPO_ROOT="$(cd -- "$(dirname -- "$SCRIPT_PATH")/.." && pwd -P)"

PROFILE="auto"
TARGET_DIR="$HOME"
DRY_RUN=0
BACKUP_CONFLICTS=0
INSTALL_DEPS=0
WITH_ROOT_SYSTEMD=0
SKIP_SYSTEMD=0
VERIFY=1
LIST_ONLY=0
DETECT_ONLY=0
ONLY_CSV=""
ENABLE_SERVICES_CSV=""
BACKUP_ROOT=""

usage() {
  cat <<'EOF'
Usage: scripts/bootstrap-host.sh [OPTIONS]

Bootstrap a host from this dotfiles repository using GNU Stow.
Auto-detects OS and device profile when --profile is omitted or "auto".

Options:
  --profile <name>          Host profile: auto (default), vps, arch, omarchy,
                            ubuntu, or windows
  --detect                  Print detected OS, hostname, and profile, then exit
  --target <dir>            Target home directory (default: $HOME)
  --dry-run                 Preview Stow operations without modifying files
  --backup-conflicts        Move conflicting non-symlink target files to
                            <target>/.dotfiles-backup/<timestamp>/ before stowing
  --install-deps            Install GNU Stow and core CLI tools (tmux, fzf, nvim, rg, fd, jq, etc.)
  --with-root-systemd       Also stow root units under /etc/systemd/system via sudo
  --skip-systemd            Skip stowing the systemd package and device selection
  --enable-services <list>  Explicit comma-separated user systemd units to enable
                            (default: stow units ONLY, do not auto-enable/start)
  --only <p1,p2,...>        Stow only the specified comma-separated packages
  --no-verify               Skip post-stow symlink verification
  --list-packages           Print the packages for the resolved profile and exit
  -h, --help                Show this help message

Examples:
  # Auto-detect host and preview changes:
  ./scripts/bootstrap-host.sh --dry-run

  # Full bootstrap on Contabo/DigitalOcean VPS (auto-detected):
  ./scripts/bootstrap-host.sh --install-deps --backup-conflicts

  # Windows laptop (Git Bash / MSYS2):
  ./scripts/bootstrap-host.sh --profile windows --backup-conflicts
EOF
}

detect_host_profile() {
  local uname_s host os_id
  uname_s="$(uname -s 2>/dev/null || echo unknown)"
  host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  os_id="unknown"
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    os_id="$(. /etc/os-release && printf '%s' "${ID:-unknown}")"
  fi

  case "$uname_s" in
    MINGW*|MSYS*|CYGWIN*)
      printf 'windows'
      return 0
      ;;
  esac
  if [[ "${OS:-}" == "Windows_NT" ]]; then
    printf 'windows'
    return 0
  fi

  if [[ "$host" == "omarchy" || -d /etc/omarchy || -d "${HOME}/.local/share/omarchy" ]]; then
    printf 'omarchy'
    return 0
  fi

  if [[ "$os_id" == "arch" || -f /etc/arch-release ]]; then
    printf 'arch'
    return 0
  fi

  case "$host" in
    ubuntu-s-*|vmi*|vps*|contabo*)
      printf 'vps'
      return 0
      ;;
  esac

  if [[ "$os_id" == "ubuntu" || "$os_id" == "debian" ]]; then
    if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
      printf 'vps'
    else
      printf 'ubuntu'
    fi
    return 0
  fi

  printf 'ubuntu'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)
      [[ $# -ge 2 ]] || { printf 'Error: --profile requires a value\n' >&2; exit 2; }
      PROFILE="$2"
      shift 2
      ;;
    --detect)
      DETECT_ONLY=1
      shift
      ;;
    --target)
      [[ $# -ge 2 ]] || { printf 'Error: --target requires a value\n' >&2; exit 2; }
      TARGET_DIR="$2"
      shift 2
      ;;
    --dry-run|--simulate)
      DRY_RUN=1
      shift
      ;;
    --backup-conflicts)
      BACKUP_CONFLICTS=1
      shift
      ;;
    --install-deps)
      INSTALL_DEPS=1
      shift
      ;;
    --with-root-systemd)
      WITH_ROOT_SYSTEMD=1
      shift
      ;;
    --skip-systemd)
      SKIP_SYSTEMD=1
      shift
      ;;
    --enable-services)
      [[ $# -ge 2 ]] || { printf 'Error: --enable-services requires a comma-separated list\n' >&2; exit 2; }
      ENABLE_SERVICES_CSV="$2"
      shift 2
      ;;
    --only)
      [[ $# -ge 2 ]] || { printf 'Error: --only requires a comma-separated list\n' >&2; exit 2; }
      ONLY_CSV="$2"
      shift 2
      ;;
    --no-verify)
      VERIFY=0
      shift
      ;;
    --list-packages)
      LIST_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Error: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

DETECTED_PROFILE="$(detect_host_profile)"
if [[ "$PROFILE" == "auto" ]]; then
  PROFILE="$DETECTED_PROFILE"
fi

if [[ "$DETECT_ONLY" -eq 1 ]]; then
  printf 'os=%s\n' "$(uname -s 2>/dev/null || echo unknown)"
  printf 'hostname=%s\n' "$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  printf 'detected_profile=%s\n' "$DETECTED_PROFILE"
  printf 'selected_profile=%s\n' "$PROFILE"
  exit 0
fi

SYSTEMD_DEVICE=""
HOME_PACKAGES=()
WINDOWS_HELPERS=0

case "$PROFILE" in
  vps)
    SYSTEMD_DEVICE="vps"
    HOME_PACKAGES=(
      bash-droplet
      bin
      git
      ssh
      nvim
      tmux
      gh
      dokploy
      skilljack
      cloudflared
      mcp
      mcp-shell-privileged
      metamcp-ops
    )
    ;;
  arch)
    SYSTEMD_DEVICE="arch"
    HOME_PACKAGES=(
      bash-archlinux
      bin
      git
      ssh
      nvim
      tmux
      tmuxp
      starship
      alacritty
      wezterm
      htop
      gh
      skilljack
    )
    ;;
  omarchy)
    # Omarchy retains its native shell startup files; do not stow a bash-* profile.
    SYSTEMD_DEVICE="omarchy"
    HOME_PACKAGES=(
      bin
      git
      ssh
      nvim
      tmux
      hyprland
      gh
      skilljack
    )
    ;;
  ubuntu)
    SYSTEMD_DEVICE=""
    HOME_PACKAGES=(
      bash-ubuntu
      bin
      git
      ssh
      nvim
      tmux
      gh
    )
    ;;
  windows)
    # Git Bash / MSYS2 home packages + Windows PowerShell helpers under windows/.
    SYSTEMD_DEVICE=""
    WINDOWS_HELPERS=1
    HOME_PACKAGES=(
      bash-git-bash
      bin
      git
      ssh
      nvim
      tmux
      gh
    )
    ;;
  *)
    printf 'Error: unsupported profile "%s" (expected: auto, vps, arch, omarchy, ubuntu, windows)\n' "$PROFILE" >&2
    exit 2
    ;;
esac

if [[ -n "$ONLY_CSV" ]]; then
  IFS=',' read -r -a HOME_PACKAGES <<< "$ONLY_CSV"
fi

SELECTED_PACKAGES=()
for pkg in "${HOME_PACKAGES[@]}"; do
  pkg="${pkg#"${pkg%%[![:space:]]*}"}"
  pkg="${pkg%"${pkg##*[![:space:]]}"}"
  [[ -z "$pkg" ]] && continue
  if [[ ! -d "$REPO_ROOT/$pkg" ]]; then
    printf 'Error: package directory not found: %s\n' "$REPO_ROOT/$pkg" >&2
    exit 1
  fi
  SELECTED_PACKAGES+=("$pkg")
done

if [[ "$LIST_ONLY" -eq 1 ]]; then
  printf 'profile=%s\n' "$PROFILE"
  printf 'systemd_device=%s\n' "${SYSTEMD_DEVICE:-none}"
  printf 'windows_helpers=%s\n' "$WINDOWS_HELPERS"
  printf 'packages=%s\n' "${SELECTED_PACKAGES[*]}"
  exit 0
fi

install_host_packages() {
  local -a apt_pkgs=(
    stow git curl tmux fzf neovim ripgrep fd-find jq bat zoxide sqlite3 tree htop btrfs-progs bubblewrap
  )
  local -a pacman_pkgs=(
    stow git curl tmux fzf neovim ripgrep fd jq bat eza zoxide sqlite tree htop btrfs-progs bubblewrap
  )

  if [[ "$DRY_RUN" -eq 1 ]]; then
    if command -v apt-get >/dev/null 2>&1; then
      printf '[dry-run] Would install apt packages: %s\n' "${apt_pkgs[*]}"
    elif command -v pacman >/dev/null 2>&1; then
      printf '[dry-run] Would install pacman packages: %s\n' "${pacman_pkgs[*]}"
    fi
    return 0
  fi

  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y "${apt_pkgs[@]}"
    mkdir -p "$HOME/.local/bin"
    if command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1; then
      ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"
    fi
    if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
      ln -sf "$(command -v batcat)" "$HOME/.local/bin/bat"
    fi
  elif command -v pacman >/dev/null 2>&1; then
    sudo pacman -S --needed --noconfirm "${pacman_pkgs[@]}"
  else
    printf 'Error: unsupported package manager; install required packages manually.\n' >&2
    exit 1
  fi
}

ensure_stow() {
  if [[ "$INSTALL_DEPS" -eq 1 ]]; then
    install_host_packages
  fi
  if command -v stow >/dev/null 2>&1; then
    return 0
  fi
  printf 'Error: GNU Stow is not installed. Re-run with --install-deps or install `stow` manually.\n' >&2
  exit 1
}

load_stow_ignore_patterns() {
  local pkg_dir="$1"
  local ignore_file line
  STOW_IGNORE_PATTERNS=()

  local -a ignore_files=()
  if [[ -f "$pkg_dir/.stow-local-ignore" ]]; then
    ignore_files+=("$pkg_dir/.stow-local-ignore")
  fi
  if [[ -f "$REPO_ROOT/.stow-local-ignore" ]]; then
    ignore_files+=("$REPO_ROOT/.stow-local-ignore")
  fi

  for ignore_file in "${ignore_files[@]}"; do
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [[ -z "$line" ]] && continue
      STOW_IGNORE_PATTERNS+=("$line")
    done < "$ignore_file"
  done
}

is_stow_ignored_rel() {
  local rel="$1"
  local pat segment
  local -a _segs

  for pat in "${STOW_IGNORE_PATTERNS[@]}"; do
    if [[ "$pat" == *"/"* ]]; then
      if [[ "/$rel" =~ $pat ]]; then
        return 0
      fi
    else
      IFS='/' read -r -a _segs <<<"$rel"
      for segment in "${_segs[@]}"; do
        if [[ "$segment" =~ $pat ]]; then
          return 0
        fi
      done
    fi
  done

  return 1
}

backup_package_conflicts() {
  local pkg="$1"
  local pkg_dir="$REPO_ROOT/$pkg"
  local rel target_path backup_path resolved_target
  local rel_dir anc_rel anc_path resolved_anc ancestor_handled

  load_stow_ignore_patterns "$pkg_dir"

  while IFS= read -r -d '' src_file; do
    rel="${src_file#"$pkg_dir/"}"
    case "$rel" in
      .stow-local-ignore|README.md|docs/*)
        continue
        ;;
      bin/*)
        if [[ "$pkg" == "systemd" ]]; then
          continue
        fi
        ;;
      etc/*|system/*)
        if [[ "$pkg" == "systemd" ]]; then
          continue
        fi
        ;;
    esac

    if is_stow_ignored_rel "$rel"; then
      continue
    fi

    # Check ancestor components first so we never follow an external directory symlink
    # and move files out of an external checkout.
    ancestor_handled=0
    rel_dir="$(dirname -- "$rel")"
    if [[ "$rel_dir" != "." ]]; then
      anc_rel=""
      IFS='/' read -r -a _parts <<<"$rel_dir"
      for _part in "${_parts[@]}"; do
        anc_rel="${anc_rel:+$anc_rel/}$_part"
        anc_path="$TARGET_DIR/$anc_rel"
        if [[ -L "$anc_path" ]]; then
          resolved_anc="$(readlink -f "$anc_path" 2>/dev/null || true)"
          if [[ -z "$resolved_anc" || "$resolved_anc" != "$REPO_ROOT/"* ]]; then
            if [[ -z "$BACKUP_ROOT" ]]; then
              BACKUP_ROOT="$TARGET_DIR/.dotfiles-backup/$(date -u +%Y%m%dT%H%M%SZ)"
            fi
            backup_path="$BACKUP_ROOT/$anc_rel"
            if [[ "$DRY_RUN" -eq 1 ]]; then
              printf '[dry-run] Would back up external directory symlink: %s -> %s\n' "$anc_path" "$backup_path"
            else
              mkdir -p "$(dirname -- "$backup_path")"
              mv "$anc_path" "$backup_path"
              printf 'Backed up external directory symlink: %s -> %s\n' "$anc_path" "$backup_path"
            fi
            ancestor_handled=1
            break
          fi
        fi
      done
    fi
    if [[ "$ancestor_handled" -eq 1 ]]; then
      continue
    fi

    target_path="$TARGET_DIR/$rel"
    resolved_target="$(readlink -f "$target_path" 2>/dev/null || true)"
    # Never move files that already resolve inside the dotfiles repository
    # (for example, through an existing repo-owned directory symlink).
    if [[ -n "$resolved_target" && "$resolved_target" == "$REPO_ROOT/"* ]]; then
      continue
    fi

    if [[ -e "$target_path" && ! -L "$target_path" ]]; then
      if [[ -z "$BACKUP_ROOT" ]]; then
        BACKUP_ROOT="$TARGET_DIR/.dotfiles-backup/$(date -u +%Y%m%dT%H%M%SZ)"
      fi
      backup_path="$BACKUP_ROOT/$rel"
      if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] Would back up conflict: %s -> %s\n' "$target_path" "$backup_path"
      else
        mkdir -p "$(dirname -- "$backup_path")"
        mv "$target_path" "$backup_path"
        printf 'Backed up conflict: %s -> %s\n' "$target_path" "$backup_path"
      fi
    elif [[ -L "$target_path" ]]; then
      if [[ -n "$resolved_target" && "$resolved_target" != "$REPO_ROOT/"* ]]; then
        if [[ -z "$BACKUP_ROOT" ]]; then
          BACKUP_ROOT="$TARGET_DIR/.dotfiles-backup/$(date -u +%Y%m%dT%H%M%SZ)"
        fi
        backup_path="$BACKUP_ROOT/$rel"
        if [[ "$DRY_RUN" -eq 1 ]]; then
          printf '[dry-run] Would back up external symlink: %s -> %s\n' "$target_path" "$backup_path"
        else
          mkdir -p "$(dirname -- "$backup_path")"
          mv "$target_path" "$backup_path"
          printf 'Backed up external symlink: %s -> %s\n' "$target_path" "$backup_path"
        fi
      fi
    fi
  done < <(find "$pkg_dir" -type f -print0)
}

run_stow() {
  local stow_args=(--no-folding --target="$TARGET_DIR")
  if [[ "$DRY_RUN" -eq 1 ]]; then
    stow_args=(--simulate --verbose "${stow_args[@]}")
    if [[ "$BACKUP_CONFLICTS" -eq 1 ]]; then
      (cd "$REPO_ROOT" && stow "${stow_args[@]}" "$@") || \
        printf 'Note: [dry-run] stow reported conflicts above that --backup-conflicts will back up during a live run.\n'
      return 0
    fi
  else
    stow_args=(--restow "${stow_args[@]}")
  fi
  (cd "$REPO_ROOT" && stow "${stow_args[@]}" "$@")
}

ensure_stow
mkdir -p "$TARGET_DIR"

printf 'Bootstrapping dotfiles profile=%s (detected=%s) repo=%s target=%s (dry_run=%s)\n' \
  "$PROFILE" "$DETECTED_PROFILE" "$REPO_ROOT" "$TARGET_DIR" "$DRY_RUN"

for pkg in "${SELECTED_PACKAGES[@]}"; do
  if [[ "$BACKUP_CONFLICTS" -eq 1 ]]; then
    backup_package_conflicts "$pkg"
  fi
  if [[ "$pkg" == "systemd" ]]; then
    printf '==> Stowing package: systemd (user units only)\n'
    run_stow --ignore='^etc$' --ignore='^system$' systemd
    SYSTEMD_STOWED=1
    continue
  fi
  printf '==> Stowing package: %s\n' "$pkg"
  run_stow "$pkg"
done

if [[ "$SKIP_SYSTEMD" -eq 0 && -n "$SYSTEMD_DEVICE" && -d "$REPO_ROOT/systemd" ]]; then
  if [[ "$BACKUP_CONFLICTS" -eq 1 ]]; then
    backup_package_conflicts "systemd"
  fi
  if [[ "${SYSTEMD_STOWED:-0}" -eq 0 ]]; then
    printf '==> Stowing systemd user units (device=%s; stow-only, not auto-enabling)\n' "$SYSTEMD_DEVICE"
    run_stow --ignore='^etc$' --ignore='^system$' systemd
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf '[dry-run] Would run: HOME=%s %s/systemd/bin/select-device-config %s\n' \
      "$TARGET_DIR" "$REPO_ROOT" "$SYSTEMD_DEVICE"
  else
    expected_systemd_profile="$REPO_ROOT/systemd/.config/dotfiles/systemd/systemd.env.$SYSTEMD_DEVICE"
    current_systemd_profile="$(readlink -f "$TARGET_DIR/.config/dotfiles/systemd/systemd.env" 2>/dev/null || true)"
    if [[ "$current_systemd_profile" == "$expected_systemd_profile" ]]; then
      printf 'Systemd device profile "%s" already selected.\n' "$SYSTEMD_DEVICE"
    else
      HOME="$TARGET_DIR" "$REPO_ROOT/systemd/bin/select-device-config" "$SYSTEMD_DEVICE"
    fi
    if [[ "$TARGET_DIR" == "$HOME" ]] && command -v systemctl >/dev/null 2>&1; then
      systemctl --user daemon-reload >/dev/null 2>&1 || \
        printf 'Note: systemctl --user daemon-reload skipped (no active user bus).\n'
    fi
  fi

  if [[ -n "$ENABLE_SERVICES_CSV" ]]; then
    IFS=',' read -r -a svcs <<< "$ENABLE_SERVICES_CSV"
    for svc in "${svcs[@]}"; do
      svc="${svc#"${svc%%[![:space:]]*}"}"
      svc="${svc%"${svc##*[![:space:]]}"}"
      [[ -z "$svc" ]] && continue
      if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] Would enable user service: systemctl --user enable --now %s\n' "$svc"
      elif [[ "$TARGET_DIR" == "$HOME" ]] && command -v systemctl >/dev/null 2>&1; then
        printf '==> Enabling user service: %s\n' "$svc"
        systemctl --user enable --now "$svc"
      fi
    done
  fi

  if [[ "$WITH_ROOT_SYSTEMD" -eq 1 ]]; then
    printf '==> Stowing systemd root units to /\n'
    if [[ "$DRY_RUN" -eq 1 ]]; then
      (cd "$REPO_ROOT" && stow --simulate --verbose --no-folding --target=/ --ignore='^[.]config$' systemd)
    else
      (cd "$REPO_ROOT" && sudo stow --restow --no-folding --target=/ --ignore='^[.]config$' systemd)
      sudo systemctl daemon-reload
    fi
  fi
fi

if [[ "$WINDOWS_HELPERS" -eq 1 ]]; then
  printf '\n==> Windows-specific PowerShell & Task Scheduler helpers (not stowed into $HOME):\n'
  printf '  - MCP Shell + Cloudflared: %s/windows/mcp-shell/Install-McpWindows.ps1\n' "$REPO_ROOT"
  printf '  - OpenSSH Server:          %s/windows/ssh/Configure-OpenSSH-Server.ps1\n' "$REPO_ROOT"
  printf '  - Scheduled Tasks XML:     %s/windows/tasks/\n' "$REPO_ROOT"
  printf '  - EchoProfile helpers:     %s/windows/echoprofile/\n' "$REPO_ROOT"
fi

if [[ "$VERIFY" -eq 1 && "$DRY_RUN" -eq 0 ]]; then
  printf '==> Verifying stowed symlinks\n'
  verify_failed=0
  check_link() {
    local path="$1"
    if [[ ! -L "$path" ]]; then
      printf '  FAIL (not a symlink): %s\n' "$path" >&2
      verify_failed=1
      return
    fi
    local resolved
    resolved="$(readlink -f "$path" 2>/dev/null || true)"
    if [[ "$resolved" != "$REPO_ROOT/"* ]]; then
      printf '  FAIL (target outside repo): %s -> %s\n' "$path" "$resolved" >&2
      verify_failed=1
      return
    fi
    printf '  OK: %s -> %s\n' "$path" "$resolved"
  }

  for pkg in "${SELECTED_PACKAGES[@]}"; do
    case "$pkg" in
      bash-droplet|bash-archlinux|bash-ubuntu|bash-git-bash)
        check_link "$TARGET_DIR/.bashrc"
        ;;
      bin)
        check_link "$TARGET_DIR/.local/bin/gpgup"
        ;;
      git)
        check_link "$TARGET_DIR/.gitignore_global"
        ;;
      ssh)
        check_link "$TARGET_DIR/.ssh/config"
        ;;
      tmux)
        check_link "$TARGET_DIR/.tmux.conf"
        ;;
    esac
  done

  if [[ "$SKIP_SYSTEMD" -eq 0 && -n "$SYSTEMD_DEVICE" ]]; then
    check_link "$TARGET_DIR/.config/dotfiles/systemd/systemd.env"
  fi

  if [[ "$verify_failed" -ne 0 ]]; then
    printf 'Bootstrap completed with verification errors.\n' >&2
    exit 1
  fi
fi

printf '\nBootstrap complete for profile "%s".\n' "$PROFILE"
if [[ -n "$BACKUP_ROOT" ]]; then
  printf 'Conflicting pre-existing files were backed up to: %s\n' "$BACKUP_ROOT"
fi
printf 'Next steps: populate any required local secret files (mode 600) and explicitly enable only the systemd services intended for this host.\n'
