param(
    [string]$ToolRoot = (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
)

$ErrorActionPreference = "Stop"
$scanner = Join-Path $ToolRoot "scan-before-publish.ps1"

if (-not (Test-Path -LiteralPath $scanner)) {
    throw "scan-before-publish.ps1 is missing"
}

function New-TestRepository {
    param([string]$Name)

    $root = Join-Path ([IO.Path]::GetTempPath()) "mpt-oauth-tests-$([guid]::NewGuid().ToString('N'))-$Name"
    New-Item -ItemType Directory -Path $root | Out-Null
    & git -C $root init --quiet
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to initialize test repository"
    }
    & git -C $root config user.email "tests@example.invalid"
    & git -C $root config user.name "Offline Tests"
    return $root
}

function Remove-TestRepository {
    param([string]$Path)

    $resolved = [IO.Path]::GetFullPath($Path)
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $leaf = [IO.Path]::GetFileName($resolved)
    if (-not $resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to clean a path outside the temporary directory"
    }
    if (-not $leaf.StartsWith("mpt-oauth-tests-", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to clean an unexpected temporary directory"
    }
    Get-ChildItem -LiteralPath $resolved -Recurse -Force | ForEach-Object {
        $_.Attributes = [IO.FileAttributes]::Normal
    }
    [IO.Directory]::Delete($resolved, $true)
}

function Invoke-Scanner {
    param([string]$RepositoryRoot)

    $output = @(
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scanner -RepositoryRoot $RepositoryRoot 2>&1
    )
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output = ($output -join [Environment]::NewLine)
    }
}

function Assert-Equal {
    param(
        [object]$Actual,
        [object]$Expected,
        [string]$Message
    )

    if ($Actual -ne $Expected) {
        throw "$Message. Expected '$Expected', got '$Actual'."
    }
}

function Assert-Contains {
    param(
        [string]$Text,
        [string]$Expected,
        [string]$Message
    )

    if (-not $Text.Contains($Expected)) {
        throw "$Message. Missing '$Expected'."
    }
}

function Assert-NotContains {
    param(
        [string]$Text,
        [string]$Unexpected,
        [string]$Message
    )

    if ($Text.Contains($Unexpected)) {
        throw "$Message. Output exposed a forbidden value."
    }
}

$repositories = [Collections.Generic.List[string]]::new()

try {
    $safeRepo = New-TestRepository -Name "safe"
    $repositories.Add($safeRepo)
    Set-Content -LiteralPath (Join-Path $safeRepo "README.md") -Value "Authorization: Bearer <local-key>" -Encoding UTF8
    & git -C $safeRepo add README.md
    $safe = Invoke-Scanner -RepositoryRoot $safeRepo
    Assert-Equal -Actual $safe.ExitCode -Expected 0 -Message "Safe placeholder content should pass"

    $authRepo = New-TestRepository -Name "auth"
    $repositories.Add($authRepo)
    $fakeOauth = '{"access_token":"' + ("x" * 40) + '"}'
    Set-Content -LiteralPath (Join-Path $authRepo "auth.json") -Value $fakeOauth -Encoding UTF8
    & git -C $authRepo add -f auth.json
    $auth = Invoke-Scanner -RepositoryRoot $authRepo
    Assert-Equal -Actual $auth.ExitCode -Expected 1 -Message "Tracked auth.json should fail"
    Assert-Contains -Text $auth.Output -Expected "forbidden-file" -Message "Tracked auth.json should name its rule"
    Assert-NotContains -Text $auth.Output -Unexpected ("x" * 40) -Message "Scanner must not echo OAuth material"

    $tokenRepo = New-TestRepository -Name "token"
    $repositories.Add($tokenRepo)
    $fakeToken = "gh" + "p_" + ("A" * 32)
    Set-Content -LiteralPath (Join-Path $tokenRepo "notes.txt") -Value $fakeToken -Encoding UTF8
    & git -C $tokenRepo add notes.txt
    $token = Invoke-Scanner -RepositoryRoot $tokenRepo
    Assert-Equal -Actual $token.ExitCode -Expected 1 -Message "Tracked token pattern should fail"
    Assert-Contains -Text $token.Output -Expected "token-pattern" -Message "Tracked token should name its rule"
    Assert-NotContains -Text $token.Output -Unexpected $fakeToken -Message "Scanner must not echo token material"

    Write-Output "Offline public-scan tests passed."
} finally {
    foreach ($repository in $repositories) {
        if (Test-Path -LiteralPath $repository) {
            Remove-TestRepository -Path $repository
        }
    }
}
