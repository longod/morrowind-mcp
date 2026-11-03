"""Bounded read-only reference observations, retaining raw evidence without controlling NPCs."""

from __future__ import annotations

import json
import math
import subprocess
import time
from datetime import datetime, UTC
from pathlib import Path


def CallTool(endpoint, timeout, invoke, log, name, arguments):
    """Retain every Inspector exchange and reject MCP tool errors."""
    response = invoke(endpoint, {"method": "tools/call", "tool_name": name, "arguments": arguments}, timeout)
    log(f"[RUN] {' '.join(response.arguments)}")
    if response.stdout:
        log("--- STDOUT ---\n" + response.stdout.rstrip())
    if response.stderr:
        log("--- STDERR ---\n" + response.stderr.rstrip())
    log(f"[EXIT] {response.exit_code}")
    if response.result.get("isError"):
        raise RuntimeError(f"{name} failed: {response.result}")
    return response.result["structuredContent"]


def ReferenceKey(reference):
    """Match only unambiguous placed-reference IDs within one cell; never use names as identity."""
    cell = reference.get("cell", {})
    return (reference["id"], cell.get("id"), cell.get("isInterior"), cell.get("gridX"), cell.get("gridY"))


def VerifyReferenceDiscovery(endpoint, timeout, invoke, evaluate, log):
    """Check both output contracts, union selection, empty results, and distance ordering."""
    measurements = []
    legacy = None
    for _ in range(3):
        for category in (None, ["interactable"]):
            arguments = {"detail_level": "minimal"}
            if category:
                arguments["category"] = category
            started = time.monotonic()
            content = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", arguments)
            measurements.append({"category": category, "client_seconds": time.monotonic() - started,
                                 "payload_bytes": len(json.dumps(content).encode()),
                                 "returned": sum(len(content.get(key, [])) for key in ("activators", "actors", "statics", "references"))})
            if category is None:
                legacy = content
                if not all(isinstance(content.get(key), list) for key in ("activators", "actors", "statics")) or "references" in content:
                    raise RuntimeError("Legacy reference response contract changed.")
                if any("bounds" in reference for key in ("activators", "actors", "statics") for reference in content[key]):
                    raise RuntimeError("Minimal detail must not include scene bounds.")
            else:
                references = content.get("references")
                if not isinstance(references, list) or any(key in content for key in ("activators", "actors", "statics")):
                    raise RuntimeError("Interactable response is not a single references array.")
                distances = [reference["distance"]["units"] for reference in references]
                if distances != sorted(distances) or any(reference.get("supportsActivate") is not True for reference in references):
                    raise RuntimeError("Interactable selection or 3D distance order is invalid.")
    empty = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", {"category": ["interactable"], "id": "mwmcp-fixture-absent-reference"})
    if empty.get("references") != []:
        raise RuntimeError("An empty query did not preserve references=[].")
    union = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", {"category": ["actors", "interactable"], "scope": "active", "detail_level": "standard"})
    if not isinstance(union.get("references"), list):
        raise RuntimeError("Mixed categories did not return their unified contract.")
    if any("bounds" in reference for reference in union["references"]):
        raise RuntimeError("Standard detail must not include scene bounds.")
    # NPCs may move between reads, so compare actor identities rather than exact positions.
    actor_ids = {reference["id"] for reference in legacy["actors"]}
    if not actor_ids.issubset({reference["id"] for reference in union["references"]}):
        raise RuntimeError("Mixed-category union lost actors from the current cell.")
    distances = [reference["distance"]["units"] for reference in union["references"]]
    if distances != sorted(distances):
        raise RuntimeError("Mixed-category union is not globally distance ordered.")
    listing = invoke(endpoint, {"method": "tools/list"}, timeout)
    log("[SCHEMA] " + listing.stdout)
    definition = next(tool for tool in listing.result["tools"] if tool["name"] == "mw-reference-fetch")
    if "include_bounds" in definition["inputSchema"]["properties"]:
        raise RuntimeError("Removed include_bounds argument is still published.")
    schema = definition["outputSchema"]
    npm_cache = Path(subprocess.run(["npm.cmd", "config", "get", "cache"], capture_output=True, text=True, check=True, timeout=timeout).stdout.strip())
    packages = list((npm_cache / "_npx").glob("*/node_modules/@modelcontextprotocol/inspector/package.json"))
    if not packages:
        raise RuntimeError("Inspector dependency installation is required for Ajv schema validation.")
    inspector_package = max(packages, key=lambda path: path.stat().st_mtime)
    validator = """
const {createRequire} = require('node:module');
const fs = require('node:fs');
const localRequire = createRequire(process.argv[1]);
const Ajv = localRequire('ajv');
const input = JSON.parse(fs.readFileSync(0, 'utf8'));
const validate = new Ajv({strict:false, allErrors:true}).compile(input.schema);
console.log(JSON.stringify(input.values.map(value => validate(value))));
"""
    validation = subprocess.run(["node", "-e", validator, str(inspector_package)], input=json.dumps({"schema": schema,
        "values": [legacy, content, empty, {**legacy, "references": []}, {"references": []}]}),
        capture_output=True, text=True, timeout=timeout, check=True)
    accepted = json.loads(validation.stdout)
    if accepted != [True, True, True, False, False]:
        raise RuntimeError(f"Published outputSchema did not enforce both reference contracts: {accepted}")
    return {"measurements": measurements, "schema_validation": accepted,
            "server_timing": "See matching reference-fetch elapsed_ms entries in retained MWSE.log; client timings include Inspector startup."}


