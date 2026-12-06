# Rex on Windows and WSL2

[Rex](https://www.superlogical.com/rex) is Superlogical's persistent client-server terminal multiplexer built on `libghostty`. On a Groundwork Windows machine, the primary Rex server and CLI belong inside **WSL2**, alongside your repositories, T3 Code Nightly, and Herdr. Native Windows host installation is optional and currently **alpha**.

## WSL2 setup (recommended)

Install Rex inside WSL2 either during bootstrap or with the standalone helper:

```bash
bash bootstrap.sh --with-rex
```

Or run the helper directly inside WSL2:

```bash
bash install-rex.sh
```

What `install-rex.sh` does:

1. Installs the Rex server and `rex` CLI using Superlogical's official Linux installer (`https://pkgs.superlogical.com/rex/install.sh`) under a 300-second timeout. Pass `--user` to install into `~/.local/bin` with no root/sudo, or `--channel <stable|preview|snapshot>` to choose a release channel. If `sudo` is unavailable and you are not root, the helper falls back to `--user`.
2. Checks whether systemd is active in WSL2 (`/run/systemd/system`). When active, it runs `rex server install` so your Rex server registers with systemd. When systemd is inactive, it skips `rex server install` and prints instructions rather than failing.
3. Seeds a clean `~/.config/rex/init.lua` (respecting `XDG_CONFIG_HOME`) **only if the file does not already exist**, then validates it with `rex config check`. Existing user configuration is never overwritten.

### Enabling systemd in WSL2

If `install-rex.sh` reports that systemd is inactive and you want `rex server install` to manage the server automatically, add the following to `/etc/wsl.conf` inside WSL2:

```ini
[boot]
systemd=true
```

Then restart WSL2 from PowerShell on the Windows host (`wsl --shutdown`), reopen your WSL2 terminal, and run:

```bash
rex server install
```

Without systemd, you can start a Rex server for your account manually with `rex server start`.

### Verify (doctor check)

Run the read-only health check inside WSL2:

```bash
bash install-rex.sh --check
```

This verifies:

- `rex --version` is available on `PATH`
- `~/.config/rex/init.lua` exists and passes `rex config check`
- WSL2 systemd status and `rex server status`

After editing `~/.config/rex/init.lua`, validate and reload live:

```bash
rex config check
rex config reload
```

## Connecting over SSH and Tailscale

Because your WSL2 Rex server persists sessions on the Linux side, you can attach to it from macOS, iOS, or Windows clients over SSH and Tailscale. Follow [Tailscale setup](tailscale.md) for host enrollment and SSH policy:

- **Host-first route (default):** SSH to the Windows host over Tailscale using its MagicDNS name, then enter WSL2 with `wsl -d <DISTRIBUTION>` and attach with `rex`.
- **Direct WSL2 node (deliberate alternative):** If you explicitly enroll your WSL2 distribution as its own Tailscale node, connect directly to that node over SSH. Avoid running two competing Rex servers (one on the Windows host and one in WSL2) unless you deliberately want separate session namespaces.

## Native Windows host server (optional, alpha)

Rex for Windows is currently **alpha** and is not part of the default `install-host-apps.ps1 -Install` package set. If you specifically want a native Windows host Rex server, preview and install it explicitly from PowerShell 7 on the Windows host:

```powershell
pwsh -File ./install-host-apps.ps1 -InstallRexServer -WhatIf
pwsh -File ./install-host-apps.ps1 -InstallRexServer
```

This adds Superlogical's explicit WinGet REST source and installs the MSI package:

```powershell
winget source add --name rex --arg https://pkgs.superlogical.com/rex/winget --type Microsoft.Rest --explicit
winget install --id Superlogical.RexServer --exact --source rex --installer-type msi
```

On the Windows host:

- Configuration lives at `%AppData%\rex\init.lua` (override with `REX_CONFIG`).
- Start the server with `rex server start` or register it for your user session with `rex server install --user`.
- Verify with `rex --version` and `rex config check`, and apply edits with `rex config reload`.

## Updating and removing

- **WSL2 (system package):** Updated through your Linux distribution's package manager (e.g. `sudo apt update && sudo apt upgrade`), or by rerunning `curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh`.
- **WSL2 (`--user` install):** Rerun `curl -fsSL https://pkgs.superlogical.com/rex/install.sh | sh -s -- --user`. Remove `~/.local/bin/rex` and `~/.local/bin/rex-open` to uninstall.
- **Windows host:** Run `winget upgrade --id Superlogical.RexServer --exact --source rex` to update, or `winget uninstall --id Superlogical.RexServer --exact` to remove.
