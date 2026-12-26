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
helper_set=0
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
      maps+=("$2")
      shift 2
      ;;
    --helper)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --helper." >&2; usage >&2; exit 64; }
      helper="$2"
      helper_set=1
      shift 2
      ;;
    --root)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "Missing or empty value for --root." >&2; usage >&2; exit 64; }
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

is_valid_map() {
  local LC_ALL=C owner="$1" account="$2"
  case "$owner" in
    [a-z]*) ;;
    *) return 1 ;;
  esac
  case "$owner$account" in
    *[!A-Za-z0-9-]*) return 1 ;;
  esac
  [ -n "$account" ] && [ "${account#-}" = "$account" ]
}

validate_setup_args() {
  local LC_ALL=C seen_owners=' ' entry owner account
  for entry in ${maps[@]+"${maps[@]}"}; do
    case "$entry" in
      *=*) ;;
      *) echo "Invalid --map value (expected OWNER=ACCOUNT): $entry" >&2; usage >&2; exit 64 ;;
    esac
    owner=$(printf '%s' "${entry%%=*}" | tr '[:upper:]' '[:lower:]')
    account="${entry#*=}"
    if ! is_valid_map "$owner" "$account"; then
      echo "Invalid --map value (expected OWNER=ACCOUNT with letters, digits, hyphens; owner starts with a letter): $entry" >&2
      usage >&2
      exit 64
    fi
    case "$seen_owners" in
      *" $owner "*) echo "Duplicate --map owner: $owner" >&2; usage >&2; exit 64 ;;
    esac
    seen_owners="$seen_owners$owner "
  done
  if [ "$helper_set" -eq 1 ]; then
    case "$helper" in
      /*) ;;
      *) echo "Invalid --helper path (must be an absolute path): $helper" >&2; usage >&2; exit 64 ;;
    esac
    case "$helper" in
      *[!A-Za-z0-9/._+@~-]*) echo "Invalid --helper path (contains characters git would split): $helper" >&2; usage >&2; exit 64 ;;
    esac
    if [ ! -x "$helper" ]; then
      echo "Invalid --helper path (not executable): $helper" >&2
      usage >&2
      exit 64
    fi
  fi
}

if [ "$check_only" -eq 1 ]; then
  if [ ${#maps[@]} -gt 0 ] || [ "$helper_set" -eq 1 ]; then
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
  validate_setup_args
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

owned_file="${XDG_CONFIG_HOME:-$HOME/.config}/groundwork/github-https.gitconfig"

if [ ${#maps[@]} -eq 0 ]; then
  if [ -f "$owned_file" ]; then
    existing_seen=' '
    while read -r key val; do
      [ -n "$key" ] || continue
      ex_owner=$(printf '%s' "${key#ghaccount.}" | tr '[:upper:]' '[:lower:]')
      ex_account="$val"
      if is_valid_map "$ex_owner" "$ex_account"; then
        case "$existing_seen" in
          *" $ex_owner "*) ;;
          *)
            existing_seen="$existing_seen$ex_owner "
            maps+=("$ex_owner=$ex_account")
            ;;
        esac
      fi
    done <<EOF
$(git config --file "$owned_file" --get-regexp '^ghaccount\.' 2>/dev/null || true)
EOF
  fi
  if [ ${#maps[@]} -eq 0 ]; then
    maps=("jasondockery=jasondockery")
  fi
fi

if [ "$helper_set" -eq 0 ] && [ -f "$owned_file" ]; then
  existing_helper=$(git config --file "$owned_file" --get-all credential.https://github.com.helper 2>/dev/null | sed -n 2p || true)
  case "$existing_helper" in
    '' | */groundwork/git-credential/owner-credential-helper.sh) ;;
    /*)
      case "$existing_helper" in
        *[!A-Za-z0-9/._+@~-]*) ;;
        *)
          if [ -x "$existing_helper" ]; then
            helper="$existing_helper"
          fi
          ;;
      esac
      ;;
  esac
fi

deactivate_stale_owned_file() {
  if [ -e "$owned_file" ] || [ -L "$owned_file" ]; then
    rm -f -- "$owned_file"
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

has_global_include() {
  local p
  while IFS= read -r p; do
    [ "$p" = "$owned_file" ] && return 0
  done <<EOF
$( (cd / && env -u GIT_DIR -u GIT_WORK_TREE git config --global --get-all include.path 2>/dev/null) || true )
EOF
  return 1
}

global_gitconfig_is_managed() {
  local g="${GIT_CONFIG_GLOBAL:-$HOME/.gitconfig}"
  local xdg="${XDG_CONFIG_HOME:-$HOME/.config}/git/config"
  [ -n "${GIT_CONFIG_GLOBAL:-}" ] || [ -e "$g" ] || [ ! -e "$xdg" ] || g="$xdg"
  [ -L "$g" ] || { command -v chezmoi >/dev/null 2>&1 && chezmoi source-path "$g" </dev/null >/dev/null 2>&1; }
}

backup_file=""
err_tmp=""
cleanup_temps() {
  [ -n "$backup_file" ] && rm -f -- "$backup_file"
  [ -n "$err_tmp" ] && rm -f -- "$err_tmp"
}
trap cleanup_temps EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

had_owned=0
if [ -f "$owned_file" ]; then
  had_owned=1
  backup_file=$(mktemp "$(dirname "$owned_file")/.github-https.gitconfig.backup.XXXXXX")
  cp -p -- "$owned_file" "$backup_file"
fi

had_include=0
if has_global_include; then
  had_include=1
fi

err_tmp=$(mktemp "${TMPDIR:-/tmp}/setup-github-https.err.XXXXXX")
rc=0
bash "$core_setup" "${active_args[@]}" 2>"$err_tmp" || rc=$?
if [ -s "$err_tmp" ]; then
  cat "$err_tmp" >&2
fi

if [ "$rc" -ne 0 ]; then
  # Do not roll back if another process holds the setup lock.
  if ! grep -Fq "${owned_file}.lock exists:" "$err_tmp"; then
    if [ "$had_owned" -eq 1 ] && [ -n "$backup_file" ] && [ -f "$backup_file" ]; then
      mv -f -- "$backup_file" "$owned_file"
      backup_file=""
    elif [ "$had_owned" -eq 0 ]; then
      rm -f -- "$owned_file"
    fi
    if [ "$had_include" -eq 0 ] && has_global_include && ! global_gitconfig_is_managed; then
      escaped_owned=$(printf '%s' "$owned_file" | sed 's/[][\\.^$*+?(){}|]/\\&/g')
      (cd / && env -u GIT_DIR -u GIT_WORK_TREE git config --global --unset-all include.path "^${escaped_owned}$" 2>/dev/null) || true
    fi
  fi
  exit "$rc"
fi
