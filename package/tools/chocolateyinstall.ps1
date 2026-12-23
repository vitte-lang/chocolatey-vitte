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
$installRoot = Get-VitteExpectedInstallRoot
$recoveryMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
if ($recoveryMarker) {
    if ([IO.Path]::GetFullPath([string]$recoveryMarker.InstallLocation) -cne $installRoot -or
        $recoveryMarker.InstallSource -cne 'Chocolatey') {
        throw 'The Chocolatey ownership marker points outside the expected Vitte install directory.'
    }
    if ($recoveryMarker.FreshRollbackPending -eq 1) {
        Complete-VitteFreshRollback -Marker $recoveryMarker
    } elseif ($recoveryMarker.TransactionState -eq 'upgrade-pending') {
        if (-not (Restore-VitteUpgradeTransaction -Marker $recoveryMarker)) {
            throw 'The pending Vitte upgrade transaction could not be recovered.'
        }
    }
}
$releasePath = Join-Path $PSScriptRoot 'vitte-release.json'
if (-not (Test-Path -LiteralPath $releasePath -PathType Leaf)) {
    throw 'This candidate package has no verified release metadata. No Vitte files were installed.'
}

$release = Get-Content -LiteralPath $releasePath -Raw -Encoding UTF8 | ConvertFrom-Json
$expectedInstallerUrl = "https://github.com/vitte-lang/vitte/releases/download/$([Uri]::EscapeDataString([string]$release.upstream_tag))/Vitte-$($release.upstream_version)-Setup-x64.exe"
if ($release.schema_version -ne 1 -or $release.upstream_version -notmatch '^[0-9A-Za-z._-]+$' -or
    $release.upstream_tag -notmatch '^[A-Za-z0-9._-]+$' -or
    $release.upstream_prerelease -isnot [bool] -or
    ($release.upstream_prerelease -and $release.chocolatey_version -notmatch '-') -or
    $release.chocolatey_version -cne $env:ChocolateyPackageVersion -or
    $release.installer_url -cne $expectedInstallerUrl -or
    $release.installer_sha256 -notmatch '^[0-9a-f]{64}$' -or
    $release.source_revision -notmatch '^[0-9a-f]{40}$') {
    throw 'Verified Vitte release metadata is invalid or does not match the Chocolatey package version.'
}

$markerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte'
$uninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
$installRoot = Get-VitteExpectedInstallRoot
$marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
$existingUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
if ($marker -and
    [IO.Path]::GetFullPath([string]$marker.InstallLocation) -ceq [IO.Path]::GetFullPath($installRoot) -and
    $marker.InstallSource -ceq 'Chocolatey' -and -not (Test-Path -LiteralPath $installRoot)) {
    Remove-VitteOwnedUninstallRegistration -InstallRoot $installRoot
    Remove-Item -LiteralPath $markerPath -Recurse -Force
    $marker = $null
    $existingUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
}
$wasExistingChocolateyInstall = [bool]$marker
if ($existingUninstall -and -not $marker) {
    throw 'A Vitte installation exists but is not owned by this Chocolatey package; refusing to overwrite it.'
}
if (-not $marker -and (Test-Path -LiteralPath $installRoot)) {
    throw 'The expected Vitte install directory already exists but is not package-owned; refusing to overwrite it.'
}
if ($marker -and ([IO.Path]::GetFullPath([string]$marker.InstallLocation) -cne [IO.Path]::GetFullPath($installRoot))) {
    throw 'The Chocolatey ownership marker points outside the expected Vitte install directory.'
}
if ($marker) {
    foreach ($requiredField in @('InstallLocation', 'SourceVersion', 'PackageVersion', 'SourceRevision', 'InstallSource')) {
        if (-not $marker.PSObject.Properties[$requiredField] -or
            [string]::IsNullOrWhiteSpace([string]$marker.$requiredField)) {
            throw "The existing Chocolatey ownership marker is incomplete: $requiredField is missing."
        }
    }
    if ($marker.InstallSource -cne 'Chocolatey') {
        throw 'The existing Vitte ownership marker belongs to another installer; refusing to overwrite it.'
    }
}
if ($marker -and (-not $existingUninstall -or $existingUninstall.DisplayName -cne 'Vitte')) {
    throw 'The Chocolatey ownership marker does not match the registered Vitte uninstaller.'
}

