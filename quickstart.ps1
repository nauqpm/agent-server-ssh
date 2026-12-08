#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$ServerHost,
    [string]$User,
    [string]$KeyPath,
    [ValidateRange(1, 65535)][int]$Port = 22,
    [string]$TailscaleContainer,
    [ValidateSet('All', 'Codex', 'Antigravity', 'None')][string]$Agent = 'All',
    [switch]$CheckOnly,
    [switch]$PrintDebianSetup
)

function Get-SavedSetting([string]$Name) {
    $value = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if ([string]::IsNullOrWhiteSpace($value)) { $value = [Environment]::GetEnvironmentVariable($Name, 'User') }
    return $value
}

function Confirm-Setup([string]$Message) {
    if ((Read-Host ($Message + ' [y/N]')) -notmatch '\A[yY]([eE][sS])?\z') { throw 'Setup cancelled. No further steps were run.' }
}

function ConvertTo-ShellLiteral([string]$Value) {
    return "'" + $Value.Replace("'", "'""'""'") + "'"
}

function ConvertTo-RemoteCommand([string]$Script) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script.Replace("`r", '')))
    return "printf %s $encoded | base64 -d | sh"
}

function Get-DebianSetupScript([switch]$Prepare, [string]$Container) {
    if ($Container -and $Container -notmatch '\A[A-Za-z0-9][A-Za-z0-9_.-]*\z') { throw 'Invalid Docker container name or ID.' }
    $mode = if ($Prepare) { 'prepare' } else { 'detect' }
    $header = "mode=$mode`ncontainer_hint=$(ConvertTo-ShellLiteral $Container)`n"
    return $header + @'
set -eu
fail() { printf '%s\n' "$*" >&2; exit 1; }
as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
docker_root=0
dc() { if [ "$docker_root" = 1 ]; then sudo docker "$@"; else docker "$@"; fi; }
kind=missing
container=
native=0
command -v tailscale >/dev/null 2>&1 && native=1
if command -v docker >/dev/null 2>&1; then
    if listing=$(docker ps -a --format '{{.ID}} {{.Image}} {{.Names}}' 2>/dev/null); then
        :
    elif listing=$(sudo -n docker ps -a --format '{{.ID}} {{.Image}} {{.Names}}' 2>/dev/null); then
        docker_root=1
    elif [ "$mode" = prepare ]; then
        listing=$(sudo docker ps -a --format '{{.ID}} {{.Image}} {{.Names}}') || fail 'Cannot inspect Docker. Refusing to install a duplicate Tailscale instance.'
        docker_root=1
    else
        fail 'Cannot inspect Docker. Grant this session Docker access or run the printed console setup. No native Tailscale installation was attempted.'
    fi
    if [ -n "$container_hint" ]; then
        containers=$(printf '%s\n' "$listing" | awk -v hint="$container_hint" '$1 == hint || $3 == hint {print $1}')
        [ -n "$containers" ] || fail 'The selected Tailscale container was not found.'
    else
        containers=$(printf '%s\n' "$listing" | awk '$2 ~ /(^|\/)tailscale([:@]|$)/ || $3 ~ /(^|[-_])tailscale([-_]|$)/ {print $1}')
    fi
    count=$(printf '%s\n' "$containers" | sed '/^$/d' | wc -l)
    [ "$count" -le 1 ] || fail 'Multiple Tailscale containers found. Rerun with -TailscaleContainer NAME.'
    if [ "$count" = 1 ]; then
        container=$containers
        [ "$native" = 0 ] || fail 'Both native and container Tailscale exist. Resolve the duplicate installation before continuing.'
        kind=docker
    fi
elif [ -n "$container_hint" ]; then
    fail 'A container was selected, but Docker is not installed.'
fi
[ "$native" = 0 ] || kind=native

if [ "$mode" = prepare ]; then
    [ -r /etc/debian_version ] || fail 'Automatic server preparation supports Debian only.'
    if [ ! -x /usr/sbin/sshd ]; then
        as_root apt-get update
        as_root apt-get install -y openssh-server
        as_root systemctl enable --now ssh
    elif ! systemctl is-active --quiet ssh; then
        as_root systemctl start ssh
    fi
    if [ "$kind" = missing ]; then
        as_root apt-get update
        as_root apt-get install -y ca-certificates curl
        installer=$(mktemp)
        trap 'rm -f "$installer"' EXIT HUP INT TERM
        curl -fsSL https://tailscale.com/install.sh -o "$installer"
        as_root sh "$installer"
        kind=native
    fi
    if [ "$kind" = native ]; then
        systemctl is-active --quiet tailscaled || as_root systemctl start tailscaled
    fi
fi

if [ "$kind" = missing ]; then
    printf 'SERVER_SSH_KIND=missing\nSERVER_SSH_STATE=NotInstalled\n'
    exit 0
fi
if [ "$kind" = docker ]; then
    network=$(dc inspect --format '{{.HostConfig.NetworkMode}}' "$container")
    [ "$network" = host ] || fail 'The Tailscale container does not use host networking. Configure it in CasaOS/Docker before continuing; do not install a duplicate host daemon.'
    running=$(dc inspect --format '{{.State.Running}}' "$container")
    if [ "$running" != true ]; then
        if [ "$mode" = prepare ]; then
            dc start "$container" >/dev/null
        else
            printf 'SERVER_SSH_KIND=docker\nSERVER_SSH_STATE=ContainerStopped\n'
            exit 0
        fi
    fi
    dc exec "$container" sh -c '[ -d "/sys/class/net/${TS_TUN:-tailscale0}" ]' || fail 'No live Tailscale kernel interface was found. Review kernel networking (/dev/net/tun and NET_ADMIN) in the existing CasaOS container; it was not redeployed.'
fi
ts() { if [ "$kind" = docker ]; then dc exec "$container" tailscale "$@"; else tailscale "$@"; fi; }
run_ssh=$(ts debug prefs 2>/dev/null | sed -n 's/^[[:space:]]*"RunSSH":[[:space:]]*\(true\|false\).*/\1/p' || true)
[ "$run_ssh" != true ] || fail 'Tailscale SSH is enabled. Review that authentication mode before using this OpenSSH wizard; no SSH settings were changed.'
state=$(ts status --json 2>/dev/null | sed -n 's/^[[:space:]]*"BackendState":[[:space:]]*"\([^"]*\)".*/\1/p' || true)
if [ "$mode" = prepare ] && [ "$state" != Running ]; then
    printf '%s\n' 'Authenticate using the Tailscale URL below. Approve the device in your tailnet if required.'
    if [ "$kind" = docker ]; then ts up --timeout=120s; else as_root tailscale up --timeout=120s; fi
    state=$(ts status --json | sed -n 's/^[[:space:]]*"BackendState":[[:space:]]*"\([^"]*\)".*/\1/p')
fi
printf 'SERVER_SSH_KIND=%s\nSERVER_SSH_STATE=%s\n' "$kind" "${state:-Unavailable}"
if [ "$state" = Running ]; then
    ip=$(ts ip -4)
    [ -n "$ip" ] || fail 'No Tailscale IPv4 address is available.'
    printf 'SERVER_SSH_IP=%s\n' "$ip"
fi
'@
}

