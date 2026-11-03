#Requires -Version 7
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "mcp_http_client.ps1")

function Assert-Equal([object]$Actual, [object]$Expected, [string]$Message) {
    if ($Actual -ne $Expected) { throw "$Message Expected '$Expected', got '$Actual'." }
}

foreach ($invalid in @($null, "", " ", @("first", "second"), "bad`r`nheader")) {
    $rejected = $false
    try { Assert-McpSessionId $invalid }
    catch { $rejected = $true }
    Assert-Equal $rejected $true "Invalid session ID must be rejected."
}

$request = New-McpRequest -Method Post -Url "http://localhost:12345/mcp" -SessionId "fixture-session" -Body '{}'
try {
    Assert-Equal ([string]::Join('', $request.Headers.GetValues("MCP-Session-Id"))) "fixture-session" "Scalar session header."
    Assert-Equal $request.Content.Headers.ContentType.MediaType "application/json" "JSON request content type."
}
finally { $request.Dispose() }

foreach ($request in @(
    (New-McpRequest -Method Post -Url "http://localhost:12345/mcp"),
    (New-McpRequest -Method Delete -Url "http://localhost:12345/mcp" -SessionId "fixture-session" -Body $null)
)) {
    try { Assert-Equal ($null -eq $request.Content) $true "Omitted or null body must not create content." }
    finally { $request.Dispose() }
}

$response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
try {
    $null = $response.Headers.TryAddWithoutValidation("MCP-Session-Id", [string[]]@("first", "second"))
    $rejected = $false
    try { Get-RequiredHeaderValue -Response $response -Name "MCP-Session-Id" | Out-Null }
    catch { $rejected = $true }
    Assert-Equal $rejected $true "Multiple session response headers must be rejected."
}
finally { $response.Dispose() }

