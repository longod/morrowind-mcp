"""terrain0000 opt-in partial routes toward a fixed region that no verified route can enter."""

from __future__ import annotations

import time
from typing import Any

from case_api import Scenario, Suite
from suites.initial_addamasartus import (CellIdentity, Content, GridStatus, HorizontalDistance, Navigation, Player,
                                         PositionArguments, RequireInitial)
from suites.terrain_addamasartus import FIXTURE


# A 1-unit disc at the cave door origin lies inside the entrance collider, so every verified route must stop short.
UNREACHABLE_RADIUS = 1
PLANNING_REPETITIONS = 3
STOP_SPREAD_LIMIT = 64


def WaitForTerrain(endpoint: str, timeout: int, invoke, log) -> dict[str, Any]:
    deadline = time.monotonic() + 30
    while True:
        status = GridStatus(endpoint, timeout, invoke, log)
        if FIXTURE.initial_cell in status.get("ready_cell_ids", []) and status.get("pending_count") == 0:
            return status
        if time.monotonic() >= deadline:
            raise RuntimeError(f"The partial-route fixture's terrain did not become ready: {status}")
        time.sleep(0.25)


def StartAttempt(endpoint: str, timeout: int, invoke, log, action: str, allow_partial: bool = False) -> dict[str, Any]:
    arguments = {"action": action, **PositionArguments("terrain", FIXTURE.door_position, UNREACHABLE_RADIUS)}
    if allow_partial:
        arguments["allow_partial"] = True
    started = Content(endpoint, timeout, invoke, log, "mw-route-navigate", arguments)["structuredContent"]
    if started.get("status") != "planning" or started.get("movement_started") is not False or not started.get("navigation_id"):
        raise RuntimeError(f"The partial-route attempt did not start as non-moving planning: {started}")
    return started


def RequirePartialRoute(state: dict[str, Any]) -> dict[str, Any]:
    route = state.get("route") or {}
    frontier = route.get("frontier") or {}
    if (route.get("kind") != "partial" or not route.get("waypoints") or not route.get("verification_scope")
            or not isinstance(route.get("remaining_line_distance"), (int, float)) or not frontier.get("reason")
            or state.get("search_complete") is True):
        raise RuntimeError(f"The unreachable fixture did not publish an incomplete verified partial route: {state}")
    if HorizontalDistance(route["stop_position"], FIXTURE.door_position) <= UNREACHABLE_RADIUS:
        raise RuntimeError(f"A partial route claims to stop inside the unreachable region: {route}")
    return route


def VerifyPlannedPartialRoute(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Plan repeatedly without moving; each plan must publish a comparable partial route."""
    initial = Player(endpoint, timeout, invoke, log)
    RequireInitial(initial, FIXTURE)
    grid = WaitForTerrain(endpoint, timeout, invoke, log)
    plans = []
    for _ in range(PLANNING_REPETITIONS):
        started = StartAttempt(endpoint, timeout, invoke, log, "plan")
        deadline = time.monotonic() + 120
        while True:
            state = Navigation(endpoint, timeout, invoke, log)
            if state.get("navigation_id") != started["navigation_id"] or state.get("movement_started"):
                raise RuntimeError(f"Plan-only attempt changed identity or started movement: {state}")
            if not state.get("active"):
                break
            if time.monotonic() >= deadline:
                raise RuntimeError(f"Plan-only partial attempt did not finish: {state}")
            time.sleep(0.5)
        if state.get("status") != "planned":
            raise RuntimeError(f"Plan-only partial attempt did not end as planned: {state}")
        route = RequirePartialRoute(state)
        plans.append({"reason": state.get("reason"), "stop_position": route["stop_position"],
                      "remaining_line_distance": route["remaining_line_distance"],
                      "remaining_distance_xy": route.get("remaining_distance_xy"),
                      "verification_scope": route["verification_scope"], "waypoint_total": route.get("waypoint_total"),
                      "frontier": route.get("frontier"), "obstacles": state.get("obstacles")})
    after = Player(endpoint, timeout, invoke, log)
    if HorizontalDistance(initial["position"], after["position"]) > 2:
        raise RuntimeError(f"Plan-only attempts moved the player: before={initial}, after={after}")
    spread = max(HorizontalDistance(first["stop_position"], second["stop_position"]) for first in plans for second in plans)
    if spread > STOP_SPREAD_LIMIT:
        raise RuntimeError(f"Repeated plans did not return a comparable partial stop: spread={spread}, plans={plans}")
    return {"fixture": FIXTURE.save_name, "target": FIXTURE.door_position, "arrival_radius": UNREACHABLE_RADIUS,
            "grid_status": grid, "plans": plans, "stop_spread": spread, "player_unchanged": True}


def VerifyPartialMovement(endpoint: str, timeout: int, invoke, evaluate, log) -> dict[str, Any]:
    """Walk only the opted-in verified partial route; its end is never destination completion."""
    before = Player(endpoint, timeout, invoke, log)
    samples = [before]
    try:
        started = StartAttempt(endpoint, timeout, invoke, log, "navigate", allow_partial=True)
        deadline = time.monotonic() + 240
        while True:
            state = Navigation(endpoint, timeout, invoke, log)
            player = Player(endpoint, timeout, invoke, log)
            samples.append(player)
            if state.get("navigation_id") != started["navigation_id"]:
                raise RuntimeError(f"Partial-route attempt identity changed: {state}")
            if player["cell"].get("isInterior") is not False:
                raise RuntimeError(f"Partial movement entered an interior without explicit activation: {player}")
            if state.get("status") == "completed":
                raise RuntimeError(f"A partial route reported destination completion: {state}")
            if not state.get("active"):
                break
            if time.monotonic() >= deadline:
                raise RuntimeError(f"Partial movement did not finish: state={state}, player={player}")
            time.sleep(0.5)
    finally:
        Content(endpoint, timeout, invoke, log, "mw-route-navigate", {"action": "cancel_navigation"}, allow_error=True)
    if state.get("status") != "partial" or not state.get("reason"):
        raise RuntimeError(f"Opted-in movement did not end as partial with the planner reason: {state}")
    route = RequirePartialRoute(state)
    final = samples[-1]
    stop_distance = HorizontalDistance(final["position"], route["stop_position"])
    if stop_distance > 48:
        raise RuntimeError(f"The player did not stop at the published partial endpoint: distance={stop_distance}, route={route}")
    moved = HorizontalDistance(before["position"], final["position"])
    if moved < 100:
        raise RuntimeError(f"Partial movement did not make physical progress: moved={moved}")
    return {"navigation": state, "final_player": final, "final_cell_id": CellIdentity(final["cell"]),
            "distance_moved_xy": moved, "stop_distance_xy": stop_distance,
            "remaining_distance_xy": HorizontalDistance(final["position"], FIXTURE.door_position)}


SUITE = Suite(id="terrain-partial", save_name=FIXTURE.save_name, cases=(
    Scenario("terrain-plan-partial-route", VerifyPlannedPartialRoute),
    Scenario("terrain-move-partial-route", VerifyPartialMovement),
))
