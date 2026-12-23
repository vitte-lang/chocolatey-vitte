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
    Write-Output 'No Chocolatey-owned Vitte files are registered; no pre-modification action is needed.'
    return
}

$expectedRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte'))
if ([IO.Path]::GetFullPath([string]$marker.InstallLocation) -cne $expectedRoot -or $marker.InstallSource -cne 'Chocolatey') {
    throw 'The Chocolatey ownership marker or Vitte uninstaller is invalid; refusing to modify the installation.'
}
if ($marker.FreshRollbackPending -eq 1) {
    Complete-VitteFreshRollback -Marker $marker
    Write-Output 'Completed the interrupted fresh-install rollback.'
    return
}
if ($marker.TransactionState -eq 'upgrade-pending') {
    if (-not (Restore-VitteUpgradeTransaction -Marker $marker)) { throw 'The pending Vitte upgrade transaction could not be recovered.' }
    Write-Output 'Restored the prior Vitte installation after an interrupted upgrade.'
    return
}
if (-not (Test-Path -LiteralPath $expectedRoot -PathType Container)) {
    Remove-VitteOwnedUninstallRegistration -InstallRoot $expectedRoot
    Remove-Item -LiteralPath $markerPath -Recurse -Force
    Write-Output 'Cleared stale Chocolatey ownership and uninstall registrations for the absent Vitte installation.'
    return
}
if (-not (Test-Path -LiteralPath (Join-Path $expectedRoot 'uninstall.exe') -PathType Leaf)) {
    throw 'The Chocolatey ownership marker or Vitte uninstaller is invalid; refusing to modify the installation.'
}
} finally {
    if ($lifecycleMutexAcquired) { $lifecycleMutex.ReleaseMutex() }
    $lifecycleMutex.Dispose()
}
