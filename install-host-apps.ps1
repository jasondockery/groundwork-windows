#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Install,
    [switch]$SetDefaultBrowser,
    [switch]$DeclineBraveDefault,
    [switch]$RunBraveDefaultStep,
    [switch]$ApplyBrowserPolicy,
    [switch]$InstallRexServer,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
$packages = @(
    @{ Name = 'Tailscale'; Id = 'Tailscale.Tailscale'; Source = 'winget' },
    @{ Name = 'Cursor'; Id = 'Anysphere.Cursor'; Source = 'winget' },
    @{ Name = 'Claude'; Id = 'Anthropic.Claude'; Source = 'winget' },
    @{ Name = 'ChatGPT'; Id = '9NT1R1C2HH7J'; Source = 'msstore' },
    @{ Name = 'FreeTube'; Id = 'FreeTube.FreeTube'; Source = 'winget' },
    @{ Name = 'Brave'; Id = 'Brave.Brave'; Source = 'winget' }
)
$script:BravePolicyKey = 'HKLM:\Software\Policies\BraveSoftware\Brave'
$script:RexWingetSourceName = 'rex'
$script:RexWingetSourceUrl = 'https://pkgs.superlogical.com/rex/winget'
$script:RexWingetPackageId = 'Superlogical.RexServer'
$script:EdgeProgIds = @('MSEdgeHTM', 'AppXq0fevzme2pys62n3e0fbqa7peapykr8v', 'Microsoft Edge')
$script:BitwardenPasswordManagerWhen = 'Bitwarden is the password manager.'
$script:UrlAssociationSource = @'
using System;
using System.Text;
using System.Runtime.InteropServices;

namespace GroundworkHostApps {
    public static class UrlAssociation {
        [DllImport("Shlwapi.dll", CharSet = CharSet.Unicode)]
        private static extern int AssocQueryString(int flags, int kind, string assoc, string extra, StringBuilder output, ref int size);

        public static string Lookup(string protocol, int kind) {
            var output = new StringBuilder(1024);
            int size = output.Capacity;
            int hr = AssocQueryString(0, kind, protocol, null, output, ref size);
            if (hr != 0) {
                throw new InvalidOperationException("Association lookup failed.");
            }
            return output.ToString();
        }
    }
}
'@

function Test-HostAppsElevated {
    if ($env:WSL_DISTRO_NAME -or $env:WSL_INTEROP) { return $false }
    if (-not $IsWindows) { return $false }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Read-GroundworkBraveSpec {
    param([string]$RepoRoot = $PSScriptRoot)
    $path = Join-Path $RepoRoot 'core/browser/brave.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'Missing core/browser/brave.json. Run: git submodule update --init'
    }
    $spec = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($spec.schemaVersion -ne 1) {
        throw "core/browser/brave.json schemaVersion '$($spec.schemaVersion)' is not 1. No Brave policies were written."
    }
    return $spec
}

function ConvertTo-BraveRegistryValue {
    param($Value)
    if ($Value -is [bool]) {
        $data = [int][bool]$Value
        return [pscustomobject]@{ Type = 'DWord'; Data = $data; Label = "DWORD $data" }
    }
    if ($Value -is [string]) {
        if ($Value -match '[\u0000-\u001F]') {
            throw 'A Brave policy string contains a control character. No Brave policies were written.'
        }
        return [pscustomobject]@{ Type = 'String'; Data = $Value; Label = "String $Value" }
    }
    throw "Unsupported Brave policy value type $($Value.GetType().FullName). No Brave policies were written."
}