function Set-VitteChocolateyMarker {
    param([hashtable]$Values)
    if ($marker) {
        $previousValues = @{}
        foreach ($name in $Values.Keys) {
            $previousValues[$name] = if ($marker.PSObject.Properties[$name]) { [string]$marker.$name } else { $null }
        }
        try {
            foreach ($name in $Values.Keys) {
                Set-ItemProperty -LiteralPath $markerPath -Name $name -Value $Values[$name]
            }
            $saved = Get-ItemProperty -LiteralPath $markerPath
            foreach ($name in $Values.Keys) {
                if ([string]$saved.$name -cne [string]$Values[$name]) { throw "Could not verify Chocolatey ownership marker field: $name" }
            }
        } catch {
            $markerFailure = $_.Exception.Message
            try {
                foreach ($name in $previousValues.Keys) {
                    if ($null -eq $previousValues[$name]) {
                        Remove-ItemProperty -LiteralPath $markerPath -Name $name -ErrorAction SilentlyContinue
                    } else {
                        Set-ItemProperty -LiteralPath $markerPath -Name $name -Value $previousValues[$name]
                    }
                }
            } catch {
                throw "Could not update the ownership marker ('$markerFailure') or restore its prior values ('$($_.Exception.Message)')."
            }
            throw $markerFailure
        }
        return
    }

    $parent = Split-Path -Parent $markerPath
    $pendingPath = Join-Path $parent ('Vitte.Pending.' + [Guid]::NewGuid().ToString('N'))
    try {
        New-Item -Path $pendingPath -Force | Out-Null
        foreach ($name in $Values.Keys) {
            Set-ItemProperty -LiteralPath $pendingPath -Name $name -Value $Values[$name]
        }
        $saved = Get-ItemProperty -LiteralPath $pendingPath
        foreach ($name in $Values.Keys) {
            if ([string]$saved.$name -cne [string]$Values[$name]) { throw "Could not verify Chocolatey ownership marker field: $name" }
        }
        Move-Item -LiteralPath $pendingPath -Destination $markerPath
    } catch {
        if (Test-Path -LiteralPath $pendingPath) { Remove-Item -LiteralPath $pendingPath -Recurse -Force }
        throw
    }
}