function Read-ServerReport([string[]]$Lines) {
    $report = @{}
    foreach ($line in $Lines) {
        if ($line -match '\ASERVER_SSH_(KIND|STATE|IP)=(.*)\z') { $report[$Matches[1]] = $Matches[2].Trim() }
    }
    if ($report.KIND -notin @('missing', 'native', 'docker') -or -not $report.STATE) { throw 'The server did not return a complete setup report.' }
    if ($report.IP) {
        $address = $null
        if (-not [Net.IPAddress]::TryParse($report.IP, [ref]$address) -or $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) { throw 'Invalid server Tailscale IPv4 address.' }
    }
    return $report
}

function Get-KeyEnrollmentScript([string]$PublicKey) {
    $PublicKey = $PublicKey.Trim()
    if ($PublicKey -notmatch '\A(?:ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp\d+) ([A-Za-z0-9+/]+={0,3})(?: [^\r\n]*)?\z') { throw 'The public-key file is not a supported, single-line SSH public key.' }
    $blob = $Matches[1]
    return "public_key=$(ConvertTo-ShellLiteral $PublicKey)`nkey_blob=$(ConvertTo-ShellLiteral $blob)`n" + @'
set -eu
umask 077
mkdir -p "$HOME/.ssh"
touch "$HOME/.ssh/authorized_keys"
chmod 700 "$HOME/.ssh"
chmod 600 "$HOME/.ssh/authorized_keys"
if ! awk -v blob="$key_blob" '{for (i=1;i<=NF;i++) if ($i==blob) found=1} END {exit !found}' "$HOME/.ssh/authorized_keys"; then
    printf '%s\n' "$public_key" >> "$HOME/.ssh/authorized_keys"
fi
'@
}

