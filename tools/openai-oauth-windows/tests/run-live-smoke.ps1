param(
    [string]$ToolRoot,

    [Parameter(Mandatory = $true)]
    [string]$PythonPath,

    [int]$PortStart = 11531,

    [int]$PortEnd = 11550
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
if ([string]::IsNullOrWhiteSpace($ToolRoot)) {
    $ToolRoot = Split-Path -Parent $PSScriptRoot
}
$resolvedToolRoot = [IO.Path]::GetFullPath($ToolRoot)
$resolvedPythonPath = [IO.Path]::GetFullPath($PythonPath)
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $resolvedToolRoot)

if (-not (Test-Path -LiteralPath $resolvedPythonPath -PathType Leaf)) {
    throw "MoneyPrinterTurbo Python executable was not found."
}
if ($PortStart -lt 1 -or $PortEnd -gt 65535 -or $PortStart -gt $PortEnd) {
    throw "The isolated live-test port range is invalid."
}

if ($env:CODEX_HOME) {
    $authBase = [IO.Path]::GetFullPath($env:CODEX_HOME)
} else {
    $authBase = Join-Path ([Environment]::GetFolderPath("UserProfile")) ".codex"
}
$authPath = Join-Path $authBase "auth.json"
if (-not (Test-Path -LiteralPath $authPath -PathType Leaf)) {
    throw "Standard Codex OAuth login is unavailable."
}

$authHashBefore = (Get-FileHash -LiteralPath $authPath -Algorithm SHA256).Hash
$existingConnectionBefore = Get-NetTCPConnection `
    -State Listen `
    -LocalAddress "127.0.0.1" `
    -LocalPort 10531 `
    -ErrorAction SilentlyContinue |
    Select-Object -First 1