function Get-ApplicableBravePolicies {
    param($Spec)
    # A when condition is skipped unless this installer can show it is true.
    # Unknown conditions fail closed so a new row is not written by guesswork.
    $applicable = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    foreach ($policy in @($Spec.policies)) {
        $name = [string]$policy.name
        if ($name -notmatch '^[A-Za-z][A-Za-z0-9]{0,127}$') {
            throw "Brave policy name '$name' is not a registry value name. No Brave policies were written."
        }
        if ($seen.ContainsKey($name)) {
            throw "Brave policy '$name' is listed more than once. No Brave policies were written."
        }
        $seen[$name] = $true
        $null = ConvertTo-BraveRegistryValue $policy.value
        $when = $null
        if ($policy.PSObject.Properties.Name -contains 'when') { $when = [string]$policy.when }
        if (-not [string]::IsNullOrWhiteSpace($when)) {
            if ($when -ne $script:BitwardenPasswordManagerWhen) {
                throw "Brave policy '$name' has a when condition this installer does not evaluate. No Brave policies were written."
            }
            $offered = @($Spec.extensions | Where-Object { $_.name -eq 'Bitwarden' -and $_.install -eq 'offer' })
            if ($offered.Count -ne 1) { continue }
        }
        $applicable.Add($policy)
    }
    return @($applicable.ToArray())
}

function Set-BravePolicyValue {
    param([string]$Name, $Converted)
    if (-not $IsWindows) { throw 'Run this script on the Windows host. No Brave policies were written.' }
    if (-not (Test-Path -LiteralPath $script:BravePolicyKey)) {
        New-Item -Path $script:BravePolicyKey -Force | Out-Null
    }
    $propertyType = if ($Converted.Type -eq 'DWord') { 'DWord' } elseif ($Converted.Type -eq 'String') { 'String' } else {
        throw "Unsupported registry type $($Converted.Type). No further Brave policies were written."
    }
    New-ItemProperty -LiteralPath $script:BravePolicyKey -Name $Name -PropertyType $propertyType -Value $Converted.Data -Force | Out-Null
}

function Invoke-GroundworkBravePolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not $WhatIfPreference) {
        if (-not (Test-HostAppsElevated)) {
            throw 'Open 64-bit PowerShell 7 as Administrator on the Windows host, then rerun with -ApplyBrowserPolicy. No Brave policies were written.'
        }
        if (-not [Environment]::Is64BitProcess) {
            throw 'Open 64-bit PowerShell 7 as Administrator. No Brave policies were written.'
        }
    }
    $spec = Read-GroundworkBraveSpec
    foreach ($policy in @(Get-ApplicableBravePolicies $spec)) {
        $converted = ConvertTo-BraveRegistryValue $policy.value
        $operation = "Set $($policy.name)=$($converted.Label)"
        Write-Output $operation
        if ($PSCmdlet.ShouldProcess($script:BravePolicyKey, $operation)) {
            Set-BravePolicyValue -Name $policy.name -Converted $converted
        }
    }
}

