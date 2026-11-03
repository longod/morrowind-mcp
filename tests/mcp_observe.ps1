#Requires -Version 7
[CmdletBinding()]
param(
    [string]$SelectionJson = '[[]]',
    [string]$OutputPath,
    [ValidateRange(1, 300)][int]$TimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'mwmcp_config.ps1')
. (Join-Path $PSScriptRoot 'mcp_http_client.ps1')
$rootUri = 'morrowind://memory/index.json'
$cache = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
$record = [ordered]@{
    observed_at = (Get-Date -Format o)
    requested = @()
    generation = $null
    complete = $false
    documents = @()
    missing_links = @()
    errors = @()
}
$client = $null
$sessionId = $null
$requestId = 1
$deadline = [Threading.CancellationTokenSource]::new()
$deadline.CancelAfter([TimeSpan]::FromSeconds($TimeoutSeconds))
$scopeChanged = $false

function Read-ObservationDocument([string]$Uri, [switch]$Refresh) {
    if (-not $Refresh -and $cache.ContainsKey($Uri)) { return $cache[$Uri] }
    $deadline.Token.ThrowIfCancellationRequested()
    $script:requestId++
    $operation = @{ jsonrpc = '2.0'; id = $requestId; method = 'resources/read'; params = @{ uri = $Uri } }
    $response = Send-McpRequest -Client $client -Url $endpoint -SessionId $sessionId -Message $operation -CancellationToken $deadline.Token
    $contents = @($response.contents | Where-Object { $_.uri -ceq $Uri -and $_.mimeType -eq 'application/json' })
    if ($contents.Count -ne 1) { throw "Expected one JSON document for $Uri." }
    $document = $contents[0].text | ConvertFrom-Json -AsHashtable -Depth 64
    if ($document.schema_version -ne 1 -or $null -eq $document.scope.generation -or $document.links -isnot [array]) {
        throw "Unsupported Memory document shape: $Uri"
    }
    $entry = [ordered]@{ uri = $Uri; observed_at = (Get-Date -Format o); operation = $operation; response = $response; document = $document }
    $record.documents += $entry
    if ($null -eq $record.generation) { $record.generation = $document.scope.generation }
    if ($record.generation -ne $document.scope.generation) {
        $script:scopeChanged = $true
        throw 'Memory generation changed during observation; discard this observation set.'
    }
    $cache[$Uri] = $document
    return $document
}

try {
    $selections = ConvertFrom-Json -InputObject $SelectionJson -AsHashtable -NoEnumerate -Depth 32
    if ($selections -isnot [array] -or $selections.Count -eq 0) { throw 'SelectionJson must be a non-empty array of link paths.' }
    foreach ($path in $selections) {
        if ($path -isnot [array]) { throw 'Each selection must be an array of link selectors.' }
        foreach ($selector in $path) {
            if ($selector -isnot [System.Collections.IDictionary] -or
                $selector.rel -isnot [string] -or [string]::IsNullOrWhiteSpace($selector.rel) -or
                @($selector.Keys | Where-Object { $_ -notin @('rel', 'uri') }).Count -gt 0 -or
                ($selector.Contains('uri') -and ($selector.uri -isnot [string] -or [string]::IsNullOrWhiteSpace($selector.uri)))) {
                throw 'Selectors require rel and optionally an observed link uri; other fields are unsupported.'
            }
        }
    }
    $record.requested = $selections
    $endpoint = (Get-MwmcpConfig).Connection.url
    $client = [Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    $session = Start-McpSession -Client $client -Url $endpoint -ClientName 'morrowind-mcp-observe' -CancellationToken $deadline.Token
    $sessionId = $session.SessionId
    Send-McpNotification -Client $client -Url $endpoint -SessionId $sessionId -Message @{ jsonrpc = '2.0'; method = 'notifications/initialized' } -CancellationToken $deadline.Token
    $root = Read-ObservationDocument $rootUri
    foreach ($path in $selections) {
        $parent = $root
        $parentUri = $rootUri
        try {
            foreach ($selector in $path) {
                $links = @($parent.links | Where-Object { $_.rel -ceq $selector.rel -and
                    (-not $selector.Contains('uri') -or $_.uri -ceq $selector.uri) })
                if ($links.Count -ne 1) {
                    $record.missing_links += [ordered]@{ parent_uri = $parentUri; selector = $selector; reason = $(if ($links.Count) { 'ambiguous' } else { 'unpublished' }); candidates = $links }
                    break
                }
                if ($links[0].uri -isnot [string] -or [string]::IsNullOrWhiteSpace($links[0].uri)) { throw 'Published link has no URI.' }
                $parentUri = $links[0].uri
                $parent = Read-ObservationDocument $parentUri
            }
        }
        catch {
            $record.errors += [ordered]@{ uri = $parentUri; message = $_.Exception.Message }
            if ($scopeChanged -or $deadline.IsCancellationRequested) { break }
        }
    }
    if (-not $scopeChanged) { $null = Read-ObservationDocument $rootUri -Refresh }
}
catch { $record.errors += [ordered]@{ message = $_.Exception.Message } }
finally {
    if ($client) {
        try {
            if ($sessionId) { Stop-McpSession -Client $client -Url $endpoint -SessionId $sessionId }
        }
        catch { $record.errors += [ordered]@{ message = "Session cleanup failed: $($_.Exception.Message)" } }
        finally { $client.Dispose() }
    }
    $deadline.Dispose()
}
$record.complete = $record.errors.Count -eq 0 -and $record.missing_links.Count -eq 0
if ($OutputPath) {
    $directory = Split-Path -Parent $OutputPath
    if ($directory) { $null = New-Item -ItemType Directory -Path $directory -Force }
    $record | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $OutputPath -Encoding utf8
}
$display = [ordered]@{} + $record
$display.documents = @($record.documents | ForEach-Object {
    [ordered]@{ uri = $_.uri; observed_at = $_.observed_at; data = $_.document.data; links = $_.document.links }
})
$display | ConvertTo-Json -Depth 64
if (-not $record.complete) { exit 1 }