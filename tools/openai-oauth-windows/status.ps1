param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot
)

$ErrorActionPreference = "Stop"
$toolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$configPath = Join-Path $resolvedInstallRoot "data\gateway.json"
$runRoot = Join-Path $resolvedInstallRoot "run"
$innerLauncherPath = Join-Path $toolRoot "inner.mjs"
$gatewayPath = Join-Path $toolRoot "gateway.mjs"

function Test-OwnedProcess {
    param(
        [string]$PidPath,
        [string[]]$RequiredFragments
    )

    if (-not (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
        return $false
    }
    $pidText = [IO.File]::ReadAllText($PidPath).Trim()
    if ($pidText -notmatch '^\d+$') {
        return $false
    }
    $process = Get-CimInstance Win32_Process -Filter "ProcessId = $([int]$pidText)" -ErrorAction SilentlyContinue
    if (-not $process -or [IO.Path]::GetFileName($process.ExecutablePath) -ne "node.exe") {
        return $false
    }
    foreach ($fragment in $RequiredFragments) {
        if ($process.CommandLine.IndexOf($fragment, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            return $false
        }
    }
    return $true
}

if (Test-Path -LiteralPath $configPath -PathType Leaf) {
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    $publicUrl = "http://127.0.0.1:$([int]$config.publicPort)/v1"
} else {
    $publicUrl = $null
}

$outerRunning = Test-OwnedProcess `
    -PidPath (Join-Path $runRoot "outer.pid") `
    -RequiredFragments @($gatewayPath, $configPath)
$innerRunning = Test-OwnedProcess `
    -PidPath (Join-Path $runRoot "inner.pid") `
    -RequiredFragments @($innerLauncherPath, $resolvedInstallRoot, "--auth-file")

if ($env:CODEX_HOME) {
    $authPath = Join-Path ([IO.Path]::GetFullPath($env:CODEX_HOME)) "auth.json"
} else {
    $authPath = Join-Path ([Environment]::GetFolderPath("UserProfile")) ".codex\auth.json"
}

[pscustomobject]@{
    Gateway = if ($outerRunning) { "running" } else { "stopped" }
    InnerService = if ($innerRunning) { "running" } else { "stopped" }
    PublicUrl = $publicUrl
    StandardOAuthFile = Test-Path -LiteralPath $authPath -PathType Leaf
}
