# Agents

This repo owns the Windows/WSL2 entry point and host-versus-Linux guidance. The shared Unix provisioning implementation currently lives in `groundwork-mac`; change managed files there instead of copying them here. Do not apply Linux home files to the Windows host or an Omarchy machine.

Engineering work follows Compass: start at `.compass/COMPASS.md`, with terms in `.compass/TERMINOLOGY.md`. Load `skills/reviewable-agent-workspaces/SKILL.md` before implementation or worktree changes, `skills/concurrent-agent-runtimes/SKILL.md` before starting or inspecting concurrent processes, and `skills/repeatable-agent-execution/SKILL.md` before the first edit in a checkout and before final proof. Selected skills, loaded from `skills/` when a task touches their area: `acceptance-evidence`, `accessible-product-development`, `agent-orchestration`, `ai-backend-change`, `ci-workflow-change`, `dependency-change`, `developer-tool-change`, `field-failure-backpressure`, `github-delivery-workflow`, `inclusive-content-design`, `inclusive-product-foundation`, `independent-code-review`, `internationalization-first`, `performance-sensitive-change`, `privacy-by-design`, `repo-contribution-etiquette`, `secure-by-design`, `shell-script-change`, `terminal-program-ux`, `testing-strategy`, `toolchain-authority`. GitHub writes follow `repo-contribution-etiquette` (act as the account that owns the repository).

Use [groundwork-core](https://github.com/jasondockery/groundwork-core) for shared operational docs and tailnet policy. The `core` submodule is pinned to a groundwork-core tag named in `.gitmodules`. `install-host-apps.ps1` reads `core/browser/brave.json` for Brave policies and the extension offer, and it does not keep a second copy. Keep original `groundwork` unchanged and available for curriculum and historical context.

Omarchy's keybindings and conventions are the target where they fit. T3 Code Nightly and Herdr must stay available inside WSL2, with providers authenticated there. Native Windows app installation and permissions are separate, explicit operations. Do not restore historical Groundwork shortcuts as the target.

Parse arguments before side effects. Help and invalid input must not mutate anything. Preserve Windows and WSL configuration, SSH credentials, Git identities, and old checkouts during migration. Test wrappers with isolated fixtures; never claim native Windows, WSL, desktop, or remote acceptance from a Linux-only fixture.

The blocking CI tier (`wrapper` and `host-contract` in `.github/workflows/ci.yml`) has a 5-minute wall-clock budget. Keep suites within budget by following `skills/testing-strategy/SKILL.md` (§7–§8) rather than raising the budget or job timeouts.

The commit identity guard belongs to the `groundwork-mac` engine (`run_after_24-commit-identity-guard.sh.tmpl`). Do not add an installer here; two installers fight over the dispatcher and the guard symlink. Documentation lives in `docs/commit-identity.md`.