function New-UnattendedKey([string]$Path) {
    if (Test-Path -LiteralPath $Path) { throw 'The private-key path already exists; it will not be overwritten.' }
    if (Test-Path -LiteralPath ($Path + '.pub')) { throw 'An orphan public-key file exists; choose a different key path.' }
    $Path = [IO.Path]::GetFullPath($Path)
    New-Item -ItemType Directory -Path (Split-Path $Path -Parent) -Force | Out-Null
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = (Get-Command ssh-keygen -ErrorAction Stop).Source
    $info.Arguments = '-q -t ed25519 -f "' + $Path + '" -C agent-server-ssh -N ""'
    $info.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($info)
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw 'SSH key generation failed.' }
}

function Get-TailscaleClient {
    $command = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $path = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $path) { return $path }
    return $null
}

function Ensure-WindowsClients([switch]$ReadOnly) {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue) -or -not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        if ($ReadOnly) { throw 'OpenSSH Client is missing.' }
        Confirm-Setup 'Install the Windows OpenSSH Client capability? Windows will request administrator permission.'
        $process = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList '-NoProfile -Command "try { Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0 -ErrorAction Stop | Out-Null } catch { exit 1 }"'
        if ($process.ExitCode -ne 0) { throw 'OpenSSH installation failed.' }
        $env:Path += ';' + (Join-Path $env:WINDIR 'System32\OpenSSH')
        if (-not (Get-Command ssh -ErrorAction SilentlyContinue) -or -not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) { throw 'OpenSSH is not available yet. Restart PowerShell and rerun the wizard.' }
    }
    $client = Get-TailscaleClient
    if (-not $client) {
        if ($ReadOnly) { throw 'The Windows Tailscale client is missing.' }
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'Install Tailscale from https://tailscale.com/download/windows, then rerun. Windows Package Manager (winget) was not found.' }
        Confirm-Setup 'Install the official Tailscale Windows package using winget? This may request administrator permission.'
        & winget install --id Tailscale.Tailscale --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) { throw 'Tailscale installation failed. Complete installation manually and rerun.' }
        $client = Get-TailscaleClient
        if (-not $client) { throw 'Tailscale is not available yet. Restart PowerShell and rerun.' }
    }
    $status = @(& $client status --json) -join "`n"
    if (-not $status) { throw 'Cannot read the Windows Tailscale state. Open the Tailscale application and check its service.' }
    if (($status | ConvertFrom-Json).BackendState -ne 'Running') {
        if ($ReadOnly) { throw 'Windows Tailscale is not connected.' }
        Confirm-Setup 'Connect Windows to Tailscale? Complete the browser login and any device approval.'
        & $client up --timeout=120s
        if ($LASTEXITCODE -ne 0) { throw 'Tailscale login did not finish. Complete login/device approval and rerun; existing custom preferences are not reset.' }
        $status = @(& $client status --json) -join "`n"
        if (($status | ConvertFrom-Json).BackendState -ne 'Running') { throw 'Windows Tailscale is not ready. Check device approval and rerun.' }
    }
}

