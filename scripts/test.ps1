[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$versionScript = Join-Path $PSScriptRoot 'sync-version.ps1'

function Assert-Equal {
    param([string]$Expected, [string]$Actual, [string]$Message)
    if ($Expected -cne $Actual) { throw "$Message Expected '$Expected'; got '$Actual'." }
}

try {
    $normalizerOutput = & $versionScript -Version '1.0_12.2026_3' -NormalizeOnly
    Assert-Equal -Expected '1.12.2026.3' -Actual ([string]$normalizerOutput).Trim() -Message 'Chocolatey normalization failed.'

    & $versionScript -Check

    [xml]$nuspec = Get-Content -LiteralPath (Join-Path $root 'package\vitte.nuspec') -Raw
    $namespace = [System.Xml.XmlNamespaceManager]::new($nuspec.NameTable)
    $namespace.AddNamespace('n', 'http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd')
    foreach ($field in @('title', 'authors', 'projectUrl', 'packageSourceUrl', 'docsUrl', 'licenseUrl', 'description', 'tags')) {
        if (-not $nuspec.SelectSingleNode("/n:package/n:metadata/n:$field", $namespace)) { throw "Nuspec is missing metadata: $field." }
    }
    if ($nuspec.SelectSingleNode('/n:package/n:metadata/n:id', $namespace).InnerText -cne 'vitte') {
        throw 'Nuspec ID must be vitte.'
    }

    $buildOutput = & (Join-Path $PSScriptRoot 'build.ps1') -ValidationManifest (Join-Path $root 'artifacts\missing-validation.json') -PreflightOnly
    if (($buildOutput -join "`n") -notmatch 'correctly blocks') {
        throw 'The build gate did not fail closed when native Windows evidence was absent.'
    }
    if (Get-ChildItem -LiteralPath (Join-Path $root 'package') -Filter '*.nupkg' -Recurse -ErrorAction SilentlyContinue) {
        throw 'A .nupkg must not be present in the candidate source tree.'
    }

    Write-Output 'Metadata and fail-closed gate tests passed. No native compiler or installer test was performed.'
} catch {
    [Console]::Error.WriteLine(('Chocolatey metadata tests failed: ' + $_.Exception.Message))
    exit 1
}
