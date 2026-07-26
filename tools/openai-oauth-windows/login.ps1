param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,

    [switch]$Force
)

$ErrorActionPreference = "Stop"
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)

if ($env:CODEX_HOME) {
    $authPath = Join-Path ([IO.Path]::GetFullPath($env:CODEX_HOME)) "auth.json"
} else {
    $authPath = Join-Path ([Environment]::GetFolderPath("UserProfile")) ".codex\auth.json"
}

if ((Test-Path -LiteralPath $authPath -PathType Leaf) -and -not $Force) {
    Write-Output "Standard Codex OAuth login is already available."
    exit 0
}

$portableNode = Get-ChildItem -LiteralPath (Join-Path $resolvedInstallRoot "runtime") -Filter "node.exe" -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
if ($portableNode) {
    $nodeExecutable = $portableNode.FullName
} else {
    $nodeCommand = Get-Command node.exe -ErrorAction SilentlyContinue
    if (-not $nodeCommand) {
        throw "Node.js was not found. Run setup.ps1 first."
    }
    $nodeExecutable = $nodeCommand.Source
}

$cliPath = Join-Path $resolvedInstallRoot "node_modules\openai-oauth\dist\cli.js"
if (-not (Test-Path -LiteralPath $cliPath -PathType Leaf)) {
    throw "openai-oauth was not found. Run setup.ps1 first."
}

$authParent = Split-Path -Parent $authPath
if (-not (Test-Path -LiteralPath $authParent)) {
    New-Item -ItemType Directory -Path $authParent -Force | Out-Null
}

& $nodeExecutable $cliPath login --oauth-file $authPath
if ($LASTEXITCODE -ne 0) {
    throw "OAuth browser login did not complete."
}
if (-not (Test-Path -LiteralPath $authPath -PathType Leaf)) {
    throw "OAuth login completed without creating the standard Codex auth file."
}

Write-Output "Standard Codex OAuth login is ready."