function Test-BraveReleaseCapabilityPath {
    param([string]$Data)
    $normalized = ($Data -replace '/', '\').Trim().TrimEnd('\')
    if ($normalized -match '(?i)Brave-Browser-(Beta|Dev|Nightly)') { return $false }
    $client = '(?i)^Software\\Clients\\StartMenuInternet\\Brave(\.[^\\]+)?\\Capabilities$'
    $product = '(?i)^Software\\BraveSoftware\\Brave-Browser\\Capabilities$'
    return ($normalized -match $client) -or ($normalized -match $product)
}

function Select-BraveRegisteredApplication {
    param($Entries)
    $found = @(foreach ($entry in @($Entries)) { if (Test-BraveReleaseCapabilityPath $entry.Data) { $entry } })
    if ($found.Count -eq 0) {
        throw 'Brave has no RegisteredApplications entry. Install Brave, open it once, then rerun: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser'
    }
    $users = @($found | Where-Object { $_.Scope -eq 'User' })
    $chosen = if ($users.Count -gt 0) { $users } else { @($found | Where-Object { $_.Scope -eq 'Machine' }) }
    if ($chosen.Count -ne 1) {
        $names = @($chosen | ForEach-Object { $_.Name }) -join ', '
        throw "More than one Brave registration is present ($names). No Settings page was opened."
    }
    return $chosen[0]
}

function ConvertTo-BraveDefaultAppsUri {
    param($Entry)
    if ([string]::IsNullOrWhiteSpace([string]$Entry.Name)) { throw 'Brave registration has no value name. No Settings page was opened.' }
    $parameter = switch ($Entry.Scope) {
        'User' { 'registeredAppUser' }
        'Machine' { 'registeredAppMachine' }
        default { throw "Brave registration scope '$($Entry.Scope)' is not User or Machine. No Settings page was opened." }
    }
    $name = [uri]::EscapeDataString([string]$Entry.Name)
    return "ms-settings:defaultapps?$parameter=$name"
}

function Get-BraveRegisteredApplicationEntries {
    if (-not $IsWindows) { return @() }
    $hives = @(
        @{ Scope = 'User'; Path = 'HKCU:\Software\RegisteredApplications' },
        @{ Scope = 'Machine'; Path = 'HKLM:\Software\RegisteredApplications' }
    )
    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($hive in $hives) {
        if (-not (Test-Path -LiteralPath $hive.Path)) { continue }
        $key = Get-Item -LiteralPath $hive.Path
        foreach ($name in @($key.GetValueNames())) {
            if ([string]::IsNullOrWhiteSpace([string]$name)) { continue }
            $data = $key.GetValue($name)
            if ($data -is [Array]) { $data = $data | Select-Object -First 1 }
            $entries.Add([pscustomobject]@{ Name = [string]$name; Scope = $hive.Scope; Data = [string]$data })
        }
    }
    return @($entries.ToArray())
}

function Open-BraveDefaultAppsSettings {
    [CmdletBinding(SupportsShouldProcess)]
    param($Entries)
    if (-not [Environment]::Is64BitProcess) {
        throw 'Open 64-bit PowerShell 7, then rerun: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser. No Settings page was opened.'
    }
    if (-not $IsWindows) { throw 'Run this script on the Windows host, not inside WSL, macOS, or Linux.' }
    if (-not $Entries) { $Entries = @(Get-BraveRegisteredApplicationEntries) }
    $selected = Select-BraveRegisteredApplication $Entries
    $uri = ConvertTo-BraveDefaultAppsUri $selected
    Write-Output $uri
    Write-Output 'In Windows Settings, set Brave as the default browser and confirm. Windows does not let an installer set this.'
    if ($PSCmdlet.ShouldProcess($uri, 'Open Windows Settings on the Brave default-apps page')) {
        Start-Process -FilePath $uri
        $script:BraveSettingsOpened = $true
    }
}

function Get-BraveDefaultStatePath {
    $root = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } elseif ($env:HOME) { Join-Path $env:HOME '.local/state' } else { [System.IO.Path]::GetTempPath() }
    return (Join-Path (Join-Path $root 'Groundwork') 'brave-default.json')
}

function Read-BraveDefaultState {
    # Returns $null when no step has run. An unreadable file is reported as state 'unreadable'
    # so the caller does nothing: a damaged record must not trigger a second Settings page.
    param([string]$Path = (Get-BraveDefaultStatePath))
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $state = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        if ($state.schemaVersion -ne 1 -or [string]::IsNullOrWhiteSpace([string]$state.state)) { throw 'bad shape' }
        return $state
    } catch {
        return [pscustomobject]@{ schemaVersion = 1; state = 'unreadable' }
    }
}