function Install-QuickstartSkill([string]$Selection) {
    if ($Selection -eq 'None') { return }
    $roots = @()
    if ($Selection -in @('All', 'Codex')) { $roots += Join-Path $HOME '.agents\skills' }
    if ($Selection -in @('All', 'Antigravity')) { $roots += Join-Path $HOME '.gemini\config\skills'; $roots += Join-Path $HOME '.gemini\antigravity\skills' }
    $source = Join-Path $PSScriptRoot 'skills\server-ssh'
    foreach ($root in $roots) {
        $target = Join-Path $root 'server-ssh'
        if (Test-Path -LiteralPath $target) {
            foreach ($relative in @('SKILL.md', 'scripts\server.ps1')) {
                $existing = Join-Path $target $relative
                if (-not (Test-Path -LiteralPath $existing) -or (Get-FileHash -LiteralPath $existing).Hash -ne (Get-FileHash -LiteralPath (Join-Path $source $relative)).Hash) { throw 'A different server-ssh skill already exists. Move it aside before rerunning, or use -Agent None. It was not overwritten.' }
            }
        } else {
            & (Join-Path $PSScriptRoot 'install.ps1') -Destination $root | Out-Host
        }
    }
}

# Dot-sourcing exposes helpers for isolated tests without running the wizard.
if ($MyInvocation.InvocationName -eq '.') { return }
$ErrorActionPreference = 'Stop'
if ($PrintDebianSetup) { Get-DebianSetupScript -Prepare -Container $TailscaleContainer; return }
if ([Environment]::OSVersion.Platform -ne 'Win32NT') { throw 'Run this wizard in Windows PowerShell. Use -PrintDebianSetup to obtain the Debian console commands.' }

if (-not $ServerHost) { $ServerHost = Get-SavedSetting 'HOME_SERVER_SSH_HOST' }
if (-not $User) { $User = Get-SavedSetting 'HOME_SERVER_SSH_USER' }
if (-not $KeyPath) { $KeyPath = Get-SavedSetting 'HOME_SERVER_SSH_KEY' }
if (-not $PSBoundParameters.ContainsKey('Port')) {
    $savedPort = Get-SavedSetting 'HOME_SERVER_SSH_PORT'
    if ($savedPort) {
        $parsedPort = 0
        if (-not [int]::TryParse($savedPort, [ref]$parsedPort) -or $parsedPort -lt 1 -or $parsedPort -gt 65535) { throw 'Invalid saved SSH port.' }
        $Port = $parsedPort
    }
}
if (-not $ServerHost -and -not $CheckOnly) {
    $ServerHost = Read-Host 'Currently reachable server SSH address (LAN IP, hostname, or Tailscale IP). Leave blank if SSH is not available yet'
    if (-not $ServerHost) {
        Write-Host 'Run the following in a trusted Debian console (normal user with sudo, or root), authenticate Tailscale, then rerun this wizard with the reported IP:'
        Get-DebianSetupScript -Prepare -Container $TailscaleContainer
        return
    }
}
if (-not $User -and -not $CheckOnly) { $User = Read-Host 'Debian login name (the existing non-root account you want agents to use)' }
if ($ServerHost -notmatch '\A[A-Za-z0-9:.][A-Za-z0-9_.:-]*\z' -or $User -notmatch '\A[A-Za-z_][A-Za-z0-9_.-]*\$?\z') { throw 'Provide a bare server IP/hostname and a valid Unix login name.' }
if (-not $KeyPath) {
    if ($CheckOnly) { throw 'Configure an existing SSH key before using -CheckOnly.' }
    $KeyPath = Join-Path $HOME '.ssh\agent_server'
}
$KeyPath = [IO.Path]::GetFullPath($KeyPath)
if ($CheckOnly -and -not (Test-Path -LiteralPath $KeyPath -PathType Leaf)) { throw 'The configured private-key file is missing.' }
Ensure-WindowsClients -ReadOnly:$CheckOnly

