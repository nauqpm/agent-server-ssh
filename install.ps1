#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Codex', 'Antigravity', 'All')]
    [string]$Agent = 'All',
    [string]$Destination
)

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'skills\server-ssh'
if (-not (Test-Path -LiteralPath (Join-Path $source 'SKILL.md') -PathType Leaf)) {
    throw 'Skill source not found. Run install.ps1 from a complete checkout.'
}

if ($Destination) {
    $roots = @($Destination)
} else {
    $roots = @()
    if ($Agent -in @('Codex', 'All')) {
        $roots += Join-Path $HOME '.agents\skills'
    }
    if ($Agent -in @('Antigravity', 'All')) {
        $roots += Join-Path $HOME '.gemini\config\skills'
        $roots += Join-Path $HOME '.gemini\antigravity\skills'
    }
}

$targets = @($roots | ForEach-Object { Join-Path $_ 'server-ssh' })
foreach ($target in $targets) {
    if (Test-Path -LiteralPath $target) {
        throw 'A server-ssh installation already exists. Move it aside before installing; no existing installation was overwritten.'
    }
}
foreach ($index in 0..($roots.Count - 1)) {
    New-Item -ItemType Directory -Path $roots[$index] -Force | Out-Null
    Copy-Item -LiteralPath $source -Destination $targets[$index] -Recurse
}
Write-Output ('Installed server-ssh in {0} skill location(s). Start a new agent conversation to load it.' -f $targets.Count)
