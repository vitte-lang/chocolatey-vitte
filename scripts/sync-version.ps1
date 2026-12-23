[CmdletBinding()]
param(
    [switch]$Check,
    [switch]$CheckLatest,
    [switch]$SyncUpstream,
    [switch]$NormalizeOnly,
    [switch]$CompareOnly,
    [string]$Version,
    [string]$OtherVersion,
    [string]$Tag,
    [string]$Commit,
    [switch]$Prerelease
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$lockPath = Join-Path $root 'SOURCES\upstream.lock'
$nuspecPath = Join-Path $root 'package\vitte.nuspec'

function ConvertTo-ChocolateyVersion {
    param(
        [Parameter(Mandatory = $true)][string]$SourceVersion,
        [string]$PrereleaseTag
    )

    $value = $SourceVersion.Trim()
    $labelParts = @()
    $canonicalParts = @()
    if ($value -match '^(\d+)\.(\d+)_(\d+)\.(\d+)_(\d+)$') {
        $major = [System.Numerics.BigInteger]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
        $encodedMajor = [System.Numerics.BigInteger]::Add([System.Numerics.BigInteger]::Multiply($major, [System.Numerics.BigInteger]::Parse('3')), [System.Numerics.BigInteger]::One)
        if ($encodedMajor -gt [int]::MaxValue) { throw 'The source major version cannot be represented as a NuGet version component.' }
        $parts = @($encodedMajor.ToString([Globalization.CultureInfo]::InvariantCulture), $Matches[2], $Matches[3])
        $year = [System.Numerics.BigInteger]::Parse($Matches[4], [Globalization.CultureInfo]::InvariantCulture)
        $revision = [System.Numerics.BigInteger]::Parse($Matches[5], [Globalization.CultureInfo]::InvariantCulture)
        $revisionBase = [System.Numerics.BigInteger]::Parse('10000', [Globalization.CultureInfo]::InvariantCulture)
        if ($revision -ge $revisionBase) { throw 'The source revision must be below 10000 to preserve release ordering.' }
        $encoded = [System.Numerics.BigInteger]::Add(
            [System.Numerics.BigInteger]::Multiply($year, $revisionBase),
            [System.Numerics.BigInteger]::Add($revision, [System.Numerics.BigInteger]::One)
        )
        if ($encoded -gt [int]::MaxValue) { throw 'The source year/revision pair cannot be represented as a NuGet version component.' }
        $parts += $encoded.ToString([Globalization.CultureInfo]::InvariantCulture)
    } elseif ($value -match '^(\d+)\.(\d+)_(\d+)\.(\d+)$') {
        $major = [System.Numerics.BigInteger]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
        $encodedMajor = [System.Numerics.BigInteger]::Multiply($major, [System.Numerics.BigInteger]::Parse('3'))
        if ($encodedMajor -gt [int]::MaxValue) { throw 'The source major version cannot be represented as a NuGet version component.' }
        $encodedYear = [System.Numerics.BigInteger]::Add(
            [System.Numerics.BigInteger]::Parse($Matches[4], [Globalization.CultureInfo]::InvariantCulture),
            [System.Numerics.BigInteger]::One
        )
        if ($encodedYear -gt [int]::MaxValue) { throw 'The source year cannot be represented as a NuGet version component.' }
        $parts = @($encodedMajor.ToString([Globalization.CultureInfo]::InvariantCulture), $Matches[2], $Matches[3], $encodedYear.ToString([Globalization.CultureInfo]::InvariantCulture))
    } elseif ($value -match '^(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$') {
        if ($Matches[4]) {
            $major = [System.Numerics.BigInteger]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
            $encodedMajor = [System.Numerics.BigInteger]::Add([System.Numerics.BigInteger]::Multiply($major, [System.Numerics.BigInteger]::Parse('3')), [System.Numerics.BigInteger]::Parse('2'))
            if ($encodedMajor -gt [int]::MaxValue) { throw 'The source major version cannot be represented as a NuGet version component.' }
            $encodedBuild = [System.Numerics.BigInteger]::Add(
                [System.Numerics.BigInteger]::Parse($Matches[4], [Globalization.CultureInfo]::InvariantCulture),
                [System.Numerics.BigInteger]::One
            )
            if ($encodedBuild -gt [int]::MaxValue) { throw 'The source build component cannot be represented as a NuGet version component.' }
            $parts = @($encodedMajor.ToString([Globalization.CultureInfo]::InvariantCulture), $Matches[2], $Matches[3], $encodedBuild.ToString([Globalization.CultureInfo]::InvariantCulture))
        } else {
            $parts = @($Matches[1], $Matches[2], $Matches[3])
        }
        $sourcePrerelease = [string]$Matches[5]
        if ($sourcePrerelease) {
            $labelParts += @('upstream', 'source-version')
            foreach ($identifier in $sourcePrerelease.Split('.')) {
                if ($identifier -match '^\d+$') {
                    if ($identifier.Length -gt 1 -and $identifier.StartsWith('0')) {
                        throw 'Numeric SemVer prerelease identifiers cannot contain leading zeroes.'
                    }
                    $labelParts += $identifier
                } else {
                    $labelParts += $identifier.ToLowerInvariant()
                }
            }
        }
    } else {
        throw "Unsupported upstream version format: '$value'."
    }

    foreach ($part in $parts) {
        $number = 0
        if (-not [int]::TryParse($part, [ref]$number) -or $number -lt 0) {
            throw "Version component is outside NuGet's supported numeric range: '$part'."
        }
        $canonicalParts += $number.ToString([Globalization.CultureInfo]::InvariantCulture)
    }
    $parts = $canonicalParts
    if ($PrereleaseTag) {
        $tagBytes = [Text.Encoding]::UTF8.GetBytes($PrereleaseTag)
        $tagLabel = [BitConverter]::ToString($tagBytes).Replace('-', '').ToLowerInvariant()
        if (-not $tagLabel) { throw 'The upstream prerelease tag cannot be empty.' }
        if ($labelParts.Count -eq 0) { $labelParts += @('upstream', 'release-tag') }
        else { $labelParts += 'release-tag' }
        $labelParts += $tagLabel
    }
    $normalized = $parts -join '.'
    if ($labelParts.Count -gt 0) { $normalized += "-$($labelParts -join '.')" }
    return $normalized
}

function Compare-ChocolateyVersions {
    param(
        [Parameter(Mandatory = $true)][string]$Left,
        [Parameter(Mandatory = $true)][string]$Right
    )
    $parsed = @()
    foreach ($candidate in @($Left, $Right)) {
        if ($candidate -match '^(\d+(?:\.\d+){0,3})(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$') {
            $numericText = $Matches[1]
            $prereleaseText = $Matches[2]
        } else {
            throw "Invalid normalized Chocolatey version: '$candidate'."
        }
        $prerelease = @()
        if ($prereleaseText) { $prerelease = @($prereleaseText.Split('.')) }
        $parsed += [pscustomobject]@{
            Numeric = @($numericText.Split('.') | ForEach-Object {
                [System.Numerics.BigInteger]::Parse($_, [Globalization.CultureInfo]::InvariantCulture)
            })
            Prerelease = $prerelease
        }
    }

    $leftParts = $parsed[0].Numeric
    $rightParts = $parsed[1].Numeric
    for ($index = 0; $index -lt [Math]::Max($leftParts.Count, $rightParts.Count); $index++) {
        $leftPart = if ($index -lt $leftParts.Count) { $leftParts[$index] } else { [System.Numerics.BigInteger]::Zero }
        $rightPart = if ($index -lt $rightParts.Count) { $rightParts[$index] } else { [System.Numerics.BigInteger]::Zero }
        if ($leftPart -lt $rightPart) { return -1 }
        if ($leftPart -gt $rightPart) { return 1 }
    }

    $leftPrerelease = $parsed[0].Prerelease
    $rightPrerelease = $parsed[1].Prerelease
    if ($leftPrerelease.Count -eq 0 -and $rightPrerelease.Count -gt 0) { return 1 }
    if ($leftPrerelease.Count -gt 0 -and $rightPrerelease.Count -eq 0) { return -1 }
    for ($index = 0; $index -lt [Math]::Min($leftPrerelease.Count, $rightPrerelease.Count); $index++) {
        $leftIdentifier = [string]$leftPrerelease[$index]
        $rightIdentifier = [string]$rightPrerelease[$index]
        $leftNumeric = $leftIdentifier -match '^\d+$'
        $rightNumeric = $rightIdentifier -match '^\d+$'
        if ($leftNumeric -and $rightNumeric) {
            $leftNumber = [System.Numerics.BigInteger]::Parse($leftIdentifier, [Globalization.CultureInfo]::InvariantCulture)
            $rightNumber = [System.Numerics.BigInteger]::Parse($rightIdentifier, [Globalization.CultureInfo]::InvariantCulture)
            if ($leftNumber -lt $rightNumber) { return -1 }
            if ($leftNumber -gt $rightNumber) { return 1 }
        } elseif ($leftNumeric) {
            return -1
        } elseif ($rightNumeric) {
            return 1
        } else {
            $comparison = [StringComparer]::OrdinalIgnoreCase.Compare($leftIdentifier, $rightIdentifier)
            if ($comparison -lt 0) { return -1 }
            if ($comparison -gt 0) { return 1 }
        }
    }
    if ($leftPrerelease.Count -lt $rightPrerelease.Count) { return -1 }
    if ($leftPrerelease.Count -gt $rightPrerelease.Count) { return 1 }
    return 0
}

function Get-SourceVersionFamily {
    param([Parameter(Mandatory = $true)][string]$SourceVersion)
    if ($SourceVersion -match '^\d+\.\d+_\d+\.\d+_\d+$') { return 'custom-five' }
    if ($SourceVersion -match '^\d+\.\d+_\d+\.\d+$') { return 'custom-four' }
    if ($SourceVersion -match '^\d+\.\d+\.\d+\.\d+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$') { return 'semver-four' }
    if ($SourceVersion -match '^\d+\.\d+\.\d+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$') { return 'semver-three' }
    throw "Unsupported upstream version format: '$SourceVersion'."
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
    $sourceVersion = (Invoke-WebRequest -Headers $headers -Uri "https://raw.githubusercontent.com/vitte-lang/vitte/$tagName/VERSION" -UseBasicParsing).Content.Trim()
    $commitInfo = Invoke-RestMethod -Headers $headers -Uri "https://api.github.com/repos/vitte-lang/vitte/commits/$tagName"
    return [pscustomobject]@{
        Version = $sourceVersion
        Tag = $tagName
        Commit = [string]$commitInfo.sha
        Prerelease = [bool]$release.prerelease
    }
}

function Write-AtomicText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $directory = Split-Path -Parent $Path
    $suffix = [Guid]::NewGuid().ToString('N')
    $temporary = Join-Path $directory ('.' + [IO.Path]::GetFileName($Path) + '.' + $suffix + '.tmp')
    $backup = Join-Path $directory ('.' + [IO.Path]::GetFileName($Path) + '.' + $suffix + '.bak')
    try {
        [IO.File]::WriteAllText($temporary, $Content, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($temporary, $Path, $backup)
        } else {
            [IO.File]::Move($temporary, $Path)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        if ([IO.File]::Exists($backup)) { [IO.File]::Delete($backup) }
    }
}

try {
    if ($NormalizeOnly) {
        if (-not $Version -or $Check -or $CheckLatest -or $SyncUpstream -or $Commit -or $CompareOnly -or $OtherVersion) { throw 'Use -NormalizeOnly with -Version and an optional -Tag.' }
        $normalizerTag = if ($Prerelease) { $Tag } else { '' }
        ConvertTo-ChocolateyVersion -SourceVersion $Version -PrereleaseTag $normalizerTag
        return
    }
    if ($CompareOnly) {
        if (-not $Version -or -not $OtherVersion -or $Check -or $CheckLatest -or $SyncUpstream -or $Tag -or $Commit -or $Prerelease) {
            throw 'Use -CompareOnly with -Version and -OtherVersion.'
        }
        Compare-ChocolateyVersions -Left $Version -Right $OtherVersion
        return
    }
    if (($Check -or $CheckLatest) -and ($SyncUpstream -or $Version -or $Tag -or $Commit -or $Prerelease)) {
        throw '-Check cannot be combined with synchronization arguments.'
    }
    if (-not $Check -and -not $CheckLatest -and -not $SyncUpstream -and -not $Version) {
        throw 'Specify -Check, -SyncUpstream, or -Version.'
    }
    if ($SyncUpstream) {
        if ($Version -or $Tag -or $Commit -or $Prerelease) { throw '-SyncUpstream cannot be combined with explicit version arguments.' }
        $release = Get-LatestUpstreamRelease
        $Version = $release.Version
        $Tag = $release.Tag
        $Commit = $release.Commit
        $Prerelease = $release.Prerelease
    }
    $prereleaseExplicit = $SyncUpstream -or $PSBoundParameters.ContainsKey('Prerelease')

    $lock = Read-VitteLock
    if ($Check -or $CheckLatest) {
        $prereleaseTag = if ($lock['upstream_prerelease'] -eq 'true') { $lock['upstream_tag'] } else { '' }
        $expected = ConvertTo-ChocolateyVersion -SourceVersion $lock['upstream_version'] -PrereleaseTag $prereleaseTag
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
        if ($lock['upstream_prerelease'] -notin @('true', 'false')) { throw 'Upstream prerelease metadata must be true or false.' }
        if ($CheckLatest) {
            $latest = Get-LatestUpstreamRelease
            if ($latest.Version -cne $lock['upstream_version'] -or $latest.Tag -cne $lock['upstream_tag'] -or
                $latest.Commit -cne $lock['upstream_commit'] -or $latest.Prerelease -ne ($lock['upstream_prerelease'] -eq 'true')) {
                throw "The upstream lock is stale; latest release is $($latest.Tag) at $($latest.Commit)."
            }
        }
        Write-Output "Version metadata is synchronized: $($lock['upstream_version']) => $($lock['chocolatey_version'])."
        return
    }

    if (-not $Version) { throw 'A source version is required.' }
    if (($Tag -and -not $Commit) -or ($Commit -and -not $Tag)) { throw 'An upstream tag and its full commit SHA must be supplied together.' }
    if ($Version.Trim() -cne $lock['upstream_version'] -and (-not $Tag -or -not $Commit)) {
        throw 'Changing the upstream version requires its matching release tag and commit SHA.'
    }
    $sourceVersionFamily = Get-SourceVersionFamily -SourceVersion $Version
    $lockedVersionFamily = Get-SourceVersionFamily -SourceVersion $lock['upstream_version']
    $advancingCustomRevision = $lockedVersionFamily -eq 'custom-four' -and
        $sourceVersionFamily -eq 'custom-five'
    if ($sourceVersionFamily -ne $lockedVersionFamily -and -not $advancingCustomRevision) {
        throw 'An upstream version-format transition requires a reviewed package-version migration; refusing a possible Chocolatey downgrade.'
    }
    if ($Tag -and $Tag -notmatch '^[A-Za-z0-9._-]+$') { throw 'Upstream release tag contains unsupported characters.' }
    if ($Commit -and $Commit -notmatch '^[0-9a-fA-F]{40}$') { throw 'Upstream commit must be a full 40-character Git SHA.' }
    $effectiveTag = if ($Tag) { $Tag } else { $lock['upstream_tag'] }
    $effectiveCommit = if ($Commit) { $Commit.ToLowerInvariant() } else { $lock['upstream_commit'] }
    $sameReleaseIdentity = $Version.Trim() -ceq $lock['upstream_version'] -and
        $effectiveTag -ceq $lock['upstream_tag'] -and $effectiveCommit -ceq $lock['upstream_commit']
    $isPrerelease = if ($prereleaseExplicit) {
        [bool]$Prerelease
    } elseif ($sameReleaseIdentity) {
        $lock['upstream_prerelease'] -eq 'true'
    } else {
        $false
    }
    $effectivePrerelease = if ($isPrerelease) { 'true' } else { 'false' }
    $prereleaseTag = if ($isPrerelease) { $effectiveTag } else { '' }
    if (-not $isPrerelease -and $Version.Trim() -ceq $lock['upstream_version'] -and
        ($effectiveTag -cne $lock['upstream_tag'] -or $effectiveCommit -cne $lock['upstream_commit'])) {
        throw 'A stable upstream release must advance VERSION before its tag or commit can change; refusing a Chocolatey version collision.'
    }
    $packageVersion = ConvertTo-ChocolateyVersion -SourceVersion $Version -PrereleaseTag $prereleaseTag
    $sameLockedRelease = $sameReleaseIdentity -and $effectivePrerelease -ceq $lock['upstream_prerelease']
    if ($packageVersion -cne $lock['chocolatey_version']) {
        if ((Compare-ChocolateyVersions -Left $packageVersion -Right $lock['chocolatey_version']) -le 0) {
            throw 'The candidate Chocolatey version would not advance the locked package version; refusing a downgrade or collision.'
        }
    } elseif (-not $sameLockedRelease) {
        throw 'The upstream release identity changed without producing a unique Chocolatey package version.'
    }

    $lock['upstream_version'] = $Version.Trim()
    $lock['chocolatey_version'] = $packageVersion
    $lock['upstream_tag'] = $effectiveTag
    $lock['upstream_commit'] = $effectiveCommit
    $lock['upstream_prerelease'] = $effectivePrerelease
    $lock['native_windows_validated'] = 'false'
    $orderedKeys = @('upstream_repo', 'upstream_version', 'upstream_tag', 'upstream_commit', 'upstream_prerelease', 'chocolatey_version', 'native_windows_validated')
    $lockContent = (($orderedKeys | ForEach-Object { "$_=$($lock[$_])" }) -join "`n") + "`n"
    $nuspecContent = Get-Content -LiteralPath $nuspecPath -Raw
    if ($nuspecContent -notmatch '<version>[^<]+</version>') { throw 'Could not find a nuspec package version element.' }
    $updatedNuspec = [regex]::Replace($nuspecContent, '<version>[^<]+</version>', "<version>$packageVersion</version>", 1)
    $originalLock = [IO.File]::ReadAllText($lockPath)
    $originalNuspec = [IO.File]::ReadAllText($nuspecPath)
    $normalizedOriginalLock = $originalLock -replace "`r`n?", "`n"
    if ($normalizedOriginalLock -ceq $lockContent -and $originalNuspec -ceq $updatedNuspec) {
        Write-Output "Upstream metadata is already current: $($lock['upstream_version']) => $packageVersion."
        return
    }
    try {
        if ($originalLock -cne $lockContent) { Write-AtomicText -Path $lockPath -Content $lockContent }
        if ($originalNuspec -cne $updatedNuspec) { Write-AtomicText -Path $nuspecPath -Content $updatedNuspec }
    } catch {
        $writeFailure = $_.Exception.Message
        try {
            Write-AtomicText -Path $lockPath -Content $originalLock
            Write-AtomicText -Path $nuspecPath -Content $originalNuspec
        } catch {
            throw "Metadata update failed ('$writeFailure') and automatic rollback failed ('$($_.Exception.Message)'). Restore SOURCES/upstream.lock and package/vitte.nuspec from version control."
        }
        throw "Metadata update failed; the prior lock and nuspec were restored. $writeFailure"
    }
    Write-Output "Synchronized Vitte $($lock['upstream_version']) as Chocolatey $packageVersion. Native validation remains false."
} catch {
    [Console]::Error.WriteLine(('Chocolatey version synchronization failed: ' + $_.Exception.Message))
    exit 1
}
