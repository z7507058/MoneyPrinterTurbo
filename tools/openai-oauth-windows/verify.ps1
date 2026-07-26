param(
    [Parameter(Mandatory = $true)]
    [string]$InstallRoot,

    [switch]$Online,

    [switch]$ChineseResponse
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$resolvedInstallRoot = [IO.Path]::GetFullPath($InstallRoot)
$configPath = Join-Path $resolvedInstallRoot "data\gateway.json"

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Local gateway configuration was not found."
}
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$publicPort = [int]$config.publicPort
$bearer = [string]$config.bearerSecret
$maxBodyBytes = [int64]$config.maxBodyBytes
if ($publicPort -lt 1 -or $publicPort -gt 65535 -or $bearer.Length -lt 32 -or $maxBodyBytes -lt 1) {
    throw "Local gateway configuration is invalid."
}
if ($ChineseResponse) {
    $Online = $true
}

function Invoke-VerificationRequest {
    param(
        [string]$Uri,
        [string]$BearerValue,
        [string]$Origin,
        [string]$Method = "GET",
        [string]$Body
    )

    $headers = @{}
    if ($BearerValue) {
        $headers.Authorization = "Bearer $BearerValue"
    }
    if ($Origin) {
        $headers.Origin = $Origin
    }
    try {
        $arguments = @{
            UseBasicParsing = $true
            Uri = $Uri
            Method = $Method
            Headers = $headers
            TimeoutSec = 5
        }
        if ($PSBoundParameters.ContainsKey("Body")) {
            $arguments.Body = $Body
            $arguments.ContentType = "application/json"
        }
        $response = Invoke-WebRequest @arguments
        return [pscustomobject]@{
            StatusCode = [int]$response.StatusCode
            Content = [string]$response.Content
            FailureCategory = "none"
        }
    } catch {
        if ($_.Exception.Response) {
            $errorContent = ""
            $reader = $null
            try {
                $responseStream = $_.Exception.Response.GetResponseStream()
                if ($responseStream) {
                    $reader = [IO.StreamReader]::new(
                        $responseStream,
                        [Text.Encoding]::UTF8
                    )
                    $errorContent = $reader.ReadToEnd()
                }
            } catch {
            } finally {
                if ($reader) {
                    $reader.Dispose()
                }
            }
            return [pscustomobject]@{
                StatusCode = [int]$_.Exception.Response.StatusCode
                Content = $errorContent
                FailureCategory = "http-error"
            }
        }
        $transportFailure = if (
            $_.Exception -is [Net.WebException] -and
            $_.Exception.Status -eq [Net.WebExceptionStatus]::Timeout
        ) {
            "transport-timeout"
        } else {
            "transport-error"
        }
        return [pscustomobject]@{
            StatusCode = 0
            Content = ""
            FailureCategory = $transportFailure
        }
    }
}

function Get-SafeFailureCategory {
    param(
        [int]$StatusCode,
        [string]$Content,
        [string]$Fallback
    )

    if ($StatusCode -eq 0) {
        return $Fallback
    }
    if ($Content -match '(?i)newer version|client[_ -]?version|upgrade.{0,24}codex') {
        return "codex-version-too-old"
    }
    if ($Content -match '(?i)unauthori[sz]ed|authentication|access token') {
        return "authentication"
    }
    if ($StatusCode -eq 429 -or $Content -match '(?i)rate.?limit|quota') {
        return "rate-limit"
    }
    if ($Content -match '(?i)reasoning') {
        return "reasoning-parameter"
    }
    if ($Content -match '(?i)model.{0,40}(?:unavailable|unsupported|not found|does not exist)') {
        return "model-unavailable"
    }
    return $Fallback
}

