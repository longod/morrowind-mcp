"""Fixed entrance scenarios; the original initial0000 crossing remains the default."""

from __future__ import annotations

import json
import math
import statistics
import time
from dataclasses import dataclass
from typing import Any

from case_api import Scenario, Suite
from suites.initial_navigate import CallTool, CellIdentity


INITIAL_CELL = "exterior:Seyda Neen:-2,-9"
INITIAL_POSITION = {"x": -10253.1, "y": -71442.1, "z": 154.0}
DOOR_CELL = "exterior:Bitter Coast Region:-1,-9"
DOOR_GRID = (-1, -9)
DOOR_REFERENCE = "ex_cave_door_01"
DOOR_POSITION = {"x": -6650.55, "y": -66865.6, "z": 390.869}
DESTINATION_CELL = "Addamasartus"
PLANNING_REPETITIONS = 3


@dataclass(frozen=True)
class EntranceFixture:
    save_name: str
    initial_cell: str
    initial_position: dict[str, float]
    door_cell: str
    door_grid: tuple[int, int]
    door_reference: str
    door_position: dict[str, float]
    destination_cell: str
    same_exterior_cell: bool
    preflight: str
    require_static_obstacles: bool = False


INITIAL_FIXTURE = EntranceFixture(
    "initial0000", INITIAL_CELL, INITIAL_POSITION, DOOR_CELL, DOOR_GRID, DOOR_REFERENCE,
    DOOR_POSITION, DESTINATION_CELL, False, "result_20261103_222954.json",
)


def HorizontalDistance(first: dict[str, Any], second: dict[str, Any]) -> float:
    return math.hypot(first["x"] - second["x"], first["y"] - second["y"])


def RequireInitial(player: dict[str, Any], fixture: EntranceFixture = INITIAL_FIXTURE) -> None:
    if (CellIdentity(player["cell"]) != fixture.initial_cell
            or HorizontalDistance(player["position"], fixture.initial_position) > 8
            or abs(player["position"]["z"] - fixture.initial_position["z"]) > 8):
        raise RuntimeError(f"{fixture.save_name} fixture changed: {player}")


def SelectEntrance(references: list[dict[str, Any]], initial: dict[str, Any],
                   fixture: EntranceFixture = INITIAL_FIXTURE) -> dict[str, Any]:
    RequireInitial(initial, fixture)
    matches = []
    for reference in references:
        destination = reference.get("destination", {})
        target = destination.get("cell", {})
        if (reference.get("cell", {}).get("isInterior") is False
                and target.get("isInterior") is True
                and target.get("id", "").casefold() == fixture.destination_cell.casefold()):
            matches.append(reference)
    if len(matches) != 1:
            raise RuntimeError(f"Expected exactly one exterior {fixture.destination_cell} entrance, found {len(matches)}: {matches}")
    door = matches[0]
    cell = door["cell"]
    grid = (cell["gridX"], cell["gridY"])
    same_grid = grid == (initial["cell"]["gridX"], initial["cell"]["gridY"])
    if same_grid != fixture.same_exterior_cell:
        raise RuntimeError(f"{fixture.destination_cell} entrance violates the fixed same/cross exterior-cell policy.")
    if (door.get("id") != fixture.door_reference or CellIdentity(cell) != fixture.door_cell or grid != fixture.door_grid
            or HorizontalDistance(door["position"], fixture.door_position) > 1
            or abs(door["position"]["z"] - fixture.door_position["z"]) > 1
            or (math.floor(door["position"]["x"] / 8192), math.floor(door["position"]["y"] / 8192)) != grid):
        raise RuntimeError(f"Observed {fixture.destination_cell} entrance differs from the measured fixture: {door}")
    return {"reference_id": door["id"], "source_cell_id": CellIdentity(cell), "source_cell": cell,
            "position": door["position"], "destination": door["destination"],
            "destination_cell": fixture.destination_cell,
            "target_marker": door["destination"].get("marker"),
            "observation": f"mw-reference-fetch active/standard; fixed preflight {fixture.preflight}"}


