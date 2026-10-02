param(
    [ValidateRange(0, 3600)]
    [int]$WatchSeconds = 0,
    [string]$OutputPath
)

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $ScriptDir "mwmcp_config.ps1")
. (Join-Path $ScriptDir "mcp_http_client.ps1")

function Get-McpListSnapshot {
    param(
        [Parameter(Mandatory = $true)][System.Net.Http.HttpClient]$Client,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$SessionId,
        [Parameter(Mandatory = $true)][int]$RequestId,
        [Parameter(Mandatory = $true)][ValidateSet("tools/list", "resources/list", "resources/templates/list", "prompts/list")][string]$Method
    )

    return Send-McpRequest -Client $Client -Url $Url -SessionId $SessionId -Message @{
        jsonrpc = "2.0"
        id = $RequestId
        method = $Method
    }
}

function Read-SseEvent {
    param(
        [Parameter(Mandatory = $true)][System.IO.StreamReader]$Reader,
        [Parameter(Mandatory = $true)][datetime]$Deadline
    )

    $dataLines = [System.Collections.Generic.List[string]]::new()
    while ([datetime]::UtcNow -lt $Deadline) {
        $remaining = [int][math]::Ceiling(($Deadline - [datetime]::UtcNow).TotalMilliseconds)
        $task = $Reader.ReadLineAsync()
        if (-not $task.Wait([math]::Max(1, $remaining))) {
            return $null
        }
        $line = $task.Result
        if ($null -eq $line) {
            throw "SSE stream ended while waiting for a notification."
        }
        if ($line.Length -eq 0) {
            if ($dataLines.Count -gt 0) {
                return $dataLines -join "`n"
            }
            continue
        }
        if ($line.StartsWith("data: ")) {
            $dataLines.Add($line.Substring(6))
        }
    }
    return $null
}

try {
    $config = Get-MwmcpConfig
    $endpointUrl = $config.Connection.url
    $postClient = [System.Net.Http.HttpClient]::new()
    $postClient.Timeout = [timespan]::FromSeconds(30)
    $sseClient = [System.Net.Http.HttpClient]::new()
    $sseRequest = $null
    $sseResponse = $null
    $stream = $null
    $reader = $null
    $sessionId = $null
    $failure = $null
    try {
        $session = Start-McpSession -Client $postClient -Url $endpointUrl
        $initializeResponse = $session.Result
        $sessionId = $session.SessionId

        Send-McpNotification -Client $postClient -Url $endpointUrl -SessionId $sessionId -Message @{
            jsonrpc = "2.0"
            method = "notifications/initialized"
        }

        $requestId = 2
        $discovery = [ordered]@{
            observed_at = (Get-Date -Format o)
            endpoint = $endpointUrl
            session_id = $sessionId
            initialize = $initializeResponse
            tools = Get-McpListSnapshot -Client $postClient -Url $endpointUrl -SessionId $sessionId -RequestId $requestId -Method "tools/list"
            resources = Get-McpListSnapshot -Client $postClient -Url $endpointUrl -SessionId $sessionId -RequestId ($requestId + 1) -Method "resources/list"
            resource_templates = Get-McpListSnapshot -Client $postClient -Url $endpointUrl -SessionId $sessionId -RequestId ($requestId + 2) -Method "resources/templates/list"
            prompts = Get-McpListSnapshot -Client $postClient -Url $endpointUrl -SessionId $sessionId -RequestId ($requestId + 3) -Method "prompts/list"
            notifications = @()
        }
        $requestId += 4

        if ($WatchSeconds -gt 0) {
            $sseRequest = New-McpRequest -Method "Get" -Url $endpointUrl -SessionId $sessionId -Body $null -Accept "text/event-stream"
            $sseResponse = $sseClient.SendAsync($sseRequest, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            if ($sseResponse.StatusCode -ne [System.Net.HttpStatusCode]::OK -or $sseResponse.Content.Headers.ContentType.MediaType -ne "text/event-stream") {
                throw "Unable to open SSE stream: HTTP $([int]$sseResponse.StatusCode)"
            }
            $stream = $sseResponse.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $reader = [System.IO.StreamReader]::new($stream)
            $deadline = [datetime]::UtcNow.AddSeconds($WatchSeconds)

            while ([datetime]::UtcNow -lt $deadline) {
                $eventData = Read-SseEvent -Reader $reader -Deadline $deadline
                if ($null -eq $eventData) { break }
                $notification = $eventData | ConvertFrom-Json -ErrorAction Stop
                $record = [ordered]@{ observed_at = (Get-Date -Format o); notification = $notification }
                $listMethod = switch ($notification.method) {
                    "notifications/tools/list_changed" { "tools/list" }
                    "notifications/resources/list_changed" { "resources/list" }
                    "notifications/prompts/list_changed" { "prompts/list" }
                    default { $null }
                }
                if ($listMethod) {
                    $record["refreshed"] = Get-McpListSnapshot -Client $postClient -Url $endpointUrl -SessionId $sessionId -RequestId $requestId -Method $listMethod
                    $requestId++
                }
                $discovery.notifications += [pscustomobject]$record
            }
        }

        $json = $discovery | ConvertTo-Json -Depth 64
        if ($OutputPath) {
            $directory = Split-Path -Parent $OutputPath
            if ($directory) { $null = New-Item -ItemType Directory -Path $directory -Force }
            Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8
            Write-Host "[INFO] Discovery record: $OutputPath" -ForegroundColor Cyan
        }
        else {
            $json
        }
    }
    catch { $failure = $_.Exception.Message }
    finally {
        if ($reader) { $reader.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($sseResponse) { $sseResponse.Dispose() }
        if ($sseRequest) { $sseRequest.Dispose() }
        try {
            if ($postClient -and $sessionId) {
                Stop-McpSession -Client $postClient -Url $endpointUrl -SessionId $sessionId
            }
        }
        catch {
            $cleanupFailure = "Session cleanup failed: $($_.Exception.Message)"
            if ($failure) { $failure += "`n$cleanupFailure" }
            else { $failure = $cleanupFailure }
        }
        finally {
            if ($sseClient) { $sseClient.Dispose() }
            if ($postClient) { $postClient.Dispose() }
        }
    }
    if ($failure) { throw $failure }
}
catch {
    Write-Error $_.Exception.Message
    exit 1
}
