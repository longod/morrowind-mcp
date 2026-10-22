param(
    [ValidateRange(0, 3600)]
    [int]$WatchSeconds = 0,
    [string]$OutputPath,
    [string[]]$SubscribeUri = @()
)

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $ScriptDir "mwmcp_config.ps1")
. (Join-Path $ScriptDir "mcp_http_client.ps1")

function Save-DiscoveryRecord {
    param([object]$Discovery)

    if ($OutputPath -and $Discovery) {
        $directory = Split-Path -Parent $OutputPath
        if ($directory) { $null = New-Item -ItemType Directory -Path $directory -Force }
        $Discovery | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
    }
}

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
    if ($SubscribeUri.Count -gt 0 -and $WatchSeconds -eq 0) {
        throw "SubscribeUri requires WatchSeconds greater than zero. Use mcp_read.ps1 for one-shot reads."
    }
    foreach ($uri in $SubscribeUri) {
        if ([string]::IsNullOrWhiteSpace($uri)) { throw "SubscribeUri must contain non-empty resource URIs." }
    }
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
    $discovery = $null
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
        Save-DiscoveryRecord $discovery

        if ($WatchSeconds -gt 0) {
            $sseRequest = New-McpRequest -Method "Get" -Url $endpointUrl -SessionId $sessionId -Body $null -Accept "text/event-stream"
            $sseResponse = $sseClient.SendAsync($sseRequest, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            if ($sseResponse.StatusCode -ne [System.Net.HttpStatusCode]::OK -or $sseResponse.Content.Headers.ContentType.MediaType -ne "text/event-stream") {
                throw "Unable to open SSE stream: HTTP $([int]$sseResponse.StatusCode)"
            }
            $stream = $sseResponse.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $reader = [System.IO.StreamReader]::new($stream)
            $deadline = [datetime]::UtcNow.AddSeconds($WatchSeconds)
            $discovery["subscriptions"] = @()
            foreach ($uri in ($SubscribeUri | Select-Object -Unique)) {
                $null = Send-McpRequest -Client $postClient -Url $endpointUrl -SessionId $sessionId -Message @{
                    jsonrpc = "2.0"
                    id = $requestId
                    method = "resources/subscribe"
                    params = @{ uri = $uri }
                }
                $requestId++
                $discovery.subscriptions += $uri
            }
            $discovery["watch_ready_at"] = (Get-Date -Format o)
            Save-DiscoveryRecord $discovery

            while ([datetime]::UtcNow -lt $deadline) {
                $eventData = Read-SseEvent -Reader $reader -Deadline $deadline
                if ($null -eq $eventData) { break }
                $notification = $eventData | ConvertFrom-Json -ErrorAction Stop
                if ($null -ne $notification.id -and $notification.method) {
                    $reply = @{ jsonrpc = "2.0"; id = $notification.id }
                    if ($notification.method -eq "ping") {
                        $reply.result = @{}
                    }
                    else {
                        $reply.error = @{ code = -32601; message = "Method not found" }
                    }
                    Send-McpNotification -Client $postClient -Url $endpointUrl -SessionId $sessionId -Message $reply
                    $discovery["last_server_request"] = [ordered]@{
                        observed_at = (Get-Date -Format o)
                        request = $notification
                        response = $reply
                    }
                    Save-DiscoveryRecord $discovery
                    continue
                }
                $record = [ordered]@{ observed_at = (Get-Date -Format o); notification = $notification }
                $discovery.notifications += $record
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
                Save-DiscoveryRecord $discovery
            }
            $discovery["watch_completed_at"] = (Get-Date -Format o)
        }

        $json = $discovery | ConvertTo-Json -Depth 64
        if ($OutputPath) {
            Save-DiscoveryRecord $discovery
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
                Stop-McpSession -Client $postClient -Url $endpointUrl -SessionId $sessionId -AllowMissing:($WatchSeconds -gt 0)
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
    if ($failure) {
        if ($discovery) {
            $discovery["error"] = $failure
            Save-DiscoveryRecord $discovery
        }
        throw $failure
    }
}
catch {
    Write-Error $_.Exception.Message
    exit 1
}
