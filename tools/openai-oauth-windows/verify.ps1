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
        }
    } catch {
        if ($_.Exception.Response) {
            return [pscustomobject]@{
                StatusCode = [int]$_.Exception.Response.StatusCode
                Content = ""
            }
        }
        return [pscustomobject]@{
            StatusCode = 0
            Content = ""
        }
    }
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
                        role = "user"
                        content = "只回复：思考深度连接成功"
                    }
                )
                reasoning_effort = "xhigh"
            } | ConvertTo-Json -Depth 5 -Compress
            $chatResponse = Invoke-VerificationRequest `
                -Uri "$baseUrl/v1/chat/completions" `
                -BearerValue $bearer `
                -Method "POST" `
                -Body $requestBody
            if ($chatResponse.StatusCode -eq 200) {
                try {
                    $chatJson = $chatResponse.Content | ConvertFrom-Json
                    $content = [string]$chatJson.choices[0].message.content
                    $result.ChineseResponse = if ($content -ceq "思考深度连接成功") { "passed" } else { "failed" }
                } catch {
                    $result.ChineseResponse = "failed"
                }
            } else {
                $result.ChineseResponse = "failed"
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
