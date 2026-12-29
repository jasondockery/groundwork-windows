# groundwork-windows

The Windows/WSL2 entry point for the Groundwork environment: T3 Code Nightly, Herdr, and Omarchy-style terminal habits where they fit. Run `bootstrap.sh` inside WSL2, not PowerShell, CMD, Git Bash, WSL1, or an Omarchy installation. The Windows host keeps its own desktop, input, and permissions.

The shared Unix provisioning implementation currently lives in `groundwork-mac`. This repo owns the Windows/WSL boundary, migration instructions, and host-side guidance; it does not duplicate that engine. Its visible engine checkout remains the chezmoi source and update owner. Shared operational guidance lives in [groundwork-core](https://github.com/jasondockery/groundwork-core); the original Groundwork curriculum stays available and unchanged.

## Setup

In PowerShell, inspect `wsl --list --verbose` and use a WSL2 distribution. Inside its Linux terminal, clone this repo over HTTPS into a new directory, install Git and chezmoi through their supported Linux sources, inspect `bootstrap.sh`, then run `bash bootstrap.sh`. Existing Groundwork users should follow [migration](docs/migration.md) to preview the new source before applying it.

`GROUNDWORK_ENGINE_DIR` selects the engine checkout, defaulting to `~/code/groundwork-mac` inside WSL. `GROUNDWORK_REPO_URL` selects its Git URL, defaulting to `https://github.com/jasondockery/groundwork-mac.git`. Public HTTPS access needs no GitHub login. If your existing engine uses SSH, set this variable to that exact origin URL before running the wrapper; its remote is preserved. Existing engine checkouts must match that URL and be clean. The engine's platform checks remain authoritative; this wrapper does not promise support for every custom WSL kernel or native Windows provisioning.

T3 Code Nightly and Herdr run in WSL2 through that engine. If you want a native Windows T3 Code UI too, use the official [Nightly releases](https://github.com/pingdotgg/t3code/releases) and select your WSL distribution in Settings → Connections. Authenticate provider CLIs inside the environment that runs them. A host app or GitHub login does not authenticate providers inside WSL.

## Keyboard and remote access

For desktop access, finish Tailscale sign-in on the Windows host, then run `pwsh -File ./setup-remote-desktop.ps1 -Enable` in **Administrator PowerShell 7** on that host. Use `-Enable -WhatIf` to preview. It configures supported native RDP with automatic startup, NLA/TLS, existing allowed users, and a firewall rule restricted to the active Tailscale adapter/address. It refuses unsupported editions, managed-policy denial, an offline tailnet, disabled/broad-default firewalls, and ambiguous existing custom RDP allows before changing RDP settings. Windows Home cannot host native RDP. This native command is intentionally separate from WSL; see [desktop access](docs/tailscale.md#desktop-access).

Use Omarchy's terminal chords inside tmux and Herdr: `Ctrl+Space`, Alt+Enter splits, Ctrl+Alt+arrow pane focus, and aligned tab/session actions. If Windows Terminal or another host app intercepts a chord, clear that host binding in its supported settings and verify delivery in the multiplexer. Do not remap the whole Windows desktop or assume Linux can configure host input.

Install Tailscale on the Windows host for normal access to that machine; see [Tailscale setup](docs/tailscale.md). WSL is a separate environment, so host connectivity alone does not publish its SSH server. Choose Both in `groundwork-configure` when you want tmux lessons alongside Herdr.

## Updates

Inside WSL2, run `update-all` from any directory for normal Groundwork tool
updates and maintenance. Run `groundwork-update` to synchronize and apply only
Unix configuration using saved settings. Configuration applies can install newly
declared tools; they do not request routine upgrades or cleanup. Existing
installations receive the new command on their next successful `update-all`.
Use `groundwork-configure` to change preferences.

The visible `groundwork-mac` engine checkout remains the update owner. This
entry-point checkout contains setup and Windows-host guidance; daily maintenance
does not require pulling it or rerunning bootstrap. Review local changes before
`git pull --ff-only` when you need newer bootstrap or host scripts.

WSL commands do not update Windows apps, change host permissions, or update
Windows itself. Use Windows Update and each app's supported Windows updater on
the host. Linux distribution packages inside WSL keep their supported package
manager. Do not run two competing Tailscale or agent-server installations
without deliberately choosing their ownership.

## License

[MIT](LICENSE), matching the Groundwork family.

## Common developer setup and macOS containers

The family uses one developer tool set across personal and managed machines, with independent identity and optional-app preferences. See the [shared setup guide](https://github.com/jasondockery/groundwork-core/blob/main/docs/developer-setup.md) for tool and platform ownership.

For a macOS machine, Groundwork recommends Colima plus the Docker CLI. The single [Docker Desktop to Colima guide](https://github.com/jasondockery/groundwork-mac/blob/main/docs/docker-desktop-to-colima.md) covers migration scenarios, data transfer, verification, rollback, and Docker Desktop uninstallation after acceptance. This recommendation applies to macOS; this repository’s Linux, WSL, or Omarchy environment keeps its native container path.

## Native Windows apps

Run `pwsh -File ./install-host-apps.ps1` on the Windows host to review the official Tailscale, Cursor, Claude, ChatGPT, FreeTube, and Brave packages. Brave's winget id is `Brave.Brave`. PowerShell 7 and Microsoft App Installer (`winget`) are required. `pwsh -File ./install-host-apps.ps1 -Install -WhatIf` previews the actions. `-Install` requests the latest available package versions and accepts their source and package agreements. Every package has a ten-minute deadline. Failed or policy-blocked operations are reported rather than called current. Store availability and organization policy remain authoritative. Open each app to verify its version, and finish sign-in for Tailscale, Cursor, Claude, and ChatGPT. FreeTube and Brave have no account.

Windows does not let a program choose the default browser, and this script never tries to get around that (no UserChoice hash workarounds). Instead, the script takes the one step Windows allows. The first time `-Install` finishes the Brave winget package, the script checks that Brave's release registration is present and that its exe has a readable product version. The script reads the version from the file and never launches Brave to ask. If that passes, it opens Windows Settings on Brave's default-apps page once, you confirm, and it reads the http and https handlers to record whether Brave took. The outcome is saved in `%LOCALAPPDATA%\Groundwork\brave-default.json`, so the step never repeats and never overrides a default you pick later.

Rules for that step:

- It runs only when the current default is Edge or unset. If the default is another browser, it prints one line offering `-SetDefaultBrowser` and changes nothing.
- In SSH, PowerShell remoting, WSL, or any session with redirected input or output, it prints one line and defers to the next `-Install` in a desktop session. Nothing is recorded, so it can still run later. Remote Desktop counts as a desktop.
- If Brave is not yet registered or has no readable version, it prints one line and tries again next time. Open Brave once, then run `pwsh -File ./install-host-apps.ps1 -RunBraveDefaultStep`, which runs only this step and reinstalls nothing.
- If the record file is unreadable, it prints one line naming the file and changes nothing. Delete the file to let the step run again.
- `pwsh -File ./install-host-apps.ps1 -DeclineBraveDefault` saves a no before anything else runs, so `-Install -DeclineBraveDefault` installs without opening Settings. A saved decline is respected until you run `-SetDefaultBrowser` yourself. Passing `-DeclineBraveDefault` with `-SetDefaultBrowser` is refused, since they contradict each other.
- `pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser` stays as the manual path, in 64-bit PowerShell 7. It always opens Settings on Brave's page, reads Brave's registration name from the registry (including a per-user `Brave.<suffix>` name), and does not set the default itself.

Shared Brave policies are pinned with the `core` submodule; `.gitmodules` names the groundwork-core tag. They are read from `core/browser/brave.json`. `pwsh -File ./install-host-apps.ps1 -ApplyBrowserPolicy` writes those values under `HKLM\Software\Policies\BraveSoftware\Brave`. Run that command in 64-bit Administrator PowerShell 7. Add `-WhatIf` to list the values without writing them. Values already under that key that are not in the spec are left alone. If `core` is missing, run `git submodule update --init`.

The script does not uninstall another browser and does not delete profile data. When Google Chrome is installed, or Chrome or Edge is the current default, it prints one line for Brave's importer at `brave://settings/importData`. That line is bookmarks and history. Passwords stay in Bitwarden. Bitwarden is the only extension the spec offers. The script prints its Web Store page and does not install it.

The native host script is separate from WSL setup. Codex CLI, Claude Code, Grok Build, and OpenCode run inside WSL through the shared engine and need provider authentication there. Tailscale is installed on the host by the script; the WSL package does not start or enroll another daemon automatically. Windows apps update through their official updater, Microsoft Store, or the supported winget command. No Windows app is installed from a WSL shell.

## GitHub HTTPS credentials

`bootstrap.sh` runs `setup-github-https.sh` after `chezmoi init --apply` to configure owner-routed GitHub HTTPS credentials and install the owner-routed `gh` CLI wrapper inside WSL2 by calling `core/git-credential/setup-github-https.sh --install-gh-wrapper ~/.local/bin` (default personal owner map: `jasondockery=jasondockery`). Inside WSL2 Linux, `~/.local/bin` is the user bin directory placed ahead of `/usr/local/bin`, `/usr/bin`, and mise shims on `PATH` by Ubuntu/WSL2 profiles and the shared `groundwork-mac` shell configuration for both interactive shells and agent sessions (pass `--install-gh-wrapper DIR` to override). Existing `gh auth ...` commands and explicit `GH_TOKEN`/`GITHUB_TOKEN` variables pass through unchanged. Setup never overwrites an existing non-Groundwork `gh` binary or symlink in that directory; if `gh` is missing or a mapped account is not logged in to `github.com`, the step reports it and skips that owner cleanly so existing git pushes keep working and setup does not abort.

Verify routing, repository configuration, and `gh` wrapper `PATH` precedence any time with `bash setup-github-https.sh --doctor` (calls `core/git-credential/check-github-https.sh --root ~/code`, plus `~/worktrees` when present, and checks that the Groundwork `gh` wrapper is installed and first on `PATH`). When `~/.gitconfig` is managed by chezmoi, add the `[include]` for `~/.config/groundwork/github-https.gitconfig` in the engine source as described in `core/git-credential/README.md` ("Managed gitconfigs"). Setup does not write SSH-to-HTTPS `insteadOf` or `pushInsteadOf` rewrites.

## History purges (opt-in)

`bootstrap.sh` also runs `setup-commit-guard.sh` (wrapping `core/commit-guard/install-commit-guard.sh`), which soft-skips cleanly when the shared `groundwork-mac` engine owns the guard in WSL2 or when no owners are configured. Run `bash setup-commit-guard.sh --owner <owner>` (or `--doctor --owner <owner>`) for standalone WSL2 setup and verification. See [commit identity guard](docs/commit-identity.md).

`bash bootstrap.sh --with-git-filter-repo` installs `git-filter-repo` inside WSL2, for your user, with pipx, with no root. It is off by default and is never installed otherwise. Setup never rewrites history. The procedure is the shared [history purge runbook](https://github.com/jasondockery/groundwork-core/blob/v0.8.1/docs/history-purge.md); the proof check and removal are in [git-filter-repo](docs/git-filter-repo.md).

## Rex (persistent terminal multiplexer)

[Rex](https://www.superlogical.com/rex) runs primarily inside WSL2 alongside your repositories and agent tools. Run `bash bootstrap.sh --with-rex` (or standalone `bash install-rex.sh`) inside WSL2 to install Rex from Superlogical's official Linux installer, run `rex server install` when WSL2 systemd is active, and seed `~/.config/rex/init.lua` non-destructively. Verify any time with `bash install-rex.sh --check`.

For optional alpha Windows-host support, use `pwsh -File ./install-host-apps.ps1 -InstallRexServer` (preview first with `-WhatIf`). See [Rex on Windows and WSL2](docs/rex.md) for systemd setup, SSH/Tailscale attachment from macOS/iOS/Windows, and Windows host details.
