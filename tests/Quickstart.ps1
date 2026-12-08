#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'quickstart.ps1')
$bash = 'C:\Program Files\Git\bin\bash.exe'
if (-not (Test-Path -LiteralPath $bash)) { throw 'Install Git for Windows to run the isolated POSIX shell checks.' }
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('quickstart-tests-' + [guid]::NewGuid().ToString('N'))
$script:checks = 0
$script:cases = 0

function Assert-Quickstart([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checks++
}

function Assert-QuickstartRejected([scriptblock]$Action, [string]$Message) {
    $rejected = $false
    try { & $Action | Out-Null } catch { $rejected = $true }
    Assert-Quickstart $rejected $Message
}

function Invoke-IsolatedShell([string]$Source) {
    $script:cases++
    $homeDirectory = Join-Path $tempRoot ([string]$script:cases)
    New-Item -ItemType Directory -Path $homeDirectory -Force | Out-Null
    $unixHome = '/' + $homeDirectory.Substring(0, 1).ToLowerInvariant() + '/' + $homeDirectory.Substring(3).Replace('\', '/')
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $bash
    $info.Arguments = '--noprofile --norc -s'
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables['HOME'] = $unixHome
    $process = [Diagnostics.Process]::Start($info)
    $process.StandardInput.Write($Source.Replace("`r", ''))
    $process.StandardInput.Close()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    return @{ ExitCode = $process.ExitCode; Output = $stdout; Error = $stderr; Home = $homeDirectory }
}

# Fixtures intercept every privileged/network-changing command. No software is installed.
$fixture = @'
export PATH=/usr/bin:/bin
export FAKE_BIN="$HOME/bin"
mkdir -p "$FAKE_BIN"
export PATH="$FAKE_BIN:$PATH"
function [ {
    if builtin test "${1:-}" = -r && builtin test "${2:-}" = /etc/debian_version; then return 0; fi
    if builtin test "${1:-}" = -d && builtin test "${2:-}" = /sys/class/net/tailscale0; then
        builtin test "$FIXTURE_KERNEL" = true
        return
    fi
    builtin [ "$@"
}
unset TS_USERSPACE TS_TUN
id() { printf '0\n'; }
systemctl() { return 0; }
apt-get() { printf 'TEST_APT\n'; }
FIXTURE_STATE=Running
FIXTURE_RUNSSH=false
FIXTURE_NETWORK=host
FIXTURE_RUNNING=true
FIXTURE_KERNEL=true
FIXTURE_LIST='cid tailscale/tailscale:stable tailscale'
ts_response() {
    case "$1" in
        debug) printf '  "RunSSH": %s,\n' "$FIXTURE_RUNSSH" ;;
        status) printf '{\n  "BackendState": "%s"\n}\n' "$FIXTURE_STATE" ;;
        ip) printf '100.64.0.10\n' ;;
        up) FIXTURE_STATE=Running ;;
        *) return 1 ;;
    esac
}
docker_response() {
    case "$1" in
        ps) printf '%s\n' "$FIXTURE_LIST" ;;
        inspect) case "$3" in *NetworkMode*) printf '%s\n' "$FIXTURE_NETWORK" ;; *Running*) printf '%s\n' "$FIXTURE_RUNNING" ;; *) return 1 ;; esac ;;
        start) FIXTURE_RUNNING=true ;;
        exec) shift 2; if [ "$1" = sh ]; then eval "$3"; else shift; ts_response "$@"; fi ;;
        *) return 1 ;;
    esac
}
sudo() { "$@"; }
'@

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null
    $detect = Get-DebianSetupScript
    $prepare = Get-DebianSetupScript -Prepare
    $native = "`ntailscale() { ts_response `"`$@`"; }`n"
    $docker = "`ndocker() { docker_response `"`$@`"; }`n"

    $result = Invoke-IsolatedShell ($fixture + "`n" + $detect)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.KIND -eq 'missing') 'Missing Tailscale was not detected without installation.'
    Assert-Quickstart ($result.Output -notmatch 'TEST_APT') 'Detection attempted package installation.'

    $result = Invoke-IsolatedShell ($fixture + $native + $detect)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.KIND -eq 'native' -and $report.IP -eq '100.64.0.10') 'Native Debian Tailscale detection failed.'

    $result = Invoke-IsolatedShell ($fixture + $docker + $detect)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.KIND -eq 'docker' -and $report.STATE -eq 'Running') 'CasaOS/Docker detection failed.'
    Assert-Quickstart ($result.Output -notmatch 'TEST_APT') 'Container detection installed a native duplicate.'

    foreach ($setting in @('FIXTURE_NETWORK=bridge', 'FIXTURE_KERNEL=false', 'FIXTURE_RUNSSH=true', "FIXTURE_LIST='one tailscale/tailscale:stable first`ntwo tailscale/tailscale:stable second'")) {
        $result = Invoke-IsolatedShell ($fixture + $docker + "`n$setting`n" + $detect)
        Assert-Quickstart ($result.ExitCode -ne 0) 'Unsafe or ambiguous container configuration was accepted.'
        Assert-Quickstart ($result.Output -notmatch 'TEST_APT') 'Unsupported container configuration caused native installation.'
    }
    $result = Invoke-IsolatedShell ($fixture + $docker + $native + $detect)
    Assert-Quickstart ($result.ExitCode -ne 0) 'Duplicate native/container installations were accepted.'

    $result = Invoke-IsolatedShell ($fixture + "`ndocker() { return 1; }`nsudo() { return 1; }`n" + $detect)
    Assert-Quickstart ($result.ExitCode -ne 0 -and $result.Error -match 'Cannot inspect Docker') 'Inaccessible Docker was mistaken for missing Tailscale.'

    $selected = Get-DebianSetupScript -Container 'second'
    $result = Invoke-IsolatedShell ($fixture + $docker + "`nFIXTURE_LIST='one tailscale/tailscale:stable first`ntwo tailscale/tailscale:stable second'`n" + $selected)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.KIND -eq 'docker') 'Explicit container selection failed.'
    Assert-QuickstartRejected { Get-DebianSetupScript -Container 'bad; command' } 'Unsafe container selection was accepted.'

    $result = Invoke-IsolatedShell ($fixture + $docker + "`nFIXTURE_RUNNING=false`n" + $detect)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.STATE -eq 'ContainerStopped' -and -not $report.IP) 'Stopped container was not reported safely.'
    $result = Invoke-IsolatedShell ($fixture + $docker + "`nFIXTURE_RUNNING=false`nFIXTURE_STATE=NeedsLogin`n" + $prepare)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.STATE -eq 'Running') 'Confirmed preparation did not start/authenticate the existing container.'

    $result = Invoke-IsolatedShell ($fixture + $native + "`nFIXTURE_STATE=NeedsLogin`n" + $prepare)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.STATE -eq 'Running') 'Native Tailscale authentication branch failed.'

    # Only this fixture's installer creates a dummy CLI inside its temporary HOME.
    $installFixture = @'
