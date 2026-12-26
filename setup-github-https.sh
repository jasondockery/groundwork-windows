#!/usr/bin/env bash
# Target: bash 3.2+ (runs in WSL2 Linux).
# Wrapper for groundwork-core's owner-routed GitHub HTTPS credential scripts.
# Calls core/git-credential/setup-github-https.sh (setup) and
# core/git-credential/check-github-https.sh (doctor); does not copy core's logic.
#
# When gh is missing or a mapped account is not logged in to github.com, skips
# that owner cleanly without activating the owner helper for it (avoiding
# quit=1 on existing pushes) and exits 0 so bootstrap/apply does not abort.
# Never writes SSH-to-HTTPS insteadOf / pushInsteadOf rewrites.
set -eu -o pipefail

usage() {
  cat <<'EOF'
Usage:
  setup-github-https.sh [--map OWNER=ACCOUNT]... [--helper PATH]
  setup-github-https.sh --check|--doctor [--root DIR]... [REPO]...

Configure or verify owner-routed GitHub HTTPS credentials in WSL2 via
core/git-credential/:
  --map OWNER=ACCOUNT  Map a GitHub owner to a gh account (repeatable;
                       defaults to jasondockery=jasondockery).
  --helper PATH        Pass a custom helper path through to core's setup.
  --check, --doctor    Run core/git-credential/check-github-https.sh
                       (defaults to --root ~/code, plus ~/worktrees if present).
  --root DIR           Directory to scan for repositories in --check/--doctor mode.
  -h, --help           Show this help text and exit without making changes.

Skips unauthenticated accounts cleanly so existing git pushes keep working.
Does not configure SSH-to-HTTPS insteadOf or pushInsteadOf rewrites.
EOF
}

check_only=0
helper=""
maps=()
doctor_args=()

while [ $# -gt 0 ]; do
  case "$1" in
    --check | --doctor)
      check_only=1
      shift
      ;;
    --map)
      [ $# -ge 2 ] || { echo "Missing value for --map (expected OWNER=ACCOUNT)." >&2; usage >&2; exit 64; }
      case "$2" in
        *=*)
          _m_owner="${2%%=*}"
          _m_account="${2#*=}"
          if [ -z "$_m_owner" ] || [ -z "$_m_account" ]; then
            echo "Invalid --map value (expected OWNER=ACCOUNT): $2" >&2
            usage >&2
            exit 64
          fi
          ;;
        *) echo "Invalid --map value (expected OWNER=ACCOUNT): $2" >&2; usage >&2; exit 64 ;;
      esac
      maps+=("$2")
      shift 2
      ;;
    --helper)
      [ $# -ge 2 ] || { echo "Missing value for --helper." >&2; usage >&2; exit 64; }
      helper="$2"
      shift 2
      ;;
    --root)
      [ $# -ge 2 ] || { echo "Missing value for --root." >&2; usage >&2; exit 64; }
      doctor_args+=(--root "$2")
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 64
      ;;
    *)
      doctor_args+=("$1")
      shift
      ;;
  esac
done

if [ "$check_only" -eq 1 ]; then
  if [ ${#maps[@]} -gt 0 ] || [ -n "$helper" ]; then
    echo "--map and --helper cannot be used with --check/--doctor." >&2
    usage >&2
    exit 64
  fi
else
  if [ ${#doctor_args[@]} -gt 0 ]; then
    echo "Unexpected argument(s) outside --check/--doctor mode: ${doctor_args[*]}" >&2
    usage >&2
    exit 64
  fi
fi

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
core_dir="$repo_dir/core/git-credential"
core_setup="$core_dir/setup-github-https.sh"
core_check="$core_dir/check-github-https.sh"
core_helper="$core_dir/owner-credential-helper.sh"

if [ "$check_only" -eq 1 ]; then
  if [ ! -f "$core_check" ]; then
    echo "Missing core/git-credential/check-github-https.sh. Run: git submodule update --init" >&2
    exit 1
  fi
  if [ ${#doctor_args[@]} -eq 0 ]; then
    doctor_args=(--root "$HOME/code")
    if [ -d "$HOME/worktrees" ]; then
      doctor_args+=(--root "$HOME/worktrees")
    fi
  fi
  exec bash "$core_check" "${doctor_args[@]}"
fi

if [ ! -f "$core_setup" ] || [ ! -f "$core_helper" ]; then
  echo "setup-github-https: missing core/git-credential scripts; skipping (run: git submodule update --init)." >&2
  exit 0
fi

if [ ${#maps[@]} -eq 0 ]; then
  maps=("jasondockery=jasondockery")
fi

owned_file="${XDG_CONFIG_HOME:-$HOME/.config}/groundwork/github-https.gitconfig"

deactivate_stale_owned_file() {
  if [ -e "$owned_file" ]; then
    rm -f "$owned_file"
    echo "setup-github-https: removed stale $owned_file so unauthenticated owners do not block git." >&2
  fi
}

gh=$(bash "$core_helper" gh-path 2>/dev/null) || gh=""
if [ -z "$gh" ] || [ ! -x "$gh" ]; then
  echo "setup-github-https: gh not found; skipping GitHub HTTPS credential routing (install gh and run 'gh auth login --hostname github.com --git-protocol https', then rerun)." >&2
  deactivate_stale_owned_file
  exit 0
fi

active_args=()
for entry in "${maps[@]}"; do
  owner="${entry%%=*}"
  account="${entry#*=}"
  token=$(GH_PROMPT_DISABLED=1 "$gh" auth token -h github.com -u "$account" </dev/null 2>/dev/null) || token=""
  case "$token" in
    '' | *[[:space:]]*)
      echo "setup-github-https: skipping $owner=$account (gh account '$account' is not logged in to github.com; run: gh auth login --hostname github.com --git-protocol https)." >&2
      ;;
    *)
      active_args+=(--map "$entry")
      ;;
  esac
done

if [ ${#active_args[@]} -eq 0 ]; then
  echo "setup-github-https: no mapped gh accounts are logged in; skipping GitHub HTTPS credential routing." >&2
  deactivate_stale_owned_file
  exit 0
fi

if [ -n "$helper" ]; then
  active_args+=(--helper "$helper")
fi

bash "$core_setup" "${active_args[@]}"
