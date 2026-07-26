param(
    [string]$RepositoryRoot = (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
)

$ErrorActionPreference = "Stop"

function Add-Finding {
    param(
        [Collections.Generic.List[object]]$Findings,
        [string]$Rule,
        [string]$Path,
        [int]$Line = 0
    )

    $Findings.Add([pscustomobject]@{
        Rule = $Rule
        Path = $Path
        Line = $Line
    })
}

function Test-TextFile {
    param([string]$Path)

    $textExtensions = @(
        ".bat", ".cmd", ".conf", ".config", ".css", ".env", ".html",
        ".ini", ".js", ".json", ".jsx", ".lock", ".md", ".mjs", ".ps1",
        ".psd1", ".psm1", ".py", ".sh", ".toml", ".ts", ".tsx", ".txt",
        ".vue", ".xml", ".yaml", ".yml"
    )
    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    return ($textExtensions -contains $extension) -or ([IO.Path]::GetFileName($Path) -eq "Dockerfile")
}

$root = [IO.Path]::GetFullPath($RepositoryRoot)
if (-not (Test-Path -LiteralPath (Join-Path $root ".git"))) {
    & git -C $root rev-parse --git-dir *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Error "RepositoryRoot is not a Git repository."
        exit 2
    }
}

$trackedPaths = @(& git -C $root ls-files)
if ($LASTEXITCODE -ne 0) {
    Write-Error "Unable to enumerate tracked files."
    exit 2
}

$findings = [Collections.Generic.List[object]]::new()
$contentRules = @(
    [pscustomobject]@{ Name = "token-pattern"; Pattern = '(?i)sk-[A-Za-z0-9_-]{20,}' },
    [pscustomobject]@{ Name = "token-pattern"; Pattern = '(?i)gh[pousr]_[A-Za-z0-9]{20,}' },
    [pscustomobject]@{ Name = "oauth-material"; Pattern = '(?i)"(?:access_token|refresh_token)"\s*:\s*"[^"]{20,}"' },
    [pscustomobject]@{ Name = "bearer-secret"; Pattern = '(?i)Authorization\s*[:=]\s*Bearer\s+[A-Za-z0-9._~+/=-]{16,}' },
    [pscustomobject]@{ Name = "personal-path"; Pattern = '(?i)C:\\Users\\(?!<user>(?:\\|$)|\[USER\](?:\\|$)|Public(?:\\|$)|Default(?:\\|$)|Test(?:%20|[ _-]))[^\\\s"''<>]+' },
    [pscustomobject]@{ Name = "private-endpoint"; Pattern = '(?i)https?://(?!(?:host\.docker\.internal|172\.17\.0\.1)(?::\d+)?(?:[/?#]|$))(?:10\.(?:\d{1,3}\.){2}\d{1,3}|192\.168\.(?:\d{1,3}\.)\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.(?:\d{1,3}\.)\d{1,3}|[A-Za-z0-9.-]+\.(?:corp|internal|intra|lan))(?::\d+)?(?:[/?#]|$)' }
)

foreach ($relativePath in $trackedPaths) {
    if ([string]::IsNullOrWhiteSpace($relativePath)) {
        continue
    }

    $normalizedPath = $relativePath.Replace("\", "/")
    $baseName = [IO.Path]::GetFileName($normalizedPath)
    $forbiddenPath = $false

    if ($baseName -in @("auth.json", "gateway.json", ".env")) {
        $forbiddenPath = $true
    }
    if ($normalizedPath -match '(?i)^config\.toml(?:$|[._-].*)') {
        $forbiddenPath = $true
    }
    if ($normalizedPath -match '(?i)^tools/openai-oauth-windows/(?:runtime|data|logs|run|node_modules)(?:/|$)') {
        $forbiddenPath = $true
    }
    if ($normalizedPath -match '(?i)^tools/openai-oauth-windows/.*\.zip$') {
        $forbiddenPath = $true
    }
    if ($forbiddenPath) {
        Add-Finding -Findings $findings -Rule "forbidden-file" -Path $normalizedPath
        continue
    }

    $fullPath = Join-Path $root $relativePath
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        continue
    }
    if (-not (Test-TextFile -Path $fullPath)) {
        continue
    }
    if ((Get-Item -LiteralPath $fullPath).Length -gt 2MB) {
        continue
    }

    $lineNumber = 0
    foreach ($line in [IO.File]::ReadLines($fullPath)) {
        $lineNumber++
        foreach ($rule in $contentRules) {
            if ($line -match $rule.Pattern) {
                Add-Finding -Findings $findings -Rule $rule.Name -Path $normalizedPath -Line $lineNumber
            }
        }
    }
}

if ($findings.Count -gt 0) {
    foreach ($finding in $findings) {
        Write-Output "$($finding.Rule)`t$($finding.Path)`t$($finding.Line)"
    }
    exit 1
}

Write-Output "Public repository scan passed."
exit 0