def ObserveNpcBounds(endpoint, timeout, invoke, evaluate, log):
    """Take four whole actor snapshots and report relative bounds changes, not aim-retention claims."""
    snapshots = []
    offsets = {}
    seen_bounds = 0
    for sample in range(4):
        content = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", {
            "category": ["actors"], "detail_level": "full",
        })
        actors = content["actors"]
        # Full responses are retained in the Inspector log; avoid duplicating unrelated deep fields in results.
        snapshots.append({"observed_at": datetime.now(UTC).isoformat(), "actors": [
            {**{key: actor[key] for key in ("id", "position", "facing", "cell", "bounds", "collisionBounds") if key in actor},
             "mobile_height": actor.get("mobile", {}).get("height")} for actor in actors]})
        keys = [ReferenceKey(actor) for actor in actors]
        for actor, key in zip(actors, keys):
            actor_type = actor.get("type") or actor.get("object", {}).get("objectType")
            if keys.count(key) != 1 or actor_type != "npc":
                continue
            bounds = actor.get("bounds")
            if bounds is None:
                continue
            center, position = bounds["center"], actor["position"]
            values = [center[axis] for axis in ("x", "y", "z")] + [bounds["radius"]]
            if bounds.get("kind") != "scene_sphere" or not all(math.isfinite(value) for value in values) or bounds["radius"] < 0:
                raise RuntimeError(f"Invalid scene bounds for {actor['id']}.")
            seen_bounds += 1
            collision = actor.get("collisionBounds")
            geometry = None
            if collision:
                origin = collision["position"]
                size = collision["bound_size_2d"]
                height = collision["height"]
                delta = {axis: center[axis] - origin[axis] for axis in ("x", "y", "z")}
                horizontal_offset = math.hypot(delta["x"], delta["y"])
                horizontal_half_diagonal = math.hypot(size["x"], size["y"]) / 2
                geometry = {
                    "offset_from_collision_origin": delta,
                    "height": height,
                    "bound_size_2d": size,
                    "relative_height": delta["z"] / height,
                    "normalized_offset_x": abs(delta["x"]) / size["x"],
                    "normalized_offset_y": abs(delta["y"]) / size["y"],
                    "outside_even_using_raw_sizes_as_half_extents": abs(delta["x"]) > size["x"] or abs(delta["y"]) > size["y"] or not 0 <= delta["z"] <= height,
                    "dimension_interpretation": "boundSize2D_full_widths_and_full_height",
                    "horizontal_offset": horizontal_offset,
                    "horizontal_half_diagonal": horizontal_half_diagonal,
                    "outside_rotation_invariant_collision_envelope": horizontal_offset > horizontal_half_diagonal or not 0 <= delta["z"] <= height,
                    "collision_center_candidate": {"x": origin["x"], "y": origin["y"], "z": origin["z"] + height / 2},
                }
            offsets.setdefault(key, []).append({"sample": sample, "position": position, "facing": actor.get("facing"),
                "offset": {axis: center[axis] - position[axis] for axis in ("x", "y", "z")}, "radius": bounds["radius"],
                "mobile_height": actor.get("mobile", {}).get("height"), "geometry": geometry})
        if sample < 3:
            time.sleep(1)
    if not seen_bounds:
        raise RuntimeError("No NPC bounds were available in any snapshot; live bounds verification is unmet.")
    comparisons = []
    for key, samples in offsets.items():
        for before, after in zip(samples, samples[1:]):
            comparisons.append({"reference": key, "samples": [before["sample"], after["sample"]],
                "position_delta": math.dist([before["position"][axis] for axis in ("x", "y", "z")], [after["position"][axis] for axis in ("x", "y", "z")]),
                "offset_delta": {axis: after["offset"][axis] - before["offset"][axis] for axis in ("x", "y", "z")},
                "radius_delta": after["radius"] - before["radius"]})
    geometry_samples = [sample["geometry"] for samples in offsets.values() for sample in samples if sample["geometry"]]
    if not geometry_samples:
        raise RuntimeError("No actor collision dimensions were available; aiming-point geometry assessment is unmet.")
    outside_count = sum(sample["outside_rotation_invariant_collision_envelope"] for sample in geometry_samples)
    return {"snapshots": snapshots, "relative_samples": [{"reference": key, "samples": value} for key, value in offsets.items()],
            "comparisons": comparisons, "bounds_samples": seen_bounds,
            "geometry_samples": len(geometry_samples), "clearly_outside_collision_dimensions": outside_count,
            "aiming_assessment": "scene_center_not_safe_as_unconditional_body_point" if outside_count else "no_clear_outside_point_observed_not_a_hit_guarantee",
            "moving_observed": any(item["position_delta"] >= 16 for item in comparisons),
            "limitations": "Passing verifies data integrity, not aiming suitability. Relative-center and radius changes must be assessed separately; sparse snapshots do not prove target retention."}


