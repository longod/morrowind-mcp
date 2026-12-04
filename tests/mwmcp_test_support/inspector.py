"""MCP Inspector CLI adapter shared by Python test runners."""

from __future__ import annotations

import json
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any


class InspectorError(RuntimeError):
    """Raised when Inspector cannot provide a successful JSON-RPC result."""


@dataclass(frozen=True)
class InspectorResponse:
    """Captured Inspector result retained in run logs and assertions."""

    arguments: list[str]
    exit_code: int
    stdout: str
    stderr: str
    document: dict[str, Any]

    @property
    def result(self) -> dict[str, Any]:
        """Return a successful MCP result envelope."""
        result = self.document.get("result")
        if isinstance(result, dict):
            return result
        if "error" in self.document:
            message = self.document["error"].get("message", "unknown MCP error")
            raise InspectorError(f"MCP returned an error: {message}")
        if self.exit_code != 0:
            detail = self.stderr.strip() or self.stdout.strip()
            suffix = f" {detail}" if detail else ""
            raise InspectorError(f"Inspector exited with code {self.exit_code}.{suffix}")
        raise InspectorError("Inspector response has no result object.")


def FormatToolArgument(value: Any) -> str:
    """Preserve Inspector scalar syntax while encoding structured values as JSON."""
    if isinstance(value, str):
        return value
    if value is True:
        return "true"
    if value is False:
        return "false"
    if value is None:
        return "null"
    if isinstance(value, (int, float)):
        return str(value)
    return json.dumps(value, separators=(",", ":"))


def InvokeInspector(endpoint: str, operation: dict[str, Any], timeout_seconds: int) -> InspectorResponse:
    """Execute one MCP operation through the Inspector CLI."""
    arguments = ["npx.cmd", "--yes", "@modelcontextprotocol/inspector", "--cli", endpoint,
                 "--transport", "http", "--connect-timeout", str(timeout_seconds * 1000),
                 "--format", "json", "--method", operation["method"]]
    if operation["method"] == "tools/call":
        arguments.extend(["--tool-name", operation["tool_name"]])
        for name, value in operation.get("arguments", {}).items():
            arguments.extend(["--tool-arg", f"{name}={FormatToolArgument(value)}"])
    elif operation["method"] == "resources/read":
        arguments.extend(["--uri", operation["uri"]])
    elif operation["method"] == "prompts/get":
        arguments.extend(["--prompt-name", operation["prompt_name"]])
    completed = subprocess.run(arguments, capture_output=True, check=False, encoding="utf-8", errors="replace",
                               timeout=timeout_seconds + 15)
    try:
        document = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        detail = completed.stderr.strip() or completed.stdout.strip()
        suffix = f" {detail}" if detail else ""
        raise InspectorError(f"Inspector did not return JSON.{suffix}") from error
    if not isinstance(document, dict):
        raise InspectorError("Inspector response root must be an object.")
    return InspectorResponse(arguments, completed.returncode, completed.stdout, completed.stderr, document)


def InvokeTypedToolCalls(repo_root: Path, endpoint: str, operations: list[dict[str, Any]], timeout_seconds: int) -> list[dict[str, Any]]:
    """Use the existing HTTP helper when Inspector CLI schema coercion would change negative-test JSON types."""
    command = r"""
$ErrorActionPreference = 'Stop'
$payload = [Console]::In.ReadToEnd() | ConvertFrom-Json -AsHashtable
. (Join-Path $payload.root 'tests/mcp_http_client.ps1')
$client = [System.Net.Http.HttpClient]::new()
$client.Timeout = [TimeSpan]::FromSeconds($payload.timeout)
$session = $null
try {
    $session = Start-McpSession -Client $client -Url $payload.endpoint -ClientName 'typed-tool-validation'
    Send-McpNotification -Client $client -Url $payload.endpoint -SessionId $session.SessionId -Message @{
        jsonrpc = '2.0'; method = 'notifications/initialized'
    }
    $results = [System.Collections.Generic.List[object]]::new()
    $requestId = 2
    foreach ($operation in $payload.operations) {
        $result = Send-McpRequest -Client $client -Url $payload.endpoint -SessionId $session.SessionId -Message @{
            jsonrpc = '2.0'; id = $requestId; method = 'tools/call'
            params = @{ name = $operation.tool_name; arguments = $operation.arguments }
        }
        $results.Add($result)
        $requestId++
    }
    ConvertTo-Json -InputObject @($results.ToArray()) -Depth 32 -Compress
}
finally {
    if ($session) { Stop-McpSession -Client $client -Url $payload.endpoint -SessionId $session.SessionId -AllowMissing }
    $client.Dispose()
}
"""
    payload = {"root": str(repo_root), "endpoint": endpoint, "operations": operations, "timeout": timeout_seconds}
    completed = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", command],
                               input=json.dumps(payload, allow_nan=False), capture_output=True, check=False,
                               encoding="utf-8", errors="replace", timeout=(len(operations) + 3) * timeout_seconds + 15)
    if completed.returncode != 0:
        raise InspectorError(f"Typed HTTP validation failed: {completed.stderr.strip()}")
    results = json.loads(completed.stdout)
    if not isinstance(results, list) or len(results) != len(operations):
        raise InspectorError("Typed HTTP validation returned an invalid response count.")
    return results
