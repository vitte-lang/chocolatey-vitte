function ConvertTo-VitteProcessArgument {
    param([Parameter(Mandatory = $true)][string]$Value)
    $builder = New-Object System.Text.StringBuilder
    $null = $builder.Append('"')
    $slashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq [char]92) { $slashes++; continue }
        if ($character -eq [char]34) {
            for ($i = 0; $i -lt (2 * $slashes + 1); $i++) { $null = $builder.Append([char]92) }
            $null = $builder.Append([char]34)
        } else {
            for ($i = 0; $i -lt $slashes; $i++) { $null = $builder.Append([char]92) }
            $null = $builder.Append($character)
        }
        $slashes = 0
    }
    for ($i = 0; $i -lt (2 * $slashes); $i++) { $null = $builder.Append([char]92) }
    $null = $builder.Append('"')
    return $builder.ToString()
}

function Invoke-VittePowerShellScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$Arguments = @()
    )
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $executableName = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
        $powerShell = (Get-Command $executableName -ErrorAction Stop).Source
    } else {
        $powerShell = Join-Path $PSHOME 'powershell.exe'
    }
    $argumentList = @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $Arguments
    $quoted = @($argumentList | ForEach-Object { ConvertTo-VitteProcessArgument -Value ([string]$_) })
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $powerShell
    $startInfo.Arguments = [string]::Join(' ', $quoted)
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw "Could not start PowerShell script: $ScriptPath" }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    return [pscustomobject]@{
        ExitCode = $process.ExitCode
        Output = $stdoutTask.Result + $stderrTask.Result
    }
}
