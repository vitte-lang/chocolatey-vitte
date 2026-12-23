$ErrorActionPreference = 'Stop'
$markerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte'
$marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
if (-not $marker) {
    Write-Output 'No Chocolatey-owned Vitte installation is registered; no files were removed.'
    return
}

$expectedRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte'))
$installRoot = [IO.Path]::GetFullPath([string]$marker.InstallLocation)
if ($installRoot -cne $expectedRoot -or -not (Test-Path -LiteralPath $installRoot -PathType Container)) {
    throw 'The Chocolatey ownership marker is invalid; refusing to remove files outside the expected Vitte directory.'
}
$uninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
$registered = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
if ($marker.InstallSource -cne 'Chocolatey' -or -not $registered -or $registered.DisplayName -cne 'Vitte') {
    throw 'The Chocolatey ownership marker does not match a registered Vitte installation.'
}
$uninstaller = Join-Path $installRoot 'uninstall.exe'
if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
    throw 'The Vitte uninstaller is missing; the ownership marker was preserved.'
}

$process = Start-Process -FilePath $uninstaller -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
if ($process.ExitCode -notin @(0, 3010)) { throw "Vitte uninstaller failed with exit code $($process.ExitCode)." }
if (Test-Path -LiteralPath $installRoot) { throw 'Vitte files remain after uninstall; the ownership marker was preserved.' }
Remove-Item -LiteralPath $markerPath -Force
