function Assert-VitteValidationManifestShape {
    param($Report)
    if (-not $Report) { throw 'Validation manifest must contain a checks object and an explicit boolean prerelease field.' }
    $checksProperty = $Report.PSObject.Properties['checks']
    $prereleaseProperty = $Report.PSObject.Properties['prerelease']
    if (-not $checksProperty -or $checksProperty.Value -isnot [System.Management.Automation.PSCustomObject] -or
        -not $prereleaseProperty -or $prereleaseProperty.Value -isnot [bool]) {
        throw 'Validation manifest must contain a checks object and an explicit boolean prerelease field.'
    }
}

function Assert-VitteTrustedValidationRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)][string]$ValidationRunId,
        [Parameter(Mandatory = $true)][string]$Repository,
        [Parameter(Mandatory = $true)][string]$WorkflowSha
    )
    if (-not $Run.PSObject.Properties['head_repository'] -or -not $Run.head_repository -or
        $Run.path -notmatch '^\.github/workflows/native-validation\.yml(@.*)?$' -or
        $Run.head_repository.full_name -cne $Repository -or
        $Run.head_branch -cne 'main' -or $Run.event -notin @('push', 'workflow_dispatch') -or
        $Run.head_sha -cne $WorkflowSha -or
        $Run.status -cne 'completed' -or $Run.conclusion -cne 'success' -or
        $Run.id.ToString() -cne $ValidationRunId) {
        throw 'Only a fresh artifact from a successful native-validation workflow run on this repository main branch may be published.'
    }
}

function Get-VitteTrustedValidationRun {
    param(
        [Parameter(Mandatory = $true)][string]$ValidationRunId,
        [Parameter(Mandatory = $true)][string]$Repository,
        [Parameter(Mandatory = $true)][string]$WorkflowSha,
        [Parameter(Mandatory = $true)][hashtable]$Headers,
        [scriptblock]$Request = {
            param($Uri, $RequestHeaders)
            Invoke-RestMethod -Headers $RequestHeaders -Uri $Uri
        }
    )
    $uri = "https://api.github.com/repos/$Repository/actions/runs/$ValidationRunId"
    $run = & $Request $uri $Headers
    Assert-VitteTrustedValidationRun -Run $run -ValidationRunId $ValidationRunId `
        -Repository $Repository -WorkflowSha $WorkflowSha
    return $run
}

function Get-VittePublishedPackageHash {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][string]$Destination,
        [scriptblock]$DownloadRequest = {
            param($DownloadUri, $OutputPath)
            Invoke-WebRequest -Uri $DownloadUri -OutFile $OutputPath -UseBasicParsing
        },
        [scriptblock]$DelayAction = {
            param($Seconds)
            Start-Sleep -Seconds $Seconds
        }
    )
    $retryDelays = @(2, 4, 8, 16, 30, 30)
    for ($attempt = 0; $attempt -le $retryDelays.Count; $attempt++) {
        try {
            if (Test-Path -LiteralPath $Destination -PathType Leaf) {
                Remove-Item -LiteralPath $Destination -Force
            }
            & $DownloadRequest $Uri $Destination
            return (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash.ToLowerInvariant()
        } catch {
            $statusCode = 0
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) { $statusCode = [int]$_.Exception.Response.StatusCode }
            if ($statusCode -ne 404 -or $attempt -eq $retryDelays.Count) { throw }
            & $DelayAction $retryDelays[$attempt]
        }
    }
    throw 'The package did not become available at the public endpoint within the bounded verification window.'
}