foreach ($invalidCase in @(
    @{ Script = "mcp_read.ps1"; Arguments = @(); Message = "Specify a non-empty resource URI" },
    @{ Script = "mcp_read.ps1"; Arguments = @("-Uri", " "); Message = "Specify a non-empty resource URI" },
    @{ Script = "mcp_discover.ps1"; Arguments = @("-SubscribeUri", "morrowind://memory/index.json"); Message = "SubscribeUri requires WatchSeconds" },
    @{ Script = "mcp_discover.ps1"; Arguments = @("-WatchSeconds", "1", "-SubscribeUri", " "); Message = "SubscribeUri must contain non-empty resource URIs" }
)) {
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = [System.Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.RedirectStandardInput = $true
    foreach ($argument in @("-NoProfile", "-NonInteractive", "-File", (Join-Path $PSScriptRoot $invalidCase.Script)) + $invalidCase.Arguments) {
        $process.StartInfo.ArgumentList.Add($argument)
    }
    try {
        $null = $process.Start()
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(10000)) { throw "Invalid arguments should fail without an interactive prompt." }
        Assert-Equal $process.ExitCode 1 "Invalid arguments exit code."
        Assert-Equal $stdout.GetAwaiter().GetResult() "" "Invalid arguments must not emit stdout."
        Assert-Equal ($stderr.GetAwaiter().GetResult().Contains($invalidCase.Message)) $true "Invalid arguments diagnostic."
    }
    finally {
        if ($process.Id -and -not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
        $process.Dispose()
    }
}

function Invoke-HttpFixture([string]$Mode, [string]$OutputPath) {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $sessionId = "fixture-" + [guid]::NewGuid().ToString("N")
    $connections = [System.Collections.Generic.List[System.Net.Sockets.TcpClient]]::new()
    $methods = [System.Collections.Generic.List[string]]::new()
    $requestIds = [System.Collections.Generic.List[int]]::new()
    $sseStream = $null
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = [System.Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.RedirectStandardInput = $true
    foreach ($argument in @("-NoProfile", "-NonInteractive", "-File")) { $process.StartInfo.ArgumentList.Add($argument) }
    if ($Mode.StartsWith("observe")) {
        $process.StartInfo.ArgumentList.Add((Join-Path $PSScriptRoot "mcp_observe.ps1"))
        $process.StartInfo.ArgumentList.Add("-SelectionJson")
        $selectorUri = if ($Mode -eq "observe-missing") { ',"uri":"morrowind://memory/not-published.json"' } elseif ($Mode -eq "observe-ambiguous") { "" } else { ',"uri":"morrowind://memory/future/leaf.json"' }
        $pathJson = '[{"rel":"future"},{"rel":"entry"' + $selectorUri + '}]'
        $process.StartInfo.ArgumentList.Add("[$pathJson,$pathJson]")
        $process.StartInfo.ArgumentList.Add("-OutputPath")
        $process.StartInfo.ArgumentList.Add($OutputPath)
        $process.StartInfo.ArgumentList.Add("-TimeoutSeconds")
        $process.StartInfo.ArgumentList.Add("1")
    }
    elseif ($Mode.StartsWith("discovery")) {
        $process.StartInfo.ArgumentList.Add((Join-Path $PSScriptRoot "mcp_discover.ps1"))
        $process.StartInfo.ArgumentList.Add("-OutputPath")
        $process.StartInfo.ArgumentList.Add($OutputPath)
        if ($Mode.StartsWith("discovery-watch")) {
            $process.StartInfo.ArgumentList.Add("-WatchSeconds")
            $process.StartInfo.ArgumentList.Add("1")
        }
        if ($Mode -eq "discovery-watch-subscribe") {
            $process.StartInfo.ArgumentList.Add("-SubscribeUri")
            $process.StartInfo.ArgumentList.Add("morrowind://memory/index.json")
        }
    }
    else {
        $process.StartInfo.ArgumentList.Add((Join-Path $PSScriptRoot "mcp_read.ps1"))
        foreach ($argument in @("-Uri", "morrowind://memory/index.json", "-TimeoutSeconds", "1")) {
            $process.StartInfo.ArgumentList.Add($argument)
        }
    }
    $process.StartInfo.Environment["MWMCP_SERVER_ADDRESS"] = "127.0.0.1"
    $process.StartInfo.Environment["MWMCP_SERVER_PORT"] = [string]$listener.LocalEndpoint.Port
    try {
        $null = $process.Start()
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $expectedCount = switch ($Mode) {
            "discovery" { 7 }
            "discovery-delete-error" { 7 }
            "discovery-double-error" { 4 }
            "discovery-watch" { 9 }
            "discovery-watch-error" { 9 }
            "discovery-watch-ping" { 10 }
            "discovery-watch-subscribe" { 11 }
            "discovery-watch-expired" { 9 }
            "discovery-watch-disconnect" { 8 }
            "discovery-missing-session" { 7 }
            "observe-success" { 7 }
            "observe-missing" { 6 }
            "observe-ambiguous" { 6 }
            "observe-generation" { 6 }
            "observe-error" { 8 }
            "observe-timeout" { 6 }
            { $_ -in @("missing-header", "multiple-header", "empty-header") } { 1 }
            "initialize-error" { 2 }
            "notification-error" { 3 }
            default { 4 }
        }
        for ($index = 0; $index -lt $expectedCount; $index++) {
            $accept = $listener.AcceptTcpClientAsync()
            if (-not $accept.Wait(10000)) { throw "${Mode}: timed out accepting request $index." }
            $connection = $accept.Result
            $connections.Add($connection)
            $stream = $connection.GetStream()
            $stream.ReadTimeout = 5000
            $headerBytes = [System.Collections.Generic.List[byte]]::new()
            do {
                $nextByte = $stream.ReadByte()
                if ($nextByte -lt 0) { throw "${Mode}: unexpected EOF." }
                $headerBytes.Add([byte]$nextByte)
                $headerText = [System.Text.Encoding]::ASCII.GetString($headerBytes.ToArray())
            } until ($headerText.EndsWith("`r`n`r`n"))
            $lines = $headerText.Split(@("`r`n"), [System.StringSplitOptions]::None)
            $headers = @{}
            foreach ($line in $lines | Select-Object -Skip 1) {
                if ($line.Contains(':')) {
                    $parts = $line.Split(':', 2)
                    $headers[$parts[0]] = $parts[1].Trim()
                }
            }
            $length = 0
            if ($headers.ContainsKey("Content-Length")) { $length = [int]$headers["Content-Length"] }
            $bodyBytes = [byte[]]::new($length)
            $offset = 0
            while ($offset -lt $length) {
                $received = $stream.Read($bodyBytes, $offset, $length - $offset)
                if ($received -eq 0) { throw "${Mode}: truncated request." }
                $offset += $received
            }
            $isDelete = $lines[0].StartsWith("DELETE ")
            $isGet = $lines[0].StartsWith("GET ")
            $message = $null
            if (-not $isDelete -and -not $isGet) {
                Assert-Equal ($lines[0].StartsWith("POST ")) $true "Requests must use POST."
                Assert-Equal ($headers["Content-Type"].StartsWith("application/json")) $true "JSON request."
                $message = [System.Text.Encoding]::UTF8.GetString($bodyBytes) | ConvertFrom-Json
                if ($null -ne $message.id -and $message.method) { $requestIds.Add([int]$message.id) }
            }
            $method = if ($isDelete) { "DELETE" } elseif ($isGet) { "GET" } elseif ($message.method) { $message.method } else { "server-response" }
            $methods.Add($method)
            Assert-Equal $headers["MCP-Protocol-Version"] "2025-11-25" "Protocol header."
            if ($index -eq 0) {
                Assert-Equal $method "initialize" "Fresh session starts with initialize."
                Assert-Equal $headers.ContainsKey("MCP-Session-Id") $false "No prior session ID on initialize."
            }
            else { Assert-Equal $headers["MCP-Session-Id"] $sessionId "Same scalar session ID within invocation."
            }
            if ($isGet) {
                Assert-Equal $length 0 "SSE GET has no body."
                Assert-Equal $headers.ContainsKey("Content-Type") $false "SSE GET has no request content type."
                Assert-Equal $headers["Accept"] "text/event-stream" "SSE GET Accept header."
                $sseStream = $stream
                $events = ""
                if ($Mode -in @("discovery-watch-ping", "discovery-watch-subscribe")) {
                    $events += "data: {`"jsonrpc`":`"2.0`",`"id`":`"server-ping-1`",`"method`":`"ping`"}`n`n"
                }
                if ($Mode -ne "discovery-watch-disconnect") {
                    $events += "data: {`"jsonrpc`":`"2.0`",`"method`":`"notifications/resources/list_changed`"}`n`n"
                }
                if ($Mode -eq "discovery-watch-subscribe") {
                    $events += "data: {`"jsonrpc`":`"2.0`",`"method`":`"notifications/resources/updated`",`"params`":{`"uri`":`"morrowind://memory/index.json`"}}`n`n"
                }
                $eventBytes = [System.Text.Encoding]::UTF8.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/event-stream`r`nConnection: close`r`n`r`n$events")
                $stream.Write($eventBytes, 0, $eventBytes.Length)
                if ($Mode -eq "discovery-watch-disconnect") { $connection.Dispose() }
                continue
            }
            if ($method -eq "resources/subscribe") {
                Assert-Equal $message.params.uri "morrowind://memory/index.json" "Subscribe only to requested resource."
                Assert-Equal $methods.Contains("GET") $true "Open SSE before subscribing."
            }
            if ($method -eq "resources/read" -and -not $Mode.StartsWith("observe")) {
                Assert-Equal $message.params.uri "morrowind://memory/index.json" "Forward requested URI."
            }
            if (($Mode -eq "read-timeout" -and $method -eq "resources/read") -or ($Mode -eq "delete-timeout" -and $isDelete) -or
                ($Mode -eq "observe-timeout" -and $message.params.uri -eq "morrowind://memory/future/leaf.json")) {
                continue
            }
            $status = 200
            $contentType = "application/json"
            $extraHeaders = ""
            $result = switch ($method) {
                "initialize" { @{ protocolVersion = "2025-11-25"; capabilities = @{}; serverInfo = @{ name = "fixture"; version = "1" } } }
                "tools/list" { @{ tools = @() } }
                "resources/list" { @{ resources = @(@{ uri = "morrowind://memory/index.json" }) } }
                "resources/templates/list" { @{ resourceTemplates = @(@{ name = "memory-entity"; uriTemplate = "morrowind://memory/{entity}/{document}" }) } }
                "prompts/list" { @{ prompts = @() } }
                "resources/read" { @{ contents = @(@{ uri = $message.params.uri; mimeType = "application/json"; text = '{"fixture":true}' }) } }
                default { @{} }
            }
            $responseBody = @{ jsonrpc = "2.0"; id = $message.id; result = $result } | ConvertTo-Json -Depth 16 -Compress
            if ($Mode.StartsWith("observe") -and $method -eq "resources/read") {
                $uri = $message.params.uri
                $memory = @{schema_version=1;scope=@{generation=1};data=@{fixture=$true};links=@()}
                if ($uri -eq "morrowind://memory/index.json") {
                    $memory.links = @(@{rel="future";uri="morrowind://memory/future/index.json"})
                }
                elseif ($uri -eq "morrowind://memory/future/index.json") {
                    $memory.links = @(@{rel="entry";uri="morrowind://memory/future/leaf.json"},@{rel="entry";uri="morrowind://memory/future/other.json"})
                }
                elseif ($uri -eq "morrowind://memory/future/leaf.json") {
                    if ($Mode -eq "observe-generation") { $memory.scope.generation = 2 }
                }
                else { throw "Unexpected observer URI: $uri" }
                $result = @{contents=@(@{uri=$uri;mimeType="application/json";text=($memory | ConvertTo-Json -Depth 12 -Compress)})}
                $responseBody = @{jsonrpc="2.0";id=$message.id;result=$result} | ConvertTo-Json -Depth 16 -Compress
                if ($Mode -eq "observe-error" -and $uri -eq "morrowind://memory/future/leaf.json") {
                    $responseBody = @{jsonrpc="2.0";id=$message.id;error=@{code=-32603;message="observer leaf failure"}} | ConvertTo-Json -Compress
                }
            }
            if ($method -eq "initialize") {
                $extraHeaders = "MCP-Session-Id: $sessionId`r`n"
                if ($Mode -eq "missing-header") { $extraHeaders = "" }
                if ($Mode -eq "multiple-header") { $extraHeaders += "MCP-Session-Id: second`r`n" }
                if ($Mode -eq "empty-header") { $extraHeaders = "MCP-Session-Id: `r`n" }
                if ($Mode -eq "initialize-error") { $responseBody = '{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"initialize fixture failure"}}' }
            }
            if ($method -eq "notifications/initialized") {
                $status = if ($Mode -eq "notification-error") { 500 } else { 202 }
                $responseBody = ""
            }
            if ($method -eq "server-response") {
                Assert-Equal $message.id "server-ping-1" "Preserve server string request ID."
                Assert-Equal $message.jsonrpc "2.0" "Reply uses JSON-RPC 2.0."
                Assert-Equal ($null -ne $message.result) $true "Ping result is present."
                Assert-Equal ($null -eq $message.error) $true "Ping reply is successful."
                Assert-Equal (@($message.result.PSObject.Properties).Count) 0 "Ping result is empty."
                $status = 202
                $responseBody = ""
            }
            if ($method -eq "resources/read") {
                switch ($Mode) {
                    "http-error" { $status = 500 }
                    "rpc-error" { $responseBody = '{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"read fixture failure"}}' }
                    "invalid-json" { $responseBody = '{' }
                    "no-result" { $responseBody = '{"jsonrpc":"2.0","id":2}' }
                    "wrong-id" { $responseBody = '{"jsonrpc":"2.0","id":99,"result":{}}' }
                    "sse-response" { $contentType = "text/event-stream" }
                }
            }
            if ($Mode -eq "discovery-double-error" -and $method -eq "tools/list") {
                $responseBody = '{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"primary discovery fixture failure"}}'
            }
            if ($Mode.StartsWith("discovery-watch") -and $method -eq "resources/list" -and $methods.Contains("GET")) {
                $responseBody = @{ jsonrpc = "2.0"; id = $message.id; result = @{ resources = @(@{ uri = "morrowind://memory/index.json"; name = "refreshed" }) } } | ConvertTo-Json -Depth 16 -Compress
                if ($Mode -eq "discovery-watch-error") {
                    $responseBody = '{"jsonrpc":"2.0","id":6,"error":{"code":-32603,"message":"watch refresh fixture failure"}}'
                }
            }
            if ($isDelete) {
                Assert-Equal $length 0 "DELETE has no body."
                $status = if ($Mode -in @("delete-error", "discovery-delete-error", "discovery-double-error")) { 500 } else { 204 }
                if ($Mode -in @("discovery-watch-expired", "discovery-missing-session")) { $status = 404 }
                $responseBody = ""
            }
            $payload = [System.Text.Encoding]::UTF8.GetBytes($responseBody)
            $responseHeaders = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status Fixture`r`n${extraHeaders}Content-Type: $contentType`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n")
            $stream.Write($responseHeaders, 0, $responseHeaders.Length)
            $stream.Write($payload, 0, $payload.Length)
            $connection.Dispose()
        }
        if (-not $process.WaitForExit(10000)) { throw "${Mode}: child failed to exit within deadline." }
        $output = $stdout.GetAwaiter().GetResult()
        $errorOutput = $stderr.GetAwaiter().GetResult()
        if ($Mode.StartsWith("observe")) {
            $document = $output | ConvertFrom-Json
            $artifact = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
            Assert-Equal ($methods[0..1] -join ',') "initialize,notifications/initialized" "One observer session initialized."
            Assert-Equal $methods[$methods.Count - 1] "DELETE" "Observer always closes its session."
            Assert-Equal $artifact.documents[0].uri "morrowind://memory/index.json" "Observation begins at live root."
            Assert-Equal ($null -ne $artifact.documents[0].response) $true "Raw response saved."
            Assert-Equal ($null -eq $document.documents[0].response) $true "Console output omits raw duplication."
            Assert-Equal $errorOutput "" "Observer failures use structured output."
            if ($Mode -eq "observe-success") {
                Assert-Equal $process.ExitCode 0 "Observer succeeds."
                Assert-Equal $document.complete $true "All requested paths resolved."
                Assert-Equal $artifact.documents.Count 4 "Shared parents and leaf read once, root rechecked."
                Assert-Equal ($artifact.documents.uri -join ',') "morrowind://memory/index.json,morrowind://memory/future/index.json,morrowind://memory/future/leaf.json,morrowind://memory/index.json" "Generic live-link traversal."
            }
            else {
                Assert-Equal $process.ExitCode 1 "Partial observation fails explicitly."
                Assert-Equal $document.complete $false "Partial result is not complete."
                if ($Mode -in @("observe-missing", "observe-ambiguous")) {
                    $reason = if ($Mode -eq "observe-missing") { "unpublished" } else { "ambiguous" }
                    Assert-Equal $document.missing_links[0].reason $reason "Missing and ambiguous links distinguished."
                    Assert-Equal $artifact.documents.Count 3 "No speculative child reads."
                }
                if ($Mode -eq "observe-generation") {
                    Assert-Equal $artifact.documents.Count 3 "Scope change stops further traversal."
                    Assert-Equal ($document.errors[0].message.Contains("generation changed")) $true "Scope change recorded."
                }
                if ($Mode -eq "observe-error") {
                    Assert-Equal $document.errors.Count 2 "Independent selections retain errors."
                    Assert-Equal $artifact.documents[-1].uri "morrowind://memory/index.json" "Root rechecked after branch failure."
                }
                if ($Mode -eq "observe-timeout") { Assert-Equal $document.errors.Count 2 "Deadline failure and final root failure retained." }
            }
            Write-Output "[PASSED] MCP resource operations $Mode"
            return
        }
        $expectedMethods = if ($Mode.StartsWith("discovery-watch")) {
            $watchMethods = "initialize,notifications/initialized,tools/list,resources/list,resources/templates/list,prompts/list,GET,"
            if ($Mode -eq "discovery-watch-subscribe") { $watchMethods += "resources/subscribe," }
            if ($Mode -in @("discovery-watch-ping", "discovery-watch-subscribe")) { $watchMethods += "server-response," }
            if ($Mode -ne "discovery-watch-disconnect") { $watchMethods += "resources/list," }
            $watchMethods + "DELETE"
        }
        elseif ($Mode -in @("discovery", "discovery-delete-error", "discovery-missing-session")) {
            "initialize,notifications/initialized,tools/list,resources/list,resources/templates/list,prompts/list,DELETE"
        }
        elseif ($Mode -eq "discovery-double-error") { "initialize,notifications/initialized,tools/list,DELETE" }
        elseif ($expectedCount -eq 1) { "initialize" }
        elseif ($expectedCount -eq 2) { "initialize,DELETE" }
        elseif ($expectedCount -eq 3) { "initialize,notifications/initialized,DELETE" }
        else { "initialize,notifications/initialized,resources/read,DELETE" }
        Assert-Equal ($methods -join ',') $expectedMethods "Request order and cleanup."
        if ($Mode.StartsWith("discovery-watch")) {
            $expectedIds = if ($Mode -eq "discovery-watch-subscribe") { "1,2,3,4,5,6,7" } elseif ($Mode -eq "discovery-watch-disconnect") { "1,2,3,4,5" } else { "1,2,3,4,5,6" }
            Assert-Equal ($requestIds -join ',') $expectedIds "Client request IDs remain independent from server pings."
        }
        if ($Mode.StartsWith("discovery-watch") -and $Mode -ne "discovery-watch-disconnect") {
            $buffer = [byte[]]::new(1)
            $peerClosed = $sseStream.ReadAsync($buffer, 0, 1)
            try {
                Assert-Equal $peerClosed.Wait(5000) $true "SSE peer closes within deadline."
                Assert-Equal $peerClosed.Result 0 "SSE peer closed on normal or error exit."
            }
            catch {
                if ($peerClosed.IsFaulted -and $peerClosed.Exception.InnerException -is [System.IO.IOException]) {
                    $socketError = $peerClosed.Exception.InnerException.InnerException
                    Assert-Equal ($socketError -is [System.Net.Sockets.SocketException] -and $socketError.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionReset) $true "Only a peer connection reset can substitute for EOF."
                }
                else { throw }
            }
        }
        if ($Mode -in @("success", "discovery", "discovery-watch", "discovery-watch-ping", "discovery-watch-subscribe", "discovery-watch-expired")) {
            Assert-Equal $process.ExitCode 0 "Successful process."
            Assert-Equal $errorOutput "" "No success diagnostics."
            if ($Mode -eq "success") {
                $document = $output | ConvertFrom-Json
                Assert-Equal $document.contents[0].uri "morrowind://memory/index.json" "Requested URI content."
                Assert-Equal (($document.contents[0].text | ConvertFrom-Json).fixture) $true "Read current content."
            }
            else {
                $document = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
                Assert-Equal $document.resources.resources[0].uri "morrowind://memory/index.json" "Concrete resources retained."
                Assert-Equal $document.resource_templates.resourceTemplates[0].name "memory-entity" "Templates stored separately."
                if ($Mode.StartsWith("discovery-watch")) {
                    $expectedNotifications = if ($Mode -eq "discovery-watch-subscribe") { 2 } else { 1 }
                    Assert-Equal $document.notifications.Count $expectedNotifications "Notifications retained without counting pings."
                    Assert-Equal $document.notifications[0].notification.method "notifications/resources/list_changed" "Matching notification recorded."
                    Assert-Equal $document.notifications[0].refreshed.resources[0].name "refreshed" "Updated concrete resource list retained."
                    Assert-Equal ([string]::IsNullOrWhiteSpace($document.watch_ready_at)) $false "Watcher readiness recorded."
                    Assert-Equal ([string]::IsNullOrWhiteSpace($document.watch_completed_at)) $false "Normal watcher completion recorded."
                    if ($Mode -in @("discovery-watch-ping", "discovery-watch-subscribe")) {
                        Assert-Equal $document.last_server_request.response.id "server-ping-1" "Ping reply evidence retained."
                    }
                    if ($Mode -eq "discovery-watch-subscribe") {
                        Assert-Equal ($document.subscriptions -join ',') "morrowind://memory/index.json" "Subscription evidence retained."
                        Assert-Equal $document.notifications[1].notification.method "notifications/resources/updated" "Resource update notification retained."
                    }
                }
                else { Assert-Equal $document.notifications.Count 0 "No watcher requested." }
            }
        }
        else {
            Assert-Equal $process.ExitCode 1 "Failure must be nonzero."
            if ($Mode -in @("discovery-delete-error", "discovery-missing-session")) {
                Assert-Equal (Test-Path -LiteralPath $OutputPath) $true "Saved discovery remains available after cleanup failure."
                $document = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
                Assert-Equal $document.session_id $sessionId "Saved discovery belongs to this failed-cleanup run."
                Assert-Equal ($errorOutput.Contains("Session cleanup failed")) $true "Cleanup-only failure is explicit."
            }
            else { Assert-Equal $output "" "Failure must not emit JSON or diagnostics on stdout." }
            Assert-Equal ([string]::IsNullOrWhiteSpace($errorOutput)) $false "Explicit error retained."
            if ($Mode -eq "discovery-double-error") {
                Assert-Equal ($errorOutput.Contains("primary discovery fixture failure")) $true "Primary error is preserved."
                Assert-Equal ($errorOutput.Contains("Session cleanup failed")) $true "Cleanup error is appended."
                Assert-Equal ($errorOutput.IndexOf("primary discovery fixture failure") -lt $errorOutput.IndexOf("Session cleanup failed")) $true "Primary error precedes cleanup error."
            }
            if ($Mode -eq "discovery-watch-error") {
                Assert-Equal ($errorOutput.Contains("watch refresh fixture failure")) $true "Watch refresh error is retained."
                $document = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
                Assert-Equal $document.session_id $sessionId "Partial artifact belongs to current session."
                Assert-Equal $document.notifications.Count 1 "Notification retained even when refresh fails."
                Assert-Equal ($document.error.Contains("watch refresh fixture failure")) $true "Artifact records failure."
            }
            if ($Mode -eq "discovery-watch-disconnect") {
                $document = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
                Assert-Equal $document.session_id $sessionId "Interrupted watch retains current discovery."
                Assert-Equal ($document.error.Contains("SSE stream ended")) $true "Stream failure retained."
                Assert-Equal $document.resources.resources[0].uri "morrowind://memory/index.json" "Initial snapshot survives stream failure."
            }
            if ($Mode -eq "discovery-missing-session") {
                Assert-Equal ($errorOutput.Contains("HTTP 404")) $true "Default cleanup remains strict for missing sessions."
            }
        }
        Write-Output "[PASSED] MCP resource operations $Mode"
    }
    finally {
        if ($process.Id -and -not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
        $process.Dispose()
        foreach ($connection in $connections) { $connection.Dispose() }
        $listener.Stop()
    }
}

$outputPath = Join-Path ([System.IO.Path]::GetTempPath()) ("mwmcp-discovery-" + [guid]::NewGuid().ToString("N") + ".json")
try {
    foreach ($mode in @("observe-success", "observe-missing", "observe-ambiguous", "observe-generation", "observe-error", "observe-timeout", "success", "success", "discovery", "discovery-watch", "discovery-watch-ping", "discovery-watch-subscribe", "discovery-watch-expired", "discovery-watch-disconnect", "discovery-missing-session", "discovery-watch-error", "discovery-delete-error", "discovery-double-error", "missing-header", "multiple-header", "empty-header", "initialize-error", "notification-error", "http-error", "rpc-error", "invalid-json", "no-result", "wrong-id", "sse-response", "delete-error", "read-timeout", "delete-timeout")) {
        Invoke-HttpFixture $mode $outputPath
    }
}
finally {
    if (Test-Path -LiteralPath $outputPath) { Remove-Item -LiteralPath $outputPath -Force }
}

Write-Output "[PASSED] MCP resource operations fixture"
