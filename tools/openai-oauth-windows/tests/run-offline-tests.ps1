param(
    [string]$ToolRoot = (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
)

$ErrorActionPreference = "Stop"
$scanner = Join-Path $ToolRoot "scan-before-publish.ps1"
$setupScript = Join-Path $ToolRoot "setup.ps1"
$loginScript = Join-Path $ToolRoot "login.ps1"
$configureScript = Join-Path $ToolRoot "configure-moneyprinter.ps1"
$packageManifest = Join-Path $ToolRoot "package.json"
$gatewayScript = Join-Path $ToolRoot "gateway.mjs"
$innerScript = Join-Path $ToolRoot "inner.mjs"
$startScript = Join-Path $ToolRoot "start.ps1"
$stopScript = Join-Path $ToolRoot "stop.ps1"
$statusScript = Join-Path $ToolRoot "status.ps1"
$verifyScript = Join-Path $ToolRoot "verify.ps1"
$chineseReadme = Join-Path $ToolRoot "README.zh-CN.md"

if (-not (Test-Path -LiteralPath $scanner)) {
    throw "scan-before-publish.ps1 is missing"
}
foreach ($requiredFile in @($setupScript, $loginScript, $configureScript, $packageManifest)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "$([IO.Path]::GetFileName($requiredFile)) is missing"
    }
}
foreach ($requiredFile in @($gatewayScript, $innerScript, $startScript, $stopScript, $statusScript)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "$([IO.Path]::GetFileName($requiredFile)) is missing"
    }
}
foreach ($requiredFile in @($verifyScript, $chineseReadme)) {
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

function Invoke-InProcessScript {
    param(
        [string]$Path,
        [hashtable]$Parameters
    )

    try {
        $output = @(& $Path @Parameters 2>&1)
        return [pscustomobject]@{
            ExitCode = 0
            Output = ($output -join [Environment]::NewLine)
        }
    } catch {
        return [pscustomobject]@{
            ExitCode = 1
            Output = $_.Exception.Message
        }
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

function Get-FreeLoopbackPort {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        return ([Net.IPEndPoint]$listener.LocalEndpoint).Port
    } finally {
        $listener.Stop()
    }
}

function Wait-HttpReady {
    param(
        [string]$Uri,
        [int]$TimeoutSeconds = 10
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec 1
            if ([int]$response.StatusCode -eq 200) {
                return
            }
        } catch {
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for a loopback HTTP endpoint"
}

function Invoke-TestHttp {
    param(
        [string]$Uri,
        [string]$Bearer,
        [string]$Origin,
        [string]$Method = "GET",
        [string]$Body
    )

    $headers = @{}
    if ($Bearer) {
        $headers.Authorization = "Bearer $Bearer"
    }
    if ($Origin) {
        $headers.Origin = $Origin
    }
    try {
        $invokeArguments = @{
            UseBasicParsing = $true
            Uri = $Uri
            Method = $Method
            Headers = $headers
            TimeoutSec = 5
        }
        if ($PSBoundParameters.ContainsKey("Body")) {
            $invokeArguments.Body = $Body
            $invokeArguments.ContentType = "application/json"
        }
        $response = Invoke-WebRequest @invokeArguments
        return [pscustomobject]@{
            StatusCode = [int]$response.StatusCode
            Content = [string]$response.Content
        }
    } catch {
        if (-not $_.Exception.Response) {
            throw
        }
        return [pscustomobject]@{
            StatusCode = [int]$_.Exception.Response.StatusCode
            Content = ""
        }
    }
}

function Invoke-OversizedDeclaredRequest {
    param(
        [int]$Port,
        [string]$Bearer,
        [int]$DeclaredLength
    )

    $client = [Net.Sockets.TcpClient]::new()
    try {
        $client.Connect([Net.IPAddress]::Loopback, $Port)
        $stream = $client.GetStream()
        $request = "POST /v1/oversized HTTP/1.1`r`nHost: 127.0.0.1:$Port`r`nAuthorization: Bearer $Bearer`r`nContent-Length: $DeclaredLength`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($request)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII)
        $statusLine = $reader.ReadLine()
        if ($statusLine -notmatch '^HTTP/1\.[01]\s+(\d{3})') {
            throw "Gateway returned an invalid HTTP status line"
        }
        return [int]$Matches[1]
    } finally {
        $client.Dispose()
    }
}

$repositories = [Collections.Generic.List[string]]::new()
$occupiedPortCase = $null
$fakeInnerProcess = $null
$gatewayProcess = $null
$unrelatedProcess = $null
$lifecycleInstallRoot = $null
$oldCodexHome = $env:CODEX_HOME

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
    Write-Output "PASS: public repository scan cases"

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
    Set-Content -LiteralPath (Join-Path $installedPackageRoot "package.json") -Encoding UTF8 -Value '{"name":"openai-oauth","version":"2.0.0","type":"module"}'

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
    Write-Output "PASS: setup and MoneyPrinterTurbo configuration cases"

    $nodeCommand = Get-Command node.exe -ErrorAction Stop
    $gatewayTestRoot = Join-Path $setupRepo "gateway 测试"
    New-Item -ItemType Directory -Path $gatewayTestRoot -Force | Out-Null
    $fakeInnerScript = Join-Path $gatewayTestRoot "fake-inner.mjs"
    Set-Content -LiteralPath $fakeInnerScript -Encoding UTF8 -Value @'
import http from "node:http";
const port = Number(process.argv[2]);
const server = http.createServer((request, response) => {
  if (request.url === "/stream") {
    response.writeHead(200, { "content-type": "text/plain" });
    response.write("part-1");
    setTimeout(() => response.end("part-2"), 50);
    return;
  }
  const chunks = [];
  request.on("data", (chunk) => chunks.push(chunk));
  request.on("end", () => {
    if (request.url === "/v1/models") {
      response.writeHead(200, { "content-type": "application/json; charset=utf-8" });
      response.end('{"data":[{"id":"gpt-5.6-sol"}]}');
      return;
    }
    if (request.url === "/v1/chat/completions") {
      response.writeHead(200, { "content-type": "application/json; charset=utf-8" });
      response.end('{"choices":[{"message":{"content":"\\n思考深度连接成功\\n"}}]}');
      return;
    }
    response.writeHead(200, { "content-type": "application/json" });
    response.end(JSON.stringify({
      authorization: request.headers.authorization ?? null,
      path: request.url,
      body: Buffer.concat(chunks).toString("utf8")
    }));
  });
});
server.listen(port, "127.0.0.1");
'@

    $innerPort = Get-FreeLoopbackPort
    do {
        $outerPort = Get-FreeLoopbackPort
    } while ($outerPort -eq $innerPort)
    $syntheticBearer = "test-" + ("B" * 48)
    $gatewayTestConfig = [ordered]@{
        schemaVersion = 1
        bearerSecret = $syntheticBearer
        publicPort = $outerPort
        innerPort = $innerPort
        maxBodyBytes = 1024
        maxConcurrent = 1
    }
    $gatewayTestDataRoot = Join-Path $gatewayTestRoot "data"
    New-Item -ItemType Directory -Path $gatewayTestDataRoot -Force | Out-Null
    $gatewayTestConfigPath = Join-Path $gatewayTestDataRoot "gateway.json"
    $gatewayTestConfig | ConvertTo-Json | Set-Content -LiteralPath $gatewayTestConfigPath -Encoding UTF8

    $fakeInnerProcess = Start-Process -FilePath $nodeCommand.Source -ArgumentList @("`"$fakeInnerScript`"", [string]$innerPort) -WindowStyle Hidden -PassThru
    Wait-HttpReady -Uri "http://127.0.0.1:$innerPort/ready"

    $gatewayStdout = Join-Path $gatewayTestRoot "gateway.stdout.log"
    $gatewayStderr = Join-Path $gatewayTestRoot "gateway.stderr.log"
    $previousGatewayConfig = $env:OPENAI_OAUTH_GATEWAY_CONFIG
    $env:OPENAI_OAUTH_GATEWAY_CONFIG = $gatewayTestConfigPath
    try {
        $gatewayProcess = Start-Process -FilePath $nodeCommand.Source -ArgumentList @("`"$gatewayScript`"") -WindowStyle Hidden -RedirectStandardOutput $gatewayStdout -RedirectStandardError $gatewayStderr -PassThru
    } finally {
        $env:OPENAI_OAUTH_GATEWAY_CONFIG = $previousGatewayConfig
    }
    Wait-HttpReady -Uri "http://127.0.0.1:$outerPort/health"

    $publicHealth = Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/health"
    Assert-Equal -Actual $publicHealth.StatusCode -Expected 200 -Message "Gateway health should be public"
    Assert-Equal -Actual (Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/v1/echo").StatusCode -Expected 401 -Message "Missing bearer should be rejected"
    Assert-Equal -Actual (Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/v1/echo" -Bearer "wrong-local-value").StatusCode -Expected 401 -Message "Wrong bearer should be rejected"
    Assert-Equal -Actual (Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/v1/echo" -Bearer $syntheticBearer -Origin "https://evil.example").StatusCode -Expected 403 -Message "Untrusted browser origin should be rejected"
    Assert-Equal -Actual (Invoke-OversizedDeclaredRequest -Port $outerPort -Bearer $syntheticBearer -DeclaredLength 1025) -Expected 413 -Message "Oversized declared request should be rejected"

    $echoResponse = Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/v1/echo" -Bearer $syntheticBearer -Method "POST" -Body '{"message":"hello"}'
    Assert-Equal -Actual $echoResponse.StatusCode -Expected 200 -Message "Authorized request should reach the inner server"
    $echoJson = $echoResponse.Content | ConvertFrom-Json
    Assert-True -Condition ($null -eq $echoJson.authorization) -Message "Outer bearer must be stripped before proxying"
    Assert-Equal -Actual $echoJson.path -Expected "/v1/echo" -Message "Gateway should preserve the request path"

    $streamResponse = Invoke-TestHttp -Uri "http://127.0.0.1:$outerPort/stream" -Bearer $syntheticBearer
    Assert-Equal -Actual $streamResponse.StatusCode -Expected 200 -Message "Streaming request should succeed"
    Assert-Equal -Actual $streamResponse.Content -Expected "part-1part-2" -Message "Streaming response chunks should pass through"
    Write-Output "PASS: protected gateway admission cases"

    $verifyResult = Invoke-PowerShellScript -Path $verifyScript -Arguments @(
        "-InstallRoot", $gatewayTestRoot,
        "-Online",
        "-ChineseResponse"
    )
    $sanitizedVerifyOutput = [regex]::Replace($verifyResult.Output, '[A-Za-z0-9_-]{40,}', '[redacted]')
    Assert-Equal -Actual $verifyResult.ExitCode -Expected 0 -Message "Complete gateway verification should succeed. Output: $sanitizedVerifyOutput"
    Assert-NotContains -Text $verifyResult.Output -Unexpected $syntheticBearer -Message "Verification output must not expose the bearer"
    $verifyJson = $verifyResult.Output | ConvertFrom-Json
    foreach ($propertyName in @("Health", "MissingBearer", "WrongBearer", "UntrustedOrigin", "OversizedBody", "Models", "ChineseResponse")) {
        Assert-Equal -Actual $verifyJson.$propertyName -Expected "passed" -Message "Verification result '$propertyName' should pass"
    }
    Assert-Equal -Actual $verifyJson.ChineseResponseHttpStatus -Expected 200 -Message "Successful Chinese verification should report HTTP 200"
    Assert-Equal -Actual $verifyJson.ChineseResponseFailure -Expected "none" -Message "Successful Chinese verification should not report a failure category"
    Assert-True -Condition ([int]$verifyJson.ChineseResponseContentLength -gt 0) -Message "Successful Chinese verification should report non-empty content"
    Assert-True -Condition ([bool]$verifyJson.ChineseResponseContainsHan) -Message "Successful Chinese verification should report Chinese content"
    Assert-True -Condition ([bool]$verifyJson.Passed) -Message "Complete verification should report Passed"

    $failedVerifyRoot = Join-Path $setupRepo "failed verify"
    $failedVerifyDataRoot = Join-Path $failedVerifyRoot "data"
    New-Item -ItemType Directory -Path $failedVerifyDataRoot -Force | Out-Null
    $failedVerifyConfig = [ordered]@{
        schemaVersion = 1
        bearerSecret = ("failed-" + ("C" * 48))
        publicPort = Get-FreeLoopbackPort
        innerPort = Get-FreeLoopbackPort
        maxBodyBytes = 1024
        maxConcurrent = 1
    }
    $failedVerifyConfig | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $failedVerifyDataRoot "gateway.json") -Encoding UTF8
    $failedVerifyResult = Invoke-PowerShellScript -Path $verifyScript -Arguments @("-InstallRoot", $failedVerifyRoot)
    Assert-True -Condition ($failedVerifyResult.ExitCode -ne 0) -Message "Unavailable gateway verification should fail"
    $failedVerifyJson = $failedVerifyResult.Output | ConvertFrom-Json
    Assert-Equal -Actual $failedVerifyJson.Health -Expected "failed" -Message "Unavailable gateway should map health to failed"
    Assert-True -Condition (-not [bool]$failedVerifyJson.Passed) -Message "Failed verification should report Passed=false"
    Write-Output "PASS: sanitized verification result cases"

    Stop-Process -Id $gatewayProcess.Id -Force
    $gatewayProcess.WaitForExit()
    $gatewayProcess = $null
    Stop-Process -Id $fakeInnerProcess.Id -Force
    $fakeInnerProcess.WaitForExit()
    $fakeInnerProcess = $null

    $lifecycleInstallRoot = $installRoot
    $fakeModuleRoot = Join-Path $lifecycleInstallRoot "node_modules\openai-oauth\dist"
    New-Item -ItemType Directory -Path $fakeModuleRoot -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fakeModuleRoot "index.js") -Encoding UTF8 -Value @'
import http from "node:http";
export async function startOpenAIOAuthServer(options) {
  const server = http.createServer((_request, response) => {
    response.writeHead(200, { "content-type": "application/json; charset=utf-8" });
    response.end(JSON.stringify({
      ok: true,
      runtimeDirectory: process.env.OPENAI_OAUTH_INTERNAL_RUNTIME_DIR ?? null,
      codexVersion: options.codexVersion ?? null,
      originator: options.headers?.originator ?? null,
      userAgent: options.headers?.["user-agent"] ?? null
    }));
  });
  await new Promise((resolve) => server.listen(options.port, options.host, resolve));
  return {
    close: () => new Promise((resolve) => server.close(resolve)),
    host: options.host,
    models: ["gpt-5.6-sol"],
    port: options.port,
    server,
    url: `http://${options.host}:${options.port}/v1`
  };
}
'@

    $testCodexHome = Join-Path $setupRepo "codex-home"
    New-Item -ItemType Directory -Path $testCodexHome -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $testCodexHome "auth.json") -Value "{}" -Encoding UTF8
    $env:CODEX_HOME = $testCodexHome

    $startResult = Invoke-InProcessScript -Path $startScript -Parameters @{
        InstallRoot = $lifecycleInstallRoot
    }
    $sanitizedStartOutput = [regex]::Replace($startResult.Output, '[A-Za-z0-9_-]{40,}', '[redacted]')
    Assert-Equal -Actual $startResult.ExitCode -Expected 0 -Message "Lifecycle start should succeed. Output: $sanitizedStartOutput"
    $lifecycleGatewayConfig = Get-Content -LiteralPath (Join-Path $lifecycleInstallRoot "data\gateway.json") -Raw | ConvertFrom-Json
    Wait-HttpReady -Uri "http://127.0.0.1:$($lifecycleGatewayConfig.publicPort)/health"
    $statusResult = Invoke-InProcessScript -Path $statusScript -Parameters @{
        InstallRoot = $lifecycleInstallRoot
    }
    Assert-Equal -Actual $statusResult.ExitCode -Expected 0 -Message "Status should report a running gateway"
    Assert-NotContains -Text $statusResult.Output -Unexpected $lifecycleGatewayConfig.bearerSecret -Message "Status must not expose the bearer"
    $innerHealth = Invoke-TestHttp -Uri "http://127.0.0.1:$($lifecycleGatewayConfig.innerPort)/health"
    $innerHealthJson = $innerHealth.Content | ConvertFrom-Json
    Assert-Equal `
        -Actual $innerHealthJson.runtimeDirectory `
        -Expected (Join-Path $lifecycleInstallRoot "run\openai-oauth-runtime") `
        -Message "Inner openai-oauth must use installation-scoped runtime state"
    Assert-Equal -Actual $innerHealthJson.codexVersion -Expected "0.144.1" -Message "Inner launcher should declare a GPT-5.6-compatible Codex version"
    Assert-Equal -Actual $innerHealthJson.originator -Expected "codex_cli_rs" -Message "Inner launcher should identify the Codex originator"
    Assert-Contains -Text $innerHealthJson.userAgent -Expected "codex_cli_rs/0.144.1" -Message "Inner launcher should provide a versioned Codex user agent"
    Write-Output "PASS: lifecycle start and status cases"

    $firstStop = Invoke-InProcessScript -Path $stopScript -Parameters @{
        InstallRoot = $lifecycleInstallRoot
    }
    Assert-Equal -Actual $firstStop.ExitCode -Expected 0 -Message "First lifecycle stop should succeed"
    $secondStop = Invoke-InProcessScript -Path $stopScript -Parameters @{
        InstallRoot = $lifecycleInstallRoot
    }
    Assert-Equal -Actual $secondStop.ExitCode -Expected 0 -Message "Repeated lifecycle stop should be harmless"

    $unrelatedProcess = Start-Process -FilePath (Join-Path $PSHOME "powershell.exe") -ArgumentList @("-NoProfile", "-Command", "Start-Sleep -Seconds 30") -WindowStyle Hidden -PassThru
    Set-Content -LiteralPath (Join-Path $lifecycleInstallRoot "run\outer.pid") -Value ([string]$unrelatedProcess.Id) -Encoding ASCII
    $unrelatedStop = Invoke-InProcessScript -Path $stopScript -Parameters @{
        InstallRoot = $lifecycleInstallRoot
    }
    Assert-True -Condition ($unrelatedStop.ExitCode -ne 0) -Message "Stop must reject a PID that is not owned by this installation"
    Assert-True -Condition ($null -ne (Get-Process -Id $unrelatedProcess.Id -ErrorAction SilentlyContinue)) -Message "Rejected unrelated process must remain running"
    Stop-Process -Id $unrelatedProcess.Id -Force
    $unrelatedProcess.WaitForExit()
    $unrelatedProcess = $null
    Remove-Item -LiteralPath (Join-Path $lifecycleInstallRoot "run\outer.pid") -Force
    Write-Output "PASS: lifecycle stop ownership cases"

    Write-Output "Offline setup, gateway, lifecycle, and public-scan tests passed."
} finally {
    $env:CODEX_HOME = $oldCodexHome
    if ($lifecycleInstallRoot -and (Test-Path -LiteralPath $stopScript)) {
        try {
            & $stopScript -InstallRoot $lifecycleInstallRoot *> $null
        } catch {
        }
    }
    if ($unrelatedProcess -and -not $unrelatedProcess.HasExited) {
        Stop-Process -Id $unrelatedProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if ($gatewayProcess -and -not $gatewayProcess.HasExited) {
        Stop-Process -Id $gatewayProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if ($fakeInnerProcess -and -not $fakeInnerProcess.HasExited) {
        Stop-Process -Id $fakeInnerProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if ($occupiedPortCase -and $occupiedPortCase.Listener) {
        $occupiedPortCase.Listener.Stop()
    }
    foreach ($repository in $repositories) {
        if (Test-Path -LiteralPath $repository) {
            Remove-TestRepository -Path $repository
        }
    }
}