$existingPidBefore = if ($existingConnectionBefore) {
    [int]$existingConnectionBefore.OwningProcess
} else {
    $null
}
$existingHealthBefore = $false
try {
    $existingHealthBefore = (
        [int](Invoke-WebRequest `
            -UseBasicParsing `
            -Uri "http://127.0.0.1:10531/health" `
            -TimeoutSec 2).StatusCode -eq 200
    )
} catch {
}

$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$liveRoot = Join-Path $temporaryBase "mpt-oauth-live-$([guid]::NewGuid().ToString('N'))"
$moneyPrinterRoot = Join-Path $liveRoot "MoneyPrinterTurbo-company-smoke"
$installRoot = Join-Path $liveRoot "openai-oauth"
$started = $false
$completed = $false
$failure = $null

try {
    New-Item -ItemType Directory -Path $moneyPrinterRoot, $installRoot -Force | Out-Null
    Copy-Item `
        -LiteralPath (Join-Path $repositoryRoot "config.example.toml") `
        -Destination (Join-Path $moneyPrinterRoot "config.toml")

    $preferredPort = $null
    foreach ($candidate in $PortStart..$PortEnd) {
        $listener = $null
        try {
            $listener = [Net.Sockets.TcpListener]::new(
                [Net.IPAddress]::Loopback,
                $candidate
            )
            $listener.Start()
            $preferredPort = $candidate
            break
        } catch {
        } finally {
            if ($listener) {
                $listener.Stop()
            }
        }
    }
    if (-not $preferredPort) {
        throw "No isolated live-test port is available."
    }

    & (Join-Path $resolvedToolRoot "setup.ps1") `
        -MoneyPrinterRoot $moneyPrinterRoot `
        -InstallRoot $installRoot `
        -PreferredPort $preferredPort `
        -FallbackPortStart $preferredPort `
        -FallbackPortEnd $preferredPort `
        -PythonPath $resolvedPythonPath `
        -SkipLogin `
        -SkipStart |
        Out-Null

    & (Join-Path $resolvedToolRoot "start.ps1") -InstallRoot $installRoot | Out-Null
    $started = $true

    $verifyOutput = @(
        & (Join-Path $PSHOME "powershell.exe") `
            -NoProfile `
            -ExecutionPolicy Bypass `
            -File (Join-Path $resolvedToolRoot "verify.ps1") `
            -InstallRoot $installRoot `
            -Online `
            -ChineseResponse
    )
    $verifyExitCode = $LASTEXITCODE
    if ($verifyExitCode -ne 0) {
        try {
            $failedVerifyResult = ($verifyOutput -join [Environment]::NewLine) |
                ConvertFrom-Json
            Write-Output "VERIFY_HEALTH=$($failedVerifyResult.Health)"
            Write-Output "VERIFY_MODELS=$($failedVerifyResult.Models)"
            Write-Output "VERIFY_CHINESE_RESPONSE=$($failedVerifyResult.ChineseResponse)"
            Write-Output "VERIFY_CHINESE_HTTP_STATUS=$($failedVerifyResult.ChineseResponseHttpStatus)"
            Write-Output "VERIFY_CHINESE_FAILURE=$($failedVerifyResult.ChineseResponseFailure)"
            Write-Output "VERIFY_CHINESE_CONTENT_LENGTH=$($failedVerifyResult.ChineseResponseContentLength)"
            Write-Output "VERIFY_CHINESE_CONTAINS_HAN=$($failedVerifyResult.ChineseResponseContainsHan)"
        } catch {
        }
        throw "Isolated online verification failed."
    }
    $verifyResult = ($verifyOutput -join [Environment]::NewLine) | ConvertFrom-Json
    if (-not $verifyResult.Passed -or $verifyResult.ChineseResponse -ne "passed") {
        throw "Isolated Chinese response verification did not pass."
    }

    & (Join-Path $resolvedToolRoot "stop.ps1") -InstallRoot $installRoot | Out-Null
    $started = $false
    $completed = $true
    Write-Output "LIVE_PORT=$preferredPort"
    Write-Output "LIVE_CHINESE_RESPONSE=passed"
} catch {
    $failure = $_
} finally {
    if ($started) {
        try {
            & (Join-Path $resolvedToolRoot "stop.ps1") -InstallRoot $installRoot | Out-Null
        } catch {
        }
    }

    $authHashAfter = (Get-FileHash -LiteralPath $authPath -Algorithm SHA256).Hash
    $existingConnectionAfter = Get-NetTCPConnection `
        -State Listen `
        -LocalAddress "127.0.0.1" `
        -LocalPort 10531 `
        -ErrorAction SilentlyContinue |
        Select-Object -First 1
    $existingPidAfter = if ($existingConnectionAfter) {
        [int]$existingConnectionAfter.OwningProcess
    } else {
        $null
    }
    $existingHealthAfter = $false
    try {
        $existingHealthAfter = (
            [int](Invoke-WebRequest `
                -UseBasicParsing `
                -Uri "http://127.0.0.1:10531/health" `
                -TimeoutSec 2).StatusCode -eq 200
        )
    } catch {
    }

    $authUnchanged = ($authHashBefore -eq $authHashAfter)
    $gatewayUnchanged = (
        $existingPidBefore -eq $existingPidAfter -and
        (-not $existingHealthBefore -or $existingHealthAfter)
    )
    Write-Output "AUTH_HASH_UNCHANGED=$authUnchanged"
    Write-Output "EXISTING_GATEWAY_UNCHANGED=$gatewayUnchanged"
    if (-not $gatewayUnchanged -and -not $failure) {
        $failure = "Existing port 10531 gateway changed during isolated verification."
    }

    if (Test-Path -LiteralPath $liveRoot) {
        $resolvedLiveRoot = [IO.Path]::GetFullPath($liveRoot)
        $leaf = [IO.Path]::GetFileName($resolvedLiveRoot)
        if (
            -not $resolvedLiveRoot.StartsWith(
                $temporaryBase,
                [StringComparison]::OrdinalIgnoreCase
            ) -or
            -not $leaf.StartsWith(
                "mpt-oauth-live-",
                [StringComparison]::OrdinalIgnoreCase
            )
        ) {
            throw "Refusing unexpected live-test cleanup target."
        }
        Get-ChildItem -LiteralPath $resolvedLiveRoot -Recurse -Force |
            ForEach-Object {
                $_.Attributes = [IO.FileAttributes]::Normal
            }
        [IO.Directory]::Delete($resolvedLiveRoot, $true)
    }
    Write-Output "TEMP_CLEANED=$(-not (Test-Path -LiteralPath $liveRoot))"
}

if ($failure) {
    throw $failure
}
if (-not $completed) {
    exit 1
}
