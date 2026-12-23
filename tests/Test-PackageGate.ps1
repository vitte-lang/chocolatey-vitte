$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $root 'scripts\test.ps1')

$installScript = Join-Path $root 'package\tools\chocolateyinstall.ps1'
$content = Get-Content -LiteralPath $installScript -Raw
if ($content -notmatch 'vitte-release\.json' -or $content -notmatch 'throw') {
    throw 'The candidate package must fail explicitly until a validated Windows payload is available.'
}

Write-Output 'Package publication and installation remain blocked until native Windows evidence is supplied.'
