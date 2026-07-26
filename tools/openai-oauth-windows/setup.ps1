param(
    [Parameter(Mandatory = $true)]
    [string]$MoneyPrinterRoot,

    [string]$InstallRoot,

    [ValidatePattern('^[A-Za-z0-9._:/-]+$')]
    [string]$Model = "gpt-5.6-sol",

    [ValidateSet("auto", "low", "medium", "high", "xhigh", "max", "ultra")]
    [string]$ReasoningEffort = "xhigh",

    [ValidateRange(1, 65535)]
    [int]$PreferredPort = 10531,

    [ValidateRange(1, 65535)]
    [int]$FallbackPortStart = 10532,

    [ValidateRange(1, 65535)]
    [int]$FallbackPortEnd = 10550,

    [string]$PythonPath,

    [switch]$SkipLogin,

    [switch]$SkipStart,

    [switch]$SkipOnlineVerification
)

$ErrorActionPreference = "Stop"
$toolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$resolvedMoneyPrinterRoot = [IO.Path]::GetFullPath($MoneyPrinterRoot)

if (-not [Environment]::Is64BitOperatingSystem) {
    throw "This setup supports Windows x64 only."
}
if (-not (Test-Path -LiteralPath $resolvedMoneyPrinterRoot -PathType Container)) {
    throw "MoneyPrinterTurbo root was not found."
}
if (-not $InstallRoot) {
    $InstallRoot = Join-Path (Split-Path -Parent $resolvedMoneyPrinterRoot) "openai-oauth"
}
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
if ($FallbackPortStart -gt $FallbackPortEnd) {
    throw "FallbackPortStart cannot be greater than FallbackPortEnd."
}

function Test-LoopbackPortAvailable {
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

function Get-SystemNode {
    $command = Get-Command node.exe -ErrorAction SilentlyContinue
    if (-not $command) {
        return $null
    }
    $versionText = (& $command.Source --version 2>$null)
    if ($LASTEXITCODE -ne 0 -or $versionText -notmatch '^v(\d+)\.') {
        return $null
    }
    if ([int]$Matches[1] -lt 20) {
        return $null
    }
    return $command.Source
}

function Install-PortableNode {
    param([string]$Root)

    $nodeVersion = "24.18.0"
    $archiveName = "node-v$nodeVersion-win-x64.zip"
    $runtimeRoot = Join-Path $Root "runtime"
    $nodeRoot = Join-Path $runtimeRoot "node-v$nodeVersion-win-x64"
    $nodeExecutable = Join-Path $nodeRoot "node.exe"
    if (Test-Path -LiteralPath $nodeExecutable -PathType Leaf) {
        return $nodeExecutable
    }

    New-Item -ItemType Directory -Path $runtimeRoot -Force | Out-Null
    $archivePath = Join-Path $runtimeRoot $archiveName
    $checksumsPath = Join-Path $runtimeRoot "SHASUMS256.txt"
    Invoke-WebRequest -UseBasicParsing -Uri "https://nodejs.org/dist/v$nodeVersion/$archiveName" -OutFile $archivePath
    Invoke-WebRequest -UseBasicParsing -Uri "https://nodejs.org/dist/v$nodeVersion/SHASUMS256.txt" -OutFile $checksumsPath

    $checksumLine = Get-Content -LiteralPath $checksumsPath | Where-Object {
        $_ -match "^[A-Fa-f0-9]{64}\s+$([regex]::Escape($archiveName))$"
    } | Select-Object -First 1
    if (-not $checksumLine) {
        throw "Official Node.js checksum was not found."
    }
    $expectedHash = ($checksumLine -split '\s+')[0].ToUpperInvariant()
    $actualHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "Downloaded Node.js archive failed SHA-256 verification."
    }

    $extractRoot = Join-Path $runtimeRoot "extract-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $extractRoot | Out-Null
    Expand-Archive -LiteralPath $archivePath -DestinationPath $extractRoot
    $extractedNodeRoot = Join-Path $extractRoot "node-v$nodeVersion-win-x64"
    if (-not (Test-Path -LiteralPath (Join-Path $extractedNodeRoot "node.exe") -PathType Leaf)) {
        throw "Verified Node.js archive did not contain node.exe."
    }
    Move-Item -LiteralPath $extractedNodeRoot -Destination $nodeRoot
    Remove-Item -LiteralPath $extractRoot -Force
    return $nodeExecutable
}

function New-LocalBearer {
    $bytes = New-Object byte[] 32
    $generator = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($bytes)
    } finally {
        $generator.Dispose()
    }
    return [Convert]::ToBase64String($bytes).TrimEnd("=").Replace("+", "-").Replace("/", "_")
}

New-Item -ItemType Directory -Path $resolvedInstallRoot -Force | Out-Null
$nodeExecutable = Get-SystemNode
if (-not $nodeExecutable) {
    $nodeExecutable = Install-PortableNode -Root $resolvedInstallRoot
}

$sourceManifest = Join-Path $toolRoot "package.json"
$installedManifest = Join-Path $resolvedInstallRoot "package.json"
Copy-Item -LiteralPath $sourceManifest -Destination $installedManifest -Force

$installedPackageManifest = Join-Path $resolvedInstallRoot "node_modules\openai-oauth\package.json"
$dependencyReady = $false
if (Test-Path -LiteralPath $installedPackageManifest -PathType Leaf) {
    try {
        $installedPackage = Get-Content -LiteralPath $installedPackageManifest -Raw | ConvertFrom-Json
        $dependencyReady = ($installedPackage.version -eq "2.0.0")
    } catch {
        $dependencyReady = $false
    }
}

