#!/usr/bin/env bash
# Install, configure, and verify Rex (https://www.superlogical.com/rex) inside WSL2.
# Can be run directly (`bash install-rex.sh [--check] [--user] [--channel ...]`)
# or via `bash bootstrap.sh --with-rex`.
#
# Never overwrites an existing ~/.config/rex/init.lua. When systemd is active in
# WSL2, runs `rex server install`; otherwise explains how to enable systemd in
# /etc/wsl.conf or start the server manually with `rex server start`.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: install-rex.sh [--check] [--user] [--channel <stable|preview|snapshot>] [--help]

Install and configure Rex inside WSL2 (Linux):
  --check, --doctor   Verify Rex CLI, ~/.config/rex/init.lua, and server/systemd status without making changes.
  --user              Install Rex into ~/.local/bin without root/sudo (passes --user to the official installer).
  --channel <name>    Select Rex release channel: stable, preview, or snapshot.
  -h, --help          Show this help text and exit without making changes.

See docs/rex.md for WSL2 setup, systemd notes, SSH/Tailscale attachment, and optional Windows host alpha support.
EOF
}

check_only=0
user_install=0
channel=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check | --doctor)
      check_only=1
      shift
      ;;
    --user)
      user_install=1
      shift
      ;;
    --channel)
      if [[ $# -lt 2 ]]; then
        echo "Missing value for --channel (expected: stable, preview, or snapshot)." >&2
        usage >&2
        exit 64
      fi
      case "$2" in
        stable | preview | snapshot) channel="$2" ;;
        *)
          echo "Invalid --channel value: $2 (expected: stable, preview, or snapshot)." >&2
          usage >&2
          exit 64
          ;;
      esac
      shift 2
      ;;
    --channel=*)
      val="${1#--channel=}"
      case "$val" in
        stable | preview | snapshot) channel="$val" ;;
        *)
          echo "Invalid --channel value: $val (expected: stable, preview, or snapshot)." >&2
          usage >&2
          exit 64
          ;;
      esac
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 64
      ;;
  esac
done

# Per-user bin first, then system dirs appended last. Tests may set
# GROUNDWORK_SYSTEM_BIN_DIRS (empty is allowed) to isolate PATH.
system_dirs="${GROUNDWORK_SYSTEM_BIN_DIRS-/usr/local/bin:/usr/bin:/bin}"
export PATH="$HOME/.local/bin:$PATH${system_dirs:+:$system_dirs}"

installer_url="${GROUNDWORK_REX_INSTALLER_URL:-https://pkgs.superlogical.com/rex/install.sh}"
install_timeout="${GROUNDWORK_REX_TIMEOUT:-300}"
systemd_run_dir="${GROUNDWORK_SYSTEMD_RUN_DIR:-/run/systemd/system}"
config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
config_file="$config_dir/init.lua"

is_systemd_active() {
  [[ -d "$systemd_run_dir" ]] && command -v systemctl >/dev/null 2>&1
}

run_doctor() {
  local ok=1

  if command -v rex >/dev/null 2>&1; then
    local version
    if version=$(rex --version 2>&1); then
      echo "rex CLI: OK ($version)"
    else
      echo "rex CLI: FAIL (found at $(command -v rex), but 'rex --version' failed)" >&2
      ok=0
    fi
  else
    echo "rex CLI: MISSING (install with: bash install-rex.sh)" >&2
    ok=0
  fi

  if [[ -f "$config_file" ]]; then
    echo "rex config: OK ($config_file exists)"
    if command -v rex >/dev/null 2>&1; then
      if rex config check >/dev/null 2>&1; then
        echo "rex config check: OK"
      else
        echo "rex config check: FAIL (run 'rex config check' to inspect $config_file)" >&2
        ok=0
      fi
    fi
  else
    echo "rex config: MISSING ($config_file; run 'bash install-rex.sh' to seed a clean default)" >&2
    ok=0
  fi

  if is_systemd_active; then
    echo "WSL2 systemd: active ($systemd_run_dir)"
    if command -v rex >/dev/null 2>&1; then
      if rex server status >/dev/null 2>&1; then
        echo "rex server: OK (running)"
      else
        echo "rex server: not running (run 'rex server install' or 'rex server start')"
      fi
    fi
  else
    echo "WSL2 systemd: inactive (enable [boot] systemd=true in /etc/wsl.conf and run 'wsl --shutdown' in PowerShell, or start manually with 'rex server start')"
  fi

  if [[ $ok -eq 1 ]]; then
    return 0
  fi
  return 1
}

