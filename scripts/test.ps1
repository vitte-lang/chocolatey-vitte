[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$testSupport = Join-Path $root 'tests\TestSupport.ps1'
. $testSupport
$versionScript = Join-Path $PSScriptRoot 'sync-version.ps1'
$temporary = $null

function Assert-Equal {
    param([string]$Expected, [string]$Actual, [string]$Message)
    if ($Expected -cne $Actual) { throw "$Message Expected '$Expected'; got '$Actual'." }
}

try {
    $normalizerOutput = & $versionScript -Version '1.0_12.2026_3' -NormalizeOnly
    Assert-Equal -Expected '4.0.12.20260004' -Actual ([string]$normalizerOutput).Trim() -Message 'Collision-free Chocolatey normalization failed.'
    $differentMinor = & $versionScript -Version '1.1_12.2026_3' -NormalizeOnly
    if ([string]$differentMinor -eq [string]$normalizerOutput) { throw 'Distinct upstream minor versions collided in the Chocolatey version.' }
    $differentRevision = & $versionScript -Version '1.0_12.2025_4' -NormalizeOnly
    if ([string]$differentRevision -eq [string]$normalizerOutput) { throw 'Distinct upstream year/revision pairs collided in the Chocolatey version.' }
    $lastRevision = & $versionScript -Version '1.0_12.2026_9999' -NormalizeOnly
    $nextYear = & $versionScript -Version '1.0_12.2027_0' -NormalizeOnly
    if ([version]$nextYear -le [version]$lastRevision) { throw 'The custom year/revision mapping is not monotonic across a year rollover.' }
    $unsupportedRevision = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', '1.0_12.2026_10000', '-NormalizeOnly'
    )
    if ($unsupportedRevision.ExitCode -eq 0) { throw 'An out-of-range custom revision was accepted.' }
    $leadingZeros = & $versionScript -Version '01.00_012.02026_003' -NormalizeOnly
    Assert-Equal -Expected ([string]$normalizerOutput).Trim() -Actual ([string]$leadingZeros).Trim() -Message 'Numeric source components are canonicalized for NuGet identity.'
    $prerelease = & $versionScript -Version '1.0_12.2026_3' -Tag 'Experimental_Version' -Prerelease -NormalizeOnly
    Assert-Equal -Expected '4.0.12.20260004-upstream.release-tag.4578706572696d656e74616c5f56657273696f6e' -Actual ([string]$prerelease).Trim() -Message 'Upstream prerelease status is preserved without lossy tag normalization.'
    $differentTag = & $versionScript -Version '1.0_12.2026_3' -Tag 'Experimental-Version' -Prerelease -NormalizeOnly
    if ([string]$differentTag -eq [string]$prerelease) { throw 'Distinct prerelease tags collided after normalization.' }
    $customFourPart = & $versionScript -Version '1.0_12.2026' -NormalizeOnly
    $semverFourPart = & $versionScript -Version '1.0.12.2026' -NormalizeOnly
    if ([string]$customFourPart -eq [string]$semverFourPart) { throw 'Distinct source version formats collided in the Chocolatey version.' }
    $customZeroYear = & $versionScript -Version '1.0_12.0' -NormalizeOnly
    $threePartSemVer = & $versionScript -Version '3.0.12' -NormalizeOnly
    if ([string]$customZeroYear -eq [string]$threePartSemVer) { throw 'A four-part source version normalized to the same NuGet identity as a three-part version.' }
    $zeroBuildSemVer = & $versionScript -Version '0.0.12.0' -NormalizeOnly
    $twoPartMajorSemVer = & $versionScript -Version '2.0.12' -NormalizeOnly
    if ([string]$zeroBuildSemVer -eq [string]$twoPartMajorSemVer) { throw 'A trailing-zero four-part source version collided after NuGet normalization.' }
    $stableSemVer = & $versionScript -Version '1.2.3' -NormalizeOnly
    Assert-Equal -Expected '1.2.3' -Actual ([string]$stableSemVer).Trim() -Message 'Stable SemVer remains unchanged.'
    $lowerCasePrerelease = & $versionScript -Version '1.2.3-alpha' -NormalizeOnly
    $upperCasePrerelease = & $versionScript -Version '1.2.3-Alpha' -NormalizeOnly
    Assert-Equal -Expected ([string]$lowerCasePrerelease).Trim() -Actual ([string]$upperCasePrerelease).Trim() -Message 'NuGet prerelease identifiers use case-insensitive identity.'
    $alphaTwo = & $versionScript -Version '1.2.3-alpha.2' -NormalizeOnly
    $alphaTen = & $versionScript -Version '1.2.3-alpha.10' -NormalizeOnly
    Assert-Equal -Expected '1.2.3-upstream.source-version.alpha.2' -Actual ([string]$alphaTwo).Trim() -Message 'SemVer prerelease identifiers retain their structure.'
    $prereleaseOrdering = & $versionScript -CompareOnly -Version ([string]$alphaTwo).Trim() -OtherVersion ([string]$alphaTen).Trim()
    Assert-Equal -Expected '-1' -Actual ([string]$prereleaseOrdering).Trim() -Message 'Numeric prerelease identifiers preserve upstream SemVer precedence.'
    $prereleaseToStable = & $versionScript -CompareOnly -Version '1.2.3-alpha' -OtherVersion '1.2.3'
    $stableToPrerelease = & $versionScript -CompareOnly -Version '1.2.3' -OtherVersion '1.2.3-alpha'
    Assert-Equal -Expected '-1' -Actual ([string]$prereleaseToStable).Trim() -Message 'Prerelease versions sort below stable versions.'
    Assert-Equal -Expected '1' -Actual ([string]$stableToPrerelease).Trim() -Message 'Stable versions sort above prerelease versions.'
    $sourceTagLikePrerelease = & $versionScript -Version '1.2.3-upstream.alpha' -NormalizeOnly
    $tagPrerelease = & $versionScript -Version '1.2.3' -Tag 'alpha' -Prerelease -NormalizeOnly
    if ([string]$sourceTagLikePrerelease -eq [string]$tagPrerelease) { throw 'Source prerelease labels collided with encoded upstream tags.' }
    $sourceEncodedLikeTag = & $versionScript -Version '1.2.3-upstream.61' -NormalizeOnly
    $singleCharacterTag = & $versionScript -Version '1.2.3' -Tag 'a' -Prerelease -NormalizeOnly
    if ([string]$sourceEncodedLikeTag -eq [string]$singleCharacterTag) {
        throw 'A source prerelease label collided with the encoded identifier of a release tag.'
    }

    $versionCheck = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @('-Check')
    if ($versionCheck.ExitCode -ne 0) {
        throw "The version metadata check failed with exit code $($versionCheck.ExitCode): $($versionCheck.Output)"
    }

    [xml]$nuspec = Get-Content -LiteralPath (Join-Path $root 'package\vitte.nuspec') -Raw
    $namespace = [System.Xml.XmlNamespaceManager]::new($nuspec.NameTable)
    $namespace.AddNamespace('n', 'http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd')
    foreach ($field in @('title', 'authors', 'projectUrl', 'packageSourceUrl', 'docsUrl', 'licenseUrl', 'description', 'tags')) {
        if (-not $nuspec.SelectSingleNode("/n:package/n:metadata/n:$field", $namespace)) { throw "Nuspec is missing metadata: $field." }
    }
    if ($nuspec.SelectSingleNode('/n:package/n:metadata/n:id', $namespace).InnerText -cne 'vitte') {
        throw 'Nuspec ID must be vitte.'
    }

    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-test-' + [Guid]::NewGuid().ToString('N'))
    $lockValues = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'SOURCES\upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $lockValues[$Matches[1]] = $Matches[2] }
    }
    $noOpArguments = @(
        '-Version', $lockValues['upstream_version'], '-Tag', $lockValues['upstream_tag'],
        '-Commit', $lockValues['upstream_commit']
    )
    if ($lockValues['upstream_prerelease'] -eq 'true') { $noOpArguments += '-Prerelease' }
    $lockBefore = [IO.File]::ReadAllText((Join-Path $root 'SOURCES\upstream.lock'))
    $nuspecBefore = [IO.File]::ReadAllText((Join-Path $root 'package\vitte.nuspec'))
    $noOpResult = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments $noOpArguments
    if ($noOpResult.ExitCode -ne 0 -or $noOpResult.Output -notmatch 'already current') {
        throw "An unchanged sync did not succeed as a no-op (exit $($noOpResult.ExitCode)): $($noOpResult.Output)"
    }
    if ($lockBefore -cne [IO.File]::ReadAllText((Join-Path $root 'SOURCES\upstream.lock')) -or
        $nuspecBefore -cne [IO.File]::ReadAllText((Join-Path $root 'package\vitte.nuspec'))) {
        throw 'An unchanged sync modified source metadata.'
    }
    $lockPath = Join-Path $root 'SOURCES\upstream.lock'
    $originalLockBytes = [IO.File]::ReadAllBytes($lockPath)
    try {
        $crlfLock = [IO.File]::ReadAllText($lockPath) -replace "`r?`n", "`r`n"
        [IO.File]::WriteAllText($lockPath, $crlfLock, [Text.UTF8Encoding]::new($false))
        $crlfNoOp = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments $noOpArguments
        if ($crlfNoOp.ExitCode -ne 0 -or $crlfNoOp.Output -notmatch 'already current') {
            throw "An unchanged sync with CRLF metadata did not succeed (exit $($crlfNoOp.ExitCode)): $($crlfNoOp.Output)"
        }
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($lockPath)) -cne
            [Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes($crlfLock))) {
            throw 'An unchanged sync rewrote CRLF metadata.'
        }
    } finally {
        [IO.File]::WriteAllBytes($lockPath, $originalLockBytes)
    }
    $sameVersionResult = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', $lockValues['upstream_version']
    )
    if ($sameVersionResult.ExitCode -ne 0 -or $sameVersionResult.Output -notmatch 'already current') {
        throw "An unchanged sync without explicit prerelease flags changed the locked release (exit $($sameVersionResult.ExitCode)): $($sameVersionResult.Output)"
    }
    $sameIdentityWithTag = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', $lockValues['upstream_version'], '-Tag', $lockValues['upstream_tag'],
        '-Commit', $lockValues['upstream_commit']
    )
    if ($sameIdentityWithTag.ExitCode -ne 0 -or $sameIdentityWithTag.Output -notmatch 'already current') {
        throw "An unchanged sync with explicit tag and commit changed prerelease state (exit $($sameIdentityWithTag.ExitCode)): $($sameIdentityWithTag.Output)"
    }
    $staleSource = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @('-Version', '1.1_12.2026_3')
    if ($staleSource.ExitCode -eq 0 -or $staleSource.Output -notmatch 'requires its matching release tag and commit') {
        throw 'A version change without its corresponding tag and commit was not rejected.'
    }
    $formatTransition = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', '1.0.13', '-Tag', 'v1.0.13', '-Commit', '0000000000000000000000000000000000000000'
    )
    if ($formatTransition.ExitCode -eq 0 -or $formatTransition.Output -notmatch 'version-format transition') {
        throw 'A source version format transition that could downgrade Chocolatey was not rejected.'
    }
    $transitionRoot = Join-Path $temporary 'custom-revision-transition'
    $transitionScripts = Join-Path $transitionRoot 'scripts'
    $transitionSources = Join-Path $transitionRoot 'SOURCES'
    $transitionPackage = Join-Path $transitionRoot 'package'
    New-Item -ItemType Directory -Path $transitionScripts, $transitionSources, $transitionPackage -Force | Out-Null
    Copy-Item -LiteralPath $versionScript -Destination (Join-Path $transitionScripts 'sync-version.ps1')
    $oldChocolateyVersion = ([string](& $versionScript -Version '1.0_12.2026' `
        -Tag 'Experimental_Version' -Prerelease -NormalizeOnly)).Trim()
    $transitionLockContent = @(
        "upstream_repo=$($lockValues['upstream_repo'])"
        'upstream_version=1.0_12.2026'
        'upstream_tag=Experimental_Version'
        "upstream_commit=$('a' * 40)"
        'upstream_prerelease=true'
        "chocolatey_version=$oldChocolateyVersion"
        'native_windows_validated=false'
    ) -join "`n" + "`n"
    [IO.File]::WriteAllText((Join-Path $transitionSources 'upstream.lock'), $transitionLockContent, [Text.UTF8Encoding]::new($false))
    $transitionNuspecContent = [IO.File]::ReadAllText((Join-Path $root 'package\vitte.nuspec'))
    $transitionNuspecContent = [regex]::Replace(
        $transitionNuspecContent, '<version>[^<]+</version>', "<version>$oldChocolateyVersion</version>", 1
    )
    [IO.File]::WriteAllText((Join-Path $transitionPackage 'vitte.nuspec'), $transitionNuspecContent, [Text.UTF8Encoding]::new($false))
    $revisionTransition = Invoke-VittePowerShellScript -ScriptPath (Join-Path $transitionScripts 'sync-version.ps1') -Arguments @(
        '-Version', '1.0_12.2026_3', '-Tag', '1.0_12.2026_3',
        '-Commit', '36a0470df426c839be6ea84b3c3306a521e30b48'
    )
    if ($revisionTransition.ExitCode -ne 0 -or $revisionTransition.Output -notmatch 'Synchronized Vitte') {
        throw "A strictly increasing custom revision transition was rejected (exit $($revisionTransition.ExitCode)): $($revisionTransition.Output)"
    }
    $transitionLock = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $transitionSources 'upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $transitionLock[$Matches[1]] = $Matches[2] }
    }
    if ($transitionLock['chocolatey_version'] -cne '4.0.12.20260004' -or
        $transitionLock['upstream_prerelease'] -cne 'false' -or
        $transitionLock['native_windows_validated'] -cne 'false') {
        throw 'The custom revision transition did not preserve package ordering and fail-closed validation state.'
    }
    $sameStableVersion = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', $lockValues['upstream_version'], '-Tag', 'Stable_Retag',
        '-Commit', '0000000000000000000000000000000000000000'
    )
    if ($sameStableVersion.ExitCode -eq 0 -or $sameStableVersion.Output -notmatch 'must advance VERSION') {
        throw 'A stable retag without a source version increment was not rejected.'
    }
    $lowerPrerelease = Invoke-VittePowerShellScript -ScriptPath $versionScript -Arguments @(
        '-Version', $lockValues['upstream_version'], '-Tag', 'A',
        '-Commit', '0000000000000000000000000000000000000000', '-Prerelease'
    )
    if ($lowerPrerelease.ExitCode -eq 0 -or $lowerPrerelease.Output -notmatch 'would not advance the locked package version') {
        throw 'A same-source-version prerelease retag that sorts below the current package was accepted.'
    }

    $missingManifest = Join-Path $temporary 'missing-validation.json'
    $output = Join-Path $temporary 'artifacts'
    $buildResult = Invoke-VittePowerShellScript -ScriptPath (Join-Path $PSScriptRoot 'build.ps1') -Arguments @(
        '-ValidationManifest', $missingManifest, '-OutputDirectory', $output
    )
    if ($buildResult.ExitCode -ne 3 -or $buildResult.Output -notmatch 'No native Windows validation manifest') {
        throw "The ordinary build path did not reject missing validation evidence (exit $($buildResult.ExitCode)): $($buildResult.Output)"
    }
    if (Test-Path -LiteralPath $output) { throw 'A failed build preflight created an output directory.' }
    if (Get-ChildItem -LiteralPath (Join-Path $root 'package') -Filter '*.nupkg' -Recurse -ErrorAction SilentlyContinue) {
        throw 'A .nupkg must not be present in the candidate source tree.'
    }

    Write-Output 'Metadata and fail-closed gate tests passed. No native compiler or installer test was performed.'
} catch {
    [Console]::Error.WriteLine(('Chocolatey metadata tests failed: ' + $_.Exception.Message))
    exit 1
} finally {
    if ($temporary -and (Test-Path -LiteralPath $temporary -PathType Container)) {
        Remove-Item -LiteralPath $temporary -Recurse -Force
    }
}
