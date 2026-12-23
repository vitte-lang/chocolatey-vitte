$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
$metadataTests = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\test.ps1')
if ($metadataTests.ExitCode -ne 0) {
    throw "The metadata regression tests failed with exit code $($metadataTests.ExitCode): $($metadataTests.Output)"
}
& (Join-Path $PSScriptRoot 'Test-Lifecycle.ps1')
. (Join-Path $root 'scripts\ValidationEvidence.ps1')

$installScript = Join-Path $root 'package\tools\chocolateyinstall.ps1'
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('vitte-choco-install-gate-' + [Guid]::NewGuid().ToString('N'))
try {
    $tools = Join-Path $temporary 'tools'
    New-Item -ItemType Directory -Path $tools -Force | Out-Null
    $isolatedInstallScript = Join-Path $tools 'chocolateyinstall.ps1'
    Copy-Item -LiteralPath $installScript -Destination $isolatedInstallScript
    Copy-Item -LiteralPath (Join-Path $root 'package\tools\vitte-recovery.ps1') -Destination $tools
    $installResult = Invoke-VittePowerShellScript -ScriptPath $isolatedInstallScript
    if ($installResult.ExitCode -eq 0 -or $installResult.Output -notmatch 'no verified release metadata') {
        throw "The install script did not fail closed without release metadata (exit $($installResult.ExitCode)): $($installResult.Output)"
    }

    $fakePackage = Join-Path $temporary 'caller-supplied.nupkg'
    $fakeReport = Join-Path $temporary 'caller-supplied.validation.json'
    [IO.File]::WriteAllText($fakePackage, 'not a package')
    [IO.File]::WriteAllText($fakeReport, '{}')
    $fabricatedBuildOutput = Join-Path $temporary 'fabricated-build'
    $fabricatedBuild = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\build.ps1') -Arguments @(
        '-ValidationManifest', $fakeReport, '-OutputDirectory', $fabricatedBuildOutput
    )
    if ($fabricatedBuild.ExitCode -eq 0 -or $fabricatedBuild.Output -notmatch 'trusted native-validation workflow') {
        throw "A caller-supplied validation manifest passed the package build gate (exit $($fabricatedBuild.ExitCode)): $($fabricatedBuild.Output)"
    }
    if (Test-Path -LiteralPath $fabricatedBuildOutput) { throw 'A rejected validation manifest created a build output directory.' }

    $originalToken = $env:GITHUB_TOKEN
    $originalRepository = $env:GITHUB_REPOSITORY
    try {
        $env:GITHUB_TOKEN = ''
        $env:GITHUB_REPOSITORY = 'vitte-lang/chocolatey-vitte'
        $publishResult = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\publish.ps1') -Arguments @(
            '-PackagePath', $fakePackage, '-ValidationManifest', $fakeReport, '-ValidationRunId', '123456'
        )
    } finally {
        if ($null -eq $originalToken) { Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITHUB_TOKEN = $originalToken }
        if ($null -eq $originalRepository) { Remove-Item Env:GITHUB_REPOSITORY -ErrorAction SilentlyContinue } else { $env:GITHUB_REPOSITORY = $originalRepository }
    }
    if ($publishResult.ExitCode -eq 0 -or $publishResult.Output -notmatch 'GitHub run provenance cannot be verified') {
        throw "Caller-supplied package paths were not refused without trusted workflow provenance (exit $($publishResult.ExitCode)): $($publishResult.Output)"
    }

    $validRun = [pscustomobject]@{
        path = '.github/workflows/native-validation.yml@refs/heads/main'
        head_repository = [pscustomobject]@{ full_name = 'vitte-lang/chocolatey-vitte' }
        head_branch = 'main'
        event = 'push'
        head_sha = 'a' * 40
        status = 'completed'
        conclusion = 'success'
        id = 123456
    }
    $malformedReportRejected = $false
    try {
        Assert-VitteValidationManifestShape -Report ([pscustomobject]@{})
    } catch {
        $malformedReportRejected = $_.Exception.Message -match 'checks object'
    }
    if (-not $malformedReportRejected) { throw 'A malformed mocked publication report passed manifest validation.' }
    $mockRunRequest = {
        param($Uri, $RequestHeaders)
        if ($Uri -cne 'https://api.github.com/repos/vitte-lang/chocolatey-vitte/actions/runs/123456' -or
            $RequestHeaders.Authorization -cne 'Bearer test-token') {
            throw 'The publication gate requested an unexpected GitHub validation run.'
        }
        return $validRun
    }
    $trustedRun = Get-VitteTrustedValidationRun -ValidationRunId '123456' `
        -Repository 'vitte-lang/chocolatey-vitte' -WorkflowSha ('a' * 40) `
        -Headers @{ Authorization = 'Bearer test-token' } -Request $mockRunRequest
    if ($trustedRun.id -ne 123456) { throw 'The trusted publication gate returned the wrong mocked validation run.' }
    $invalidRun = $validRun | Select-Object *
    $invalidRun.conclusion = 'failure'
    $runRejected = $false
    try {
        Get-VitteTrustedValidationRun -ValidationRunId '123456' `
            -Repository 'vitte-lang/chocolatey-vitte' -WorkflowSha ('a' * 40) `
            -Headers @{ Authorization = 'Bearer test-token' } -Request {
                param($Uri, $RequestHeaders)
                return $invalidRun
            } | Out-Null
    } catch {
        $runRejected = $_.Exception.Message -match 'successful native-validation workflow run'
    }
    if (-not $runRejected) { throw 'A non-successful mocked native-validation run passed provenance validation.' }
    $forkRun = $validRun | Select-Object *
    $forkRun.head_repository = [pscustomobject]@{ full_name = 'untrusted/fork' }
    $forkRunRejected = $false
    try {
        Get-VitteTrustedValidationRun -ValidationRunId '123456' `
            -Repository 'vitte-lang/chocolatey-vitte' -WorkflowSha ('a' * 40) `
            -Headers @{ Authorization = 'Bearer test-token' } -Request {
                param($Uri, $RequestHeaders)
                return $forkRun
            } | Out-Null
    } catch {
        $forkRunRejected = $_.Exception.Message -match 'successful native-validation workflow run'
    }
    if (-not $forkRunRejected) { throw 'A successful-looking workflow run from a fork passed provenance validation.' }

    $retryState = @{ Attempts = 0; Delays = @() }
    $mockDownload = {
        param($DownloadUri, $OutputPath)
        $retryState.Attempts++
        if ($retryState.Attempts -lt 3) {
            $notFound = New-Object System.Exception('Package index is still updating.')
            $notFound | Add-Member -MemberType NoteProperty -Name Response -Value ([pscustomobject]@{ StatusCode = 404 })
            throw $notFound
        }
        [IO.File]::WriteAllText($OutputPath, 'published nupkg')
    }
    $mockDelay = { param($Seconds) $retryState.Delays += $Seconds }
    $publishedPath = Join-Path $temporary 'published.nupkg'
    $publishedHash = Get-VittePublishedPackageHash -Uri 'https://example.invalid/vitte.nupkg' `
        -Destination $publishedPath -DownloadRequest $mockDownload -DelayAction $mockDelay
    $expectedPublishedHash = (Get-FileHash -LiteralPath $publishedPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($publishedHash -cne $expectedPublishedHash -or $retryState.Attempts -ne 3 -or
        ($retryState.Delays -join ',') -cne '2,4') {
        throw 'Public package verification did not retry bounded 404 responses as expected.'
    }

    $trustedBuildEnvironment = @{
        GITHUB_ACTIONS = 'true'
        GITHUB_REPOSITORY = 'vitte-lang/chocolatey-vitte'
        GITHUB_WORKFLOW_REF = 'vitte-lang/chocolatey-vitte/.github/workflows/native-validation.yml@refs/heads/main'
        GITHUB_REF = 'refs/heads/main'
        GITHUB_EVENT_NAME = 'push'
        GITHUB_RUN_ID = '123456'
        GITHUB_SHA = 'a' * 40
    }
    $previousBuildEnvironment = @{}
    try {
        foreach ($name in $trustedBuildEnvironment.Keys) {
            $previousBuildEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, $trustedBuildEnvironment[$name], 'Process')
        }
        $malformedManifest = Join-Path $temporary 'malformed-validation.json'
        [IO.File]::WriteAllText($malformedManifest, '{}')
        $trustedBuild = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\build.ps1') -Arguments @(
            '-ValidationManifest', $malformedManifest, '-OutputDirectory', $fabricatedBuildOutput
        )
    } finally {
        foreach ($name in $trustedBuildEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previousBuildEnvironment[$name], 'Process')
        }
    }
    if ($trustedBuild.ExitCode -ne 3 -or $trustedBuild.Output -notmatch 'Validation manifest must contain') {
        throw "The trusted build context did not reach validation-manifest rejection (exit $($trustedBuild.ExitCode)): $($trustedBuild.Output)"
    }

    $lockValues = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'SOURCES\upstream.lock')) {
        if ($line -match '^([^=]+)=(.*)$') { $lockValues[$Matches[1]] = $Matches[2] }
    }
    $validManifest = [ordered]@{
        schema_version = 1
        product = 'Vitte'
        native_windows = $true
        architecture = 'x86_64'
        version = $lockValues['upstream_version']
        package_version = $lockValues['chocolatey_version']
        source_revision = $lockValues['upstream_commit']
        tag = $lockValues['upstream_tag']
        prerelease = ($lockValues['upstream_prerelease'] -eq 'true')
        validation_run_id = '123456'
        validation_run_sha = 'a' * 40
        checks = [ordered]@{
            compiler_starts = $true
            qbe_emits_amd64_win_assembly = $true
            assembler_generates_pe_coff_objects = $true
            linker_generates_pe = $true
            generated_executable_runs = $true
            compiler_only_smoke = $true
            memory_runtime = $true
            external_calls = $true
        }
        installer_url = "https://github.com/vitte-lang/vitte/releases/download/$([Uri]::EscapeDataString($lockValues['upstream_tag']))/Vitte-$($lockValues['upstream_version'])-Setup-x64.exe"
        installer_sha256 = 'a' * 64
    }
    $validManifestPath = Join-Path $temporary 'valid-validation.json'
    [IO.File]::WriteAllText($validManifestPath, ($validManifest | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    $preflightOutput = Join-Path $temporary 'valid-preflight-output'
    $previousPreflightEnvironment = @{}
    try {
        foreach ($name in $trustedBuildEnvironment.Keys) {
            $previousPreflightEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, $trustedBuildEnvironment[$name], 'Process')
        }
        $validPreflight = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\build.ps1') -Arguments @(
            '-ValidationManifest', $validManifestPath, '-OutputDirectory', $preflightOutput, '-PreflightOnly'
        )
        if ($validPreflight.ExitCode -ne 0 -or $validPreflight.Output -notmatch 'manifest is valid' -or
            (Test-Path -LiteralPath $preflightOutput)) {
            throw "A valid preflight unexpectedly built or rejected a package (exit $($validPreflight.ExitCode)): $($validPreflight.Output)"
        }
        $wrongTagManifest = ConvertFrom-Json -InputObject ($validManifest | ConvertTo-Json -Depth 5)
        $wrongTagManifest.installer_url = "https://github.com/vitte-lang/vitte/releases/download/unrelated-tag/Vitte-$($lockValues['upstream_version'])-Setup-x64.exe"
        $wrongTagManifestPath = Join-Path $temporary 'wrong-tag-validation.json'
        [IO.File]::WriteAllText($wrongTagManifestPath, ($wrongTagManifest | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
        $wrongTagResult = Invoke-VittePowerShellScript -ScriptPath (Join-Path $root 'scripts\build.ps1') -Arguments @(
            '-ValidationManifest', $wrongTagManifestPath, '-OutputDirectory', $preflightOutput, '-PreflightOnly'
        )
        if ($wrongTagResult.ExitCode -ne 3 -or $wrongTagResult.Output -notmatch 'exact locked release tag and version') {
            throw "A mismatched installer tag passed the build evidence gate (exit $($wrongTagResult.ExitCode)): $($wrongTagResult.Output)"
        }
    } finally {
        foreach ($name in $trustedBuildEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previousPreflightEnvironment[$name], 'Process')
        }
    }
} finally {
    if (Test-Path -LiteralPath $temporary -PathType Container) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}

Write-Output 'Package publication and installation remain blocked until native Windows evidence is supplied.'
