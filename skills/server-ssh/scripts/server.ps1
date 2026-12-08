#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Configure')]
    [switch]$Configure,
    [Parameter(Mandatory, ParameterSetName = 'Configure')]
    [string]$ServerHost,
    [Parameter(Mandatory, ParameterSetName = 'Configure')]
    [string]$User,
    [Parameter(Mandatory, ParameterSetName = 'Configure')]
    [string]$KeyPath,
    [Parameter(ParameterSetName = 'Configure')]
    [ValidateRange(1, 65535)]
    [int]$Port = 22,
    [Parameter(ParameterSetName = 'Configure')]
    [switch]$SessionOnly,
    [Parameter(ParameterSetName = 'Run')]
    [ValidateNotNullOrEmpty()]
    [string]$Command = 'whoami; hostname'
)

$ErrorActionPreference = 'Stop'

if ($PSCmdlet.ParameterSetName -eq 'Configure') {
    $settings = @{
        HOME_SERVER_SSH_HOST = $ServerHost
        HOME_SERVER_SSH_USER = $User
        HOME_SERVER_SSH_KEY = $KeyPath
        HOME_SERVER_SSH_PORT = [string]$Port
    }
} else {
    $settings = @{}
    foreach ($name in @('HOME_SERVER_SSH_HOST', 'HOME_SERVER_SSH_USER', 'HOME_SERVER_SSH_KEY', 'HOME_SERVER_SSH_PORT')) {
        $value = [Environment]::GetEnvironmentVariable($name, 'Process')
        if ([string]::IsNullOrWhiteSpace($value)) {
            $value = [Environment]::GetEnvironmentVariable($name, 'User')
        }
        $settings[$name] = $value
    }
    if ([string]::IsNullOrWhiteSpace($settings.HOME_SERVER_SSH_PORT)) {
        $settings.HOME_SERVER_SSH_PORT = '22'
    }
}

foreach ($name in @('HOME_SERVER_SSH_HOST', 'HOME_SERVER_SSH_USER', 'HOME_SERVER_SSH_KEY')) {
    if ([string]::IsNullOrWhiteSpace($settings[$name])) {
        throw "Missing $name. Run the configuration command first."
    }
}
if ($settings.HOME_SERVER_SSH_HOST -notmatch '\A[A-Za-z0-9:.][A-Za-z0-9_.:-]*\z') {
    throw 'HOME_SERVER_SSH_HOST must be a bare IP address or hostname, not a URL or user@host.'
}
if ($settings.HOME_SERVER_SSH_USER -notmatch '\A[A-Za-z_][A-Za-z0-9_.-]*\$?\z') {
    throw 'HOME_SERVER_SSH_USER must be a Unix login name, not an SSH option.'
}
$sshPort = 0
if (-not [int]::TryParse($settings.HOME_SERVER_SSH_PORT, [ref]$sshPort) -or $sshPort -lt 1 -or $sshPort -gt 65535) {
    throw 'HOME_SERVER_SSH_PORT must be an integer from 1 to 65535.'
}
if (-not (Test-Path -LiteralPath $settings.HOME_SERVER_SSH_KEY -PathType Leaf)) {
    throw 'HOME_SERVER_SSH_KEY must point to an existing private-key file, not key contents.'
}
$settings.HOME_SERVER_SSH_KEY = (Get-Item -LiteralPath $settings.HOME_SERVER_SSH_KEY).FullName

if ($PSCmdlet.ParameterSetName -eq 'Configure') {
    if (-not $SessionOnly -and [Environment]::OSVersion.Platform -ne 'Win32NT') {
        throw 'Persistent setup requires Windows. Use -SessionOnly for this process instead.'
    }
    foreach ($name in $settings.Keys) {
        if (-not $SessionOnly) {
            [Environment]::SetEnvironmentVariable($name, $settings[$name], 'User')
        }
        [Environment]::SetEnvironmentVariable($name, $settings[$name], 'Process')
    }
    if ($SessionOnly) {
        Write-Output 'SSH configuration saved for this PowerShell process only.'
    } else {
        Write-Output 'SSH configuration saved to the Windows User environment. Restart existing agent applications.'
    }
    return
}

$sshArguments = @(
    '-n', '-T',
    '-i', $settings.HOME_SERVER_SSH_KEY,
    '-p', [string]$sshPort,
    '-o', 'BatchMode=yes',
    '-o', 'IdentitiesOnly=yes',
    '-o', 'PreferredAuthentications=publickey',
    '-o', 'StrictHostKeyChecking=yes',
    '-o', 'ConnectTimeout=10',
    '-o', 'ServerAliveInterval=30',
    '-o', 'ServerAliveCountMax=3',
    '-l', $settings.HOME_SERVER_SSH_USER,
    $settings.HOME_SERVER_SSH_HOST,
    $Command
)
& ssh @sshArguments
exit $LASTEXITCODE