if (-not $dependencyReady) {
    if ($nodeExecutable.StartsWith((Join-Path $resolvedInstallRoot "runtime"), [StringComparison]::OrdinalIgnoreCase)) {
        $npmExecutable = Join-Path (Split-Path -Parent $nodeExecutable) "npm.cmd"
    } else {
        $npmCommand = Get-Command npm.cmd -ErrorAction SilentlyContinue
        if (-not $npmCommand) {
            throw "npm was not found next to the selected Node.js installation."
        }
        $npmExecutable = $npmCommand.Source
    }
    if (-not (Test-Path -LiteralPath $npmExecutable -PathType Leaf)) {
        throw "npm was not found next to the selected Node.js installation."
    }

    Push-Location $resolvedInstallRoot
    try {
        & $npmExecutable install --omit=dev --ignore-scripts --no-audit --no-fund
        if ($LASTEXITCODE -ne 0) {
            throw "Installing openai-oauth 2.0.0 failed."
        }
    } finally {
        Pop-Location
    }
}

$installedPackage = Get-Content -LiteralPath $installedPackageManifest -Raw | ConvertFrom-Json
if ($installedPackage.version -ne "2.0.0") {
    throw "Installed openai-oauth version is not 2.0.0."
}

$dataRoot = Join-Path $resolvedInstallRoot "data"
$logsRoot = Join-Path $resolvedInstallRoot "logs"
$runRoot = Join-Path $resolvedInstallRoot "run"
New-Item -ItemType Directory -Path $dataRoot, $logsRoot, $runRoot -Force | Out-Null
$gatewayConfigPath = Join-Path $dataRoot "gateway.json"

if (Test-Path -LiteralPath $gatewayConfigPath -PathType Leaf) {
    $gatewayConfig = Get-Content -LiteralPath $gatewayConfigPath -Raw | ConvertFrom-Json
    if (($gatewayConfig.bearerSecret -isnot [string]) -or $gatewayConfig.bearerSecret.Length -lt 32) {
        throw "Existing gateway configuration has an invalid bearer."
    }
    if ([int]$gatewayConfig.publicPort -lt 1 -or [int]$gatewayConfig.publicPort -gt 65535) {
        throw "Existing gateway configuration has an invalid public port."
    }
    if ([int]$gatewayConfig.innerPort -lt 1 -or [int]$gatewayConfig.innerPort -gt 65535) {
        throw "Existing gateway configuration has an invalid inner port."
    }
} else {
    $selectedPublicPort = $null
    foreach ($candidatePort in @($PreferredPort) + @($FallbackPortStart..$FallbackPortEnd)) {
        if (Test-LoopbackPortAvailable -Port $candidatePort) {
            $selectedPublicPort = $candidatePort
            break
        }
    }
    if (-not $selectedPublicPort) {
        throw "No free protected gateway port is available."
    }

    do {
        $innerPort = Get-Random -Minimum 20000 -Maximum 50000
    } while (($innerPort -eq $selectedPublicPort) -or -not (Test-LoopbackPortAvailable -Port $innerPort))

    $gatewayConfig = [ordered]@{
        schemaVersion = 1
        bearerSecret = New-LocalBearer
        publicPort = $selectedPublicPort
        innerPort = $innerPort
        maxBodyBytes = 33554432
        maxConcurrent = 1
    }
    $gatewayJson = $gatewayConfig | ConvertTo-Json
    [IO.File]::WriteAllText($gatewayConfigPath, $gatewayJson, [Text.UTF8Encoding]::new($false))
}

$principal = [Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls.exe $gatewayConfigPath /inheritance:r /grant:r "${principal}:(F)" "*S-1-5-18:(F)" | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Unable to restrict the local gateway configuration."
}

if (-not $SkipLogin) {
    & (Join-Path $toolRoot "login.ps1") -InstallRoot $resolvedInstallRoot
}

$startedBySetup = $false
try {
    if (-not $SkipStart) {
        & (Join-Path $toolRoot "start.ps1") -InstallRoot $resolvedInstallRoot
        $startedBySetup = $true

        $verifyScript = Join-Path $toolRoot "verify.ps1"
        & (Join-Path $PSHOME "powershell.exe") -NoProfile -ExecutionPolicy Bypass -File $verifyScript -InstallRoot $resolvedInstallRoot | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Local gateway admission verification failed."
        }
        if (-not $SkipOnlineVerification) {
            & (Join-Path $PSHOME "powershell.exe") -NoProfile -ExecutionPolicy Bypass -File $verifyScript -InstallRoot $resolvedInstallRoot -Online -ChineseResponse | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Online model and Chinese response verification failed."
            }
        }
    }

    & (Join-Path $toolRoot "configure-moneyprinter.ps1") `
        -MoneyPrinterRoot $resolvedMoneyPrinterRoot `
        -InstallRoot $resolvedInstallRoot `
        -Model $Model `
        -ReasoningEffort $ReasoningEffort `
        -PythonPath $PythonPath
} catch {
    if ($startedBySetup) {
        try {
            & (Join-Path $toolRoot "stop.ps1") -InstallRoot $resolvedInstallRoot | Out-Null
        } catch {
        }
    }
    throw
}

Write-Output "Company OAuth setup is ready on loopback port $([int]$gatewayConfig.publicPort)."
