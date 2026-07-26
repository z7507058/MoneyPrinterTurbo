param(
    [string]$ToolRoot = (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
)

$ErrorActionPreference = "Stop"
$scanner = Join-Path $ToolRoot "scan-before-publish.ps1"
$setupScript = Join-Path $ToolRoot "setup.ps1"
$loginScript = Join-Path $ToolRoot "login.ps1"
$configureScript = Join-Path $ToolRoot "configure-moneyprinter.ps1"
$packageManifest = Join-Path $ToolRoot "package.json"

if (-not (Test-Path -LiteralPath $scanner)) {
    throw "scan-before-publish.ps1 is missing"
}
foreach ($requiredFile in @($setupScript, $loginScript, $configureScript, $packageManifest)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "$([IO.Path]::GetFileName($requiredFile)) is missing"
    }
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

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Invoke-PowerShellScript {
    param(
        [string]$Path,
        [string[]]$Arguments
    )

    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = @(
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments 2>&1
        )
        $scriptExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    return [pscustomobject]@{
        ExitCode = $scriptExitCode
        Output = ($output -join [Environment]::NewLine)
    }
}

function New-OccupiedPortCase {
    for ($candidate = 28000; $candidate -lt 45000; $candidate += 2) {
        $first = $null
        $second = $null
        try {
            $first = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $candidate)
            $first.Start()
            $second = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, ($candidate + 1))
            $second.Start()
            $second.Stop()
            return [pscustomobject]@{
                Listener = $first
                PreferredPort = $candidate
                FallbackPort = ($candidate + 1)
            }
        } catch {
            if ($second) {
                $second.Stop()
            }
            if ($first) {
                $first.Stop()
            }
        }
    }
    throw "Unable to reserve a consecutive loopback port pair for tests"
}