$freshInstallClaimId = $null
$ownsFreshClaim = $false
$installerStarted = $false
$upgradeBackupRoot = $null
$upgradeBackupInstallRoot = $null
$upgradeUninstallRegistry = $null
$upgradeMarkerRegistry = $null
$downloadRoot = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-download-' + [Guid]::NewGuid().ToString('N'))
$installerPath = Join-Path $downloadRoot 'Vitte-Setup-x64.exe'
try {
    New-Item -ItemType Directory -Path $downloadRoot -Force | Out-Null
    Get-ChocolateyWebFile -PackageName 'vitte' -FileFullPath $installerPath `
        -Url ([string]$release.installer_url) -Checksum ([string]$release.installer_sha256) -ChecksumType 'sha256'
    if (-not (Test-Path -LiteralPath $installerPath -PathType Leaf) -or
        (Get-FileHash -LiteralPath $installerPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne [string]$release.installer_sha256) {
        throw 'The downloaded official installer is missing or does not match the verified SHA-256.'
    }

    $currentMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
    $currentUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
    if (-not $wasExistingChocolateyInstall) {
        if ($currentMarker -or $currentUninstall -or (Test-Path -LiteralPath $installRoot)) {
            throw 'The Vitte install target changed while the verified installer was being downloaded; refusing to claim or overwrite it.'
        }
    } elseif (-not $currentMarker -or $currentMarker.InstallSource -cne 'Chocolatey' -or
        [IO.Path]::GetFullPath([string]$currentMarker.InstallLocation) -cne [IO.Path]::GetFullPath($installRoot) -or
        -not $currentUninstall -or $currentUninstall.DisplayName -cne 'Vitte' -or
        -not (Test-Path -LiteralPath $installRoot -PathType Container)) {
        throw 'The Chocolatey-owned installation changed while the verified installer was being downloaded.'
    } else {
        $marker = $currentMarker
        $upgradeBackupRoot = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-upgrade-' + [Guid]::NewGuid().ToString('N'))
        $upgradeBackupInstallRoot = Join-Path $upgradeBackupRoot 'Vitte'
        $upgradeUninstallRegistry = Join-Path $upgradeBackupRoot 'uninstall.reg'
        $upgradeMarkerRegistry = Join-Path $upgradeBackupRoot 'marker.reg'
        $machinePathSnapshot = Join-Path $upgradeBackupRoot 'machine-path.txt'
        New-Item -ItemType Directory -Path $upgradeBackupRoot -Force | Out-Null
        try {
            New-Item -ItemType Directory -Path $upgradeBackupInstallRoot -Force | Out-Null
            Get-ChildItem -LiteralPath $installRoot -Force | Copy-Item -Destination $upgradeBackupInstallRoot -Recurse -Force
            [IO.File]::WriteAllText($machinePathSnapshot, [string][Environment]::GetEnvironmentVariable('Path', 'Machine'), [Text.Encoding]::UTF8)
            $reg = Get-Command 'reg.exe' -ErrorAction Stop
            & $reg.Source 'export' 'HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte' $upgradeUninstallRegistry '/y' | Out-Null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $upgradeUninstallRegistry -PathType Leaf)) {
                throw 'Could not back up the existing Vitte uninstaller registration.'
            }
            & $reg.Source 'export' 'HKLM\Software\VitteFoundation\Chocolatey\Vitte' $upgradeMarkerRegistry '/y' | Out-Null
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $upgradeMarkerRegistry -PathType Leaf)) {
                throw 'Could not back up the existing Chocolatey ownership marker.'
            }
            Set-VitteChocolateyMarker -Values @{
                RollbackLocation = $upgradeBackupRoot
                TargetPackageVersion = [string]$release.chocolatey_version
                InstallerStarted = 0
            }
            Set-VitteChocolateyMarker -Values @{ TransactionState = 'upgrade-pending' }
        } catch {
            if (Test-Path -LiteralPath $upgradeBackupRoot -PathType Container) {
                Remove-Item -LiteralPath $upgradeBackupRoot -Recurse -Force
            }
            Remove-ItemProperty -LiteralPath $markerPath -Name 'TransactionState', 'RollbackLocation', 'TargetPackageVersion', 'InstallerStarted' -ErrorAction SilentlyContinue
            $upgradeBackupRoot = $null
            throw "Could not create an upgrade rollback snapshot; no upgrade was started. $($_.Exception.Message)"
        }
    }

    if (-not $wasExistingChocolateyInstall) {
        $freshInstallClaimId = [Guid]::NewGuid().ToString('N')
        Set-VitteChocolateyMarker -Values @{
            InstallLocation = $installRoot
            SourceVersion = [string]$release.upstream_version
            PackageVersion = [string]$release.chocolatey_version
            SourceRevision = [string]$release.source_revision
            InstallSource = 'Chocolatey'
            FreshRollbackPending = 1
            FreshInstallPending = 1
            FreshInstallerStarted = 0
            InstallClaimId = $freshInstallClaimId
        }
        $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
        $ownsFreshClaim = $true
        $currentUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
        if ($currentUninstall -or (Test-Path -LiteralPath $installRoot)) {
            if ($marker.InstallClaimId -ceq $freshInstallClaimId) {
                Remove-Item -LiteralPath $markerPath -Recurse -Force
            }
            $marker = $null
            $ownsFreshClaim = $false
            throw 'The Vitte install target changed after the package claim; refusing to overwrite the concurrent installation.'
        }
    }

    if ($wasExistingChocolateyInstall) {
        Set-VitteChocolateyMarker -Values @{ InstallerStarted = 1 }
    } else {
        Set-VitteChocolateyMarker -Values @{ FreshInstallerStarted = 1 }
        $claimedMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
        $currentUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
        if (-not $claimedMarker -or $claimedMarker.InstallClaimId -cne $freshInstallClaimId -or
            $currentUninstall -or (Test-Path -LiteralPath $installRoot)) {
            if ($claimedMarker -and $claimedMarker.InstallClaimId -ceq $freshInstallClaimId) {
                Remove-Item -LiteralPath $markerPath -Recurse -Force
            }
            $marker = $null
            $ownsFreshClaim = $false
            throw 'The Vitte install target changed after the package claim and before installer launch; refusing to overwrite it.'
        }
    }
    $installerStarted = $true
    Install-ChocolateyInstallPackage -PackageName 'vitte' -FileType 'exe' -File $installerPath `
        -SilentArgs (Get-VitteChocolateyInstallerArguments -InstallRoot $installRoot) -ValidExitCodes @(0, 3010)

    $compiler = Join-Path $installRoot 'bin\vittec.exe'
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
        throw 'The Vitte installer returned success but vittec.exe is missing.'
    }
    Assert-VitteUninstallRegistration -InstallRoot $installRoot -RegistryPath $uninstallPath
    $versionOutput = (& $compiler '-v' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $versionOutput -cne "vittec $($release.upstream_version)") {
        throw "Installed vittec.exe did not report the expected source version: $versionOutput"
    }

    Set-VitteChocolateyMarker -Values @{
        InstallLocation = $installRoot
        SourceVersion = [string]$release.upstream_version
        PackageVersion = [string]$release.chocolatey_version
        SourceRevision = [string]$release.source_revision
        InstallSource = 'Chocolatey'
    }
    if ($ownsFreshClaim) {
        Remove-ItemProperty -LiteralPath $markerPath -Name 'FreshRollbackPending', 'FreshInstallPending', 'FreshInstallerStarted', 'InstallClaimId' -ErrorAction SilentlyContinue
        $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
        if ($marker.FreshRollbackPending -eq 1 -or $marker.FreshInstallPending -eq 1 -or
            $marker.PSObject.Properties['InstallClaimId']) {
            throw 'The fresh-install ownership claim could not be finalized.'
        }
        $ownsFreshClaim = $false
    }
    if ($marker -and $upgradeBackupRoot) {
        Remove-ItemProperty -LiteralPath $markerPath -Name 'TransactionState' -ErrorAction Stop
        Remove-ItemProperty -LiteralPath $markerPath -Name 'RollbackLocation', 'TargetPackageVersion', 'InstallerStarted' -ErrorAction SilentlyContinue
    }
} catch {
    $originalFailure = $_.Exception.Message
    if ($marker -and $upgradeBackupRoot) {
        try {
            if ($installerStarted) {
                $transactionMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
                if (-not (Restore-VitteUpgradeTransaction -Marker $transactionMarker -InstallRoot $installRoot `
                    -MarkerPath $markerPath -UninstallPath $uninstallPath)) {
                    throw 'The pending Vitte upgrade transaction was not restored.'
                }
            } else {
                Remove-ItemProperty -LiteralPath $markerPath -Name 'TransactionState', 'RollbackLocation', 'TargetPackageVersion', 'InstallerStarted' -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $upgradeBackupRoot) { Remove-Item -LiteralPath $upgradeBackupRoot -Recurse -Force }
            }
            $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
            $upgradeBackupRoot = $null
        } catch {
            throw "Upgrade failed: $originalFailure. Automatic rollback failed: $($_.Exception.Message). Preserve the backup at $upgradeBackupRoot for recovery."
        }
    } elseif ($ownsFreshClaim) {
        try {
            if ($installerStarted) {
                $freshUninstaller = Join-Path $installRoot 'uninstall.exe'
                if (Test-Path -LiteralPath $freshUninstaller -PathType Leaf) {
                    $rollback = Start-Process -FilePath $freshUninstaller -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
                    if ($rollback.ExitCode -eq 3010) {
                        Set-VitteChocolateyMarker -Values @{
                            InstallLocation = $installRoot
                            SourceVersion = [string]$release.upstream_version
                            PackageVersion = [string]$release.chocolatey_version
                            SourceRevision = [string]$release.source_revision
                            InstallSource = 'Chocolatey'
                            FreshRollbackPending = 1
                            FreshInstallPending = 1
                            FreshInstallerStarted = 1
                            InstallClaimId = $freshInstallClaimId
                        }
                        throw 'Fresh-install rollback requires a reboot; the recovery marker will resume cleanup on the next Chocolatey operation.'
                    }
                    if ($rollback.ExitCode -ne 0) { throw "Fresh-install uninstaller returned $($rollback.ExitCode)." }
                }
                Remove-VitteOwnedUninstallRegistration -InstallRoot $installRoot
            }
            $currentMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
            if ($currentMarker -and $currentMarker.InstallClaimId -ceq $freshInstallClaimId) {
                Remove-Item -LiteralPath $markerPath -Recurse -Force
            }
            $marker = $null
            $ownsFreshClaim = $false
        } catch {
            throw "Installation failed: $originalFailure. Fresh-install cleanup failed: $($_.Exception.Message)"
        }
    }
    throw $originalFailure
} finally {
    if (Test-Path -LiteralPath $downloadRoot -PathType Container) {
        Remove-Item -LiteralPath $downloadRoot -Recurse -Force
    }
}
if ($upgradeBackupRoot -and (Test-Path -LiteralPath $upgradeBackupRoot -PathType Container)) {
    Remove-Item -LiteralPath $upgradeBackupRoot -Recurse -Force
}
} finally {
    if ($lifecycleMutexAcquired) { $lifecycleMutex.ReleaseMutex() }
    $lifecycleMutex.Dispose()
}
