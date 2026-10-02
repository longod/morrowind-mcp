[CmdletBinding()]
param(
    [string]$Uri,
    [ValidateRange(1, 300)][int]$TimeoutSeconds = 30
)

$ErrorActionPreference = "Stop"
$client = $null
$sessionId = $null
$failure = $null
$result = $null
try {
    if ([string]::IsNullOrWhiteSpace($Uri)) { throw "Specify a non-empty resource URI with -Uri." }
    . (Join-Path $PSScriptRoot "mwmcp_config.ps1")
    . (Join-Path $PSScriptRoot "mcp_http_client.ps1")
    $endpoint = (Get-MwmcpConfig).Connection.url
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [timespan]::FromSeconds($TimeoutSeconds)
    $session = Start-McpSession -Client $client -Url $endpoint -ClientName "morrowind-mcp-read"
    $sessionId = $session.SessionId
    Send-McpNotification -Client $client -Url $endpoint -SessionId $sessionId -Message @{
        jsonrpc = "2.0"
        method = "notifications/initialized"
    }
    $result = Send-McpRequest -Client $client -Url $endpoint -SessionId $sessionId -Message @{
        jsonrpc = "2.0"
        id = 2
        method = "resources/read"
        params = @{ uri = $Uri }
    }
}
catch { $failure = $_.Exception.Message }
finally {
    if ($client) {
        try {
            if ($sessionId) { Stop-McpSession -Client $client -Url $endpoint -SessionId $sessionId }
        }
        catch {
            $cleanupFailure = "Session cleanup failed: $($_.Exception.Message)"
            if ($failure) { $failure += "`n$cleanupFailure" }
            else { $failure = $cleanupFailure }
        }
        finally { $client.Dispose() }
    }
}

if ($failure) {
    [Console]::Error.WriteLine($failure)
    exit 1
}
$result | ConvertTo-Json -Depth 64
