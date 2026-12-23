$ErrorActionPreference = 'Stop'
$lifecycleMutex = [Threading.Mutex]::new($false, 'Global\VitteChocolateyLifecycle')
$lifecycleMutexAcquired = $false
try {
    try {
        $lifecycleMutexAcquired = $lifecycleMutex.WaitOne([TimeSpan]::FromMinutes(30))
    } catch [Threading.AbandonedMutexException] {
        $lifecycleMutexAcquired = $true
    }
    if (-not $lifecycleMutexAcquired) { throw 'Another Vitte Chocolatey lifecycle operation is still running.' }

$recoveryPath = Join-Path $PSScriptRoot 'vitte-recovery.ps1'
. $recoveryPath
$markerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte'
$marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
if (-not $marker) {
    Write-Output 'No Chocolatey-owned Vitte installation is registered; no files were removed.'
    return
}

$expectedRoot = Get-VitteExpectedInstallRoot
$installRoot = [IO.Path]::GetFullPath([string]$marker.InstallLocation)
if ($installRoot -cne $expectedRoot -or $marker.InstallSource -cne 'Chocolatey') {
    throw 'The Chocolatey ownership marker is invalid; refusing to remove files outside the expected Vitte directory.'
}
if ($marker.FreshRollbackPending -eq 1) {
    Complete-VitteFreshRollback -Marker $marker
    Write-Output 'Completed the interrupted fresh-install rollback.'
    return
}
if ($marker.TransactionState -eq 'upgrade-pending') {
    if (-not (Restore-VitteUpgradeTransaction -Marker $marker)) { throw 'The pending Vitte upgrade transaction could not be recovered.' }
    $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
    if (-not $marker) { throw 'Upgrade recovery did not restore the prior Chocolatey ownership marker.' }
}
if (-not (Test-Path -LiteralPath $installRoot -PathType Container)) {
    Complete-VitteChocolateyUninstall -InstallRoot $installRoot -MarkerPath $markerPath
    Write-Output 'The owned install directory is already absent; removed the stale ownership marker.'
    return
}
$uninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
$registered = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
$pendingReboot = [int]$marker.UninstallPendingReboot -eq 1
if ($marker.InstallSource -cne 'Chocolatey') {
    throw 'The Chocolatey ownership marker does not identify a Chocolatey-managed Vitte installation.'
}
if (-not $pendingReboot -and (-not $registered -or $registered.DisplayName -cne 'Vitte')) {
    throw 'The Chocolatey ownership marker does not match a registered Vitte installation.'
}
$uninstaller = Join-Path $installRoot 'uninstall.exe'
if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
    Complete-VitteChocolateyUninstall -InstallRoot $installRoot -MarkerPath $markerPath
    Write-Output 'The Vitte uninstaller was already removed; cleared owned registration while preserving remaining files.'
    return
}

Set-ItemProperty -LiteralPath $markerPath -Name UninstallStarted -Value 1
$process = Start-Process -FilePath $uninstaller -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
if ($process.ExitCode -eq 3010) {
    Set-ItemProperty -LiteralPath $markerPath -Name UninstallPendingReboot -Value 1
    throw 'Vitte uninstall requires a reboot. The Chocolatey package and ownership marker are retained; rerun choco uninstall after reboot.'
}
if ($process.ExitCode -ne 0) { throw "Vitte uninstaller failed with exit code $($process.ExitCode)." }
if (Test-Path -LiteralPath $uninstaller -PathType Leaf) {
    throw 'The Vitte uninstaller returned success but remains present; the ownership marker was preserved.'
}
Complete-VitteChocolateyUninstall -InstallRoot $installRoot -MarkerPath $markerPath
Write-Output 'Removed the Chocolatey-owned uninstall registration; any remaining user files were preserved.'
} finally {
    if ($lifecycleMutexAcquired) { $lifecycleMutex.ReleaseMutex() }
    $lifecycleMutex.Dispose()
}