def VerifyNearbyNpcAim(endpoint, timeout, invoke, evaluate, log):
    """Check one immediate live interaction target, without freezing NPCs or running a retention trial."""
    actors = CallTool(endpoint, timeout, invoke, log, "mw-reference-fetch", {
        "category": ["actors"], "detail_level": "minimal",
    })["actors"]
    candidates = [actor for actor in actors if actor.get("type") == "npc" and not actor.get("isDead")]
    if not candidates:
        raise RuntimeError("No live NPC was observed for the immediate aiming check.")
    actor = min(candidates, key=lambda value: value["distance"]["units"])
    result = CallTool(endpoint, timeout, invoke, log, "mw-player-look", {"mode": "target", "target_id": actor["id"]})
    if result.get("target_point_kind") != "npc_collision_center":
        raise RuntimeError(f"NPC aiming did not use current collision dimensions: {result}")
    target = CallTool(endpoint, timeout, invoke, log, "mw-target-fetch", {"detail_level": "minimal"})
    if target.get("playerTarget", {}).get("id") != actor["id"]:
        raise RuntimeError(f"Immediate aiming did not acquire the observed NPC as an activation target: {target}")
    return {"reference_id": actor["id"], "look": result, "target": target,
            "limitations": "One immediate target acquisition, not a claim about holding a moving NPC indefinitely or seeing through obstacles."}


def VerifyMemoryObserver(endpoint, timeout, invoke, evaluate, log):
    """Exercise the short-lived link observer against the loaded game's live Memory."""
    root = Path(__file__).resolve().parents[3]
    selection = json.dumps([[{"rel": "player"}], [{"rel": "player"}, {"rel": "vitals"}]])
    completed = subprocess.run(["pwsh", "-NoProfile", "-File", str(root / "tests/mcp_observe.ps1"),
        "-SelectionJson", selection], cwd=root, capture_output=True, text=True, timeout=timeout)
    log("[OBSERVER] " + completed.stdout)
    if completed.returncode:
        raise RuntimeError(f"Memory observation failed: {completed.stdout} {completed.stderr}")
    result = json.loads(completed.stdout)
    if not result["complete"] or len(result["documents"]) != 4:
        raise RuntimeError("Live observation did not reuse its common parent and recheck generation.")
    return result
