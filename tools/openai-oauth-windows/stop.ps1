param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot
)

$ErrorActionPreference = "Stop"
$toolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$runRoot = Join-Path $resolvedInstallRoot "run"
$configPath = Join-Path $resolvedInstallRoot "data\gateway.json"
$innerLauncherPath = Join-Path $toolRoot "inner.mjs"
$gatewayPath = Join-Path $toolRoot "gateway.mjs"

function Test-CommandContains {
    param(
        [string]$CommandLine,
        [string[]]$RequiredFragments
    )

    if (-not $CommandLine) {
        return $false
    }
    foreach ($fragment in $RequiredFragments) {
        if ($CommandLine.IndexOf($fragment, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            return $false
        }
    }
    return $true
}

$ownedProcesses = [Collections.Generic.List[object]]::new()
$stalePidFiles = [Collections.Generic.List[string]]::new()
$definitions = @(
    [pscustomobject]@{
        Name = "outer"
        PidPath = (Join-Path $runRoot "outer.pid")
        RequiredFragments = @($gatewayPath, $configPath)
    },
    [pscustomobject]@{
        Name = "inner"
        PidPath = (Join-Path $runRoot "inner.pid")
        RequiredFragments = @($innerLauncherPath, $resolvedInstallRoot, "--auth-file")
    }
)

foreach ($definition in $definitions) {
    if (-not (Test-Path -LiteralPath $definition.PidPath -PathType Leaf)) {
        continue
    }
    $pidText = [IO.File]::ReadAllText($definition.PidPath).Trim()
    if ($pidText -notmatch '^\d+$') {
        throw "Refusing to stop: $($definition.Name) PID state is invalid."
    }
    $processId = [int]$pidText
    $process = Get-CimInstance Win32_Process -Filter "ProcessId = $processId" -ErrorAction SilentlyContinue
    if (-not $process) {
        $stalePidFiles.Add($definition.PidPath)
        continue
    }
    if ([IO.Path]::GetFileName($process.ExecutablePath) -ne "node.exe") {
        throw "Refusing to stop: $($definition.Name) PID is not a Node.js process."
    }
    if (-not (Test-CommandContains -CommandLine $process.CommandLine -RequiredFragments $definition.RequiredFragments)) {
        throw "Refusing to stop: $($definition.Name) PID is not owned by this installation."
    }
    $ownedProcesses.Add([pscustomobject]@{
        Id = $processId
        PidPath = $definition.PidPath
    })
}

foreach ($ownedProcess in $ownedProcesses) {
    Stop-Process -Id $ownedProcess.Id -Force
    Remove-Item -LiteralPath $ownedProcess.PidPath -Force
}
foreach ($stalePidFile in $stalePidFiles) {
    Remove-Item -LiteralPath $stalePidFile -Force
}

Write-Output "Protected openai-oauth processes are stopped."
