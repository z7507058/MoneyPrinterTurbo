param(
    [Parameter(Mandatory = $true)]
    [string]$MoneyPrinterRoot,

    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,

    [ValidatePattern('^[A-Za-z0-9._:/-]+$')]
    [string]$Model = "gpt-5.6-sol",

    [ValidateSet("auto", "low", "medium", "high", "xhigh", "max", "ultra")]
    [string]$ReasoningEffort = "xhigh",

    [string]$PythonPath
)

$ErrorActionPreference = "Stop"

function Resolve-PythonExecutable {
    param(
        [string]$Root,
        [string]$RequestedPath
    )

    if ($RequestedPath) {
        $resolvedRequestedPath = [IO.Path]::GetFullPath($RequestedPath)
        if (-not (Test-Path -LiteralPath $resolvedRequestedPath -PathType Leaf)) {
            throw "The requested Python executable was not found."
        }
        return $resolvedRequestedPath
    }

    $venvPython = Join-Path $Root ".venv\Scripts\python.exe"
    if (Test-Path -LiteralPath $venvPython -PathType Leaf) {
        return [IO.Path]::GetFullPath($venvPython)
    }

    $pythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($pythonCommand) {
        return $pythonCommand.Source
    }
    throw "Python 3.11 or newer is required to validate config.toml."
}

function Set-SingleTomlString {
    param(
        [string]$Content,
        [string]$Key,
        [string]$Value
    )

    $pattern = "(?m)^$([regex]::Escape($Key))\s*=\s*`"[^`"\r\n]*`"\s*$"
    $matches = [regex]::Matches($Content, $pattern)
    if ($matches.Count -ne 1) {
        throw "Expected exactly one '$Key' assignment in config.toml; found $($matches.Count)."
    }
    return [regex]::Replace(
        $Content,
        $pattern,
        "$Key = `"$Value`"",
        [Text.RegularExpressions.RegexOptions]::None,
        [TimeSpan]::FromSeconds(2)
    )
}

$resolvedMoneyPrinterRoot = [IO.Path]::GetFullPath($MoneyPrinterRoot)
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$configPath = Join-Path $resolvedMoneyPrinterRoot "config.toml"
$gatewayConfigPath = Join-Path $resolvedInstallRoot "data\gateway.json"

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "MoneyPrinterTurbo config.toml was not found."
}
if (-not (Test-Path -LiteralPath $gatewayConfigPath -PathType Leaf)) {
    throw "Local gateway configuration was not found."
}

$gatewayConfig = Get-Content -LiteralPath $gatewayConfigPath -Raw | ConvertFrom-Json
if (($gatewayConfig.bearerSecret -isnot [string]) -or $gatewayConfig.bearerSecret.Length -lt 32) {
    throw "Local gateway configuration has an invalid bearer."
}
$publicPort = [int]$gatewayConfig.publicPort
if ($publicPort -lt 1 -or $publicPort -gt 65535) {
    throw "Local gateway configuration has an invalid public port."
}

$pythonExecutable = Resolve-PythonExecutable -Root $resolvedMoneyPrinterRoot -RequestedPath $PythonPath
$originalBytes = [IO.File]::ReadAllBytes($configPath)
$content = [IO.File]::ReadAllText($configPath, [Text.UTF8Encoding]::new($false, $true))
$content = Set-SingleTomlString -Content $content -Key "llm_provider" -Value "openai"
$content = Set-SingleTomlString -Content $content -Key "openai_api_key" -Value $gatewayConfig.bearerSecret
$content = Set-SingleTomlString -Content $content -Key "openai_base_url" -Value "http://127.0.0.1:$publicPort/v1"
$content = Set-SingleTomlString -Content $content -Key "openai_model_name" -Value $Model
$content = Set-SingleTomlString -Content $content -Key "openai_reasoning_effort" -Value $ReasoningEffort

$timestamp = Get-Date -Format "yyyyMMdd-HHmmssfff"
$backupPath = Join-Path $resolvedMoneyPrinterRoot "config.toml.backup-before-openai-oauth-$timestamp"
$stagingPath = Join-Path $resolvedMoneyPrinterRoot "config.toml.openai-oauth-$([guid]::NewGuid().ToString('N')).tmp"
$replacementBackupPath = Join-Path $resolvedMoneyPrinterRoot "config.toml.openai-oauth-replace-$([guid]::NewGuid().ToString('N')).tmp"

try {
    [IO.File]::WriteAllBytes($backupPath, $originalBytes)
    [IO.File]::WriteAllText($stagingPath, $content, [Text.UTF8Encoding]::new($false))
    & $pythonExecutable -c "import pathlib,tomllib,sys; tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8'))" $stagingPath
    if ($LASTEXITCODE -ne 0) {
        throw "The staged MoneyPrinterTurbo TOML did not parse."
    }
    [IO.File]::Replace($stagingPath, $configPath, $replacementBackupPath, $true)
} finally {
    if (Test-Path -LiteralPath $stagingPath) {
        Remove-Item -LiteralPath $stagingPath -Force
    }
    if (Test-Path -LiteralPath $replacementBackupPath) {
        Remove-Item -LiteralPath $replacementBackupPath -Force
    }
}

Write-Output "MoneyPrinterTurbo OpenAI provider configuration is ready."
