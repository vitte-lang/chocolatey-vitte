$ErrorActionPreference = 'Stop'

function Get-VitteExpectedInstallRoot {
    return [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte\Chocolatey'))
}

function Get-VitteChocolateyInstallerArguments {
    param([Parameter(Mandatory = $true)][string]$InstallRoot)
    $installRoot = [IO.Path]::GetFullPath($InstallRoot)
    return "/S /SCOPE=Machine /D=`"$installRoot`""
}

function Get-VitteRestoredMachinePath {
    param(
        [AllowEmptyString()][string]$PathBeforeUpgrade,
        [AllowEmptyString()][string]$CurrentMachinePath,
        [Parameter(Mandatory = $true)][string]$InstallRoot
    )
    $expectedEntry = [IO.Path]::GetFullPath((Join-Path $InstallRoot 'bin'))
    $normalizeEntry = {
        param([string]$Entry)
        $expanded = [Environment]::ExpandEnvironmentVariables($Entry.Trim().Trim('"'))
        if ([string]::IsNullOrWhiteSpace($expanded)) { return '' }
        return ([IO.Path]::GetFullPath($expanded)).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    }
    $originalEntry = $null
    foreach ($entry in $PathBeforeUpgrade -split ';') {
        if (-not [string]::IsNullOrWhiteSpace($entry) -and
            [StringComparer]::OrdinalIgnoreCase.Equals((& $normalizeEntry $entry), $expectedEntry.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar))) {
            $originalEntry = $entry.Trim()
            break
        }
    }
    if ($null -eq $originalEntry) { return $CurrentMachinePath }
    foreach ($entry in $CurrentMachinePath -split ';') {
        if (-not [string]::IsNullOrWhiteSpace($entry) -and
            [StringComparer]::OrdinalIgnoreCase.Equals((& $normalizeEntry $entry), $expectedEntry.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar))) {
            return $CurrentMachinePath
        }
    }
    if ([string]::IsNullOrEmpty($CurrentMachinePath)) { return $originalEntry }
    return $CurrentMachinePath.TrimEnd(';') + ';' + $originalEntry
}

function Restore-VitteMachinePathEntry {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$PathBeforeUpgrade,
        [Parameter(Mandatory = $true)][string]$InstallRoot
    )
    $currentPath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $restoredPath = Get-VitteRestoredMachinePath -PathBeforeUpgrade $PathBeforeUpgrade `
        -CurrentMachinePath $currentPath -InstallRoot $InstallRoot
    if ($restoredPath -cne $currentPath) {
        [Environment]::SetEnvironmentVariable('Path', $restoredPath, 'Machine')
    }
}

function Remove-VitteOwnedUninstallRegistration {
    param(
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [string]$RegistryPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
    )
    $uninstallPath = $RegistryPath
    $registered = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
    if (-not $registered) { return }
    $expectedRoot = [IO.Path]::GetFullPath($InstallRoot)
    $registeredRoot = [string]$registered.InstallLocation
    $expectedUninstaller = [regex]::Escape((Join-Path $expectedRoot 'uninstall.exe'))
    $matchesExpectedRoot = $registeredRoot -and
        [IO.Path]::GetFullPath($registeredRoot) -ceq $expectedRoot
    $matchesExpectedUninstaller = [string]$registered.UninstallString -match $expectedUninstaller
    if ($registered.DisplayName -cne 'Vitte' -or
        (-not $matchesExpectedRoot -and -not $matchesExpectedUninstaller)) {
        throw 'The Vitte uninstall registration does not match the Chocolatey-owned install directory.'
    }
    Remove-Item -LiteralPath $uninstallPath -Recurse -Force
    if (Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue) {
        throw 'The Vitte uninstall registration still exists after cleanup.'
    }
}

function Assert-VitteUninstallRegistration {
    param(
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [string]$RegistryPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
    )
    $registered = Get-ItemProperty -LiteralPath $RegistryPath -ErrorAction SilentlyContinue
    $expectedRoot = [IO.Path]::GetFullPath($InstallRoot)
    if (-not $registered -or $registered.DisplayName -cne 'Vitte' -or
        [IO.Path]::GetFullPath([string]$registered.InstallLocation) -ine $expectedRoot) {
        throw 'The Vitte uninstall registration changed during installation or points to a different install directory.'
    }
}

function Complete-VitteFreshRollback {
    param(
        [Parameter(Mandatory = $true)]$Marker,
        [string]$InstallRoot,
        [string]$MarkerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte',
        [string]$UninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
    )
    if (-not $InstallRoot) { $InstallRoot = Get-VitteExpectedInstallRoot }
    $installRoot = [IO.Path]::GetFullPath($InstallRoot)
    if ([IO.Path]::GetFullPath([string]$Marker.InstallLocation) -cne $installRoot -or
        $Marker.InstallSource -cne 'Chocolatey' -or [int]$Marker.FreshRollbackPending -ne 1) {
        throw 'The pending fresh-install rollback marker is invalid.'
    }
    if ($Marker.PSObject.Properties['FreshInstallerStarted'] -and
        [int]$Marker.FreshInstallerStarted -ne 1) {
        Remove-Item -LiteralPath $MarkerPath -Recurse -Force
        return
    }
    $uninstaller = Join-Path $installRoot 'uninstall.exe'
    if (Test-Path -LiteralPath $installRoot -PathType Container) {
        if (Test-Path -LiteralPath $uninstaller -PathType Leaf) {
            $process = Start-Process -FilePath $uninstaller -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
            if ($process.ExitCode -eq 3010) {
                throw 'Fresh-install rollback still requires a reboot; rerun the Chocolatey install after reboot.'
            }
            if ($process.ExitCode -ne 0) { throw "Fresh-install rollback returned exit code $($process.ExitCode)." }
        }
    }
    Remove-VitteOwnedUninstallRegistration -InstallRoot $installRoot -RegistryPath $UninstallPath
    Remove-Item -LiteralPath $MarkerPath -Recurse -Force
}

function Set-VitteUninstallPendingReboot {
    param([Parameter(Mandatory = $true)][string]$MarkerPath)
    Set-ItemProperty -LiteralPath $MarkerPath -Name UninstallPendingReboot -Value 1
    Set-PowerShellExitCode -ExitCode 3010
}

function Complete-VitteChocolateyUninstall {
    param(
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [Parameter(Mandatory = $true)][string]$MarkerPath,
        [string]$UninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
    )
    Remove-VitteOwnedUninstallRegistration -InstallRoot $InstallRoot -RegistryPath $UninstallPath
    if (Get-ItemProperty -LiteralPath $UninstallPath -ErrorAction SilentlyContinue) {
        throw 'The Vitte uninstall registration remains after package cleanup.'
    }
    Remove-Item -LiteralPath $MarkerPath -Recurse -Force
}

function Restore-VitteUpgradeTransaction {
    param(
        [Parameter(Mandatory = $true)]$Marker,
        [string]$InstallRoot,
        [string]$MarkerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte',
        [string]$UninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
    )
    if ($Marker.TransactionState -cne 'upgrade-pending') { return $false }
    if (-not $InstallRoot) { $InstallRoot = Get-VitteExpectedInstallRoot }
    $installRoot = [IO.Path]::GetFullPath($InstallRoot)
    $backupRoot = [IO.Path]::GetFullPath([string]$Marker.RollbackLocation)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $backupName = [IO.Path]::GetFileName($backupRoot)
    if ([IO.Path]::GetFullPath([string]$Marker.InstallLocation) -cne $installRoot -or
        $Marker.InstallSource -cne 'Chocolatey' -or
        [IO.Path]::GetDirectoryName($backupRoot) -cne $tempRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) -or
        $backupName -notmatch '^vitte-choco-upgrade-[0-9a-f]{32}$') {
        throw 'The pending upgrade transaction points outside the verified Vitte rollback location.'
    }
    $backupInstallRoot = Join-Path $backupRoot 'Vitte'
    $uninstallRegistry = Join-Path $backupRoot 'uninstall.reg'
    $markerRegistry = Join-Path $backupRoot 'marker.reg'
    if (-not (Test-Path -LiteralPath $backupInstallRoot -PathType Container) -or
        -not (Test-Path -LiteralPath $uninstallRegistry -PathType Leaf) -or
        -not (Test-Path -LiteralPath $markerRegistry -PathType Leaf)) {
        throw "The saved Vitte upgrade rollback snapshot is incomplete: $backupRoot"
    }
    if ($Marker.PSObject.Properties['InstallerStarted'] -and [int]$Marker.InstallerStarted -ne 1) {
        Remove-ItemProperty -LiteralPath $MarkerPath -Name 'TransactionState', 'RollbackLocation', 'TargetPackageVersion', 'InstallerStarted' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $backupRoot -Recurse -Force
        return $true
    }
    $machinePathSnapshot = Join-Path $backupRoot 'machine-path.txt'
    if ($Marker.PSObject.Properties['InstallerStarted'] -and
        -not (Test-Path -LiteralPath $machinePathSnapshot -PathType Leaf)) {
        throw "The saved Vitte upgrade snapshot has no machine PATH backup: $backupRoot"
    }
    $restoreRoot = Join-Path (Split-Path -Parent $installRoot) ('.Vitte.Restore.' + $backupName)
    $previousRoot = $restoreRoot + '.previous'
    if (Test-Path -LiteralPath $restoreRoot) { Remove-Item -LiteralPath $restoreRoot -Recurse -Force }
    New-Item -ItemType Directory -Path $restoreRoot -Force | Out-Null
    Get-ChildItem -LiteralPath $backupInstallRoot -Force | Copy-Item -Destination $restoreRoot -Recurse -Force
    if (Test-Path -LiteralPath $installRoot) {
        if (Test-Path -LiteralPath $previousRoot) { Remove-Item -LiteralPath $previousRoot -Recurse -Force }
        Move-Item -LiteralPath $installRoot -Destination $previousRoot
    }
    if (-not (Test-Path -LiteralPath $installRoot)) {
        Move-Item -LiteralPath $restoreRoot -Destination $installRoot
    }
    $reg = Get-Command 'reg.exe' -ErrorAction Stop
    Remove-Item -LiteralPath $UninstallPath -Recurse -Force -ErrorAction SilentlyContinue
    & $reg.Source 'import' $uninstallRegistry | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restore the previous Vitte uninstall registration; backup retained at $backupRoot." }
    & $reg.Source 'import' $markerRegistry | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restore the previous Chocolatey ownership marker; backup retained at $backupRoot." }
    Remove-ItemProperty -LiteralPath $MarkerPath -Name 'TransactionState', 'RollbackLocation', 'TargetPackageVersion', 'InstallerStarted' -ErrorAction SilentlyContinue
    $machinePathBeforeUpgrade = if (Test-Path -LiteralPath $machinePathSnapshot -PathType Leaf) {
        Get-Content -LiteralPath $machinePathSnapshot -Raw
    } else {
        Join-Path $installRoot 'bin'
    }
    Restore-VitteMachinePathEntry -PathBeforeUpgrade $machinePathBeforeUpgrade -InstallRoot $installRoot
    $restoredMarker = Get-ItemProperty -LiteralPath $MarkerPath -ErrorAction Stop
    if (($restoredMarker.PSObject.Properties['TransactionState'] -and $restoredMarker.TransactionState -eq 'upgrade-pending') -or
        $restoredMarker.PSObject.Properties['RollbackLocation'] -or
        $restoredMarker.PSObject.Properties['TargetPackageVersion'] -or
        $restoredMarker.PSObject.Properties['InstallerStarted']) {
        throw "The restored Chocolatey ownership marker still contains pending transaction fields; backup retained at $backupRoot."
    }
    if (Test-Path -LiteralPath $restoreRoot) { Remove-Item -LiteralPath $restoreRoot -Recurse -Force }
    if (Test-Path -LiteralPath $previousRoot) { Remove-Item -LiteralPath $previousRoot -Recurse -Force }
    Remove-Item -LiteralPath $backupRoot -Recurse -Force
    return $true
}