def Content(endpoint, timeout, invoke, log, tool, arguments, allow_error=False):
    return CallTool(endpoint, timeout, invoke, log, tool, arguments, allow_error=allow_error)["result"]


def Player(endpoint, timeout, invoke, log):
    return Content(endpoint, timeout, invoke, log, "mw-player-fetch", {
        "detail_level": "minimal",
    })["structuredContent"]["player"]


def Navigation(endpoint, timeout, invoke, log):
    return Content(endpoint, timeout, invoke, log, "mw-route-fetch", {
        "mode": "navigation",
    })["structuredContent"]["navigation"]


def GridStatus(endpoint, timeout, invoke, log):
    return Content(endpoint, timeout, invoke, log, "mw-debug-action", {
        "action": "terrain:GetGridStatus",
    })["structuredContent"]


def PositionArguments(source, position, arrival_radius=None):
    arguments = {"route_source": source, **{f"position_{axis}": position[axis] for axis in ("x", "y", "z")}}
    if source == "terrain" and arrival_radius is not None:
        arguments["arrival_radius"] = arrival_radius
    return arguments


def ActivationArrivalRadius(response):
    radius = response.get("structuredContent", {}).get("activation_distance")
    if isinstance(radius, bool) or not isinstance(radius, (int, float)) or not math.isfinite(radius) or not 0.001 <= radius <= 8192:
        raise RuntimeError(f"The engine activation distance is unavailable or outside the arrival-radius contract: {response}")
    return radius


def RequireNavigation(state, navigation_id, source):
    if not navigation_id or state.get("navigation_id") != navigation_id or state.get("route_source") != source:
        raise RuntimeError(f"Navigation identity/source changed: {state}")


def RequirePlanningStationary(state, player, anchor):
    if state.get("status") == "planning":
        if state.get("movement_started") is not False or HorizontalDistance(player["position"], anchor) > 8:
            raise RuntimeError(f"Movement started before obstacle verification: state={state}, player={player}")


def RequireObstacleEvidence(states):
    observations = []
    for state in states:
        observations.append(state.get("obstacles") or {})
        observations.extend(state.get("obstacle_history") or [])
    if not any(state.get("status") == "planning" and state.get("movement_started") is False for state in states):
        raise RuntimeError("The fixed obstacle fixture did not expose non-moving planning.")
    verified_support_route = any(item.get("route_planner") == "layered" and item.get("support_static_nodes", 0) > 0
                                 and item.get("validated_connections", 0) > 0 for item in observations)
    if (not any(item.get("blocked_edges", 0) > 0 for item in observations)
            or not (verified_support_route or any(item.get("searches", 0) > 1 for item in observations))):
        raise RuntimeError("The fixed obstacle fixture lacks blocked-edge detection and replanning evidence.")


def RecordPlayerSample(evidence, player, started, fixture=INITIAL_FIXTURE):
    samples = evidence["player_samples"]
    if samples and CellIdentity(samples[-1]["cell"]) != CellIdentity(player["cell"]):
        evidence["cell_transitions"].append({"from": CellIdentity(samples[-1]["cell"]), "to": CellIdentity(player["cell"]),
                                             "position": player["position"], "seconds_since_navigate_call": time.perf_counter() - started})
    samples.append(player)
    if (player["cell"].get("isInterior") is not False
            or (fixture.same_exterior_cell and CellIdentity(player["cell"]) != fixture.initial_cell)):
        raise RuntimeError(f"Player left the permitted exterior before explicit activation: {player}")


