# Agents

Universal engineering invariants live in `.compass/COMPASS.md`; load consolidated skills from `skills/` on demand.

## Scope & Architecture

- Owns the Windows/WSL2 entry point and host-versus-Linux guidance.
- Shared Unix provisioning lives in `groundwork-mac`; change managed files there instead of copying them here. Do not apply Linux home files to the Windows host or an Omarchy machine.
- Use [groundwork-core](https://github.com/jasondockery/groundwork-core) (`core` submodule pinned to a tag in `.gitmodules`) for shared operational docs and tailnet policy.
- `install-host-apps.ps1` reads `core/browser/brave.json` for Brave policies and the extension offer.
- `setup-github-https.sh` calls `core/git-credential/setup-github-https.sh` and `core/git-credential/check-github-https.sh` without copying their logic.
- `setup-commit-guard.sh` calls `core/commit-guard/install-commit-guard.sh` without copying core's hook dispatch or `includeIf` wiring logic, and soft-skips cleanly when the shared `groundwork-mac` engine owns commit-guard in WSL2 (`home/run_after_24-commit-identity-guard*` or `~/.config/groundwork/git-hooks`) or when no owners are configured. See `docs/commit-identity.md`.
- Keep original `groundwork` unchanged for curriculum and historical context.

## Product & Safety Invariants

- Omarchy keybindings and conventions are the target where they fit; do not restore historical Groundwork shortcuts.
- T3 Code Nightly and Herdr must stay available inside WSL2 with providers authenticated there.
- Native Windows app installation and permissions are separate, explicit operations.
- Parse arguments before side effects; help and invalid input must not mutate anything.
- Preserve Windows and WSL configuration, SSH credentials, Git identities, and old checkouts during migration.
- Test wrappers with isolated fixtures; never claim native Windows, WSL, desktop, or remote acceptance from a Linux-only fixture.

## Verification & CI Budget

- Local checks:
  - `node .compass/check-compass.mjs`
  - `bash -n bootstrap.sh install-git-filter-repo.sh install-rex.sh setup-github-https.sh setup-commit-guard.sh`
  - `python3 -B -m unittest discover -s tests -v`
  - On Windows (`pwsh`): `./tests/test_host_apps.ps1`
- Blocking CI (`wrapper` and `host-contract` in `.github/workflows/ci.yml`) has a 5-minute wall-clock budget. Keep suites within budget per `skills/verification/SKILL.md` (§3) rather than raising the budget or job timeouts.
