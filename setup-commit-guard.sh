#!/usr/bin/env bash
# Target: bash 3.2+ (runs in WSL2 Linux).
# Wrapper for groundwork-core's commit-identity guard installer and verifier.
# Calls core/commit-guard/install-commit-guard.sh; does not copy core's hook
# dispatch or includeIf wiring logic.
#
# During non-interactive bootstrap, soft-skips cleanly when the shared
# groundwork-mac chezmoi engine already owns the guard in WSL2 or when no
# owners are configured, so bootstrap never aborts or fights the engine.
set -eu -o pipefail

usage() {
  cat <<'EOF'
Usage:
  setup-commit-guard.sh [--owner OWNER]...
                        [--accounts-file PATH --account ACCOUNT]
                        [--guard PATH] [--user-email EMAIL] [--user-name NAME]
                        [--claude-attribution | --no-claude-attribution]
  setup-commit-guard.sh --check|--doctor [--owner OWNER]...
                        [--accounts-file PATH --account ACCOUNT]
                        [--guard PATH] [--user-email EMAIL] [--user-name NAME]
                        [--claude-attribution | --no-claude-attribution]

Configure or verify the Groundwork commit identity guard in WSL2 via
core/commit-guard/install-commit-guard.sh:
  --owner OWNER               GitHub owner to guard (repeatable).
  --accounts-file PATH        Accounts file (OWNER=ACCOUNT lines); requires --account.
  --account ACCOUNT           Account name to select from --accounts-file.
  --guard PATH                Absolute path to commit-identity-guard.sh.
  --user-email EMAIL          Write [user] email into commit-guard.gitconfig.
  --user-name NAME            Write [user] name into commit-guard.gitconfig.
  --claude-attribution        Ensure Claude Code attribution commit/pr are empty (default).
  --no-claude-attribution     Skip Claude Code attribution settings.
  --check, --doctor           Run read-only verification via core's --doctor mode.
  -h, --help                  Show this help text and exit without making changes.

Optional environment variables for flagless invocation:
  GROUNDWORK_COMMIT_GUARD_OWNERS    Space- or comma-separated GitHub owners.
  GROUNDWORK_COMMIT_GUARD_ACCOUNT   Account name for ~/.config/groundwork/github-https-accounts.conf.

Soft-skips cleanly when ~/.config/groundwork/commit-guard-off is present, when
the shared groundwork-mac engine manages commit-guard in WSL2, or when no
owners are configured.
EOF
}

validate_owner() {
  local LC_ALL=C
  case "$1" in
    [a-zA-Z]*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *[!a-zA-Z0-9-]*) return 1 ;;
  esac
  return 0
}

validate_account() {
  local LC_ALL=C
  [ -n "$1" ] || return 1
  case "$1" in
    -*) return 1 ;;
    *[!a-zA-Z0-9-]*) return 1 ;;
  esac
  return 0
}

check_only=0
explicit_owner_or_accounts=0
owners=()
accounts_file=""
account=""
core_extra_args=()

