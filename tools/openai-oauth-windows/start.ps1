param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot
)

$ErrorActionPreference = "Stop"
$toolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$configPath = Join-Path $resolvedInstallRoot "data\gateway.json"
$runRoot = Join-Path $resolvedInstallRoot "run"
$logsRoot = Join-Path $resolvedInstallRoot "logs"
$innerPidPath = Join-Path $runRoot "inner.pid"
$outerPidPath = Join-Path $runRoot "outer.pid"

function Quote-ProcessArgument {
    param([string]$Value)

    return '"' + $Value.Replace('"', '\"') + '"'
}

function Resolve-NodeExecutable {
    param([string]$Root)

    $runtimeRoot = Join-Path $Root "runtime"
    if (Test-Path -LiteralPath $runtimeRoot -PathType Container) {
        $portableNode = Get-ChildItem -LiteralPath $runtimeRoot -Filter "node.exe" -Recurse |
            Select-Object -First 1
        if ($portableNode) {
            return $portableNode.FullName
        }
    }
    $nodeCommand = Get-Command node.exe -ErrorAction SilentlyContinue
    if (-not $nodeCommand) {
        throw "Node.js was not found. Run setup.ps1 first."
    }
    return $nodeCommand.Source
}

function Test-PortAvailable {
    param([int]$Port)

    $listener = $null
    try {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $Port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) {
            $listener.Stop()
        }
    }
}

function Wait-Endpoint {
    param(
        [string]$Uri,
        [Diagnostics.Process]$Process,
        [int]$TimeoutSeconds = 10
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($Process.HasExited) {
            return $false
        }
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec 1
            if ([int]$response.StatusCode -eq 200) {
                return $true
            }
        } catch {
        }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Local gateway configuration was not found. Run setup.ps1 first."
}
New-Item -ItemType Directory -Path $runRoot, $logsRoot -Force | Out-Null

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$publicPort = [int]$config.publicPort
$innerPort = [int]$config.innerPort
if ($publicPort -lt 1 -or $publicPort -gt 65535 -or $innerPort -lt 1 -or $innerPort -gt 65535) {
    throw "Local gateway configuration has invalid ports."
}
if ((Test-Path -LiteralPath $innerPidPath) -or (Test-Path -LiteralPath $outerPidPath)) {
    throw "Gateway PID state already exists. Run stop.ps1 before starting again."
}
if (-not (Test-PortAvailable -Port $publicPort)) {
    throw "The configured protected gateway port is already in use."
}
if (-not (Test-PortAvailable -Port $innerPort)) {
    throw "The configured inner OAuth port is already in use."
}

if ($env:CODEX_HOME) {
    $authPath = Join-Path ([IO.Path]::GetFullPath($env:CODEX_HOME)) "auth.json"
} else {
    $authPath = Join-Path ([Environment]::GetFolderPath("UserProfile")) ".codex\auth.json"
}
if (-not (Test-Path -LiteralPath $authPath -PathType Leaf)) {
    throw "Standard Codex OAuth login is missing. Run login.ps1 first."
}

$nodeExecutable = Resolve-NodeExecutable -Root $resolvedInstallRoot
$openaiOAuthModulePath = Join-Path $resolvedInstallRoot "node_modules\openai-oauth\dist\index.js"
$innerLauncherPath = Join-Path $toolRoot "inner.mjs"
$gatewayPath = Join-Path $toolRoot "gateway.mjs"
if (-not (Test-Path -LiteralPath $openaiOAuthModulePath -PathType Leaf)) {
    throw "openai-oauth was not found. Run setup.ps1 first."
}
if (-not (Test-Path -LiteralPath $innerLauncherPath -PathType Leaf)) {
    throw "Inner openai-oauth launcher was not found."
}
if (-not (Test-Path -LiteralPath $gatewayPath -PathType Leaf)) {
    throw "Protected gateway script was not found."
}

$innerProcess = $null
$outerProcess = $null
try {
    $runtimeStateRoot = Join-Path $runRoot "openai-oauth-runtime"
    New-Item -ItemType Directory -Path $runtimeStateRoot -Force | Out-Null
    $innerArguments = @(
        (Quote-ProcessArgument -Value $innerLauncherPath),
        "--install-root", (Quote-ProcessArgument -Value $resolvedInstallRoot),
        "--host", "127.0.0.1",
        "--port", [string]$innerPort,
        "--auth-file", (Quote-ProcessArgument -Value $authPath),
        "--codex-version", "0.144.1"
    )
    $previousRuntimeStateRoot = $env:OPENAI_OAUTH_INTERNAL_RUNTIME_DIR
    $env:OPENAI_OAUTH_INTERNAL_RUNTIME_DIR = $runtimeStateRoot
    try {
        $innerProcess = Start-Process `
            -FilePath $nodeExecutable `
            -ArgumentList $innerArguments `
            -WorkingDirectory $resolvedInstallRoot `
            -RedirectStandardOutput (Join-Path $logsRoot "inner.stdout.log") `
            -RedirectStandardError (Join-Path $logsRoot "inner.stderr.log") `
            -WindowStyle Hidden `
            -PassThru
    } finally {
        $env:OPENAI_OAUTH_INTERNAL_RUNTIME_DIR = $previousRuntimeStateRoot
    }
    [IO.File]::WriteAllText($innerPidPath, [string]$innerProcess.Id, [Text.Encoding]::ASCII)

    if (-not (Wait-Endpoint -Uri "http://127.0.0.1:$innerPort/health" -Process $innerProcess)) {
        throw "The inner OAuth service did not become healthy."
    }

    $previousGatewayConfig = $env:OPENAI_OAUTH_GATEWAY_CONFIG
    $env:OPENAI_OAUTH_GATEWAY_CONFIG = $configPath
    try {
        $outerArguments = @(
            (Quote-ProcessArgument -Value $gatewayPath),
            "--config-marker",
            (Quote-ProcessArgument -Value $configPath)
        )
        $outerProcess = Start-Process `
            -FilePath $nodeExecutable `
            -ArgumentList $outerArguments `
            -WorkingDirectory $resolvedInstallRoot `
            -RedirectStandardOutput (Join-Path $logsRoot "gateway.stdout.log") `
            -RedirectStandardError (Join-Path $logsRoot "gateway.stderr.log") `
            -WindowStyle Hidden `
            -PassThru
    } finally {
        $env:OPENAI_OAUTH_GATEWAY_CONFIG = $previousGatewayConfig
    }
    [IO.File]::WriteAllText($outerPidPath, [string]$outerProcess.Id, [Text.Encoding]::ASCII)

    if (-not (Wait-Endpoint -Uri "http://127.0.0.1:$publicPort/health" -Process $outerProcess)) {
        throw "The protected local gateway did not become healthy."
    }
} catch {
    if ($outerProcess -and -not $outerProcess.HasExited) {
        Stop-Process -Id $outerProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if ($innerProcess -and -not $innerProcess.HasExited) {
        Stop-Process -Id $innerProcess.Id -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $outerPidPath, $innerPidPath -Force -ErrorAction SilentlyContinue
    throw
}

Write-Output "Protected openai-oauth is running on http://127.0.0.1:$publicPort."
