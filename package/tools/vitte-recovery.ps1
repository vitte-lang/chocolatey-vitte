$ErrorActionPreference = 'Stop'

function Get-VitteExpectedInstallRoot {
    return [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte'))
}

function Remove-VitteOwnedUninstallRegistration {
    param([Parameter(Mandatory = $true)][string]$InstallRoot)
    $uninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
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
}

function Complete-VitteFreshRollback {
    param([Parameter(Mandatory = $true)]$Marker)
    $installRoot = Get-VitteExpectedInstallRoot
    if ([IO.Path]::GetFullPath([string]$Marker.InstallLocation) -cne $installRoot -or
        $Marker.InstallSource -cne 'Chocolatey' -or [int]$Marker.FreshRollbackPending -ne 1) {
        throw 'The pending fresh-install rollback marker is invalid.'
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
        if (Test-Path -LiteralPath $installRoot) { Remove-Item -LiteralPath $installRoot -Recurse -Force }
        if (Test-Path -LiteralPath $installRoot) { throw 'Fresh-install rollback left files behind.' }
    }
    Remove-VitteOwnedUninstallRegistration -InstallRoot $installRoot
    Remove-Item -LiteralPath 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte' -Recurse -Force
}

function Restore-VitteUpgradeTransaction {
    param([Parameter(Mandatory = $true)]$Marker)
    if ($Marker.TransactionState -cne 'upgrade-pending') { return $false }
    $installRoot = Get-VitteExpectedInstallRoot
    $backupRoot = [IO.Path]::GetFullPath([string]$Marker.RollbackLocation)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $requiredPrefix = Join-Path $tempRoot 'vitte-choco-upgrade-'
    if ([IO.Path]::GetFullPath([string]$Marker.InstallLocation) -cne $installRoot -or
        $Marker.InstallSource -cne 'Chocolatey' -or
        -not $backupRoot.StartsWith($requiredPrefix, [StringComparison]::OrdinalIgnoreCase)) {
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
    $uninstaller = Join-Path $installRoot 'uninstall.exe'
    if (Test-Path -LiteralPath $uninstaller -PathType Leaf) {
        $process = Start-Process -FilePath $uninstaller -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
        if ($process.ExitCode -eq 3010) { throw 'Upgrade recovery requires a reboot; retry after reboot.' }
        if ($process.ExitCode -ne 0) { throw "The interrupted upgrade uninstaller returned $($process.ExitCode)." }
    }
    if (Test-Path -LiteralPath $installRoot) { Remove-Item -LiteralPath $installRoot -Recurse -Force }
    New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
    Get-ChildItem -LiteralPath $backupInstallRoot -Force | Copy-Item -Destination $installRoot -Recurse -Force
    $reg = Get-Command 'reg.exe' -ErrorAction Stop
    & $reg.Source 'import' $uninstallRegistry | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restore the previous Vitte uninstall registration; backup retained at $backupRoot." }
    & $reg.Source 'import' $markerRegistry | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restore the previous Chocolatey ownership marker; backup retained at $backupRoot." }
    Remove-Item -LiteralPath $backupRoot -Recurse -Force
    return $true
}
