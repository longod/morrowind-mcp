"""Verify opt-in terrain navigation on a measured, fixed initial0000 ground segment."""

from __future__ import annotations

import math
import time
from typing import Any

from case_api import Scenario, Suite
from suites.initial_navigate import CallTool, CellIdentity


EXPECTED_CELL = "exterior:Seyda Neen:-2,-9"
INITIAL_POSITION = {"x": -10253.1, "y": -71442.1, "z": 154.0}
DESTINATION = {"x": -10176.919, "y": -70903.391, "z": 163.634}


def HorizontalDistance(first: dict[str, Any], second: dict[str, Any]) -> float:
    """Measure horizontal displacement independently of the navigator's status."""
    return math.hypot(first["x"] - second["x"], first["y"] - second["y"])


def Player(endpoint: str, timeout: int, invoke, log) -> dict[str, Any]:
    return CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})["result"]["structuredContent"]["player"]


def Navigation(endpoint: str, timeout: int, invoke, log) -> dict[str, Any]:
    return CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {
        "mode": "navigation", "route_source": "pathgrid",
    })["result"]["structuredContent"]["navigation"]


def DestinationArguments(position: dict[str, float]) -> dict[str, Any]:
    return {"route_source": "terrain", **{f"position_{axis}": position[axis] for axis in ("x", "y", "z")}}


def VerifyContract(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Require the opt-in enum, backward-compatible default, and experimental descriptions."""
    response = invoke(endpoint, {"method": "tools/list"}, timeout)
    log(f"[RUN] {' '.join(response.arguments)}")
    log("--- STDOUT ---\n" + response.stdout.rstrip())
    if response.stderr:
        log("--- STDERR ---\n" + response.stderr.rstrip())
    log(f"[EXIT] {response.exit_code}")
    tools = {tool["name"]: tool for tool in response.document["result"]["tools"]}
    capabilities = CallTool(endpoint, timeout, invoke, log, "mw-capabilities-fetch", {})["result"]["structuredContent"]["tools"]
    conditions = {tool["name"]: tool["conditions"] for tool in capabilities}
    for description in (tools["mw-route-navigate"]["description"], conditions["mw-route-navigate"]):
        if "empty travel_nodes array without querying pathgrid travel nodes" not in description:
            raise RuntimeError("Navigation descriptions do not distinguish terrain startup failures from pathgrid travel-node discovery.")
    for name in ("mw-route-fetch", "mw-route-navigate"):
        tool = tools[name]
        selector = tool["inputSchema"]["properties"]["route_source"]
        if selector.get("enum") != ["pathgrid", "terrain"] or selector.get("default") != "pathgrid":
            raise RuntimeError(f"{name} does not expose the expected opt-in route source: {selector}")
        if "experimental" not in tool["description"].lower():
            raise RuntimeError(f"{name} does not identify terrain as experimental.")
        invalid = CallTool(endpoint, timeout, invoke, log, name, {
            **DestinationArguments(DESTINATION), "route_source": "invalid",
        }, allow_error=True)
        result = invalid["result"]
        text = " ".join(block.get("text", "") for block in result.get("content", []) if block.get("type") == "text")
        if result.get("isError") is not True or "structuredContent" in result or "route_source" not in text:
            raise RuntimeError(f"{name} did not reject route_source at input validation: {result}")
    return {"route_sources": ["pathgrid", "terrain"], "default": "pathgrid", "experimental": True}


def VerifyTerrainArrival(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Walk one fixed same-cell terrain route without discovering a pathgrid destination."""
    before = Player(endpoint, timeout, invoke, log)
    if CellIdentity(before["cell"]) != EXPECTED_CELL or HorizontalDistance(before["position"], INITIAL_POSITION) > 8:
        raise RuntimeError(f"initial0000 no longer matches the measured terrain fixture: {before}")
    deadline = time.monotonic() + 30
    while True:
        grid_status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
            "action": "terrain:GetGridStatus",
        })["result"]["structuredContent"]
        if EXPECTED_CELL in grid_status.get("ready_cell_ids", []):
            break
        if time.monotonic() >= deadline:
            raise RuntimeError(f"The fixture's terrain grid did not become ready: {grid_status}")
        time.sleep(0.25)
    candidate = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", DestinationArguments(DESTINATION))["result"]["structuredContent"]
    if candidate.get("destination_walkable") is not True or candidate.get("route_source") != "terrain":
        raise RuntimeError(f"The fixed terrain destination has no candidate route: {candidate}")
    try:
        started = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "navigate", **DestinationArguments(DESTINATION),
        })["result"]["structuredContent"]
        if started.get("route_source") != "terrain" or not started.get("navigation_id"):
            raise RuntimeError(f"Terrain was not explicitly selected at navigation startup: {started}")
        deadline = time.monotonic() + 30
        while True:
            state = Navigation(endpoint, timeout, invoke, log)
            after = Player(endpoint, timeout, invoke, log)
            if state.get("navigation_id") != started["navigation_id"] or state.get("route_source") != "terrain":
                raise RuntimeError(f"Terrain attempt identity changed during navigation: {state}")
            if CellIdentity(after["cell"]) != EXPECTED_CELL:
                raise RuntimeError(f"The same-cell terrain route left the expected cell: {after}")
            if state.get("status") == "completed" and not state.get("active"):
                break
            if state.get("status") in {"failed", "cancelled"} or time.monotonic() >= deadline:
                raise RuntimeError(f"The fixed terrain route did not complete: state={state}, player={after}")
            time.sleep(0.25)
        displacement = HorizontalDistance(before["position"], after["position"])
        remaining = HorizontalDistance(after["position"], DESTINATION)
        if displacement < 100 or remaining > 48:
            raise RuntimeError(f"Terrain completion did not match physical arrival: displacement={displacement}, remaining={remaining}")
        retained = Navigation(endpoint, timeout, invoke, log)
        if retained.get("status") != "completed" or retained.get("navigation_id") != started["navigation_id"]:
            raise RuntimeError(f"Terrain completion was not retained: {retained}")
        return {"fixture": "initial0000", "cell_id": EXPECTED_CELL, "grid_status": grid_status,
                "initial_position": before["position"], "destination": DESTINATION, "final_position": after["position"],
                "distance_moved_xy": displacement, "remaining_distance_xy": remaining, "navigation": retained}
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)