def RequireArrival(samples, state, target, fixture=INITIAL_FIXTURE, arrival_radius=48):
    final = samples[-1]
    grids = {(sample["cell"].get("gridX"), sample["cell"].get("gridY"))
             for sample in samples if sample["cell"].get("isInterior") is False}
    initial_grid = (math.floor(fixture.initial_position["x"] / 8192), math.floor(fixture.initial_position["y"] / 8192))
    policy_matches = (grids == {initial_grid} if fixture.same_exterior_cell
                      else initial_grid != fixture.door_grid and initial_grid in grids and fixture.door_grid in grids)
    if (state.get("status") != "completed" or state.get("active") is not False
            or CellIdentity(samples[0]["cell"]) != fixture.initial_cell
            or any(sample["cell"].get("isInterior") is not False for sample in samples)
            or (fixture.same_exterior_cell and any(CellIdentity(sample["cell"]) != fixture.initial_cell for sample in samples))
            or not policy_matches
            or CellIdentity(final["cell"]) != target["source_cell_id"]
            or HorizontalDistance(final["position"], target["position"]) > arrival_radius
            or (state.get("arrival_radius") is not None and state["arrival_radius"] != arrival_radius)):
        policy = "same-cell arrival" if fixture.same_exterior_cell else "crossing"
        raise RuntimeError(f"No completed physical exterior {policy}/{arrival_radius}-unit arrival: state={state}, grids={grids}, final={final}")


def SummarizeTimings(planning, source):
    def Statistics(values):
        return {"count": len(values), "median": statistics.median(values), "min": min(values), "max": max(values)}

    result = {"client_call_latency_ms": Statistics([sample["client_call_latency_ms"] for sample in planning]),
              "client_timing_meaning": "Inspector process startup plus transport and server call; NOT pure server A* time",
              "server_timing_meaning": "terrain GetGridStatus.last_search after route-fetch; last server search, not whole request",
              "server_last_search_elapsed_ms": None}
    if source == "terrain":
        durations = [sample["server_last_search"]["elapsed_milliseconds"] for sample in planning
                     if isinstance(sample.get("server_last_search", {}).get("elapsed_milliseconds"), (int, float))]
        if durations:
            result["server_last_search_elapsed_ms"] = Statistics(durations)
    else:
        result["server_timing_meaning"] = "unavailable: equivalent pathgrid server timing is not exposed"
    return result


def RequireTarget(reference, target):
    if (reference.get("id") != target["reference_id"]
            or CellIdentity(reference.get("cell", {})) != target["source_cell_id"]
            or HorizontalDistance(reference["position"], target["position"]) > 1
            or abs(reference["position"]["z"] - target["position"]["z"]) > 1
            or reference.get("destination", {}).get("cell", {}).get("id", "").casefold() != target["destination_cell"].casefold()
            or reference.get("destination", {}).get("cell", {}).get("isInterior") is not True):
        raise RuntimeError(f"The activation target is not the fixed {target['destination_cell']} entrance: {reference}")


def ActivateEntrance(endpoint, timeout, invoke, log, target, evidence):
    look = Content(endpoint, timeout, invoke, log, "mw-player-look", {
        "mode": "target", "target_id": target["reference_id"],
    })["structuredContent"]
    evidence["look"] = look
    if look.get("target_id") != target["reference_id"]:
        raise RuntimeError(f"Look did not resolve the fixed entrance: {look}")
    deadline = time.monotonic() + 10
    while True:
        observed = Content(endpoint, timeout, invoke, log, "mw-target-fetch", {
            "detail_level": "standard",
        })["structuredContent"]
        evidence["activation_target"] = observed
        if observed.get("playerTarget"):
            RequireTarget(observed["playerTarget"], target)
            break
        if time.monotonic() >= deadline:
            raise RuntimeError("The fixed entrance did not become the activatable playerTarget.")
        time.sleep(0.25)
    started = time.perf_counter()
    try:
        evidence["activation_submitted"] = True
        activated = Content(endpoint, timeout, invoke, log, "mw-player-action", {
            "action": "activate", "how": "tap",
        }, allow_error=True)
        evidence["activation_response"] = activated
        if activated.get("isError") is True:
            raise RuntimeError(f"Fixed entrance activation failed: {activated}")
        deadline = time.monotonic() + 30
        while True:
            player = Player(endpoint, timeout, invoke, log)
            evidence["after_activation"] = player
            cell = player["cell"]
            if cell.get("isInterior") is True:
                if cell.get("id", "").casefold() != target["destination_cell"].casefold():
                    raise RuntimeError(f"Activation entered a different interior: {player}")
                evidence["door_transition_verified"] = True
                return
            if time.monotonic() >= deadline:
                raise RuntimeError(f"Fixed entrance activation timed out without entering interior {target['destination_cell']}.")
            time.sleep(0.25)
    finally:
        evidence["activation_duration_seconds"] = time.perf_counter() - started


