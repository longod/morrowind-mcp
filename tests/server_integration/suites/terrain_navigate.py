"""Verify opt-in terrain navigation on a measured, fixed initial0000 ground segment."""

from __future__ import annotations

import math
import time
from pathlib import Path
from typing import Any

from case_api import Scenario, Suite
from suites.initial_navigate import CallTool, CellIdentity
from mwmcp_test_support.inspector import InvokeTypedToolCalls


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
    typed_operations = []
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
        properties = tool["inputSchema"]["properties"]
        radius = properties.get("arrival_radius", {})
        if radius.get("type") != "number" or radius.get("minimum") != 0.001 or radius.get("maximum") != 8192:
            raise RuntimeError(f"{name} does not declare the bounded horizontal arrival radius: {radius}")
        if "target_id" in properties or "clearance" in properties:
            raise RuntimeError(f"{name} unexpectedly exposes an object-specific mode or mutable body clearance.")
        invalid = CallTool(endpoint, timeout, invoke, log, name, {
            **DestinationArguments(DESTINATION), "route_source": "invalid",
        }, allow_error=True)
        result = invalid["result"]
        text = " ".join(block.get("text", "") for block in result.get("content", []) if block.get("type") == "text")
        if result.get("isError") is not True or "structuredContent" in result or "route_source" not in text:
            raise RuntimeError(f"{name} did not reject route_source at input validation: {result}")
        rejected = [{**DestinationArguments(DESTINATION), "arrival_radius": value} for value in (0, -1, 8193, "48", "not-a-number")]
        rejected.append({**DestinationArguments(DESTINATION), "arrival_radius": 48, "route_source": "pathgrid"})
        if name == "mw-route-fetch":
            rejected.extend(({"mode": "navigation", "route_source": "terrain", "arrival_radius": 48},
                             {"mode": "routes", "route_source": "terrain", "arrival_radius": 48}))
        else:
            rejected.append({"action": "cancel_navigation", "route_source": "terrain", "arrival_radius": 48})
        for arguments in rejected:
            typed_operations.append({"tool_name": name, "arguments": arguments})
    log("[RUN] typed HTTP arrival-radius validation using tests/mcp_http_client.ps1")
    results = InvokeTypedToolCalls(Path(__file__).resolve().parents[3], endpoint, typed_operations, timeout)
    for operation, invalid in zip(typed_operations, results, strict=True):
        log(f"[TYPED REQUEST] {operation!r} [RESPONSE] {invalid!r}")
        text = " ".join(block.get("text", "") for block in invalid.get("content", []) if block.get("type") == "text")
        if invalid.get("isError") is not True or "arrival_radius" not in text or "structuredContent" in invalid:
            raise RuntimeError(f"Tool did not reject invalid arrival radius at the JSON boundary: {operation}, {invalid}")
    log("[EXIT] 0")
    planning = VerifyPlanContract(endpoint, timeout, invoke, log, tools["mw-route-navigate"])
    before = Player(endpoint, timeout, invoke, log)
    deadline = time.monotonic() + 30
    while True:
        status = CallTool(endpoint, timeout, invoke, log, "mw-debug-action", {"action": "terrain:GetGridStatus"})["result"]["structuredContent"]
        if status.get("pending_count") == 0 and status.get("queued_count") == 0:
            break
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Terrain did not become ready for the region contract: {status}")
        time.sleep(0.25)
    query = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", DestinationArguments(before["position"]))["result"]["structuredContent"]
    selected = query.get("selected_goal_position")
    if (query.get("arrival_radius") != 48 or query.get("destination_walkable") is not True
            or query.get("search_complete") is False or not selected or HorizontalDistance(selected, before["position"]) > 48):
        raise RuntimeError(f"The default arrival region was not passed through or reported truthfully: {query}")
    target = CallTool(endpoint, timeout, invoke, log, "mw-target-fetch", {"detail_level": "minimal"})["result"]["structuredContent"]
    distance = target.get("activation_distance")
    if isinstance(distance, bool) or not isinstance(distance, (int, float)) or not math.isfinite(distance) or distance <= 0:
        raise RuntimeError(f"The target tool did not expose the engine activation distance: {target}")
    after = Player(endpoint, timeout, invoke, log)
    if CellIdentity(before["cell"]) != CellIdentity(after["cell"]) or HorizontalDistance(before["position"], after["position"]) > 2:
        raise RuntimeError("Arrival-region discovery moved the player.")
    return {"route_sources": ["pathgrid", "terrain"], "default": "pathgrid", "experimental": True,
            "arrival_region": query, "activation_distance": distance, "player_unchanged": True, "plan": planning}