def VerifyCancellationAndScope(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Cancel a terrain route and reject a cross-boundary locator without pathgrid fallback."""
    try:
        started = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "navigate", **DestinationArguments(INITIAL_POSITION),
        })["result"]["structuredContent"]
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "cancel_navigation", "route_source": "pathgrid",
        })
        cancelled = Navigation(endpoint, timeout, invoke, log)
        if cancelled.get("status") != "cancelled" or cancelled.get("active") or cancelled.get("route_source") != "terrain" or cancelled.get("navigation_id") != started["navigation_id"]:
            raise RuntimeError(f"Terrain cancellation did not retain the attempt: {cancelled}")
        outside = {**DESTINATION, "y": -65536.0}
        rejected = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "navigate", **DestinationArguments(outside),
        }, allow_error=True)["result"]
        failure = rejected.get("structuredContent", {})
        failed_state = Navigation(endpoint, timeout, invoke, log)
        if rejected.get("isError") is not True or failure.get("reason") != "terrain_unsupported" or failure.get("movement_started") is not False or failure.get("route_source") != "terrain":
            raise RuntimeError(f"Out-of-cell terrain request was not explicitly rejected: {rejected}")
        if failed_state.get("status") != "failed" or failed_state.get("route_source") != "terrain" or failed_state.get("navigation_id") != failure.get("navigation_id"):
            raise RuntimeError(f"Terrain start failure was not retained: {failed_state}")
        return {"cancelled": cancelled, "unsupported": failure, "failed_state": failed_state}
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)


SUITE = Suite(
    id="terrain-navigate",
    save_name="initial0000",
    cases=(
        Scenario("terrain-source-contract", VerifyContract),
        Scenario("same-cell-terrain-arrival", VerifyTerrainArrival),
        Scenario("terrain-cancellation-and-scope", VerifyCancellationAndScope),
    ),
)
