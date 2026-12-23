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
if ($release.schema_version -ne 1 -or $release.upstream_version -notmatch '^[0-9A-Za-z._-]+$' -or
    $release.upstream_tag -notmatch '^[A-Za-z0-9._-]+$' -or
    $release.upstream_prerelease -isnot [bool] -or
    ($release.upstream_prerelease -and $release.chocolatey_version -notmatch '-') -or
    $release.chocolatey_version -cne $env:ChocolateyPackageVersion -or
    $release.installer_url -notmatch '^https://github\.com/vitte-lang/vitte/releases/download/[^/]+/Vitte-[^/]+-Setup-x64\.exe$' -or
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
$upgradeBackupRoot = $null
$upgradeBackupInstallRoot = $null
$upgradeUninstallRegistry = $null
$upgradeMarkerRegistry = $null
if ($marker) {
    $upgradeBackupRoot = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-upgrade-' + [Guid]::NewGuid().ToString('N'))
    $upgradeBackupInstallRoot = Join-Path $upgradeBackupRoot 'Vitte'
    $upgradeUninstallRegistry = Join-Path $upgradeBackupRoot 'uninstall.reg'
    $upgradeMarkerRegistry = Join-Path $upgradeBackupRoot 'marker.reg'
    New-Item -ItemType Directory -Path $upgradeBackupRoot -Force | Out-Null
    try {
        New-Item -ItemType Directory -Path $upgradeBackupInstallRoot -Force | Out-Null
        Get-ChildItem -LiteralPath $installRoot -Force | Copy-Item -Destination $upgradeBackupInstallRoot -Recurse -Force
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
        }
        Set-VitteChocolateyMarker -Values @{ TransactionState = 'upgrade-pending' }
    } catch {
        if (Test-Path -LiteralPath $upgradeBackupRoot -PathType Container) {
            Remove-Item -LiteralPath $upgradeBackupRoot -Recurse -Force
        }
        Remove-ItemProperty -LiteralPath $markerPath -Name 'TransactionState', 'RollbackLocation', 'TargetPackageVersion' -ErrorAction SilentlyContinue
        throw "Could not create an upgrade rollback snapshot; no upgrade was started. $($_.Exception.Message)"
    }
}

$packageArgs = @{
    PackageName = 'vitte'
    FileType = 'exe'
    Url64bit = [string]$release.installer_url
    Checksum64 = [string]$release.installer_sha256
    ChecksumType64 = 'sha256'
    SilentArgs = '/S /SCOPE=Machine'
    ValidExitCodes = @(0, 3010)
}
try {
    if (-not $wasExistingChocolateyInstall) {
        $currentMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
        $currentUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
        if ($currentMarker -or $currentUninstall -or (Test-Path -LiteralPath $installRoot)) {
            throw 'The Vitte install target changed during package preflight; refusing to claim or overwrite it.'
        }
        $freshInstallClaimId = [Guid]::NewGuid().ToString('N')
        Set-VitteChocolateyMarker -Values @{
            InstallLocation = $installRoot
            SourceVersion = [string]$release.upstream_version
            PackageVersion = [string]$release.chocolatey_version
            SourceRevision = [string]$release.source_revision
            InstallSource = 'Chocolatey'
            FreshRollbackPending = 1
            FreshInstallPending = 1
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

    Install-ChocolateyPackage @packageArgs

    $compiler = Join-Path $installRoot 'bin\vittec.exe'
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
        throw 'The Vitte installer returned success but vittec.exe is missing.'
    }
    $versionOutput = (& $compiler '-v' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $versionOutput -cne [string]$release.upstream_version) {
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
        Remove-ItemProperty -LiteralPath $markerPath -Name 'FreshRollbackPending', 'FreshInstallPending', 'InstallClaimId' -ErrorAction SilentlyContinue
        $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
        if ($marker.FreshRollbackPending -eq 1 -or $marker.FreshInstallPending -eq 1 -or
            $marker.PSObject.Properties['InstallClaimId']) {
            throw 'The fresh-install ownership claim could not be finalized.'
        }
        $ownsFreshClaim = $false
    }
    if ($marker -and $upgradeBackupRoot) {
        Remove-ItemProperty -LiteralPath $markerPath -Name 'TransactionState' -ErrorAction Stop
        Remove-ItemProperty -LiteralPath $markerPath -Name 'RollbackLocation', 'TargetPackageVersion' -ErrorAction SilentlyContinue
    }
} catch {
    $originalFailure = $_.Exception.Message
    if ($marker -and $upgradeBackupRoot) {
        try {
            $transactionMarker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
            if (-not (Restore-VitteUpgradeTransaction -Marker $transactionMarker -InstallRoot $installRoot `
                -MarkerPath $markerPath -UninstallPath $uninstallPath)) {
                throw 'The pending Vitte upgrade transaction was not restored.'
            }
            $marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction Stop
            $upgradeBackupRoot = $null
        } catch {
            throw "Upgrade failed: $originalFailure. Automatic rollback failed: $($_.Exception.Message). Preserve the backup at $upgradeBackupRoot for recovery."
        }
    } elseif ($ownsFreshClaim) {
        try {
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
                        InstallClaimId = $freshInstallClaimId
                    }
                    throw 'Fresh-install rollback requires a reboot; the recovery marker will resume cleanup on the next Chocolatey operation.'
                }
                if ($rollback.ExitCode -ne 0) { throw "Fresh-install uninstaller returned $($rollback.ExitCode)." }
            }
            if (Test-Path -LiteralPath $installRoot) { Remove-Item -LiteralPath $installRoot -Recurse -Force }
            if (Test-Path -LiteralPath $installRoot) { throw 'Fresh-install rollback left files behind.' }
            Remove-VitteOwnedUninstallRegistration -InstallRoot $installRoot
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
}
if ($upgradeBackupRoot -and (Test-Path -LiteralPath $upgradeBackupRoot -PathType Container)) {
    Remove-Item -LiteralPath $upgradeBackupRoot -Recurse -Force
}
} finally {
    if ($lifecycleMutexAcquired) { $lifecycleMutex.ReleaseMutex() }
    $lifecycleMutex.Dispose()
}
