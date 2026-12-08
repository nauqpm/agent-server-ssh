#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$serverScript = Join-Path $root 'skills\server-ssh\scripts\server.ps1'
$installer = Join-Path $root 'install.ps1'
$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ('server-ssh-tests-' + [guid]::NewGuid().ToString('N'))
$names = @('HOME_SERVER_SSH_HOST', 'HOME_SERVER_SSH_USER', 'HOME_SERVER_SSH_KEY', 'HOME_SERVER_SSH_PORT')
$savedProcess = @{}
$savedUser = @{}
foreach ($name in $names) {
    $savedProcess[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    $savedUser[$name] = [Environment]::GetEnvironmentVariable($name, 'User')
}
$script:checks = 0

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checks++
}

function Assert-Rejected([scriptblock]$Action, [string]$Message) {
    $rejected = $false
    try { & $Action | Out-Null } catch { $rejected = $true }
    Assert-True $rejected $Message
}

function Invoke-Setup([hashtable]$Changes) {
    $parameters = $valid.Clone()
    foreach ($name in $Changes.Keys) { $parameters[$name] = $Changes[$name] }
    & $serverScript @parameters
}

try {
    New-Item -ItemType Directory -Path $tempRoot | Out-Null
    $keyDirectory = Join-Path $tempRoot 'path with spaces'
    New-Item -ItemType Directory -Path $keyDirectory | Out-Null
    $key = Join-Path $keyDirectory 'dummy-file'
    [IO.File]::WriteAllText($key, 'Not an SSH key. Used only for path validation.')
    $valid = @{ Configure = $true; ServerHost = 'server.example.invalid'; User = 'serveruser'; KeyPath = $key; SessionOnly = $true }

    $output = @(& $serverScript @valid)
    Assert-True ($env:HOME_SERVER_SSH_HOST -eq $valid.ServerHost) 'Host was not applied to this process.'
    Assert-True ($env:HOME_SERVER_SSH_USER -eq $valid.User) 'Login was not applied to this process.'
    Assert-True ($env:HOME_SERVER_SSH_KEY -eq (Get-Item -LiteralPath $key).FullName) 'A key path containing spaces was not resolved.'
    Assert-True ($env:HOME_SERVER_SSH_PORT -eq '22') 'Default SSH port is incorrect.'
    Assert-True (($output -join "`n") -notmatch [regex]::Escape($valid.ServerHost)) 'Setup output exposed the host.'
    Assert-True (($output -join "`n") -notmatch [regex]::Escape($key)) 'Setup output exposed the key path.'

    foreach ($badHost in @('-oProxyCommand=anything', 'user@server', 'https://server', 'server name', "server`nother")) {
        Assert-Rejected { Invoke-Setup @{ ServerHost = $badHost } } 'An invalid host was accepted.'
    }
    foreach ($badUser in @('-root', 'user name', "user`nother")) {
        Assert-Rejected { Invoke-Setup @{ User = $badUser } } 'An invalid login was accepted.'
    }
    Assert-Rejected { Invoke-Setup @{ ServerHost = ' ' } } 'A blank required setting was accepted.'
    Assert-Rejected { Invoke-Setup @{ KeyPath = (Join-Path $tempRoot 'absent') } } 'A missing key file was accepted.'
    Assert-Rejected { Invoke-Setup @{ KeyPath = $keyDirectory } } 'A directory was accepted as a private-key file.'
    Assert-Rejected { Invoke-Setup @{ Port = 0 } } 'Port zero was accepted.'
    Assert-Rejected { Invoke-Setup @{ Port = 65536 } } 'An out-of-range port was accepted.'
    foreach ($portNumber in @(1, 65535)) {
        Invoke-Setup @{ Port = $portNumber } | Out-Null
        Assert-True ($env:HOME_SERVER_SSH_PORT -eq [string]$portNumber) 'A valid port boundary was rejected.'
    }
    Invoke-Setup @{ ServerHost = '::1' } | Out-Null
    Assert-True ($env:HOME_SERVER_SSH_HOST -eq '::1') 'An IPv6 address was rejected.'

    foreach ($file in Get-ChildItem -LiteralPath $root -Filter '*.ps1' -Recurse -File) {
        $tokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
        Assert-True ($parseErrors.Count -eq 0) ('PowerShell parse failed: ' + $file.Name)
    }

    $destination = Join-Path $tempRoot 'installed skills'
    & $installer -Destination $destination | Out-Null
    $installedScript = Join-Path $destination 'server-ssh\scripts\server.ps1'
    Assert-True (Test-Path -LiteralPath (Join-Path $destination 'server-ssh\SKILL.md')) 'Skill was not installed.'
    Assert-True ((Get-FileHash -LiteralPath $installedScript).Hash -eq (Get-FileHash -LiteralPath $serverScript).Hash) 'Bundled script changed during installation.'
    Assert-Rejected { & $installer -Destination $destination } 'Installer overwrote an existing installation.'
    Assert-True ((Get-FileHash -LiteralPath $installedScript).Hash -eq (Get-FileHash -LiteralPath $serverScript).Hash) 'Rejected installation damaged the existing script.'
    & $installedScript @valid | Out-Null
    Assert-True ($env:HOME_SERVER_SSH_HOST -eq $valid.ServerHost) 'Installed setup script did not work independently.'

    $readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    Assert-True ($readme -notmatch '(?i)\bomp\b') 'README includes an excluded product name.'
    $ignoredFiles = @('.env', '.env.production', '.ssh/private', 'keys/private', 'secrets/token', 'private.pem', 'private.key', 'private.ppk', 'id_ed25519', 'agent_ed25519', 'agent.pub')
    $ignored = @(& git -C $root check-ignore --no-index -- @ignoredFiles)
    if ($LASTEXITCODE -ne 0) { throw 'Git ignore check failed.' }
    foreach ($path in $ignoredFiles) {
        Assert-True ($ignored -contains $path) 'A common secret path is not ignored.'
    }
    foreach ($name in $names) {
        Assert-True ([Environment]::GetEnvironmentVariable($name, 'User') -ceq $savedUser[$name]) 'Tests changed persistent User settings.'
    }
    Write-Output ('PASS: {0} isolated checks; no server connection or persistent settings changed.' -f $script:checks)
} finally {
    foreach ($name in $names) {
        [Environment]::SetEnvironmentVariable($name, $savedProcess[$name], 'Process')
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
