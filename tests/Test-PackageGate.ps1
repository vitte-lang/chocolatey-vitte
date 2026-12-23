$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'TestSupport.ps1')
& (Join-Path $root 'scripts\test.ps1')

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
} finally {
    if (Test-Path -LiteralPath $temporary -PathType Container) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}

Write-Output 'Package publication and installation remain blocked until native Windows evidence is supplied.'
