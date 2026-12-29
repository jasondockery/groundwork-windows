# Commit identity guard

The contract is `core/docs/commit-identity.md` in the pinned `groundwork-core` submodule (v0.19.0 or later): no `Co-authored-by` trailer, and no author or committer that matches your local denylist (`~/.config/groundwork/commit-denylist`).

## Ownership and coexistence

`setup-commit-guard.sh` wraps `core/commit-guard/install-commit-guard.sh` inside WSL2 without copying core's hook dispatch or `includeIf` wiring logic.

- When the shared `groundwork-mac` chezmoi engine owns commit-guard in WSL2 (via `home/run_after_24-commit-identity-guard*` or a legacy `~/.config/groundwork/git-hooks` directory), `setup-commit-guard.sh` soft-skips during `bootstrap.sh` so the two never fight over the dispatcher or `commit-guard.gitconfig`.
- When running `bootstrap.sh` non-interactively without configured owners, `setup-commit-guard.sh` also soft-skips cleanly without mutating `~/.config/groundwork` or `~/.claude/settings.json`.
- For standalone WSL2 setup or explicit verification, invoke `setup-commit-guard.sh` directly:

```bash
bash setup-commit-guard.sh --owner <owner>
bash setup-commit-guard.sh --doctor --owner <owner>
```

You can also pass `--accounts-file PATH --account ACCOUNT`, `--user-email EMAIL`, `--user-name NAME`, `--guard PATH`, or `--no-claude-attribution` (all forwarded to `core/commit-guard/install-commit-guard.sh`), or set `GROUNDWORK_COMMIT_GUARD_OWNERS` / `GROUNDWORK_COMMIT_GUARD_ACCOUNT` for flagless runs.

## What the installer configures

- Hooks live in `~/.config/groundwork/hooks` (`dispatch` plus all 28 standard git hook symlinks), forwarding `commit-msg` and `pre-push` to `core/commit-guard/commit-identity-guard.sh` and chaining to any repo-local hook.
- `core.hooksPath` is never set unconditionally in global git config. It is written to `~/.config/groundwork/commit-guard.gitconfig` (alongside optional `[user]` `name`/`email`) and included from global git config through `includeIf "hasconfig:remote.*.url:..."` entries for the configured GitHub owners only (requires Git 2.36+).
- Claude Code `attribution.commit` and `attribution.pr` are set to empty where unset (with a numbered backup), unless `--no-claude-attribution` is passed. The denylist stays outside every repository and is never populated by Groundwork.
- Opt out with `~/.config/groundwork/commit-guard-off` or `GROUNDWORK_COMMIT_GUARD=off` for one command. Verify with `bash setup-commit-guard.sh --doctor --owner <owner>` (or `groundwork-doctor --commit-identity` when managed by `groundwork-mac`).