if [[ $check_only -eq 1 ]]; then
  run_doctor
  exit $?
fi

seed_config() {
  if [[ -e "$config_file" ]]; then
    echo "Rex config already exists at $config_file; leaving it unchanged."
    return 0
  fi
  mkdir -p "$config_dir"
  cat <<'EOF' > "$config_file"
-- Groundwork default Rex configuration (WSL2 / Linux).
-- Rex runs with sensible defaults when this file has no active overrides.
-- Validate edits with `rex config check` and apply with `rex config reload`.
-- Reference: https://www.superlogical.com/rex
--
-- Example keybinding:
-- rex.bind("alt+enter", "pane.split", { direction = "right" })
EOF
  echo "Seeded default Rex config at $config_file."
}

# 1. Install Rex if not already available.
if command -v rex >/dev/null 2>&1 && rex --version >/dev/null 2>&1; then
  echo "Rex is already installed ($(rex --version 2>&1))."
else
  if ! command -v curl >/dev/null 2>&1; then
    echo "curl is required to fetch the official Rex installer ($installer_url). Install curl first, then rerun." >&2
    exit 1
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    echo "GNU timeout is required to bound the Rex install. Install coreutils, then rerun." >&2
    exit 1
  fi

  tmp_installer=$(mktemp)
  trap 'rm -f "$tmp_installer"' EXIT

  echo "Downloading official Rex installer from $installer_url..."
  timeout --kill-after=5s "$install_timeout" curl -fsSL "$installer_url" -o "$tmp_installer" </dev/null

  installer_args=()
  if [[ $user_install -eq 1 ]]; then
    installer_args+=(--user)
  elif [[ "$(id -u)" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    echo "sudo is not available; falling back to per-user Rex install (--user)."
    installer_args+=(--user)
  fi
  if [[ -n "$channel" ]]; then
    installer_args+=(--channel "$channel")
  fi

  echo "Running official Rex installer..."
  timeout --kill-after=5s "$install_timeout" sh "$tmp_installer" "${installer_args[@]}" </dev/null

  if ! command -v rex >/dev/null 2>&1 || ! rex --version >/dev/null 2>&1; then
    echo "Rex installer finished, but 'rex --version' is not usable on PATH ($PATH)." >&2
    exit 1
  fi
  echo "Rex installed ($(rex --version 2>&1))."
fi

# 2. Configure systemd service when systemd is active in WSL2.
if is_systemd_active; then
  echo "WSL2 systemd is active; running 'rex server install'..."
  if ! rex server install </dev/null; then
    echo "Warning: 'rex server install' exited non-zero; inspect with 'rex server status' or run 'rex server install' manually." >&2
  fi
else
  echo "WSL2 systemd is not active; skipped 'rex server install'."
  echo "To enable systemd in WSL2, add '[boot]' and 'systemd=true' to /etc/wsl.conf, run 'wsl --shutdown' in PowerShell, then rerun 'rex server install'."
  echo "Without systemd, start a Rex server manually with: rex server start"
fi

# 3. Seed ~/.config/rex/init.lua non-destructively and verify config syntax.
seed_config
if rex config check >/dev/null 2>&1; then
  echo "Rex config check passed ($config_file)."
else
  echo "Warning: 'rex config check' reported an issue with $config_file; run 'rex config check' for details." >&2
fi
