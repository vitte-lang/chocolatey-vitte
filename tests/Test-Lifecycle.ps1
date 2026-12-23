$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $root 'package\tools\vitte-recovery.ps1')
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('vitte-lifecycle-test-' + [Guid]::NewGuid().ToString('N'))
$registrySuffix = [Guid]::NewGuid().ToString('N')
$registryBase = "Software\VitteChocolateyTests\$registrySuffix"
$registryRoot = "HKCU:\Software\VitteChocolateyTests\$registrySuffix"
$markerPath = "HKCU:\$registryBase\Marker"
$uninstallPath = "HKCU:\$registryBase\Uninstall"
$markerRegPath = "HKCU\$registryBase\Marker"
$uninstallRegPath = "HKCU\$registryBase\Uninstall"
$backupRoot = $null

function Assert-Lifecycle {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

try {
    New-Item -ItemType Directory -Path $temporary -Force | Out-Null
    $installRoot = Join-Path $temporary 'Vitte'
    $backupRoot = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-upgrade-' + [Guid]::NewGuid().ToString('N'))
    $backupInstallRoot = Join-Path $backupRoot 'Vitte'
    New-Item -ItemType Directory -Path $backupInstallRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $backupInstallRoot 'old-install.txt'), 'original')
    [IO.File]::WriteAllText((Join-Path $installRoot 'partial-install.txt'), 'partial')
    [IO.File]::WriteAllText((Join-Path $installRoot 'uninstall.exe'), 'must not be launched from a partial tree')

    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $installRoot
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    Set-ItemProperty -LiteralPath $markerPath -Name SourceVersion -Value '1.0'
    Set-ItemProperty -LiteralPath $markerPath -Name PackageVersion -Value '1.0.0'
    Set-ItemProperty -LiteralPath $markerPath -Name SourceRevision -Value ('a' * 40)
    New-Item -Path $uninstallPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $uninstallPath -Name DisplayName -Value 'Vitte'
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value $installRoot
    Set-ItemProperty -LiteralPath $uninstallPath -Name UninstallString -Value (Join-Path $installRoot 'uninstall.exe')

    $markerBackup = Join-Path $backupRoot 'marker.reg'
    $uninstallBackup = Join-Path $backupRoot 'uninstall.reg'
    $reg = Get-Command 'reg.exe' -ErrorAction Stop
    & $reg.Source 'export' $markerRegPath $markerBackup '/y' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not export the test ownership marker.' }
    & $reg.Source 'export' $uninstallRegPath $uninstallBackup '/y' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not export the test uninstall registration.' }
    Set-ItemProperty -LiteralPath $markerPath -Name TransactionState -Value 'upgrade-pending'
    Set-ItemProperty -LiteralPath $markerPath -Name RollbackLocation -Value $backupRoot
    Set-ItemProperty -LiteralPath $markerPath -Name TargetPackageVersion -Value '2.0.0'

    $pending = Get-ItemProperty -LiteralPath $markerPath
    $restored = Restore-VitteUpgradeTransaction -Marker $pending -InstallRoot $installRoot `
        -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition $restored -Message 'The upgrade recovery did not report success.'
    Assert-Lifecycle -Condition ((Get-Content -LiteralPath (Join-Path $installRoot 'old-install.txt') -Raw) -ceq 'original') -Message 'The upgrade recovery did not restore the saved installation.'
    Assert-Lifecycle -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot 'partial-install.txt'))) -Message 'A partial upgrade file remained after recovery.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath).PSObject.Properties['TransactionState']) -Message 'The restored marker retained pending transaction state.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath).PSObject.Properties['RollbackLocation']) -Message 'The restored marker retained a stale rollback location.'
    Assert-Lifecycle -Condition (-not (Test-Path -LiteralPath $backupRoot)) -Message 'A completed rollback retained its snapshot.'

    $userFilesRoot = Join-Path $temporary 'Vitte-user-files'
    New-Item -ItemType Directory -Path $userFilesRoot -Force | Out-Null
    $userFile = Join-Path $userFilesRoot 'user-data.txt'
    [IO.File]::WriteAllText($userFile, 'preserve')
    Remove-Item -LiteralPath $markerPath -Recurse -Force
    Remove-Item -LiteralPath $uninstallPath -Recurse -Force
    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $userFilesRoot
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    New-Item -Path $uninstallPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $uninstallPath -Name DisplayName -Value 'Vitte'
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value $userFilesRoot
    Set-ItemProperty -LiteralPath $uninstallPath -Name UninstallString -Value (Join-Path $userFilesRoot 'uninstall.exe')
    Complete-VitteChocolateyUninstall -InstallRoot $userFilesRoot -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition (Test-Path -LiteralPath $userFile -PathType Leaf) -Message 'Package cleanup removed user data.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue)) -Message 'Package cleanup retained the ownership marker.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue)) -Message 'Package cleanup retained a stale uninstall registration.'

    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value (Join-Path $temporary 'absent')
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    Set-ItemProperty -LiteralPath $markerPath -Name FreshRollbackPending -Value 1
    Complete-VitteFreshRollback -Marker (Get-ItemProperty -LiteralPath $markerPath) `
        -InstallRoot (Join-Path $temporary 'absent') -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue)) -Message 'Fresh-install rollback recovery retained its marker.'

    Write-Output 'Lifecycle recovery, stale registration, and user-data preservation tests passed.'
} finally {
    Remove-Item -LiteralPath $registryRoot -Recurse -Force -ErrorAction SilentlyContinue
    if ($backupRoot -and (Test-Path -LiteralPath $backupRoot)) {
        Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}
