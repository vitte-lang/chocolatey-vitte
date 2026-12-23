[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [Parameter(Mandatory = $true)][string]$ValidationManifest,
    [Parameter(Mandatory = $true)][string]$ValidationRunId
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

try {
    if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) { throw "Package file does not exist: $PackagePath" }
    if (-not (Test-Path -LiteralPath $ValidationManifest -PathType Leaf)) { throw 'Native Windows validation evidence is required before publication.' }
    if ($ValidationRunId -notmatch '^\d+$') { throw 'A trusted native-validation workflow run ID is required.' }
    if (-not $env:GITHUB_TOKEN -or -not $env:GITHUB_REPOSITORY) { throw 'GitHub run provenance cannot be verified without the workflow token and repository context.' }
    if (-not $env:CHOCO_API_KEY) { throw 'CHOCO_API_KEY must be configured in the protected chocolatey-publishing environment.' }
    $headers = @{ Authorization = "Bearer $env:GITHUB_TOKEN"; 'User-Agent' = 'vitte-chocolatey-publisher' }
    $run = Invoke-RestMethod -Headers $headers -Uri "https://api.github.com/repos/$env:GITHUB_REPOSITORY/actions/runs/$ValidationRunId"
    if ($run.path -notmatch '^\.github/workflows/native-validation\.yml(@.*)?$' -or
        $run.head_repository.full_name -cne $env:GITHUB_REPOSITORY -or
        $run.head_branch -cne 'main' -or $run.event -notin @('push', 'workflow_dispatch') -or
        $run.head_sha -cne $env:GITHUB_SHA -or
        $run.status -cne 'completed' -or $run.conclusion -cne 'success' -or
        $run.id.ToString() -cne $ValidationRunId) {
        throw 'Only a fresh artifact from a successful native-validation workflow run on this repository main branch may be published.'
    }
    $report = Get-Content -LiteralPath $ValidationManifest -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $report -or -not $report.checks -or -not $report.PSObject.Properties['prerelease'] -or
        $report.prerelease -isnot [bool]) {
        throw 'Validation report must contain a checks object and an explicit boolean prerelease field.'
    }
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $lock = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'SOURCES\upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $lock[$Matches[1]] = $Matches[2] }
    }
    $checks = @(
        'compiler_starts', 'qbe_emits_amd64_win_assembly', 'assembler_generates_pe_coff_objects',
        'linker_generates_pe', 'generated_executable_runs', 'compiler_only_smoke',
        'memory_runtime', 'external_calls', 'installer_silent_install', 'installer_upgrade',
        'installer_uninstall', 'package_install', 'package_compile_run', 'package_upgrade',
        'package_uninstall'
    )
    if ($report.schema_version -ne 1 -or $report.product -ne 'Vitte' -or
        $report.native_windows -ne $true -or $report.architecture -ne 'x86_64' -or
        $report.version -cne $lock['upstream_version'] -or
        $report.tag -cne $lock['upstream_tag'] -or
        ([string][bool]$report.prerelease).ToLowerInvariant() -cne $lock['upstream_prerelease'] -or
        $report.package_version -cne $lock['chocolatey_version'] -or
        $report.source_revision -cne $lock['upstream_commit'] -or
        $report.validation_run_id.ToString() -cne $ValidationRunId -or
        $report.validation_run_sha -cne $run.head_sha) {
        throw 'Only an end-to-end validated native Windows x86_64 package may be published.'
    }
    foreach ($check in $checks) { if ($report.checks.$check -ne $true) { throw "Required validation check is missing or false: $check." } }
    $hashPath = $PackagePath + '.sha256'
    if (-not (Test-Path -LiteralPath $hashPath -PathType Leaf)) { throw 'A generated .nupkg SHA-256 sidecar is required.' }
    $expectedHash = ((Get-Content -LiteralPath $hashPath -Raw).Trim() -split '\s+')[0]
    $actualHash = (Get-FileHash -LiteralPath $PackagePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($expectedHash -cne $actualHash) { throw 'The .nupkg SHA-256 does not match its sidecar.' }
    if ($report.package_sha256 -cne $actualHash) { throw 'The tested package SHA-256 does not match this .nupkg.' }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead([IO.Path]::GetFullPath($PackagePath))
    try {
        $nuspecEntry = $archive.Entries | Where-Object { $_.FullName -match '(^|/)vitte\.nuspec$' } | Select-Object -First 1
        if (-not $nuspecEntry) { throw 'The .nupkg contains no vitte.nuspec.' }
        $reader = [IO.StreamReader]::new($nuspecEntry.Open())
        try { [xml]$packageNuspec = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $namespace = [System.Xml.XmlNamespaceManager]::new($packageNuspec.NameTable)
        $namespace.AddNamespace('n', 'http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd')
        if ($packageNuspec.SelectSingleNode('/n:package/n:metadata/n:id', $namespace).InnerText -cne 'vitte' -or
            $packageNuspec.SelectSingleNode('/n:package/n:metadata/n:version', $namespace).InnerText -cne $lock['chocolatey_version']) {
            throw 'The .nupkg ID or version does not match the validated upstream release.'
        }
    } finally {
        $archive.Dispose()
    }
    $existingPackage = Join-Path ([IO.Path]::GetTempPath()) ('vitte-existing-' + [Guid]::NewGuid().ToString('N') + '.nupkg')
    try {
        $packageUri = "https://community.chocolatey.org/api/v2/package/vitte/$($lock['chocolatey_version'])"
        $existingHash = $null
        try {
            Invoke-WebRequest -Uri $packageUri -OutFile $existingPackage -UseBasicParsing
            $existingHash = (Get-FileHash -LiteralPath $existingPackage -Algorithm SHA256).Hash.ToLowerInvariant()
        } catch {
            $statusCode = 0
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) { $statusCode = [int]$_.Exception.Response.StatusCode }
            if ($statusCode -ne 404) { throw "Could not safely check whether this package version was already published: $($_.Exception.Message)" }
        }
        if ($existingHash) {
            if ($existingHash -cne $actualHash) { throw 'This Chocolatey version already exists with a different SHA-256; refusing to overwrite or treat it as success.' }
            Write-Output 'The exact package version and SHA-256 are already published; treating this retry as successful.'
            return
        }
    } finally {
        if (Test-Path -LiteralPath $existingPackage -PathType Leaf) { Remove-Item -LiteralPath $existingPackage -Force }
    }

    $choco = Get-Command 'choco.exe', 'choco' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $choco) { throw 'Chocolatey CLI is required to publish the package.' }
    & $choco.Source 'push' $PackagePath '--source' 'https://push.chocolatey.org/' '--api-key' $env:CHOCO_API_KEY
    $pushExitCode = $LASTEXITCODE
    $publishedPackage = Join-Path ([IO.Path]::GetTempPath()) ('vitte-published-' + [Guid]::NewGuid().ToString('N') + '.nupkg')
    try {
        Invoke-WebRequest -Uri $packageUri -OutFile $publishedPackage -UseBasicParsing
        $publishedHash = (Get-FileHash -LiteralPath $publishedPackage -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($publishedHash -cne $actualHash) { throw 'The publicly downloaded package does not match the validated SHA-256.' }
        if ($pushExitCode -ne 0) {
            Write-Output 'Chocolatey accepted the exact package before the push response failed; treating the retry as successful.'
        } else {
            Write-Output 'Chocolatey package push succeeded and the public package SHA-256 was verified.'
        }
    } catch {
        if ($pushExitCode -ne 0) {
            throw "choco push failed with exit code $pushExitCode and the public package could not be verified: $($_.Exception.Message)"
        }
        throw "choco push reported success, but the public package could not be verified: $($_.Exception.Message)"
    } finally {
        if (Test-Path -LiteralPath $publishedPackage -PathType Leaf) { Remove-Item -LiteralPath $publishedPackage -Force }
    }
} catch {
    [Console]::Error.WriteLine(('Chocolatey publication blocked: ' + $_.Exception.Message))
    exit 3
}
