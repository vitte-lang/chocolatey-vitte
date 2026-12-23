$ErrorActionPreference = 'Stop'
$markerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte'
$marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
if (-not $marker) {
    Write-Output 'No Chocolatey-owned Vitte files are registered; no pre-modification action is needed.'
    return
}

$expectedRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte'))
if ([IO.Path]::GetFullPath([string]$marker.InstallLocation) -cne $expectedRoot -or
    $marker.InstallSource -cne 'Chocolatey' -or
    -not (Test-Path -LiteralPath (Join-Path $expectedRoot 'uninstall.exe') -PathType Leaf)) {
    throw 'The Chocolatey ownership marker or Vitte uninstaller is invalid; refusing to modify the installation.'
}