$repositories = [Collections.Generic.List[string]]::new()
$occupiedPortCase = $null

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

    $manifest = Get-Content -LiteralPath $packageManifest -Raw | ConvertFrom-Json
    Assert-Equal -Actual $manifest.dependencies."openai-oauth" -Expected "2.0.0" -Message "openai-oauth must be exactly pinned"

    $setupRepo = New-TestRepository -Name "setup"
    $repositories.Add($setupRepo)
    $companyRoot = Join-Path $setupRepo "公司 工具"
    $moneyPrinterRoot = Join-Path $companyRoot "MoneyPrinterTurbo"
    $installRoot = Join-Path $companyRoot "openai-oauth"
    New-Item -ItemType Directory -Path $moneyPrinterRoot, $installRoot -Force | Out-Null

    $repositoryRoot = Split-Path -Parent (Split-Path -Parent $ToolRoot)
    $commonGitDirectory = (& git -C $repositoryRoot rev-parse --path-format=absolute --git-common-dir).Trim()
    $testPython = Join-Path (Split-Path -Parent $commonGitDirectory) ".venv\Scripts\python.exe"
    Assert-True -Condition (Test-Path -LiteralPath $testPython -PathType Leaf) -Message "MoneyPrinterTurbo test Python was not found"
    $moneyPrinterConfig = Join-Path $moneyPrinterRoot "config.toml"
    Copy-Item -LiteralPath (Join-Path $repositoryRoot "config.example.toml") -Destination $moneyPrinterConfig
    $originalConfigHash = (Get-FileHash -LiteralPath $moneyPrinterConfig -Algorithm SHA256).Hash

    $installedPackageRoot = Join-Path $installRoot "node_modules\openai-oauth"
    New-Item -ItemType Directory -Path $installedPackageRoot -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $installedPackageRoot "package.json") -Encoding UTF8 -Value '{"name":"openai-oauth","version":"2.0.0"}'

    $occupiedPortCase = New-OccupiedPortCase
    $setupArguments = @(
        "-MoneyPrinterRoot", $moneyPrinterRoot,
        "-InstallRoot", $installRoot,
        "-Model", "gpt-5.6-sol",
        "-ReasoningEffort", "xhigh",
        "-PreferredPort", [string]$occupiedPortCase.PreferredPort,
        "-FallbackPortStart", [string]$occupiedPortCase.FallbackPort,
        "-FallbackPortEnd", [string]($occupiedPortCase.FallbackPort + 2),
        "-PythonPath", $testPython,
        "-SkipLogin",
        "-SkipStart"
    )
    $firstSetup = Invoke-PowerShellScript -Path $setupScript -Arguments $setupArguments
    $sanitizedFirstSetupOutput = [regex]::Replace($firstSetup.Output, '[A-Za-z0-9_-]{40,}', '[redacted]')
    Assert-Equal -Actual $firstSetup.ExitCode -Expected 0 -Message "Offline setup should succeed in a path with spaces and Chinese characters. Output: $sanitizedFirstSetupOutput"

    $gatewayConfigPath = Join-Path $installRoot "data\gateway.json"
    Assert-True -Condition (Test-Path -LiteralPath $gatewayConfigPath) -Message "Setup should create local gateway configuration"
    $gatewayConfig = Get-Content -LiteralPath $gatewayConfigPath -Raw | ConvertFrom-Json
    Assert-Equal -Actual $gatewayConfig.publicPort -Expected $occupiedPortCase.FallbackPort -Message "Occupied preferred port should select the first fallback"
    Assert-NotContains -Text $firstSetup.Output -Unexpected $gatewayConfig.bearerSecret -Message "Setup output must not expose the generated bearer"

    $configuredContent = Get-Content -LiteralPath $moneyPrinterConfig -Raw
    Assert-Contains -Text $configuredContent -Expected 'llm_provider = "openai"' -Message "Setup should configure the OpenAI provider"
    Assert-Contains -Text $configuredContent -Expected "openai_base_url = `"http://127.0.0.1:$($gatewayConfig.publicPort)/v1`"" -Message "Setup should configure the selected loopback port"
    Assert-Contains -Text $configuredContent -Expected 'openai_model_name = "gpt-5.6-sol"' -Message "Setup should configure the selected model"
    Assert-Contains -Text $configuredContent -Expected 'openai_reasoning_effort = "xhigh"' -Message "Setup should configure reasoning effort"

    $backup = Get-ChildItem -LiteralPath $moneyPrinterRoot -Filter "config.toml.backup-before-openai-oauth-*" | Sort-Object LastWriteTime | Select-Object -First 1
    Assert-True -Condition ($null -ne $backup) -Message "Configuration should create a timestamped backup"
    Assert-Equal -Actual (Get-FileHash -LiteralPath $backup.FullName -Algorithm SHA256).Hash -Expected $originalConfigHash -Message "Configuration backup must be byte-identical"

    & $testPython -c "import pathlib,tomllib,sys; tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8'))" $moneyPrinterConfig
    Assert-Equal -Actual $LASTEXITCODE -Expected 0 -Message "Configured TOML must parse"

    $preservedPort = $gatewayConfig.publicPort
    $preservedBearer = $gatewayConfig.bearerSecret
    $secondSetup = Invoke-PowerShellScript -Path $setupScript -Arguments $setupArguments
    Assert-Equal -Actual $secondSetup.ExitCode -Expected 0 -Message "Repeated setup should succeed"
    $repeatedConfig = Get-Content -LiteralPath $gatewayConfigPath -Raw | ConvertFrom-Json
    Assert-Equal -Actual $repeatedConfig.publicPort -Expected $preservedPort -Message "Repeated setup should preserve the selected public port"
    Assert-Equal -Actual $repeatedConfig.bearerSecret -Expected $preservedBearer -Message "Repeated setup should preserve the bearer"
    Assert-NotContains -Text $secondSetup.Output -Unexpected $preservedBearer -Message "Repeated setup output must not expose the bearer"

    $hashBeforeInvalidReasoning = (Get-FileHash -LiteralPath $moneyPrinterConfig -Algorithm SHA256).Hash
    $backupsBeforeInvalidReasoning = @(Get-ChildItem -LiteralPath $moneyPrinterRoot -Filter "config.toml.backup-before-openai-oauth-*").Count
    $invalidReasoning = Invoke-PowerShellScript -Path $configureScript -Arguments @(
        "-MoneyPrinterRoot", $moneyPrinterRoot,
        "-InstallRoot", $installRoot,
        "-Model", "gpt-5.6-sol",
        "-ReasoningEffort", "impossible",
        "-PythonPath", $testPython
    )
    Assert-True -Condition ($invalidReasoning.ExitCode -ne 0) -Message "Invalid reasoning effort should fail"
    Assert-Equal -Actual (Get-FileHash -LiteralPath $moneyPrinterConfig -Algorithm SHA256).Hash -Expected $hashBeforeInvalidReasoning -Message "Invalid reasoning must not change config.toml"
    Assert-Equal -Actual @(Get-ChildItem -LiteralPath $moneyPrinterRoot -Filter "config.toml.backup-before-openai-oauth-*").Count -Expected $backupsBeforeInvalidReasoning -Message "Invalid reasoning must fail before creating a backup"

    Write-Output "Offline setup and public-scan tests passed."
} finally {
    if ($occupiedPortCase -and $occupiedPortCase.Listener) {
        $occupiedPortCase.Listener.Stop()
    }
    foreach ($repository in $repositories) {
        if (Test-Path -LiteralPath $repository) {
            Remove-TestRepository -Path $repository
        }
    }
}