curl() {
    printf '%s\n' 'cat > "$FAKE_BIN/tailscale" <<'"'"'CLI'"'"'' '#!/bin/sh' 'case "$1" in' 'debug) printf "  \"RunSSH\": false,\n" ;;' 'status) printf "{\n  \"BackendState\": \"Running\"\n}\n" ;;' 'ip) printf "100.64.0.10\n" ;;' '*) exit 1 ;;' 'esac' 'CLI' 'chmod +x "$FAKE_BIN/tailscale"' > "$4"
}
'@
    $result = Invoke-IsolatedShell ($fixture + "`n" + $installFixture + "`n" + $prepare)
    $report = Read-ServerReport ($result.Output -split "`n")
    Assert-Quickstart ($result.ExitCode -eq 0 -and $report.KIND -eq 'native' -and $report.STATE -eq 'Running') 'Missing-Tailscale preparation branch failed.'
    Assert-Quickstart ($result.Output -match 'TEST_APT') 'Missing-Tailscale branch never reached package preparation.'

    Assert-QuickstartRejected { Read-ServerReport @('SERVER_SSH_KIND=docker') } 'An incomplete report was accepted.'
    Assert-QuickstartRejected { Read-ServerReport @('SERVER_SSH_KIND=native', 'SERVER_SSH_STATE=Running', 'SERVER_SSH_IP=not-an-ip') } 'An invalid IP address was accepted.'

    $keyPath = Join-Path $tempRoot 'key directory with spaces\agent_test'
    New-UnattendedKey $keyPath
    Assert-Quickstart ((Test-Path -LiteralPath $keyPath) -and (Test-Path -LiteralPath ($keyPath + '.pub'))) 'Unattended key generation failed with spaces in the path.'
    Assert-QuickstartRejected { New-UnattendedKey $keyPath } 'Existing private key was overwritten.'
    $orphan = Join-Path $tempRoot 'orphan'
    [IO.File]::WriteAllText($orphan + '.pub', 'test')
    Assert-QuickstartRejected { New-UnattendedKey $orphan } 'Orphan public key was overwritten.'

    $publicKey = [IO.File]::ReadAllText($keyPath + '.pub').Trim()
    $enroll = Get-KeyEnrollmentScript $publicKey
    $result = Invoke-IsolatedShell ($enroll + "`n" + $enroll)
    Assert-Quickstart ($result.ExitCode -eq 0) 'Public-key enrollment failed.'
    $authorized = @(Get-Content -LiteralPath (Join-Path $result.Home '.ssh\authorized_keys'))
    Assert-Quickstart ($authorized.Count -eq 1 -and $authorized[0] -eq $publicKey) 'Repeated enrollment duplicated or damaged the authorized key.'
    $restricted = 'restrict ' + $publicKey
    $setupRestricted = "mkdir -p `"`$HOME/.ssh`"; printf '%s\n' $(ConvertTo-ShellLiteral $restricted) > `"`$HOME/.ssh/authorized_keys`"`n"
    $result = Invoke-IsolatedShell ($setupRestricted + $enroll)
    $authorized = @(Get-Content -LiteralPath (Join-Path $result.Home '.ssh\authorized_keys'))
    Assert-Quickstart ($result.ExitCode -eq 0 -and $authorized.Count -eq 1 -and $authorized[0] -eq $restricted) 'Enrollment bypassed restrictions on an existing authorized key.'
    Assert-QuickstartRejected { Get-KeyEnrollmentScript "ssh-ed25519 abc`nother-line" } 'A multiline public-key payload was accepted.'

    $value = "a'b; `"quoted`" `$HOME"
    $source = "printf '%s' $(ConvertTo-ShellLiteral $value)"
    $result = Invoke-IsolatedShell (ConvertTo-RemoteCommand $source)
    Assert-Quickstart ($result.ExitCode -eq 0 -and $result.Output -ceq $value) 'Remote command encoding changed shell metacharacters.'
    $result = Invoke-IsolatedShell (ConvertTo-RemoteCommand 'exit 7')
    Assert-Quickstart ($result.ExitCode -eq 7) 'Encoded remote command lost its exit status.'
    Write-Output ('PASS: {0} quick-start checks across {1} isolated shell cases; no real installations or server changes.' -f $script:checks, $script:cases)
} finally {
    if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force }
}
