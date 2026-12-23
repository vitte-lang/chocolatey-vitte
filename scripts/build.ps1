[CmdletBinding()]
param(
    [string]$ValidationManifest = (Join-Path $PSScriptRoot '..\artifacts\windows-validation.json'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\artifacts'),
    [switch]$PreflightOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'ValidationEvidence.ps1')

try {
    $manifestPath = [IO.Path]::GetFullPath($ValidationManifest)
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        if ($PreflightOnly) {
            Write-Output 'Build gate correctly blocks: no native Windows validation manifest is present.'
            return
        }
        throw 'No native Windows validation manifest is present; refusing to build a Chocolatey package.'
    }

    $expectedWorkflowRef = "$env:GITHUB_REPOSITORY/.github/workflows/native-validation.yml@refs/heads/main"
    if ($env:GITHUB_ACTIONS -cne 'true' -or
        $env:GITHUB_REPOSITORY -cne 'vitte-lang/chocolatey-vitte' -or
        $env:GITHUB_WORKFLOW_REF -cne $expectedWorkflowRef -or
        $env:GITHUB_REF -cne 'refs/heads/main' -or
        $env:GITHUB_EVENT_NAME -notin @('push', 'workflow_dispatch') -or
        $env:GITHUB_RUN_ID -notmatch '^\d+$' -or
        $env:GITHUB_SHA -notmatch '^[0-9a-f]{40}$') {
        throw 'A package can only be built inside the trusted native-validation workflow on the repository main branch.'
    }

    $report = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-VitteValidationManifestShape -Report $report
    if ($report.validation_run_id.ToString() -cne $env:GITHUB_RUN_ID -or
        $report.validation_run_sha -cne $env:GITHUB_SHA) {
        throw 'Validation evidence does not belong to this trusted native-validation workflow run and commit.'
    }
    $lock = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'SOURCES\upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $lock[$Matches[1]] = $Matches[2] }
    }
    if ($lock['upstream_prerelease'] -notin @('true', 'false')) { throw 'The upstream prerelease status is missing or invalid.' }
    $expectedChecks = @(
        'compiler_starts',
        'qbe_emits_amd64_win_assembly',
        'assembler_generates_pe_coff_objects',
        'linker_generates_pe',
        'generated_executable_runs',
        'compiler_only_smoke',
        'memory_runtime',
        'external_calls'
    )
    if ($report.schema_version -ne 1 -or $report.product -ne 'Vitte' -or
        $report.native_windows -ne $true -or $report.architecture -ne 'x86_64' -or
        $report.version -ne $lock['upstream_version'] -or
        $report.package_version -ne $lock['chocolatey_version'] -or
        $report.source_revision -ne $lock['upstream_commit'] -or
        $report.tag -cne $lock['upstream_tag'] -or
        ([string][bool]$report.prerelease).ToLowerInvariant() -cne $lock['upstream_prerelease']) {
        throw 'Validation evidence does not match the locked Vitte release, architecture, and source revision.'
    }
    foreach ($check in $expectedChecks) {
        if ($report.checks.$check -ne $true) { throw "Native validation is incomplete: checks.$check must be true." }
    }
    $expectedInstallerUrl = "https://github.com/vitte-lang/vitte/releases/download/$([Uri]::EscapeDataString([string]$report.tag))/Vitte-$($report.version)-Setup-x64.exe"
    if ($report.installer_url -cne $expectedInstallerUrl) {
        throw 'Validation evidence must identify the official installer for the exact locked release tag and version.'
    }
    if ($report.installer_sha256 -notmatch '^[0-9a-fA-F]{64}$') {
        throw 'Validation evidence must provide the actual installer SHA-256.'
    }
    if ($PreflightOnly) {
        Write-Output 'Build gate passed: the run-bound native validation manifest is valid.'
        return
    }

    $choco = Get-Command 'choco.exe', 'choco' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $choco) { throw 'Chocolatey CLI is required to create a .nupkg.' }

    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-' + [Guid]::NewGuid().ToString('N'))
    $sourcePackage = Join-Path $root 'package'
    $stagedPackage = Join-Path $temporary 'package'
    $downloadPath = Join-Path $temporary 'Vitte-Setup-x64.exe'
    try {
        New-Item -ItemType Directory -Path $stagedPackage -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $sourcePackage 'vitte.nuspec') -Destination $stagedPackage
        Copy-Item -LiteralPath (Join-Path $sourcePackage 'tools') -Destination $stagedPackage -Recurse
        Invoke-WebRequest -Uri $report.installer_url -OutFile $downloadPath -UseBasicParsing
        $actualHash = (Get-FileHash -LiteralPath $downloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $report.installer_sha256.ToLowerInvariant()) { throw 'Downloaded official installer SHA-256 does not match the validation report.' }

        $toolDirectory = Join-Path $stagedPackage 'tools'
        $releaseMetadata = [ordered]@{
            schema_version = 1
            upstream_version = [string]$report.version
            upstream_tag = [string]$report.tag
            upstream_prerelease = [bool]$report.prerelease
            chocolatey_version = [string]$report.package_version
            installer_url = [string]$report.installer_url
            installer_sha256 = $actualHash
            source_revision = [string]$report.source_revision
        } | ConvertTo-Json
        [IO.File]::WriteAllText((Join-Path $toolDirectory 'vitte-release.json'), $releaseMetadata + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
        $nuspecPath = Join-Path $stagedPackage 'vitte.nuspec'
        $nuspec = Get-Content -LiteralPath $nuspecPath -Raw
        $nuspec = [regex]::Replace($nuspec, '<version>[^<]+</version>', "<version>$($report.package_version)</version>", 1)
        [IO.File]::WriteAllText($nuspecPath, $nuspec, [Text.UTF8Encoding]::new($false))

        $output = [IO.Path]::GetFullPath($OutputDirectory)
        New-Item -ItemType Directory -Path $output -Force | Out-Null
        $packagePath = Join-Path $output "vitte.$($report.package_version).nupkg"
        if (Test-Path -LiteralPath $packagePath) { throw "Refusing to overwrite an existing Chocolatey package: $packagePath" }
        Push-Location $stagedPackage
        try {
            & $choco.Source 'pack' 'vitte.nuspec' '--outputdirectory' $output
            if ($LASTEXITCODE -ne 0) { throw "choco pack failed with exit code $LASTEXITCODE." }
        } finally {
            Pop-Location
        }
        if (-not (Test-Path -LiteralPath $packagePath -PathType Leaf)) { throw 'choco pack did not create its expected package.' }
        $packageHash = (Get-FileHash -LiteralPath $packagePath -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText($packagePath + '.sha256', "$packageHash  $([IO.Path]::GetFileName($packagePath))`n", [Text.Encoding]::ASCII)
        Write-Output "Built validated package: $packagePath"
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
    }
} catch {
    [Console]::Error.WriteLine(('Chocolatey package build blocked: ' + $_.Exception.Message))
    exit 3
}