function Test-OversizedRequest {
    param(
        [int]$Port,
        [string]$BearerValue,
        [int64]$DeclaredLength
    )

    $client = [Net.Sockets.TcpClient]::new()
    try {
        $client.ReceiveTimeout = 5000
        $client.SendTimeout = 5000
        $client.Connect([Net.IPAddress]::Loopback, $Port)
        $stream = $client.GetStream()
        $request = "POST /v1/chat/completions HTTP/1.1`r`nHost: 127.0.0.1:$Port`r`nAuthorization: Bearer $BearerValue`r`nContent-Length: $DeclaredLength`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($request)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII)
        $statusLine = $reader.ReadLine()
        return ($statusLine -match '^HTTP/1\.[01]\s+413(?:\s|$)')
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

$baseUrl = "http://127.0.0.1:$publicPort"
$result = [ordered]@{
    Health = "failed"
    MissingBearer = "skipped"
    WrongBearer = "skipped"
    UntrustedOrigin = "skipped"
    OversizedBody = "skipped"
    Models = if ($Online) { "skipped" } else { "not-requested" }
    ChineseResponse = if ($ChineseResponse) { "skipped" } else { "not-requested" }
    ChineseResponseHttpStatus = if ($ChineseResponse) { 0 } else { -1 }
    ChineseResponseFailure = if ($ChineseResponse) { "skipped" } else { "not-requested" }
    ChineseResponseContentLength = if ($ChineseResponse) { 0 } else { -1 }
    ChineseResponseContainsHan = $false
    Passed = $false
}

$health = Invoke-VerificationRequest -Uri "$baseUrl/health"
if ($health.StatusCode -eq 200) {
    $result.Health = "passed"
    $missingBearer = Invoke-VerificationRequest -Uri "$baseUrl/v1/models"
    $wrongBearer = Invoke-VerificationRequest -Uri "$baseUrl/v1/models" -BearerValue "wrong-local-bearer"
    $untrustedOrigin = Invoke-VerificationRequest -Uri "$baseUrl/v1/models" -BearerValue $bearer -Origin "https://untrusted.example"

    $result.MissingBearer = if ($missingBearer.StatusCode -eq 401) { "passed" } else { "failed" }
    $result.WrongBearer = if ($wrongBearer.StatusCode -eq 401) { "passed" } else { "failed" }
    $result.UntrustedOrigin = if ($untrustedOrigin.StatusCode -eq 403) { "passed" } else { "failed" }
    $result.OversizedBody = if (Test-OversizedRequest -Port $publicPort -BearerValue $bearer -DeclaredLength ($maxBodyBytes + 1)) { "passed" } else { "failed" }

    if ($Online) {
        $modelsResponse = Invoke-VerificationRequest -Uri "$baseUrl/v1/models" -BearerValue $bearer
        if ($modelsResponse.StatusCode -eq 200) {
            try {
                $modelsJson = $modelsResponse.Content | ConvertFrom-Json
                $modelIds = @($modelsJson.data | ForEach-Object { [string]$_.id } | Where-Object { $_ })
                if ($modelIds.Count -gt 0) {
                    $result.Models = "passed"
                    $selectedModel = if ($modelIds -contains "gpt-5.6-sol") {
                        "gpt-5.6-sol"
                    } else {
                        $modelIds[0]
                    }
                } else {
                    $result.Models = "failed"
                }
            } catch {
                $result.Models = "failed"
            }
        } else {
            $result.Models = "failed"
        }

        if ($ChineseResponse -and $result.Models -eq "passed") {
            $requestBody = [ordered]@{
                model = $selectedModel
                messages = @(
                    [ordered]@{
                        role = "system"
                        content = "You must answer only in Simplified Chinese. Do not translate the requested text into English."
                    },
                    [ordered]@{
                        role = "user"
                        content = "请写一句约15字的中文短视频开场白，主题是人工智能，只输出这句话。"
                    }
                )
                reasoning_effort = "xhigh"
            } | ConvertTo-Json -Depth 5 -Compress
            $chatResponse = Invoke-VerificationRequest `
                -Uri "$baseUrl/v1/chat/completions" `
                -BearerValue $bearer `
                -Method "POST" `
                -Body $requestBody
            $result.ChineseResponseHttpStatus = $chatResponse.StatusCode
            if ($chatResponse.StatusCode -eq 200) {
                try {
                    $chatJson = $chatResponse.Content | ConvertFrom-Json
                    $content = [string]$chatJson.choices[0].message.content
                    $result.ChineseResponseContentLength = $content.Length
                    $result.ChineseResponseContainsHan = [regex]::IsMatch(
                        $content,
                        '[\u3400-\u9FFF]'
                    )
                    if (
                        $result.ChineseResponseContentLength -gt 0 -and
                        $result.ChineseResponseContainsHan
                    ) {
                        $result.ChineseResponse = "passed"
                        $result.ChineseResponseFailure = "none"
                    } elseif ($result.ChineseResponseContentLength -eq 0) {
                        $result.ChineseResponse = "failed"
                        $result.ChineseResponseFailure = "empty-content"
                    } else {
                        $result.ChineseResponse = "failed"
                        $result.ChineseResponseFailure = "unexpected-language"
                    }
                } catch {
                    $result.ChineseResponse = "failed"
                    $result.ChineseResponseFailure = "invalid-json"
                }
            } else {
                $result.ChineseResponse = "failed"
                $result.ChineseResponseFailure = Get-SafeFailureCategory `
                    -StatusCode $chatResponse.StatusCode `
                    -Content $chatResponse.Content `
                    -Fallback $chatResponse.FailureCategory
            }
        }
    }
}

$requiredResults = @(
    $result.Health,
    $result.MissingBearer,
    $result.WrongBearer,
    $result.UntrustedOrigin,
    $result.OversizedBody
)
if ($Online) {
    $requiredResults += $result.Models
}
if ($ChineseResponse) {
    $requiredResults += $result.ChineseResponse
}
$result.Passed = (@($requiredResults | Where-Object { $_ -ne "passed" }).Count -eq 0)

[pscustomobject]$result | ConvertTo-Json -Compress
if (-not $result.Passed) {
    exit 1
}