function Write-BraveDefaultState {
    # state is 'opened' (step ran; outcome says whether Brave became the default), 'declined', or 'manual'.
    param([string]$Path = (Get-BraveDefaultStatePath), [string]$State, [string]$Outcome = '')
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    $record = [ordered]@{ schemaVersion = 1; state = $State; outcome = $Outcome; recordedAt = [DateTime]::UtcNow.ToString('o') }
    $temporary = "$Path.tmp"
    ($record | ConvertTo-Json) | Set-Content -LiteralPath $temporary -Encoding utf8
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Get-DefaultBrowserKind {
    # Classifies the http and https handlers. Anything that is not wholly Brave, wholly Edge, or unset is 'other'.
    param([string[]]$ProgIds)
    $ids = @($ProgIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($ids.Count -eq 0) { return 'none' }
    if (@($ids | Where-Object { $_ -notmatch '^BraveHTML' }).Count -eq 0) { return 'brave' }
    if (@($ids | Where-Object { $_ -notin $script:EdgeProgIds }).Count -eq 0) { return 'edge' }
    return 'other'
}

function Get-NonInteractiveReason {
    # Returns $null for an interactive desktop session, else a short reason. RDP is a desktop and counts as interactive.
    param(
        [bool]$UserInteractive = [Environment]::UserInteractive,
        [bool]$InputRedirected = [Console]::IsInputRedirected,
        [bool]$OutputRedirected = [Console]::IsOutputRedirected,
        [bool]$Remoting = ($null -ne $PSSenderInfo),
        [bool]$Ssh = [bool]($env:SSH_CONNECTION -or $env:SSH_CLIENT -or $env:SSH_TTY),
        [bool]$Wsl = [bool]($env:WSL_DISTRO_NAME -or $env:WSL_INTEROP)
    )
    if ($Wsl) { return 'this is WSL, not the Windows desktop' }
    if ($Remoting) { return 'this is a PowerShell remoting session' }
    if ($Ssh) { return 'this is an SSH session' }
    if (-not $UserInteractive) { return 'this session is not interactive' }
    if ($InputRedirected -or $OutputRedirected) { return 'input or output is redirected' }
    return $null
}

function Get-BraveDefaultDecision {
    # Pure decision for the one-time automatic step. Order matters: a record or decline always wins.
    param($State, [string]$DefaultKind, [bool]$CheckPassed, [string]$NonInteractiveReason)
    if ($State) {
        if ($State.state -eq 'declined') { return 'skip-declined' }
        return 'skip-done'
    }
    if (-not $CheckPassed) { return 'skip-check' }
    if ($DefaultKind -eq 'brave') { return 'already-brave' }
    if ($DefaultKind -eq 'other') { return 'offer' }
    if ($NonInteractiveReason) { return 'defer' }
    return 'open'
}

function Get-BraveExecutablePath {
    $keys = @(
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\brave.exe',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\brave.exe'
    )
    foreach ($key in $keys) {
        if (-not (Test-Path -LiteralPath $key)) { continue }
        $value = (Get-Item -LiteralPath $key).GetValue('')
        if ($value -and (Test-Path -LiteralPath $value -PathType Leaf)) { return [string]$value }
    }
    return $null
}

function Get-BraveProductVersion {
    # Reads the exe's file version resource. It never starts Brave, because on Windows the exe
    # ignores the version flag and opens the browser on the person's profile.
    param([string]$ExePath)
    return [string](Get-Item -LiteralPath $ExePath).VersionInfo.ProductVersion
}

function Test-BraveInstallCheck {
    # The check for the automatic default step: winget reported success (the caller only gets here then),
    # the release-channel registration is present, and the exe carries a numeric product version.
    param($Entries, [string]$ExePath, [scriptblock]$VersionReader = { param($Path) Get-BraveProductVersion -ExePath $Path })
    try { $null = Select-BraveRegisteredApplication $Entries } catch { return $false }
    if ([string]::IsNullOrWhiteSpace($ExePath)) { return $false }
    try { $text = [string](& $VersionReader $ExePath) } catch { return $false }
    return ($text.Trim() -match '^\d+\.\d+\.\d+(\.\d+)?$')
}

function Get-BraveDefaultKindFromHost {
    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($protocol in @('http', 'https')) {
        try { foreach ($value in @(Get-WindowsUrlAssociation $protocol @(20))) { $ids.Add($value) } } catch { }
    }
    return Get-DefaultBrowserKind $ids.ToArray()
}

function Invoke-GroundworkBraveDefaultStep {
    # Runs once, after winget reported Brave installed. Windows will not let a program set the default,
    # so "set" means opening Brave's page in Settings. It never writes the registry or works around the default-app protection.
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$StatePath = (Get-BraveDefaultStatePath))
    $state = Read-BraveDefaultState -Path $StatePath
    if ($state) {
        if ($state.state -eq 'unreadable') { Write-Output "Brave default: $StatePath is unreadable, so nothing was changed. Delete that file to let the step run again, or run -DeclineBraveDefault to replace it with a no." }
        if ($state.state -eq 'declined') { Write-Output 'Brave default: you declined earlier, so nothing was changed. To switch yourself: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser' }
        return
    }
    $entries = @(Get-BraveRegisteredApplicationEntries)
    $check = Test-BraveInstallCheck -Entries $entries -ExePath (Get-BraveExecutablePath)
    $kind = Get-BraveDefaultKindFromHost
    $reason = Get-NonInteractiveReason
    $decision = Get-BraveDefaultDecision -State $null -DefaultKind $kind -CheckPassed $check -NonInteractiveReason $reason
    switch ($decision) {
        'skip-check' { Write-Output 'Brave default: Brave is not registered yet or has no readable version. Open Brave once, then rerun: pwsh -File ./install-host-apps.ps1 -RunBraveDefaultStep'; return }
        'already-brave' {
            Write-Output 'Brave is already the default browser.'
            if ($PSCmdlet.ShouldProcess($StatePath, 'Record the Brave default step')) { Write-BraveDefaultState -Path $StatePath -State 'opened' -Outcome 'already-brave' }
            return
        }
        'offer' { Write-Output 'Brave default: your default browser is not Edge, so it was left alone. To switch: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser'; return }
        'defer' { Write-Output "Brave default: deferred because $reason. Rerun in a desktop session: pwsh -File ./install-host-apps.ps1 -RunBraveDefaultStep"; return }
    }
    Write-Output 'Opening Windows Settings once so you can confirm Brave as the default browser. To skip this for good: pwsh -File ./install-host-apps.ps1 -DeclineBraveDefault'
    $script:BraveSettingsOpened = $false
    Open-BraveDefaultAppsSettings -Entries $entries
    if (-not $script:BraveSettingsOpened) { return }
    $outcome = 'not-confirmed'
    for ($waited = 0; $waited -lt 60; $waited += 3) {
        Start-Sleep -Seconds 3
        if ((Get-BraveDefaultKindFromHost) -eq 'brave') { $outcome = 'brave'; break }
    }
    Write-BraveDefaultState -Path $StatePath -State 'opened' -Outcome $outcome
    if ($outcome -eq 'brave') { Write-Output 'Brave is now the default browser. To switch back, pick another browser in Settings > Apps > Default apps.' }
    else { Write-Output 'Brave was not confirmed as the default. This step will not run again; to retry: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser' }
}

function Test-ShouldOfferBraveImport {
    param([string[]]$Association, [bool]$ChromeInstalled)
    if ($ChromeInstalled) { return $true }
    foreach ($value in @($Association)) {
        if ($value -in @('ChromeHTML', 'MSEdgeHTM', 'AppXq0fevzme2pys62n3e0fbqa7peapykr8v', 'Google Chrome', 'Microsoft Edge')) {
            return $true
        }
    }
    return $false
}

function Get-BraveImportNotice {
    param([string[]]$Association, [bool]$ChromeInstalled)
    if (-not (Test-ShouldOfferBraveImport -Association $Association -ChromeInstalled $ChromeInstalled)) { return $null }
    return 'Brave can import bookmarks and history at brave://settings/importData. Nothing was uninstalled.'
}

function Test-GoogleChromeInstalled {
    if (-not $IsWindows) { return $false }
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($root in $roots) {
        foreach ($item in @(Get-ItemProperty -Path $root -ErrorAction SilentlyContinue)) {
            if ($item.DisplayName -eq 'Google Chrome') { return $true }
        }
    }
    return $false
}

function Get-WindowsUrlAssociation {
    param([string]$Protocol, [int[]]$Kinds = @(20, 4))
    if (-not ('GroundworkHostApps.UrlAssociation' -as [type])) {
        Add-Type -TypeDefinition $script:UrlAssociationSource
    }
    $values = [System.Collections.Generic.List[string]]::new()
    foreach ($kind in $Kinds) {
        try {
            $found = [GroundworkHostApps.UrlAssociation]::Lookup($Protocol, $kind)
            if (-not [string]::IsNullOrWhiteSpace($found)) { $values.Add($found) }
        } catch {
            # One failed lookup must not drop the others or the Chrome-installed check.
        }
    }
    return @($values.ToArray())
}

function Get-BraveImportNoticeFromHost {
    if (-not $IsWindows) { return $null }
    $associations = [System.Collections.Generic.List[string]]::new()
    foreach ($protocol in @('http', 'https')) {
        try {
            foreach ($value in @(Get-WindowsUrlAssociation $protocol)) {
                if (-not [string]::IsNullOrWhiteSpace($value)) { $associations.Add($value) }
            }
        } catch {
            # Add-Type or another setup failure skips that protocol only.
        }
    }
    $chromeInstalled = $false
    try { $chromeInstalled = [bool](Test-GoogleChromeInstalled) } catch { $chromeInstalled = $false }
    return Get-BraveImportNotice -Association $associations.ToArray() -ChromeInstalled $chromeInstalled
}

function Get-BraveExtensionNotice {
    param([string]$RepoRoot = $PSScriptRoot)
    $path = Join-Path $RepoRoot 'core/browser/brave.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return 'Brave policies and the extension offer need core/browser/brave.json. Run: git submodule update --init'
    }
    $spec = Read-GroundworkBraveSpec -RepoRoot $RepoRoot
    $offers = @($spec.extensions)
    if ($offers.Count -eq 0) { return $null }
    $urls = [System.Collections.Generic.List[string]]::new()
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($offer in $offers) {
        if ($offer.PSObject.Properties.Name -contains 'forceInstall') {
            throw "Extension '$($offer.name)' asks for a force install. No extension was installed."
        }
        if ($offer.install -ne 'offer') {
            throw "Extension '$($offer.name)' is not an offer. No extension was installed."
        }
        $id = [string]$offer.id
        if ($id -notmatch '^[a-p]{32}$') {
            throw "Extension '$($offer.name)' does not have a Chrome Web Store id. No extension was installed."
        }
        $names.Add([string]$offer.name)
        $urls.Add("https://chromewebstore.google.com/detail/$id")
    }
    $listed = $names -join ', '
    $pages = $urls -join ' '
    return "$listed is offered, not installed. Open $pages in Brave."
}

