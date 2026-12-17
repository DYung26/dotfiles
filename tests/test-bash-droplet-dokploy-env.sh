#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
bashrc="$repo_root/bash-droplet/.bashrc"
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/dokploy-env-test.XXXXXX")"
trap 'rm -rf -- "$tmp_root"' EXIT

fake_home="$tmp_root/home"
mkdir -p "$fake_home/.cargo" "$fake_home/.local/bin" "$fake_home/.config/dokploy"
: > "$fake_home/.cargo/env"
: > "$fake_home/.local/bin/env"

cat > "$fake_home/.config/dokploy/.env" <<'EOF'
DOKPLOY_URL="https://shared.example.com"
DOKPLOY_API_KEY="shared-secret-key"
EOF

run_interactive() {
    local bash_flags=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do
        if [[ "$1" == -* ]]; then
            bash_flags+=("$1")
            shift
        else
            break
        fi
    done
    [[ "${1-}" == "--" ]] && shift

    env -i HOME="$fake_home" PATH="$PATH" TERM="xterm-256color" "$@" \
        bash --rcfile "$bashrc" "${bash_flags[@]}" -i -c '
            allexport_state=$([[ $- == *a* ]] && echo on || echo off)
            _dokploy_probe_var="probe-value"
            probe_env="$(printenv _dokploy_probe_var 2>/dev/null || true)"
            unset _dokploy_probe_var
            temp_vars="${!_dokploy_@}"
            env_url="$(printenv DOKPLOY_URL 2>/dev/null || true)"
            env_key="$(printenv DOKPLOY_API_KEY 2>/dev/null || true)"
            printf "URL_SET=%s\nURL=%s\nENV_URL=%s\nKEY_SET=%s\nKEY=%s\nENV_KEY=%s\nHELPER=%s\nALLEXPORT=%s\nPROBE_ENV=%s\nTEMP_VARS=%s\n" \
                "${DOKPLOY_URL+1}" "${DOKPLOY_URL-}" "$env_url" \
                "${DOKPLOY_API_KEY+1}" "${DOKPLOY_API_KEY-}" "$env_key" \
                "$(declare -F _load_dokploy_env >/dev/null 2>&1 && echo present || echo absent)" \
                "$allexport_state" "$probe_env" "$temp_vars"
        ' 2>/dev/null
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    if ! grep -Fxq -- "$needle" <<< "$haystack"; then
        printf 'FAIL: expected line %q\nActual output:\n%s\n' "$needle" "$haystack" >&2
        exit 1
    fi
}

# 1. Loads and exports both variables when unset and cleans up helper function
out="$(run_interactive)"
assert_contains "$out" 'URL_SET=1'
assert_contains "$out" 'URL=https://shared.example.com'
assert_contains "$out" 'ENV_URL=https://shared.example.com'
assert_contains "$out" 'KEY_SET=1'
assert_contains "$out" 'KEY=shared-secret-key'
assert_contains "$out" 'ENV_KEY=shared-secret-key'
assert_contains "$out" 'HELPER=absent'

# 2. Preserves pre-set DOKPLOY_URL while loading unset DOKPLOY_API_KEY
out="$(run_interactive DOKPLOY_URL="https://override.example.com")"
assert_contains "$out" 'URL=https://override.example.com'
assert_contains "$out" 'ENV_URL=https://override.example.com'
assert_contains "$out" 'KEY=shared-secret-key'
assert_contains "$out" 'ENV_KEY=shared-secret-key'

# 3. Preserves pre-set DOKPLOY_API_KEY while loading unset DOKPLOY_URL
out="$(run_interactive DOKPLOY_API_KEY="override-key")"
assert_contains "$out" 'URL=https://shared.example.com'
assert_contains "$out" 'ENV_URL=https://shared.example.com'
assert_contains "$out" 'KEY=override-key'
assert_contains "$out" 'ENV_KEY=override-key'

# 4. Preserves both pre-set values (including empty value)
out="$(run_interactive DOKPLOY_URL="https://alt.example.com" DOKPLOY_API_KEY="")"
assert_contains "$out" 'URL=https://alt.example.com'
assert_contains "$out" 'ENV_URL=https://alt.example.com'
assert_contains "$out" 'KEY_SET=1'
assert_contains "$out" 'KEY='

# 5. Leaves allexport off when caller started without it
out="$(run_interactive)"
assert_contains "$out" 'ALLEXPORT=off'
assert_contains "$out" 'PROBE_ENV='
assert_contains "$out" 'TEMP_VARS='

# 6. Preserves pre-existing allexport option without leaking temporary variables
out="$(run_interactive -a)"
assert_contains "$out" 'ALLEXPORT=on'
assert_contains "$out" 'PROBE_ENV=probe-value'
assert_contains "$out" 'URL=https://shared.example.com'
assert_contains "$out" 'ENV_URL=https://shared.example.com'
assert_contains "$out" 'KEY=shared-secret-key'
assert_contains "$out" 'ENV_KEY=shared-secret-key'
assert_contains "$out" 'TEMP_VARS='

# 7. Leaves missing variable unset when .env defines only one variable
cat > "$fake_home/.config/dokploy/.env" <<'EOF'
DOKPLOY_URL="https://only-url.example.com"
EOF
out="$(run_interactive)"
assert_contains "$out" 'URL_SET=1'
assert_contains "$out" 'URL=https://only-url.example.com'
assert_contains "$out" 'KEY_SET='

# 8. Handles missing .env cleanly
rm -f "$fake_home/.config/dokploy/.env"
out="$(run_interactive)"
assert_contains "$out" 'URL_SET='
assert_contains "$out" 'KEY_SET='

printf 'PASS: bash-droplet/.bashrc loads unset Dokploy credentials without overwriting pre-set values\n'
