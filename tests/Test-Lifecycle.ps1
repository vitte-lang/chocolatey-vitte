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
    $expectedInstallRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte\Chocolatey'))
    Assert-Lifecycle ([IO.Path]::GetFullPath((Get-VitteExpectedInstallRoot)) -ceq $expectedInstallRoot) `
        'The Chocolatey package must use its isolated machine install directory.'
    Assert-Lifecycle ((Get-VitteChocolateyInstallerArguments -InstallRoot $expectedInstallRoot) -ceq
        "/S /SCOPE=Machine /D=`"$expectedInstallRoot`"") `
        'The silent installer arguments must target the isolated Chocolatey directory.'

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
    Assert-VitteUninstallRegistration -InstallRoot $installRoot -RegistryPath $uninstallPath
    $registrationRejected = $false
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value (Join-Path $temporary 'manual-install')
    try {
        Assert-VitteUninstallRegistration -InstallRoot $installRoot -RegistryPath $uninstallPath
    } catch {
        $registrationRejected = $_.Exception.Message -match 'different install directory'
    }
    Assert-Lifecycle $registrationRejected 'A concurrently changed uninstall registration must not be claimed.'
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value $installRoot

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
    Set-ItemProperty -LiteralPath $markerPath -Name InstallerStarted -Value 1
    [IO.File]::WriteAllText((Join-Path $backupRoot 'machine-path.txt'), 'C:\Before;C:\Shared')

    $pending = Get-ItemProperty -LiteralPath $markerPath
    $restored = Restore-VitteUpgradeTransaction -Marker $pending -InstallRoot $installRoot `
        -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition $restored -Message 'The upgrade recovery did not report success.'
    Assert-Lifecycle -Condition ((Get-Content -LiteralPath (Join-Path $installRoot 'old-install.txt') -Raw) -ceq 'original') -Message 'The upgrade recovery did not restore the saved installation.'
    Assert-Lifecycle -Condition (-not (Test-Path -LiteralPath (Join-Path $installRoot 'partial-install.txt'))) -Message 'A partial upgrade file remained after recovery.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath).PSObject.Properties['TransactionState']) -Message 'The restored marker retained pending transaction state.'
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath).PSObject.Properties['RollbackLocation']) -Message 'The restored marker retained a stale rollback location.'
    Assert-Lifecycle -Condition (-not (Test-Path -LiteralPath $backupRoot)) -Message 'A completed rollback retained its snapshot.'
    $restoredPath = Get-VitteRestoredMachinePath -PathBeforeUpgrade "$installRoot\bin;C:\Before" `
        -CurrentMachinePath 'C:\Before;C:\After' -InstallRoot $installRoot
    Assert-Lifecycle -Condition ($restoredPath -ceq "C:\Before;C:\After;$installRoot\bin") `
        -Message 'PATH recovery did not restore the Vitte entry while preserving unrelated PATH changes.'
    $unchangedPath = Get-VitteRestoredMachinePath -PathBeforeUpgrade "$installRoot\bin;C:\Before" `
        -CurrentMachinePath "C:\Before;$installRoot\bin;C:\After" -InstallRoot $installRoot
    Assert-Lifecycle -Condition ($unchangedPath -ceq "C:\Before;$installRoot\bin;C:\After") `
        -Message 'PATH recovery duplicated an existing Vitte entry.'

    $backupRoot = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-upgrade-' + [Guid]::NewGuid().ToString('N'))
    $backupInstallRoot = Join-Path $backupRoot 'Vitte'
    New-Item -ItemType Directory -Path $backupInstallRoot -Force | Out-Null
    Get-ChildItem -LiteralPath $installRoot -Force | Copy-Item -Destination $backupInstallRoot -Recurse -Force
    & $reg.Source 'export' $markerRegPath (Join-Path $backupRoot 'marker.reg') '/y' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not export the pre-start upgrade marker.' }
    & $reg.Source 'export' $uninstallRegPath (Join-Path $backupRoot 'uninstall.reg') '/y' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not export the pre-start uninstall registration.' }
    Set-ItemProperty -LiteralPath $markerPath -Name TransactionState -Value 'upgrade-pending'
    Set-ItemProperty -LiteralPath $markerPath -Name RollbackLocation -Value $backupRoot
    Set-ItemProperty -LiteralPath $markerPath -Name TargetPackageVersion -Value '3.0.0'
    Set-ItemProperty -LiteralPath $markerPath -Name InstallerStarted -Value 0
    [IO.File]::WriteAllText((Join-Path $installRoot 'created-before-launch.txt'), 'preserve')
    $notStarted = Restore-VitteUpgradeTransaction -Marker (Get-ItemProperty -LiteralPath $markerPath) `
        -InstallRoot $installRoot -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition ($notStarted -and
        (Test-Path -LiteralPath (Join-Path $installRoot 'created-before-launch.txt')) -and
        -not (Get-ItemProperty -LiteralPath $markerPath).PSObject.Properties['TransactionState']) `
        -Message 'Recovery restored over files or left a pending transaction when the installer had not started.'
    Assert-Lifecycle -Condition (-not (Test-Path -LiteralPath $backupRoot)) `
        -Message 'A pre-start transaction cleanup retained its unused snapshot.'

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

    $absentInstallRoot = Join-Path $temporary 'deleted-install'
    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $absentInstallRoot
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    New-Item -Path $uninstallPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $uninstallPath -Name DisplayName -Value 'Vitte'
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value $absentInstallRoot
    Set-ItemProperty -LiteralPath $uninstallPath -Name UninstallString -Value (Join-Path $absentInstallRoot 'uninstall.exe')
    Complete-VitteChocolateyUninstall -InstallRoot $absentInstallRoot -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue)) `
        -Message 'Uninstall left a matching stale registration after the owned install directory was deleted.'

    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value (Join-Path $temporary 'absent')
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    Set-ItemProperty -LiteralPath $markerPath -Name FreshRollbackPending -Value 1
    Complete-VitteFreshRollback -Marker (Get-ItemProperty -LiteralPath $markerPath) `
        -InstallRoot (Join-Path $temporary 'absent') -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition (-not (Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue)) -Message 'Fresh-install rollback recovery retained its marker.'

    $manualInstallRoot = Join-Path $temporary 'manual-install'
    New-Item -ItemType Directory -Path $manualInstallRoot -Force | Out-Null
    $manualFile = Join-Path $manualInstallRoot 'keep.txt'
    [IO.File]::WriteAllText($manualFile, 'preserve')
    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $manualInstallRoot
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    Set-ItemProperty -LiteralPath $markerPath -Name FreshRollbackPending -Value 1
    Set-ItemProperty -LiteralPath $markerPath -Name FreshInstallerStarted -Value 0
    Set-ItemProperty -LiteralPath $markerPath -Name InstallClaimId -Value ([Guid]::NewGuid().ToString('N'))
    New-Item -Path $uninstallPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $uninstallPath -Name DisplayName -Value 'Vitte'
    Set-ItemProperty -LiteralPath $uninstallPath -Name InstallLocation -Value $manualInstallRoot
    Set-ItemProperty -LiteralPath $uninstallPath -Name UninstallString -Value (Join-Path $manualInstallRoot 'uninstall.exe')
    Complete-VitteFreshRollback -Marker (Get-ItemProperty -LiteralPath $markerPath) `
        -InstallRoot $manualInstallRoot -MarkerPath $markerPath -UninstallPath $uninstallPath
    Assert-Lifecycle -Condition (Test-Path -LiteralPath $manualFile -PathType Leaf) `
        -Message 'Recovery removed files when the Chocolatey installer had not started.'
    Assert-Lifecycle -Condition ($null -ne (Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue)) `
        -Message 'Recovery removed a concurrent manual installation registration.'

    $script:capturedPackageExitCode = 0
    function Set-PowerShellExitCode {
        param([int]$ExitCode)
        $script:capturedPackageExitCode = $ExitCode
    }
    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $manualInstallRoot
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
    Set-VitteUninstallPendingReboot -MarkerPath $markerPath
    Assert-Lifecycle -Condition ($script:capturedPackageExitCode -eq 3010 -and
        (Get-ItemProperty -LiteralPath $markerPath).UninstallPendingReboot -eq 1) `
        -Message 'Uninstall recovery did not preserve the reboot-required exit code and marker.'

    Write-Output 'Lifecycle recovery, rollback safety, reboot status, PATH restoration, and user-data preservation tests passed.'
} finally {
    Remove-Item -LiteralPath $registryRoot -Recurse -Force -ErrorAction SilentlyContinue
    if ($backupRoot -and (Test-Path -LiteralPath $backupRoot)) {
        Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}