function Write-BraveHostOffers {
    $import = Get-BraveImportNoticeFromHost
    if ($import) { Write-Output $import }
    $extension = Get-BraveExtensionNotice
    if ($extension) { Write-Output $extension }
}

function Invoke-GroundworkRexHostInstall {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not $IsWindows -and -not $WhatIfPreference) {
        throw 'Run this script on the Windows host, not inside WSL, macOS, or Linux.'
    }
    $sourceTarget = "$($script:RexWingetSourceName) ($($script:RexWingetSourceUrl))"
    $shouldAddSource = $PSCmdlet.ShouldProcess($sourceTarget, 'Add explicit WinGet REST source for Rex')
    $shouldInstallPkg = $PSCmdlet.ShouldProcess($script:RexWingetPackageId, 'Install alpha Rex server via MSI from explicit rex WinGet source')
    if (-not $shouldAddSource -and -not $shouldInstallPkg) {
        return $true
    }
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction Stop
    if ($shouldAddSource) {
        $checkArgs = @('source', 'list', '--name', $script:RexWingetSourceName, '--disable-interactivity')
        $checkProc = Start-Process -FilePath $winget.Source -ArgumentList $checkArgs -PassThru -NoNewWindow -Wait
        $sourceExists = ($checkProc.ExitCode -eq 0)
        $checkProc.Dispose()
        if (-not $sourceExists) {
            $sourceArgs = @(
                'source', 'add',
                '--name', $script:RexWingetSourceName,
                '--arg', $script:RexWingetSourceUrl,
                '--type', 'Microsoft.Rest',
                '--explicit',
                '--accept-source-agreements',
                '--disable-interactivity'
            )
            Write-Output ("Requesting WinGet source '{0}' ({1}); deadline 10 minutes." -f $script:RexWingetSourceName, $script:RexWingetSourceUrl)
            $sourceProc = Start-Process -FilePath $winget.Source -ArgumentList $sourceArgs -PassThru -NoNewWindow
            try {
                if (-not $sourceProc.WaitForExit(600000)) {
                    throw 'Adding the rex WinGet source exceeded its 10-minute deadline.'
                }
                if ($sourceProc.ExitCode -ne 0) {
                    Write-Warning ("WinGet source add for '{0}' exited {1}. Check network and device policy; Rex server was not installed." -f $script:RexWingetSourceName, $sourceProc.ExitCode)
                    return $false
                }
            } finally {
                if (-not $sourceProc.HasExited) {
                    $sourceProc.Kill($true)
                    if (-not $sourceProc.WaitForExit(10000)) { throw 'The owned winget source process could not be confirmed stopped.' }
                }
                $sourceProc.Dispose()
            }
        }
    }
    if ($shouldInstallPkg) {
        $installArgs = @(
            'install',
            '--id', $script:RexWingetPackageId,
            '--exact',
            '--source', $script:RexWingetSourceName,
            '--installer-type', 'msi',
            '--accept-source-agreements',
            '--accept-package-agreements',
            '--disable-interactivity'
        )
        Write-Output ("Requesting {0} (alpha); deadline 10 minutes. Ctrl+C cancels the owned installer process tree." -f $script:RexWingetPackageId)
        $installProc = Start-Process -FilePath $winget.Source -ArgumentList $installArgs -PassThru -NoNewWindow
        try {
            if (-not $installProc.WaitForExit(600000)) {
                throw ("{0} exceeded its 10-minute deadline; installation was not verified." -f $script:RexWingetPackageId)
            }
            if ($installProc.ExitCode -ne 0) {
                Write-Warning ("{0}: winget exited {1}. Check source availability and device policy; this is not verified success." -f $script:RexWingetPackageId, $installProc.ExitCode)
                return $false
            }
            Write-Output 'Rex server (alpha): package command completed. Verify with `rex --version`, configure %AppData%\rex\init.lua (`rex config check`), and run `rex server install --user` or `rex server start`. See docs/rex.md.'
        } finally {
            if (-not $installProc.HasExited) {
                $installProc.Kill($true)
                if (-not $installProc.WaitForExit(10000)) { throw 'The owned installer could not be confirmed stopped.' }
            }
            $installProc.Dispose()
        }
    }
    return $true
}

