[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [Parameter(Mandatory = $true)][string]$ValidationManifest
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

try {
    if (-not $env:CHOCO_API_KEY) { throw 'CHOCO_API_KEY must be configured as a protected GitHub Actions secret.' }
    if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) { throw "Package file does not exist: $PackagePath" }
    if (-not (Test-Path -LiteralPath $ValidationManifest -PathType Leaf)) { throw 'Native Windows validation evidence is required before publication.' }
    $report = Get-Content -LiteralPath $ValidationManifest -Raw -Encoding UTF8 | ConvertFrom-Json
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $lock = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'SOURCES\upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $lock[$Matches[1]] = $Matches[2] }
    }
    $checks = @(
        'compiler_starts', 'qbe_emits_amd64_win_assembly', 'assembler_generates_pe_coff_objects',
        'linker_generates_pe', 'generated_executable_runs', 'compiler_only_smoke',
        'memory_runtime', 'external_calls', 'installer_silent_install', 'installer_upgrade',
        'installer_uninstall'
    )
    if ($report.schema_version -ne 1 -or $report.product -ne 'Vitte' -or
        $report.native_windows -ne $true -or $report.architecture -ne 'x86_64' -or
        $report.version -cne $lock['upstream_version'] -or
        $report.package_version -cne $lock['chocolatey_version'] -or
        $report.source_revision -cne $lock['upstream_commit']) {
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
    $choco = Get-Command 'choco.exe', 'choco' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $choco) { throw 'Chocolatey CLI is required to publish the package.' }
    & $choco.Source 'push' $PackagePath '--source' 'https://push.chocolatey.org/' '--api-key' $env:CHOCO_API_KEY
    if ($LASTEXITCODE -ne 0) { throw "choco push failed with exit code $LASTEXITCODE." }
} catch {
    [Console]::Error.WriteLine(('Chocolatey publication blocked: ' + $_.Exception.Message))
    exit 3
}
