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
CROSS_CELL_DESTINATION = {**DESTINATION, "y": -65280.0}
INACTIVE_CACHE_DESTINATION = {**DESTINATION, "y": -57088.0}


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


def VerifyTerrainReadiness(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Keep absent destination data unknown and a measured exhaustive no_path result complete."""
    before = Player(endpoint, timeout, invoke, log)
    if CellIdentity(before["cell"]) != EXPECTED_CELL or HorizontalDistance(before["position"], INITIAL_POSITION) > 8:
        raise RuntimeError(f"initial0000 no longer matches the terrain readiness fixture: {before}")
    unavailable_destination = {**DESTINATION, "y": 0.0}
    deadline = time.monotonic() + 30
    while True:
        status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
            "action": "terrain:GetGridStatus",
        })["result"]["structuredContent"]
        if any(cell_id.endswith(":-2,0") for cell_id in status.get("ready_cell_ids", [])):
            raise RuntimeError(f"The unavailable destination unexpectedly has a resident grid: {status}")
        if EXPECTED_CELL in status.get("ready_cell_ids", []):
            break
        if time.monotonic() >= deadline:
            raise RuntimeError(f"The readiness fixture's source grid did not become ready: {status}")
        time.sleep(0.25)
    unavailable = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {
        **DestinationArguments(unavailable_destination),
    })["result"]["structuredContent"]
    if ("destination_walkable" in unavailable or unavailable.get("search_complete") is not False
            or unavailable.get("reason") != "terrain_unavailable"):
        raise RuntimeError(f"An absent terrain grid was reported as proven unreachable: {unavailable}")
    while True:
        no_path = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {
            **DestinationArguments(CROSS_CELL_DESTINATION),
        })["result"]["structuredContent"]
        if no_path.get("search_complete") is not False:
            break
        if time.monotonic() >= deadline:
            raise RuntimeError(f"The measured no_path query did not finish: {no_path}")
        time.sleep(0.25)
    if no_path.get("destination_walkable") is not False:
        raise RuntimeError(f"The measured exhaustive no_path fixture changed: {no_path}")
    return {"unavailable_destination": unavailable_destination, "unavailable": unavailable,
            "no_path_destination": CROSS_CELL_DESTINATION, "no_path": no_path, "grid_status": status}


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
        if "exterior" not in description.lower() or "pathgrid" not in description.lower():
            raise RuntimeError("Navigation descriptions do not identify exterior terrain scope and pathgrid independence.")
    for name in ("mw-route-fetch", "mw-route-navigate"):
        tool = tools[name]
        selector = tool["inputSchema"]["properties"]["route_source"]
        if selector.get("enum") != ["pathgrid", "terrain"] or selector.get("default") != "pathgrid":
            raise RuntimeError(f"{name} does not expose the expected opt-in route source: {selector}")
        if "experimental" not in tool["description"].lower():
            raise RuntimeError(f"{name} does not identify terrain as experimental.")
        if "search_complete" not in tool["outputSchema"]["properties"]:
            raise RuntimeError(f"{name} does not declare incomplete search metadata.")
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
    """Cancel a terrain route, then physically enter the fixed northern exterior cell."""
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
        crossing = WalkFixedTerrain(endpoint, timeout, invoke, log, CROSS_CELL_DESTINATION, (-2, -8))
        return {"cancelled": cancelled, "crossing": crossing}
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)


def WalkFixedTerrain(endpoint: str, timeout: int, invoke, log, destination: dict[str, float],
                     expected_grid: tuple[int, int]) -> dict[str, Any]:
    """Keep the chosen endpoint fixed; status alone cannot establish boundary crossing or arrival."""
    before = Player(endpoint, timeout, invoke, log)
    try:
        response = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "navigate", **DestinationArguments(destination),
        }, allow_error=True)["result"]
        if response.get("isError") is True:
            diagnostics = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
                "action": "terrain:GetGridStatus",
            })["result"]["structuredContent"]
            after = Player(endpoint, timeout, invoke, log)
            raise RuntimeError(f"Fixed cross-cell terrain start failed: response={response}, player={after}, diagnostics={diagnostics}")
        started = response["structuredContent"]
        deadline = time.monotonic() + 180
        while True:
            state = Navigation(endpoint, timeout, invoke, log)
            after = Player(endpoint, timeout, invoke, log)
            if state.get("navigation_id") != started.get("navigation_id") or state.get("route_source") != "terrain":
                raise RuntimeError(f"Cross-cell terrain attempt identity changed: {state}")
            if not state.get("active"):
                if state.get("status") != "completed":
                    raise RuntimeError(f"The fixed cross-cell terrain route failed: state={state}, player={after}")
                break
            if time.monotonic() >= deadline:
                raise RuntimeError(f"The fixed cross-cell terrain route timed out: state={state}, player={after}")
            time.sleep(0.5)
        cell = after["cell"]
        if cell.get("isInterior") or (cell.get("gridX"), cell.get("gridY")) != expected_grid:
            raise RuntimeError(f"Physical arrival did not enter the expected exterior cell {expected_grid}: {after}")
        if HorizontalDistance(after["position"], destination) > 48:
            raise RuntimeError(f"Completed cross-cell route did not physically reach the fixed endpoint: {after}")
        return {"before": before, "after": after, "initial_cell_id": CellIdentity(before["cell"]),
                "final_cell_id": CellIdentity(cell), "destination": destination, "navigation": state}
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)


def WaitForActiveTerrain(endpoint: str, timeout: int, invoke, log, expected_grid: tuple[int, int]) -> dict[str, Any]:
    """Wait for a fixed destination's naturally activated grid, without loading or moving anything."""
    deadline = time.monotonic() + 30
    suffix = f":{expected_grid[0]},{expected_grid[1]}"
    while True:
        status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
            "action": "terrain:GetGridStatus",
        })["result"]["structuredContent"]
        active = set(status.get("active_cell_ids", []))
        if any(cell_id in active and cell_id.endswith(suffix) for cell_id in status.get("ready_cell_ids", [])):
            return status
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Fixed terrain grid {expected_grid} did not become active and ready: {status}")
        time.sleep(0.25)