$sshOptions = @('-p', [string]$Port, '-i', $KeyPath, '-l', $User, '-o', 'ConnectTimeout=10', '-o', 'IdentitiesOnly=yes')
if ($CheckOnly) {
    $sshOptions += @('-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes')
} else {
    if (-not (Test-Path -LiteralPath $KeyPath)) {
        Confirm-Setup 'Create a dedicated Ed25519 key without a passphrase? Keep its private file protected; existing files are never overwritten.'
        New-UnattendedKey $KeyPath
    }
    if (-not (Test-Path -LiteralPath ($KeyPath + '.pub') -PathType Leaf)) { throw 'The matching .pub file is missing. Restore it or choose a different dedicated key path; the private key was not changed.' }
    $sshOptions += @('-o', 'StrictHostKeyChecking=ask')
    Write-Host 'Verify any SSH fingerprint through a trusted server console before accepting it. Initial enrollment may request your existing server password.'
    Confirm-Setup 'Enroll this public key on the selected server account? This preserves other authorized keys.'
    $enroll = Get-KeyEnrollmentScript ([IO.File]::ReadAllText($KeyPath + '.pub'))
    & ssh @sshOptions $ServerHost (ConvertTo-RemoteCommand $enroll)
    if ($LASTEXITCODE -ne 0) { throw 'Public-key enrollment failed. No connection settings were saved.' }
    $sshOptions += @('-o', 'BatchMode=yes')
}

$probe = ConvertTo-RemoteCommand (Get-DebianSetupScript -Container $TailscaleContainer)
$lines = @(& ssh @sshOptions $ServerHost $probe)
if ($LASTEXITCODE -ne 0) { throw 'Server detection failed. Resolve the reported condition; no server packages or saved settings were changed by detection. For Docker permissions, use -PrintDebianSetup at the server console.' }
$report = Read-ServerReport $lines
Write-Host ('Server Tailscale installation: {0}; state: {1}.' -f $report.KIND, $report.STATE)
if ($report.KIND -eq 'missing' -or $report.STATE -ne 'Running') {
    if ($CheckOnly) { throw 'The server Tailscale connection is not ready. Check-only mode made no changes.' }
    Confirm-Setup 'Prepare Debian OpenSSH/Tailscale, install missing native packages or start the existing container, and authenticate if needed? sudo may request your password.'
    & ssh -tt @sshOptions $ServerHost (ConvertTo-RemoteCommand (Get-DebianSetupScript -Prepare -Container $TailscaleContainer))
    if ($LASTEXITCODE -ne 0) { throw 'Server preparation did not finish. Complete authentication/device approval or fix the reported condition, then rerun.' }
    $lines = @(& ssh @sshOptions $ServerHost $probe)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot verify the prepared server.' }
    $report = Read-ServerReport $lines
}
if ($report.STATE -ne 'Running' -or -not $report.IP) { throw 'The server is not connected with a Tailscale IPv4 address. No settings were saved.' }
if ($CheckOnly) {
    & ssh @sshOptions $report.IP 'whoami; hostname'
    if ($LASTEXITCODE -ne 0) { throw 'SSH over the discovered Tailscale IP failed. Check ACLs, firewall, host-key trust, and container networking.' }
    Write-Output 'PASS: Windows Tailscale, server detection, and key-only SSH over the server Tailscale IP. No settings changed.'
    return
}

Write-Host 'Testing the discovered Tailscale IP. A new address may require verifying the same server fingerprint again; password fallback is disabled.'
# BatchMode must be off for the first host-key confirmation, but only public-key authentication is allowed.
& ssh -p $Port -i $KeyPath -l $User -o IdentitiesOnly=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=ask -o ConnectTimeout=10 $report.IP 'true'
if ($LASTEXITCODE -ne 0) { throw 'SSH over the Tailscale IP failed. No settings were saved.' }
$runtime = Join-Path $PSScriptRoot 'skills\server-ssh\scripts\server.ps1'
$config = @{ Configure = $true; ServerHost = $report.IP; User = $User; KeyPath = $KeyPath; Port = $Port }
& $runtime @config -SessionOnly | Out-Null
& $runtime -Command 'whoami; hostname'
if ($LASTEXITCODE -ne 0) { throw 'Unattended SSH verification failed. No persistent settings were saved.' }
& $runtime @config | Out-Host
Install-QuickstartSkill $Agent
Write-Output 'Setup complete. Connection settings are saved locally. Restart existing agent apps and start a new conversation.'
