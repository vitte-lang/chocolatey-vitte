[CmdletBinding()]
param(
    [switch]$Check,
    [switch]$SyncUpstream,
    [switch]$NormalizeOnly,
    [string]$Version,
    [string]$Tag,
    [string]$Commit
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$lockPath = Join-Path $root 'SOURCES\upstream.lock'
$nuspecPath = Join-Path $root 'package\vitte.nuspec'

function ConvertTo-ChocolateyVersion {
    param([Parameter(Mandatory = $true)][string]$SourceVersion)

    $value = $SourceVersion.Trim()
    if ($value -match '^(\d+)\.\d+_(\d+)\.(\d+)_(\d+)$') {
        $parts = @($Matches[1], $Matches[2], $Matches[3], $Matches[4])
    } elseif ($value -match '^(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?$') {
        $parts = @($Matches[1], $Matches[2], $Matches[3])
        if ($Matches[4]) { $parts += $Matches[4] }
    } else {
        throw "Unsupported upstream version format: '$value'."
    }

    foreach ($part in $parts) {
        $number = 0
        if (-not [int]::TryParse($part, [ref]$number) -or $number -lt 0) {
            throw "Version component is outside NuGet's supported numeric range: '$part'."
        }
    }
    return ($parts -join '.')
}

function Read-VitteLock {
    $values = @{}
    foreach ($line in Get-Content -LiteralPath $lockPath) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $separator = $line.IndexOf('=')
        if ($separator -lt 1) { throw "Invalid upstream lock entry: $line" }
        $values[$line.Substring(0, $separator)] = $line.Substring($separator + 1)
    }
    return $values
}

function Get-LatestUpstreamRelease {
    $headers = @{ 'User-Agent' = 'vitte-chocolatey-version-sync' }
    $releases = @(Invoke-RestMethod -Headers $headers -Uri 'https://api.github.com/repos/vitte-lang/vitte/releases?per_page=1')
    if ($releases.Count -eq 0) { throw 'No published upstream release is available to synchronize.' }
    $release = $releases[0]
    $tagName = [string]$release.tag_name
    if (-not $tagName) { throw 'Latest upstream release has no tag name.' }
    $sourceVersion = (Invoke-WebRequest -Headers $headers -Uri "https://raw.githubusercontent.com/vitte-lang/vitte/$tagName/VERSION").Content.Trim()
    $commitInfo = Invoke-RestMethod -Headers $headers -Uri "https://api.github.com/repos/vitte-lang/vitte/commits/$tagName"
    return [pscustomobject]@{
        Version = $sourceVersion
        Tag = $tagName
        Commit = [string]$commitInfo.sha
    }
}

try {
    if ($NormalizeOnly) {
        if (-not $Version -or $Check -or $SyncUpstream) { throw 'Use -NormalizeOnly with -Version only.' }
        ConvertTo-ChocolateyVersion -SourceVersion $Version
        return
    }
    if ($Check -and ($SyncUpstream -or $Version -or $Tag -or $Commit)) {
        throw '-Check cannot be combined with synchronization arguments.'
    }
    if (-not $Check -and -not $SyncUpstream -and -not $Version) {
        throw 'Specify -Check, -SyncUpstream, or -Version.'
    }
    if ($SyncUpstream) {
        if ($Version -or $Tag -or $Commit) { throw '-SyncUpstream cannot be combined with explicit version arguments.' }
        $release = Get-LatestUpstreamRelease
        $Version = $release.Version
        $Tag = $release.Tag
        $Commit = $release.Commit
    }

    $lock = Read-VitteLock
    if ($Check) {
        $expected = ConvertTo-ChocolateyVersion -SourceVersion $lock['upstream_version']
        if ($expected -ne $lock['chocolatey_version']) {
            throw "Chocolatey version drift: expected $expected, found $($lock['chocolatey_version'])."
        }
        [xml]$nuspec = Get-Content -LiteralPath $nuspecPath -Raw
        $namespace = [System.Xml.XmlNamespaceManager]::new($nuspec.NameTable)
        $namespace.AddNamespace('n', 'http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd')
        $idNode = $nuspec.SelectSingleNode('/n:package/n:metadata/n:id', $namespace)
        $versionNode = $nuspec.SelectSingleNode('/n:package/n:metadata/n:version', $namespace)
        if (-not $idNode -or $idNode.InnerText -ne 'vitte') { throw 'Nuspec package ID must be vitte.' }
        if (-not $versionNode -or $versionNode.InnerText -ne $lock['chocolatey_version']) {
            throw 'Nuspec version does not match the normalized upstream version.'
        }
        if ($lock['upstream_commit'] -notmatch '^[0-9a-f]{40}$') { throw 'Upstream commit must be a full lowercase Git SHA.' }
        Write-Output "Version metadata is synchronized: $($lock['upstream_version']) => $($lock['chocolatey_version'])."
        return
    }

    if (-not $Version) { throw 'A source version is required.' }
    $packageVersion = ConvertTo-ChocolateyVersion -SourceVersion $Version
    if ($Tag -and $Tag -notmatch '^[A-Za-z0-9._-]+$') { throw 'Upstream release tag contains unsupported characters.' }
    if ($Commit -and $Commit -notmatch '^[0-9a-fA-F]{40}$') { throw 'Upstream commit must be a full 40-character Git SHA.' }
    if ($SyncUpstream -and (-not $Tag -or -not $Commit)) { throw 'Upstream release tag and commit are required.' }

    $lock['upstream_version'] = $Version.Trim()
    $lock['chocolatey_version'] = $packageVersion
    if ($Tag) { $lock['upstream_tag'] = $Tag }
    if ($Commit) { $lock['upstream_commit'] = $Commit.ToLowerInvariant() }
    $lock['native_windows_validated'] = 'false'
    $orderedKeys = @('upstream_repo', 'upstream_version', 'upstream_tag', 'upstream_commit', 'chocolatey_version', 'native_windows_validated')
    $lockContent = (($orderedKeys | ForEach-Object { "$_=$($lock[$_])" }) -join [Environment]::NewLine) + [Environment]::NewLine
    [IO.File]::WriteAllText($lockPath, $lockContent, [Text.UTF8Encoding]::new($false))

    $nuspecContent = Get-Content -LiteralPath $nuspecPath -Raw
    $updatedNuspec = [regex]::Replace($nuspecContent, '<version>[^<]+</version>', "<version>$packageVersion</version>", 1)
    if ($updatedNuspec -eq $nuspecContent) { throw 'Could not update the nuspec package version.' }
    [IO.File]::WriteAllText($nuspecPath, $updatedNuspec, [Text.UTF8Encoding]::new($false))
    Write-Output "Synchronized Vitte $($lock['upstream_version']) as Chocolatey $packageVersion. Native validation remains false."
} catch {
    [Console]::Error.WriteLine(('Chocolatey version synchronization failed: ' + $_.Exception.Message))
    exit 1
}
