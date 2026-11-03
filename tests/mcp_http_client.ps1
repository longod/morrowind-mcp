$ProtocolVersion = "2025-11-25"

function Assert-McpSessionId {
    param([object]$SessionId)

    if ($SessionId -isnot [string] -or $SessionId -notmatch '^[\x21-\x7e]+$') {
        throw "MCP-Session-Id must be one non-empty scalar string of visible ASCII characters."
    }
}

function New-McpRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $true)][string]$Url,
        [object]$SessionId,
        [AllowNull()][object]$Body,
        [string]$Accept = "application/json, text/event-stream"
    )

    if ($null -ne $SessionId) { Assert-McpSessionId $SessionId }
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::$Method, $Url)
    $null = $request.Headers.TryAddWithoutValidation("Accept", $Accept)
    $null = $request.Headers.TryAddWithoutValidation("MCP-Protocol-Version", $ProtocolVersion)
    if ($null -ne $SessionId) {
        $null = $request.Headers.TryAddWithoutValidation("MCP-Session-Id", $SessionId)
    }
    if ($null -ne $Body) {
        $request.Content = [System.Net.Http.StringContent]::new($Body, [System.Text.Encoding]::UTF8, "application/json")
    }
    return $request
}

function Get-RequiredHeaderValue {
    param(
        [Parameter(Mandatory = $true)][System.Net.Http.HttpResponseMessage]$Response,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $values = [string[]]@()
    if (-not $Response.Headers.TryGetValues($Name, [ref]$values) -or $values.Count -ne 1) {
        throw "Missing or multiple response header values: $Name"
    }
    Assert-McpSessionId $values[0]
    return $values[0]
}

function Get-McpResponseResult {
    param(
        [System.Net.Http.HttpResponseMessage]$Response,
        [hashtable]$Message
    )

    if ($Response.StatusCode -ne [System.Net.HttpStatusCode]::OK) {
        throw "MCP request $($Message.method) failed: HTTP $([int]$Response.StatusCode)"
    }
    if ($Response.Content.Headers.ContentType.MediaType -ne "application/json") {
        throw "MCP request $($Message.method) returned an unsupported response content type."
    }
    $document = $Response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json -ErrorAction Stop
    if ($document.jsonrpc -ne "2.0" -or $document.id -ne $Message.id) {
        throw "MCP request $($Message.method) returned an invalid JSON-RPC envelope."
    }
    if ($null -ne $document.error) {
        throw "MCP request $($Message.method) failed: JSON-RPC $($document.error.code): $($document.error.message)"
    }
    if ($null -eq $document.result) {
        throw "MCP request $($Message.method) returned no result."
    }
    return $document.result
}

function Send-McpRequest {
    param(
        [Parameter(Mandatory = $true)][System.Net.Http.HttpClient]$Client,
        [Parameter(Mandatory = $true)][string]$Url,
        [object]$SessionId,
        [Parameter(Mandatory = $true)][hashtable]$Message,
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $request = New-McpRequest -Method Post -Url $Url -SessionId $SessionId -Body ($Message | ConvertTo-Json -Depth 32 -Compress)
    $response = $null
    try {
        $response = $Client.SendAsync($request, $CancellationToken).GetAwaiter().GetResult()
        return Get-McpResponseResult -Response $response -Message $Message
    }
    finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Send-McpNotification {
    param(
        [Parameter(Mandatory = $true)][System.Net.Http.HttpClient]$Client,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][object]$SessionId,
        [Parameter(Mandatory = $true)][hashtable]$Message,
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $request = New-McpRequest -Method Post -Url $Url -SessionId $SessionId -Body ($Message | ConvertTo-Json -Depth 32 -Compress)
    $response = $null
    try {
        $response = $Client.SendAsync($request, $CancellationToken).GetAwaiter().GetResult()
        if ($response.StatusCode -ne [System.Net.HttpStatusCode]::Accepted) {
            throw "MCP notification $($Message.method) failed: HTTP $([int]$response.StatusCode)"
        }
    }
    finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Stop-McpSession {
    param(
        [System.Net.Http.HttpClient]$Client,
        [string]$Url,
        [object]$SessionId,
        [switch]$AllowMissing
    )

    $request = New-McpRequest -Method Delete -Url $Url -SessionId $SessionId -Body $null -Accept "application/json"
    $response = $null
    try {
        $response = $Client.SendAsync($request).GetAwaiter().GetResult()
        if ($AllowMissing -and $response.StatusCode -eq [System.Net.HttpStatusCode]::NotFound) { return }
        if ($response.StatusCode -ne [System.Net.HttpStatusCode]::NoContent) {
            throw "Session DELETE failed: HTTP $([int]$response.StatusCode)"
        }
    }
    finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Start-McpSession {
    param(
        [Parameter(Mandatory = $true)][System.Net.Http.HttpClient]$Client,
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$ClientName = "morrowind-mcp-discover",
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $message = @{
        jsonrpc = "2.0"
        id = 1
        method = "initialize"
        params = @{
            protocolVersion = $ProtocolVersion
            capabilities = @{}
            clientInfo = @{ name = $ClientName; version = "1.0.0" }
        }
    }
    $request = New-McpRequest -Method Post -Url $Url -Body ($message | ConvertTo-Json -Depth 16 -Compress)
    $response = $null
    $sessionId = $null
    try {
        $response = $Client.SendAsync($request, $CancellationToken).GetAwaiter().GetResult()
        if ($response.StatusCode -ne [System.Net.HttpStatusCode]::OK) {
            throw "Initialize failed: HTTP $([int]$response.StatusCode)"
        }
        $sessionId = Get-RequiredHeaderValue -Response $response -Name "MCP-Session-Id"
        $result = Get-McpResponseResult -Response $response -Message $message
        return [pscustomobject]@{ Result = $result; SessionId = $sessionId }
    }
    catch {
        if ($sessionId) {
            try { Stop-McpSession -Client $Client -Url $Url -SessionId $sessionId }
            catch { [Console]::Error.WriteLine("Initialize cleanup failed: $($_.Exception.Message)") }
        }
        throw
    }
    finally {
        if ($response) { $response.Dispose() }
        $request.Dispose()
    }
}