while [ $# -gt 0 ]; do
  case "$1" in
    --check | --doctor)
      check_only=1
      shift
      ;;
    --owner)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --owner." >&2; usage >&2; exit 64; }
      validate_owner "$2" || { echo "Invalid --owner value (expected [a-zA-Z][a-zA-Z0-9-]*): $2" >&2; usage >&2; exit 64; }
      owners+=("$2")
      explicit_owner_or_accounts=1
      shift 2
      ;;
    --accounts-file)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --accounts-file." >&2; usage >&2; exit 64; }
      accounts_file="$2"
      explicit_owner_or_accounts=1
      shift 2
      ;;
    --account)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --account." >&2; usage >&2; exit 64; }
      validate_account "$2" || { echo "Invalid --account value: $2" >&2; usage >&2; exit 64; }
      account="$2"
      shift 2
      ;;
    --guard)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --guard." >&2; usage >&2; exit 64; }
      case "$2" in
        /*) ;;
        *) echo "Invalid --guard path (must be an absolute path): $2" >&2; usage >&2; exit 64 ;;
      esac
      core_extra_args+=(--guard "$2")
      shift 2
      ;;
    --user-email)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --user-email." >&2; usage >&2; exit 64; }
      core_extra_args+=(--user-email "$2")
      shift 2
      ;;
    --user-name)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --user-name." >&2; usage >&2; exit 64; }
      core_extra_args+=(--user-name "$2")
      shift 2
      ;;
    --claude-attribution | --no-claude-attribution)
      core_extra_args+=("$1")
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

if [ -n "$accounts_file" ] && [ -z "$account" ]; then
  echo "--accounts-file requires --account." >&2
  usage >&2
  exit 64
fi
if [ -z "$accounts_file" ] && [ -n "$account" ]; then
  echo "--account requires --accounts-file." >&2
  usage >&2
  exit 64
fi

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
core_install="$repo_dir/core/commit-guard/install-commit-guard.sh"
xdg_cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
gw="$xdg_cfg/groundwork"
legacy_hooks="$gw/git-hooks"
new_dispatch="$gw/hooks/dispatch"
opt_out_file="$gw/commit-guard-off"
engine_dir="${GROUNDWORK_ENGINE_DIR:-$HOME/code/groundwork-mac}"
if [ "$engine_dir" != "/" ]; then
  engine_dir="${engine_dir%/}"
fi
if [ -d "$engine_dir" ]; then
  engine_dir_real=$(cd "$engine_dir" && pwd -P)
else
  engine_dir_real="$engine_dir"
fi
engine_install="$engine_dir/core/commit-guard/install-commit-guard.sh"

engine_has_commit_guard_script() {
  local f
  for f in "$engine_dir"/home/run_after_24-commit-identity-guard*; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      return 0
    fi
  done
  return 1
}

dispatch_guard_path() {
  local line
  [ -r "$new_dispatch" ] || return 1
  line=$(grep -m 1 '^guard=' "$new_dispatch" 2>/dev/null || true)
  [ -n "$line" ] || return 1
  line=${line#guard=}
  case "$line" in
    \'*\')
      line=${line#\'}
      line=${line%\'}
      line=$(printf '%s' "$line" | sed "s/'\\\\''/'/g")
      ;;
  esac
  printf '%s' "$line"
}

dispatch_targets_engine() {
  local guard_path
  guard_path=$(dispatch_guard_path) || return 1
  case "$guard_path" in
    "$engine_dir"/* | "$engine_dir_real"/*) return 0 ;;
  esac
  return 1
}

dispatch_targets_engine_guard() {
  local guard_path
  guard_path=$(dispatch_guard_path) || return 1
  case "$guard_path" in
    "$engine_dir/core/commit-guard/commit-identity-guard.sh" | \
    "$engine_dir_real/core/commit-guard/commit-identity-guard.sh")
      return 0
      ;;
  esac
  return 1
}

legacy_hooks_only() {
  { [ -d "$legacy_hooks" ] || [ -L "$legacy_hooks" ]; } && [ ! -e "$new_dispatch" ]
}

engine_owns_commit_guard() {
  engine_has_commit_guard_script || dispatch_targets_engine || legacy_hooks_only
}

# Populate owners from optional environment variables when none were passed on the CLI.
if [ "$explicit_owner_or_accounts" -eq 0 ]; then
  if [ -n "${GROUNDWORK_COMMIT_GUARD_OWNERS:-}" ]; then
    raw_list=$(printf '%s' "$GROUNDWORK_COMMIT_GUARD_OWNERS" | tr ',' ' ')
    restore_glob=0
    case "$-" in
      *f*) ;;
      *) set -f; restore_glob=1 ;;
    esac
    for tok in $raw_list; do
      [ -n "$tok" ] || continue
      if ! validate_owner "$tok"; then
        [ "$restore_glob" -eq 1 ] && set +f
        echo "Invalid owner in GROUNDWORK_COMMIT_GUARD_OWNERS: $tok" >&2
        exit 64
      fi
      owners+=("$tok")
    done
    [ "$restore_glob" -eq 1 ] && set +f
  fi
  if [ -n "${GROUNDWORK_COMMIT_GUARD_ACCOUNT:-}" ]; then
    validate_account "$GROUNDWORK_COMMIT_GUARD_ACCOUNT" || {
      echo "Invalid GROUNDWORK_COMMIT_GUARD_ACCOUNT: $GROUNDWORK_COMMIT_GUARD_ACCOUNT" >&2
      exit 64
    }
    if [ -r "$gw/github-https-accounts.conf" ]; then
      accounts_file="$gw/github-https-accounts.conf"
      account="$GROUNDWORK_COMMIT_GUARD_ACCOUNT"
    fi
  fi
fi

core_args=()
for o in ${owners[@]+"${owners[@]}"}; do
  core_args+=(--owner "$o")
done
if [ -n "$accounts_file" ]; then
  core_args+=(--accounts-file "$accounts_file" --account "$account")
fi
for extra in ${core_extra_args[@]+"${core_extra_args[@]}"}; do
  core_args+=("$extra")
done

if [ "$check_only" -eq 1 ]; then
  if engine_owns_commit_guard; then
    if dispatch_targets_engine_guard && [ -x "$engine_install" ]; then
      if [ "${#owners[@]}" -eq 0 ] && [ -z "$accounts_file" ]; then
        echo "setup-commit-guard: --doctor requires --owner OWNER or --accounts-file PATH --account ACCOUNT (or GROUNDWORK_COMMIT_GUARD_OWNERS)." >&2
        exit 64
      fi
      exec bash "$engine_install" "${core_args[@]}" --doctor
    fi
    printf 'setup-commit-guard: commit-identity guard is managed by groundwork-mac; verify with groundwork-doctor --commit-identity\n'
    exit 0
  fi
  if [ ! -f "$core_install" ]; then
    echo "Missing core/commit-guard/install-commit-guard.sh. Run: git submodule update --init" >&2
    exit 1
  fi
  if [ "${#owners[@]}" -eq 0 ] && [ -z "$accounts_file" ]; then
    echo "setup-commit-guard: --doctor requires --owner OWNER or --accounts-file PATH --account ACCOUNT (or GROUNDWORK_COMMIT_GUARD_OWNERS)." >&2
    exit 64
  fi
  exec bash "$core_install" "${core_args[@]}" --doctor
fi

# Opt-out flag: do nothing and succeed silently.
if [ -e "$opt_out_file" ]; then
  exit 0
fi

# Coexistence: never overwrite or fight hooks owned by the shared groundwork-mac engine.
if engine_owns_commit_guard; then
  echo "setup-commit-guard: skipping because the shared groundwork-mac engine manages commit-identity hooks in this home directory (see docs/commit-identity.md)." >&2
  exit 0
fi

if [ ! -f "$core_install" ]; then
  echo "setup-commit-guard: missing core/commit-guard/install-commit-guard.sh; skipping (run: git submodule update --init)." >&2
  exit 0
fi

# Soft-skip cleanly when unconfigured (e.g. non-interactive bootstrap without owners).
if [ "${#owners[@]}" -eq 0 ] && [ -z "$accounts_file" ]; then
  echo "setup-commit-guard: no owners configured; skipping commit-identity guard setup (pass --owner OWNER or --accounts-file PATH --account ACCOUNT to configure)." >&2
  exit 0
fi

exec bash "$core_install" "${core_args[@]}"