def RunEntrance(endpoint, timeout, invoke, log, source, fixture=INITIAL_FIXTURE):
    evidence = {"fixture": fixture.save_name, "route_source": source, "planning": [], "player_samples": [],
                "cell_transitions": [], "activation_submitted": False, "door_transition_verified": False,
                "expected_initial_cell": fixture.initial_cell, "expected_initial_position": fixture.initial_position,
                "exterior_policy": "same-cell" if fixture.same_exterior_cell else "cross-cell",
                "fixed_target": {"reference_id": fixture.door_reference, "source_cell_id": fixture.door_cell,
                                 "position": fixture.door_position, "destination_cell": fixture.destination_cell},
                "limits": "server internal defaults; no suite overrides or fallback",
                "preflight": fixture.preflight, "navigation_states": []}
    failure = None
    try:
        before = Player(endpoint, timeout, invoke, log)
        evidence["initial_player"] = before
        RequireInitial(before, fixture)
        references = Content(endpoint, timeout, invoke, log, "mw-reference-fetch", {
            "category": ["activators"], "scope": "active", "detail_level": "standard",
        })["structuredContent"]["activators"]
        target = SelectEntrance(references, before, fixture)
        evidence["target"] = target
        arrival_radius = 48
        if source == "terrain" and fixture.require_static_obstacles:
            observed = Content(endpoint, timeout, invoke, log, "mw-target-fetch", {"detail_level": "minimal"})
            evidence["activation_distance_observation"] = observed
            arrival_radius = ActivationArrivalRadius(observed)
        evidence["arrival_radius"] = arrival_radius
        deadline = time.monotonic() + 30
        while True:
            grid = GridStatus(endpoint, timeout, invoke, log)
            evidence["grid_status_before_planning"] = grid
            if (fixture.initial_cell in grid.get("ready_cell_ids", []) and fixture.door_cell in grid.get("ready_cell_ids", [])
                    and grid.get("pending_count") == 0 and grid.get("queued_count") == 0):
                break
            if time.monotonic() >= deadline:
                raise RuntimeError("The naturally active initial/door terrain grids did not become ready.")
            time.sleep(0.25)
        for repetition in range(PLANNING_REPETITIONS):
            started = time.perf_counter()
            response = Content(endpoint, timeout, invoke, log, "mw-route-fetch", PositionArguments(source, target["position"], arrival_radius), allow_error=True)
            latency = (time.perf_counter() - started) * 1000
            sample = {"repetition": repetition + 1, "client_call_latency_ms": latency, "response": response}
            evidence["planning"].append(sample)
            status = GridStatus(endpoint, timeout, invoke, log)
            sample["grid_status"] = status
            sample["server_last_search"] = (status.get("last_search") or {}) if source == "terrain" else None
        evidence["planning_timings"] = SummarizeTimings(evidence["planning"], source)
        after_planning = Player(endpoint, timeout, invoke, log)
        evidence["after_planning"] = after_planning
        RequireInitial(after_planning, fixture)
        for sample in evidence["planning"]:
            response = sample["response"]
            content = response.get("structuredContent", {})
            if (response.get("isError") is True or content.get("route_source") != source
                    or content.get("destination_walkable") is not True or content.get("search_complete") is False):
                raise RuntimeError(f"Fixed {source} planning failed; no alternate target/provider or door activation: {response}")
        started = time.perf_counter()
        response = Content(endpoint, timeout, invoke, log, "mw-route-navigate", {
            "action": "navigate", **PositionArguments(source, target["position"], arrival_radius),
        }, allow_error=True)
        evidence["navigate_client_call_latency_ms"] = (time.perf_counter() - started) * 1000
        evidence["navigation_start"] = response
        evidence["grid_status_after_start"] = GridStatus(endpoint, timeout, invoke, log)
        if response.get("isError") is True:
            evidence["navigation_terminal"] = Navigation(endpoint, timeout, invoke, log)
            raise RuntimeError(f"Fixed {source} navigation did not start: {response}")
        navigation_id = response["structuredContent"].get("navigation_id")
        RequireNavigation(response["structuredContent"], navigation_id, source)
        if fixture.require_static_obstacles and response["structuredContent"].get("arrival_radius") != arrival_radius:
            raise RuntimeError(f"Navigation did not retain the requested arrival radius: {response}")
        evidence["navigation_states"].append(response["structuredContent"])
        RecordPlayerSample(evidence, before, started, fixture)
        deadline = time.monotonic() + 180
        planning_anchor = before["position"]
        previous_status = response["structuredContent"].get("status")
        try:
            while True:
                player = Player(endpoint, timeout, invoke, log)
                RecordPlayerSample(evidence, player, started, fixture)
                state = Navigation(endpoint, timeout, invoke, log)
                evidence["navigation_terminal"] = state
                RequireNavigation(state, navigation_id, source)
                evidence["navigation_states"].append(state)
                if state.get("status") == "planning" and previous_status != "planning":
                    # A replan starts only after the player rests; the sample taken before this state can predate that.
                    player = Player(endpoint, timeout, invoke, log)
                    RecordPlayerSample(evidence, player, started, fixture)
                    planning_anchor = player["position"]
                RequirePlanningStationary(state, player, planning_anchor)
                previous_status = state.get("status")
                if not state.get("active"):
                    final = Player(endpoint, timeout, invoke, log)
                    RecordPlayerSample(evidence, final, started, fixture)
                    evidence["remaining_distance_xy"] = HorizontalDistance(final["position"], target["position"])
                    RequireArrival(evidence["player_samples"], state, target, fixture, arrival_radius)
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Fixed {source} walking timed out: {state}")
                time.sleep(0.25)
        finally:
            evidence["walking_duration_seconds"] = time.perf_counter() - started
        if fixture.require_static_obstacles:
            RequireObstacleEvidence(evidence["navigation_states"])
        ActivateEntrance(endpoint, timeout, invoke, log, target, evidence)
    except Exception as error:
        failure = f"{type(error).__name__}: {error}"
        evidence["failure"] = failure
        try:
            evidence["grid_status_at_failure"] = GridStatus(endpoint, timeout, invoke, log)
        except Exception as observation_error:
            evidence["grid_status_at_failure_error"] = f"{type(observation_error).__name__}: {observation_error}"
        try:
            evidence["failure_player"] = Player(endpoint, timeout, invoke, log)
        except Exception as observation_error:
            evidence["failure_player_error"] = f"{type(observation_error).__name__}: {observation_error}"
    finally:
        try:
            state = Navigation(endpoint, timeout, invoke, log)
            evidence["cleanup_navigation"] = state
            if state.get("active"):
                evidence["cleanup_cancel"] = Content(endpoint, timeout, invoke, log, "mw-route-navigate", {
                    "action": "cancel_navigation",
                })
                state = Navigation(endpoint, timeout, invoke, log)
                evidence["cleanup_navigation"] = state
            if state.get("active") is not False:
                raise RuntimeError("Navigation remained active or unconfirmed after cleanup cancellation.")
        except Exception as error:
            evidence["cleanup_error"] = f"{type(error).__name__}: {error}"
            failure = failure or evidence["cleanup_error"]
    log("[ADDAMASARTUS EVIDENCE] " + json.dumps(evidence, ensure_ascii=True))
    if failure:
        raise RuntimeError(f"{failure}; evidence={json.dumps(evidence, ensure_ascii=True)}")
    return evidence


def VerifyTerrainEntrance(endpoint, timeout, invoke, evaluate, log):
    return RunEntrance(endpoint, timeout, invoke, log, "terrain")


SUITE = Suite(id="initial-addamasartus", save_name="initial0000",
              cases=(Scenario("terrain-cross-cell-and-enter-addamasartus", VerifyTerrainEntrance),))
