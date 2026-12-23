$ErrorActionPreference = 'Stop'
$releasePath = Join-Path $PSScriptRoot 'vitte-release.json'
if (-not (Test-Path -LiteralPath $releasePath -PathType Leaf)) {
    throw 'This candidate package has no verified release metadata. No Vitte files were installed.'
}

$release = Get-Content -LiteralPath $releasePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($release.schema_version -ne 1 -or $release.upstream_version -notmatch '^[0-9A-Za-z._-]+$' -or
    $release.chocolatey_version -cne $env:ChocolateyPackageVersion -or
    $release.installer_url -notmatch '^https://github\.com/vitte-lang/vitte/releases/download/[^/]+/Vitte-[^/]+-Setup-x64\.exe$' -or
    $release.installer_sha256 -notmatch '^[0-9a-f]{64}$' -or
    $release.source_revision -notmatch '^[0-9a-f]{40}$') {
    throw 'Verified Vitte release metadata is invalid or does not match the Chocolatey package version.'
}

$markerPath = 'HKLM:\Software\VitteFoundation\Chocolatey\Vitte'
$uninstallPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Vitte'
$installRoot = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Vitte'
$marker = Get-ItemProperty -LiteralPath $markerPath -ErrorAction SilentlyContinue
$existingUninstall = Get-ItemProperty -LiteralPath $uninstallPath -ErrorAction SilentlyContinue
if ($existingUninstall -and -not $marker) {
    throw 'A Vitte installation exists but is not owned by this Chocolatey package; refusing to overwrite it.'
}
if (-not $marker -and (Test-Path -LiteralPath $installRoot)) {
    throw 'The expected Vitte install directory already exists but is not package-owned; refusing to overwrite it.'
}
if ($marker -and ([IO.Path]::GetFullPath([string]$marker.InstallLocation) -cne [IO.Path]::GetFullPath($installRoot))) {
    throw 'The Chocolatey ownership marker points outside the expected Vitte install directory.'
}
if ($marker -and (-not $existingUninstall -or $existingUninstall.DisplayName -cne 'Vitte')) {
    throw 'The Chocolatey ownership marker does not match the registered Vitte uninstaller.'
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
    Install-ChocolateyPackage @packageArgs

    $compiler = Join-Path $installRoot 'bin\vittec.exe'
    if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
        throw 'The Vitte installer returned success but vittec.exe is missing.'
    }
    $versionOutput = (& $compiler '-v' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $versionOutput -notmatch [regex]::Escape([string]$release.upstream_version)) {
        throw "Installed vittec.exe did not report the expected source version: $versionOutput"
    }

    New-Item -Path $markerPath -Force | Out-Null
    Set-ItemProperty -LiteralPath $markerPath -Name InstallLocation -Value $installRoot
    Set-ItemProperty -LiteralPath $markerPath -Name SourceVersion -Value ([string]$release.upstream_version)
    Set-ItemProperty -LiteralPath $markerPath -Name PackageVersion -Value ([string]$release.chocolatey_version)
    Set-ItemProperty -LiteralPath $markerPath -Name SourceRevision -Value ([string]$release.source_revision)
    Set-ItemProperty -LiteralPath $markerPath -Name InstallSource -Value 'Chocolatey'
} catch {
    if (-not $marker -and (Test-Path -LiteralPath (Join-Path $installRoot 'uninstall.exe') -PathType Leaf)) {
        $rollback = Start-Process -FilePath (Join-Path $installRoot 'uninstall.exe') -ArgumentList @('/S', '/SCOPE=Machine') -Wait -PassThru
        if ($rollback.ExitCode -notin @(0, 3010)) {
            throw "Installation failed and rollback also failed with exit code $($rollback.ExitCode); preserve the installation for manual recovery. Original error: $($_.Exception.Message)"
        }
    }
    throw
}
