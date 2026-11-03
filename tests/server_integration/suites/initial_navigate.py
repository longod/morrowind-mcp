"""Verify state-changing route navigation from the initial exterior saved game."""

from __future__ import annotations

import time
from typing import Any

from case_api import Scenario, Suite


def CallTool(endpoint: str, timeout: int, invoke, log, tool_name: str, arguments: dict[str, Any],
             allow_error: bool = False) -> dict[str, Any]:
    """Call a tool with native JSON argument values and retain the Inspector exchange."""
    response = invoke(endpoint, {"method": "tools/call", "tool_name": tool_name, "arguments": arguments}, timeout)
    log(f"[RUN] {' '.join(response.arguments)}")
    if response.stderr:
        log("--- STDERR ---\n" + response.stderr.rstrip())
    if response.stdout:
        log("--- STDOUT ---\n" + response.stdout.rstrip())
    log(f"[EXIT] {response.exit_code}")
    if response.result.get("isError") is True and not allow_error:
        raise RuntimeError(f"{tool_name} returned isError=true: {response.result}")
    return response.document


def FindWalkingNode(endpoint: str, timeout: int, invoke, log, minimum_distance: float,
                    maximum_distance: float) -> dict[str, Any]:
    """Select one bounded exterior walking route from live route discovery."""
    route = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {})
    nodes = route["result"].get("structuredContent", {}).get("travel_nodes")
    if not isinstance(nodes, list):
        raise RuntimeError(f"mw-route-fetch did not return travel nodes: {route}")
    for node in nodes:
        distance = node.get("walk_distance")
        if isinstance(distance, (int, float)) and minimum_distance <= distance <= maximum_distance and isinstance(node.get("position"), dict):
            return node
    raise RuntimeError(f"mw-route-fetch returned no walking route in the requested distance range: {nodes}")


def CellIdentity(cell: dict[str, Any]) -> str:
    """Return the graph identity format from a serialized player cell."""
    if cell.get("isInterior") is True:
        return "interior:" + cell["id"]
    return f"exterior:{cell['id']}:{cell['gridX']},{cell['gridY']}"


def FindCrossCellWalkingNode(endpoint: str, timeout: int, invoke, log, current_cell_id: str) -> dict[str, Any]:
    """Select a discovered walk-only travel node whose source is another loaded cell."""
    route = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {})
    nodes = route["result"].get("structuredContent", {}).get("travel_nodes")
    if not isinstance(nodes, list):
        raise RuntimeError(f"mw-route-fetch did not return travel nodes: {route}")
    for node in nodes:
        if node.get("source_cell_id") != current_cell_id and isinstance(node.get("position"), dict):
            return node
    raise RuntimeError(f"mw-route-fetch returned no walk-reachable travel node outside {current_cell_id}: {nodes}")


def NavigateToNode(endpoint: str, timeout: int, invoke, log, node: dict[str, Any]) -> dict[str, Any]:
    """Start a walking route to one discovered travel-node position."""
    position = node["position"]
    result = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {
        "action": "navigate",
        "position_x": position["x"],
        "position_y": position["y"],
        "position_z": position["z"],
    })
    content = result["result"].get("structuredContent", {})
    if not isinstance(content.get("route_node_count"), (int, float)) or not isinstance(content.get("waypoint_count"), (int, float)):
        raise RuntimeError(f"mw-route-navigate did not report route startup counts: {result}")
    if content.get("route_source") != "pathgrid":
        raise RuntimeError(f"Navigation without an explicit route_source did not default to pathgrid: {result}")
    return result


def DistanceBetween(first: dict[str, Any], second: dict[str, Any]) -> float:
    """Calculate world-space distance between two serialized player positions."""
    return sum((first[axis] - second[axis]) ** 2 for axis in ("x", "y", "z")) ** 0.5


def WaitForMovement(endpoint: str, timeout: int, invoke, log, initial_position: dict[str, Any]) -> float:
    """Poll for a material player-position change during the bounded navigation window."""
    for _ in range(5):
        time.sleep(2)
        current = CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})
        position = current["result"]["structuredContent"]["player"]["position"]
        distance = DistanceBetween(position, initial_position)
        if distance >= 16:
            return distance
    return 0


def WaitForCell(endpoint: str, timeout: int, invoke, log, expected_cell_id: str) -> dict[str, Any] | None:
    """Poll the bounded navigation window until the player enters the expected source cell."""
    for _ in range(10):
        time.sleep(2)
        current = CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})
        player = current["result"].get("structuredContent", {}).get("player", {})
        cell = player.get("cell")
        if isinstance(cell, dict) and CellIdentity(cell) == expected_cell_id:
            return player
    return None


def HasNearbyActor(endpoint: str, timeout: int, invoke, log) -> bool:
    """Inspect nearby actors and target state once before a lateral recovery attempt."""
    references = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", {
        "category": ["actors"],
        "detail_level": "minimal",
        "scope": "nearby",
    })
    CallTool(endpoint, timeout, invoke, log, "mw-target-fetch", {"detail_level": "minimal"})
    actors = references["result"].get("structuredContent", {}).get("actors")
    if not isinstance(actors, list):
        raise RuntimeError(f"mw-reference-fetch did not return nearby actors: {references}")
    for actor in actors:
        distance = actor.get("distance", {}).get("units")
        if isinstance(distance, (int, float)) and distance <= 128:
            return True
    return False