if ($Help) {
    Write-Output 'Usage: pwsh -File ./install-host-apps.ps1 [-Install [-WhatIf]] [-SetDefaultBrowser [-WhatIf]] [-DeclineBraveDefault] [-RunBraveDefaultStep] [-ApplyBrowserPolicy [-WhatIf]] [-InstallRexServer [-WhatIf]]'
    Write-Output 'Default: show the package plan. -Install requests the newest available official packages and accepts their source/package agreements.'
    Write-Output 'The Brave package id is Brave.Brave from winget. -Install opens Windows Settings on Brave once, after Brave installs and its version is readable, so you can confirm it as the default; it never overrides a later choice, and only offers when the default is not Edge. In a remote or non-interactive session it defers. -SetDefaultBrowser is the manual path. -DeclineBraveDefault records a no and cannot be combined with -SetDefaultBrowser. -RunBraveDefaultStep runs only that one-time step, for a retry. Windows does not let a program set that default.'
    Write-Output '-ApplyBrowserPolicy writes the shared policies from core/browser/brave.json. It needs 64-bit Administrator PowerShell and leaves other values under that key alone.'
    Write-Output '-InstallRexServer is an explicit opt-in for the alpha Windows Rex server (adds the explicit rex WinGet REST source and installs Superlogical.RexServer via MSI). Most Groundwork setups run Rex inside WSL2 instead; see docs/rex.md.'
    Write-Output 'Run on the Windows host with PowerShell 7 and App Installer (winget). Sign-in and device approval remain local.'
    return
}
if (-not $Install -and -not $SetDefaultBrowser -and -not $ApplyBrowserPolicy -and -not $DeclineBraveDefault -and -not $RunBraveDefaultStep -and -not $InstallRexServer) {
    $packages | ForEach-Object { Write-Output ("{0}: {1} ({2})" -f $_.Name, $_.Id, $_.Source) }
    Write-Output 'Plan only. Use -Install after reviewing the packages; -Install -WhatIf previews without running winget.'
    Write-BraveHostOffers
    return
}
if ($DeclineBraveDefault -and $SetDefaultBrowser) {
    throw '-DeclineBraveDefault and -SetDefaultBrowser contradict each other. Pass one. Nothing was changed.'
}
$failed = $false
if ($DeclineBraveDefault) {
    if ($PSCmdlet.ShouldProcess((Get-BraveDefaultStatePath), 'Record that Brave should not be made the default')) {
        Write-BraveDefaultState -State 'declined'
        Write-Output 'Recorded. Brave will not be offered as the default again. -SetDefaultBrowser still works by hand.'
    }
}
if ($Install) {
    if (-not $IsWindows -and -not $WhatIfPreference) {
        throw 'Run this script on the Windows host, not inside WSL, macOS, or Linux.'
    }
    foreach ($package in $packages) {
        if (-not $PSCmdlet.ShouldProcess($package.Name, 'Install or upgrade from its official package source')) { continue }
        $winget = Get-Command winget.exe -CommandType Application -ErrorAction Stop
        $arguments = @('install', '--id', $package.Id, '--exact', '--source', $package.Source,
                       '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity')
        Write-Output ("Requesting {0}; deadline 10 minutes. Ctrl+C cancels the owned installer process tree." -f $package.Name)
        $process = Start-Process -FilePath $winget.Source -ArgumentList $arguments -PassThru -NoNewWindow
        try {
            if (-not $process.WaitForExit(600000)) {
                throw ("{0} exceeded its 10-minute deadline; installation was not verified." -f $package.Name)
            }
            if ($process.ExitCode -ne 0) {
                Write-Warning ("{0}: winget exited {1}. Check package availability, pinning, Store access, and device policy; this is not verified success." -f $package.Name, $process.ExitCode)
                $failed = $true
            } else {
                $check = if ($package.Name -eq 'FreeTube') {
                    'its version (FreeTube has no account)'
                } elseif ($package.Name -eq 'Brave') {
                    'its version (Brave has no account)'
                } else {
                    'its version and sign-in'
                }
                Write-Output ("{0}: package command completed. Open the app and verify {1}." -f $package.Name, $check)
                if ($package.Name -eq 'Brave' -and -not $SetDefaultBrowser) {
                    try { Invoke-GroundworkBraveDefaultStep } catch {
                        Write-Warning ("Brave default step stopped: {0} To retry by hand: pwsh -File ./install-host-apps.ps1 -SetDefaultBrowser" -f $_.Exception.Message)
                    }
                }
            }
        } finally {
            if (-not $process.HasExited) {
                $process.Kill($true)
                if (-not $process.WaitForExit(10000)) { throw 'The owned installer could not be confirmed stopped.' }
            }
            $process.Dispose()
        }
    }
    Write-BraveHostOffers
}
if ($RunBraveDefaultStep -and -not $Install) {
    if (-not $IsWindows -and -not $WhatIfPreference) { throw 'Run this script on the Windows host, not inside WSL, macOS, or Linux.' }
    if ($WhatIfPreference) { Write-Output 'What if: would run the one-time Brave default step.' } else { Invoke-GroundworkBraveDefaultStep }
}
if ($SetDefaultBrowser) {
    $script:BraveSettingsOpened = $false
    Open-BraveDefaultAppsSettings
    if ($script:BraveSettingsOpened) { Write-BraveDefaultState -State 'manual' -Outcome 'settings-opened' }
}
if ($ApplyBrowserPolicy) { Invoke-GroundworkBravePolicy }
if ($InstallRexServer) {
    if (-not (Invoke-GroundworkRexHostInstall)) { $failed = $true }
}
if ($failed) { throw 'One or more requested native apps could not be verified. Successful installations remain installed; repair the reported package and rerun.' }