def VerifyPlanContract(endpoint: str, timeout: int, invoke, log, tool: dict[str, Any]) -> dict[str, Any]:
    """Reject conflicting plan/partial options, then plan the fixed route without moving the player."""
    properties = tool["inputSchema"]["properties"]
    if "plan" not in properties["action"].get("enum", []):
        raise RuntimeError(f"mw-route-navigate does not expose action=plan: {properties['action']}")
    partial = properties.get("allow_partial", {})
    if partial.get("type") != "boolean" or partial.get("default") is not False:
        raise RuntimeError(f"mw-route-navigate does not declare a default-off allow_partial: {partial}")
    destination = DestinationArguments(DESTINATION)
    expectations = [
        ({"action": "plan", **destination, "route_source": "pathgrid"}, "route_source"),
        ({"action": "plan", "route_source": "terrain"}, "position_x"),
        ({"action": "navigate", **destination, "route_source": "pathgrid", "allow_partial": True}, "allow_partial"),
        ({"action": "plan", **destination, "allow_partial": True}, "allow_partial"),
        ({"action": "cancel_navigation", "allow_partial": True}, "allow_partial"),
        ({"action": "navigate", **destination, "allow_partial": "true"}, "allow_partial"),
    ]
    operations = [{"tool_name": "mw-route-navigate", "arguments": arguments} for arguments, _ in expectations]
    log("[RUN] typed HTTP plan/partial validation using tests/mcp_http_client.ps1")
    results = InvokeTypedToolCalls(Path(__file__).resolve().parents[3], endpoint, operations, timeout)
    for (arguments, field), invalid in zip(expectations, results, strict=True):
        log(f"[TYPED REQUEST] {arguments!r} [RESPONSE] {invalid!r}")
        text = " ".join(block.get("text", "") for block in invalid.get("content", []) if block.get("type") == "text")
        if invalid.get("isError") is not True or field not in text or "structuredContent" in invalid:
            raise RuntimeError(f"mw-route-navigate did not reject {field} at the JSON boundary: {arguments}, {invalid}")
    log("[EXIT] 0")
    before = Player(endpoint, timeout, invoke, log)
    started = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "plan", **destination})["result"]["structuredContent"]
    if started.get("status") != "planning" or started.get("movement_started") is not False or not started.get("navigation_id"):
        raise RuntimeError(f"Plan-only terrain did not start as non-moving planning: {started}")
    deadline = time.monotonic() + 60
    while True:
        state = Navigation(endpoint, timeout, invoke, log)
        if state.get("navigation_id") != started["navigation_id"] or state.get("movement_started"):
            raise RuntimeError(f"Plan-only terrain changed identity or started movement: {state}")
        if not state.get("active"):
            break
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Plan-only terrain did not finish: {state}")
        time.sleep(0.25)
    route = state.get("route") or {}
    after = Player(endpoint, timeout, invoke, log)
    if (state.get("status") != "planned" or route.get("kind") != "complete" or not route.get("waypoints")
            or HorizontalDistance(route.get("stop_position", {"x": math.inf, "y": math.inf}), DESTINATION) > 48):
        raise RuntimeError(f"Plan-only terrain did not publish the fixed complete route: {state}")
    if HorizontalDistance(before["position"], after["position"]) > 2:
        raise RuntimeError(f"Plan-only terrain moved the player: before={before}, after={after}")
    return {"navigation": state, "player_unchanged": True}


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