def VerifyWalkOnlyRouteMovesPlayer(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Verify a stable exterior walk-only route starts input and materially moves the player."""
    node = FindWalkingNode(endpoint, timeout, invoke, log, 1800, 3500)
    before = CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})
    before_position = before["result"]["structuredContent"]["player"]["position"]
    NavigateToNode(endpoint, timeout, invoke, log, node)
    try:
        distance = WaitForMovement(endpoint, timeout, invoke, log, before_position)
        if distance >= 16:
            return {"distance_moved": distance, "travel_node": node["reference_id"], "recovery_used": False}
        if not HasNearbyActor(endpoint, timeout, invoke, log):
            raise RuntimeError("mw-route-navigate made no progress and no nearby actor justified lateral recovery.")
        CallTool(endpoint, timeout, invoke, log, "mw-player-action", {
            "action": "right",
            "how": "push",
            "seconds": 1,
        })
        NavigateToNode(endpoint, timeout, invoke, log, node)
        distance = WaitForMovement(endpoint, timeout, invoke, log, before_position)
        if distance >= 16:
            return {"distance_moved": distance, "travel_node": node["reference_id"], "recovery_used": True}
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)
    raise RuntimeError("mw-route-navigate started but did not materially move the player within ten seconds.")


def VerifyWalkOnlyRouteCrossesExteriorCell(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Verify route navigation reaches a discovered travel node source in a neighboring exterior cell."""
    before = CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})
    initial_cell = before["result"]["structuredContent"]["player"]["cell"]
    initial_cell_id = CellIdentity(initial_cell)
    node = FindCrossCellWalkingNode(endpoint, timeout, invoke, log, initial_cell_id)
    source_cell_id = node.get("source_cell_id")
    if not isinstance(source_cell_id, str):
        raise RuntimeError(f"Cross-cell travel node did not include source_cell_id: {node}")
    NavigateToNode(endpoint, timeout, invoke, log, node)
    try:
        player = WaitForCell(endpoint, timeout, invoke, log, source_cell_id)
        if player is None:
            raise RuntimeError(f"mw-route-navigate did not enter cross-cell travel-node source {source_cell_id} within twenty seconds.")
        return {
            "travel_node": node["reference_id"],
            "initial_cell_id": initial_cell_id,
            "source_cell_id": source_cell_id,
            "final_position": player.get("position"),
        }
    finally:
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)


def VerifyNavigationLifecycle(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Read shared state, explicitly require an observed menu pause, and match failed attempt IDs."""
    def State():
        return CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {"mode": "navigation"})["result"]["structuredContent"]["navigation"]

    initial = State()
    if initial["status"] != "idle" or initial["active"]:
        raise RuntimeError(f"Newly loaded game retained navigation from an earlier scope: {initial}")
    node = FindWalkingNode(endpoint, timeout, invoke, log, 1800, 3500)
    first = NavigateToNode(endpoint, timeout, invoke, log, node)["result"]["structuredContent"]["navigation_id"]
    menu_open = False
    try:
        CallTool(endpoint, timeout, invoke, log, "mw-player-action", {"action": "menuMode", "how": "tap"})
        menu_open = True
        player = CallTool(endpoint, timeout, invoke, log, "mw-player-fetch", {"detail_level": "minimal"})["result"]["structuredContent"]
        paused = State()
        pause_observed = player["menu_mode"] and paused["active"] and paused["status"] == "paused_menu"
        if not pause_observed or paused["navigation_id"] != first or paused.get("route_source") != "pathgrid":
            raise RuntimeError(f"paused_menu was not observed for this route; pause verification is unmet: {paused}")
    finally:
        if menu_open:
            CallTool(endpoint, timeout, invoke, log, "mw-player-action", {"action": "menuMode", "how": "tap"})
        CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)
    terminal = State()
    if terminal["active"] or terminal["status"] not in {"completed", "cancelled", "failed"} or terminal["navigation_id"] != first or terminal.get("route_source") != "pathgrid":
        raise RuntimeError(f"Terminal navigation state was not retained: {terminal}")
    second = NavigateToNode(endpoint, timeout, invoke, log, node)["result"]["structuredContent"]["navigation_id"]
    if second == first or State()["navigation_id"] != second:
        raise RuntimeError("A new navigation attempt did not replace the latest state.")
    CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)
    invalid = CallTool(endpoint, timeout, invoke, log, "mw-route-fetch", {"mode": "navigation", "position_x": 0}, allow_error=True)
    if invalid["result"].get("isError") is not True:
        raise RuntimeError("Navigation mode accepted destination arguments.")
    destination = node["destinations"][0]
    marker = destination["marker_position"]
    failure = CallTool(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "navigate",
        "cell_id": destination["cell_id"], "position_x": marker["x"], "position_y": marker["y"], "position_z": marker["z"]}, allow_error=True)
    failed_state = State()
    failed_result = failure["result"].get("structuredContent", {})
    if failure["result"].get("isError") is not True or not failed_result.get("navigation_id") or failed_result.get("movement_started") is not False or failed_result.get("route_source") != "pathgrid":
        raise RuntimeError(f"Cross-door navigation did not return an identified start failure: {failure}")
    if failed_state["status"] != "failed" or failed_state["navigation_id"] != failed_result["navigation_id"] or failed_state["reason"] != failed_result["reason"] or failed_state.get("route_source") != "pathgrid":
        raise RuntimeError(f"Start failure was not retained under the same attempt: {failed_state}")
    return {"initial": initial, "menu_state": paused, "paused_menu_observed": pause_observed,
            "load_reset_observed": False, "load_reset_note": "Only fresh-load idle was exercised; reload during an active route remains unverified.",
            "terminal": terminal, "failed_attempt": failed_state}


SUITE = Suite(
    id="initial-navigate",
    save_name="initial0000",
    cases=(
        Scenario("navigation-state-lifecycle", VerifyNavigationLifecycle),
        Scenario("walk-only-route-moves-player", VerifyWalkOnlyRouteMovesPlayer),
        Scenario("walk-only-route-crosses-exterior-cell", VerifyWalkOnlyRouteCrossesExteriorCell),
    ),
)