def VerifyInactiveCache(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Require retention ON and actual deactivation before testing the old terrain snapshot."""
    status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
        "action": "terrain:GetGridStatus",
    })["result"]["structuredContent"]
    if status.get("retain_inactive_grids") is not True:
        raise RuntimeError("The retained terrain suite requires development.retainInactiveTerrainGrids=true.")
    try:
        adjacent_status = WaitForActiveTerrain(endpoint, timeout, invoke, log, (-2, -8))
        adjacent_crossing = WalkFixedTerrain(endpoint, timeout, invoke, log, CROSS_CELL_DESTINATION, (-2, -8))
    except RuntimeError as error:
        raise RuntimeError(f"Inactive-cache prerequisite failed at the adjacent fixed northern crossing: {error}") from error
    next_status = WaitForActiveTerrain(endpoint, timeout, invoke, log, (-2, -7))
    crossing = WalkFixedTerrain(endpoint, timeout, invoke, log, INACTIVE_CACHE_DESTINATION, (-2, -7))
    status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {
        "action": "terrain:GetGridStatus",
    })["result"]["structuredContent"]
    if EXPECTED_CELL in status.get("active_cell_ids", []) or EXPECTED_CELL not in status.get("ready_cell_ids", []):
        raise RuntimeError(f"The original grid was not proven inactive and resident: {status}")
    if status.get("resident_ready_count", 0) <= status.get("active_ready_count", 0):
        raise RuntimeError(f"No retained inactive grid is visible in diagnostics: {status}")
    candidate = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", DestinationArguments(INITIAL_POSITION))["result"]["structuredContent"]
    if candidate.get("destination_walkable") is not True or candidate.get("search_complete") is False:
        raise RuntimeError(f"The inactive resident start grid is not reachable through completed terrain: {candidate}")
    return {"adjacent_crossing": adjacent_crossing, "adjacent_grid_status": adjacent_status,
            "crossing": crossing, "next_grid_status": next_status,
            "inactive_cell_id": EXPECTED_CELL, "grid_status": status, "candidate": candidate}


SUITE = Suite(
    id="terrain-navigate",
    save_name="initial0000",
    cases=(
        Scenario("terrain-source-contract", VerifyContract),
        Scenario("same-cell-terrain-arrival", VerifyTerrainArrival),
        Scenario("terrain-cancellation-and-scope", VerifyCancellationAndScope),
    ),
)
