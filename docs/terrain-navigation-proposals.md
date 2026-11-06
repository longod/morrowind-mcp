# Terrain Navigation Proposals

This document is non-normative. It records possible extensions and alternatives that are not implemented or guaranteed by the current [Terrain Grid Specification](terrain-grid.md).

## Open Decisions and Follow-Up Work

This section tracks work identified during implementation review. A listed item does not change the current terrain-grid contract. When a decision is made, update [Terrain Grid Specification](terrain-grid.md), implementation, and focused tests together.

### Decisions Required Before Implementation

| ID | Decision required | Current state | Evidence needed to decide | Completion condition |
|---|---|---|---|---|
| TD-01 | Define the route-provider policy between pathgrid and terrain grid. | Explicit experimental terrain selection now supports completed neighboring exterior grids and exterior door candidates without pathgrid fallback. The default remains pathgrid; automatic selection and interior fusion remain deferred. | Representative destinations and a contract for automatic selection/fusion. | Any future automatic-provider contract is normative and tested. |
| TD-02 | Define active-cell boundary traversal. | Implemented for completed neighboring exterior grids, with optional inactive numeric retention, duplicate cardinal seams, pending/unavailable handling and request-wide search limits. See [specification](terrain-grid.md#grid-model). This does not discover or load unknown terrain. | Fixed physical cross-cell acceptance and inactive-ON evidence remain required; UnitWind covers boundary and lifecycle rules. | Runtime evidence establishes physical traversal and actual inactive residence, not just candidate reachability. |
| TD-03 | Define the final quality gate and default interval. | `128` is provisional from height-only comparison. | An independent land-root ray reference, fixed route pairs, and thresholds for error, reachability, route length, and frame cost. | The quality command reports agreed metrics and the accepted interval is recorded as normative. |
| TD-04 | Define persistent-obstacle policy for stateful references. | Static and unattributed ray hits become learned blocked edges. A closed local door was observed through open and close activation without any exposed action flags. | Runtime captures for additional doors, activators, moving platforms, and actors across state changes. | Classification and invalidation rules prevent stateful obstacles from being permanently learned as static. |

### Implementation and Validation Follow-Up

| ID | Work | Current limitation | Acceptance check |
|---|---|---|---|
| TF-01 | Replace the temporary 64-unit grid reference with independent downward land-root ray samples. | The 64-unit result self-compares to zero height error. | Measurements include between-vertex samples and produce non-self-referential metrics for all three resolutions. |
| TF-02 | Add route-quality metrics after TD-03 defines their corpus and thresholds. | Normal angular error, slope disagreement, climb false-pass/false-block, components, reachability, path length, and direction changes are not reported. | The debug comparison returns each approved metric for the fixed scene and route pairs. |
| TF-03 | Add detailed non-moving route diagnostics. | `mw-route-fetch` queries terrain candidates and navigation state reports the selected source, but obstacle-validated queries, reroutes, ray count, elapsed time, and hit classifications have no public per-route diagnostic. | A debug-only operation reports these measurements without moving the player. |
| TF-04 | Measure and remove fallback player dimensions. | Ray validation uses hard-coded bounds only when `tes3.mobilePlayer` is unavailable. | Runtime probe confirms normal values; fallback values have a documented source or are replaced by a conservative no-query result. |
| TF-06 | Confirm the checkerboard quad diagonal rule outside the Pelagiad scene. | The rule is verified exhaustively on one cell and, at construction, only against the leading triangles of each land patch. A landscape that conforms in the verified triangles but deviates elsewhere is not detected. | Representative cells from other regions report a full `terrain:ProbeLandGridAlignment` match, or the construction verification budget is raised to cover the observed deviation. |
| TF-07 | Decide whether incremental height-source construction is still needed. | Construction runs in one frame step. Heightfield sampling reduced it to 4-7 milliseconds, but that remains above the per-frame budget. | Either the measured step fits the budget across representative cells, or construction is split across frames with the same completion contract. |

## Staged Terrain Development

The initial experimental integration is implemented in [Terrain Grid Specification](terrain-grid.md#experimental-tool-integration). Further work should establish terrain-only navigation independently of authored pathgrids before comparing or merging providers. Outdoor pathgrids do not cover every destination, so their presence should not be a prerequisite for validating terrain routing.

Proposed next stages are:

1. The resolution-dependent absolute-rise cap is removed for continuous LAND; sampled normals and segment slope remain required (see [current policy](terrain-grid.md#grid-model)). Matching 26.565-degree ramps at 64/128/256 intervals and a duplicate-seam ramp have focused bidirectional coverage. Actual step/discontinuity detection and endpoint attachment remain separate future work: endpoint heights alone do not identify a vertical step, and a nearest sample does not guarantee a safe direct attachment from/to the actual player or door.
2. Completed neighboring grid connectivity and optional inactive retention are implemented. Continue fixed physical boundary/retention acceptance; same-cell success alone does not establish outdoor travel across cells.
3. Measure route reachability, false-pass/false-block rates, length, physical arrival, and frame cost on fixed representative scenes before finalizing resolution. A 64-unit self-reference does not replace independent land sampling.
4. Introduce obstacle-aware candidate validation and bounded replanning only after its reliability is measured. Consider validated string pulling before replacing eight-neighbor A* with an any-angle algorithm.
5. Evaluate automatic provider selection and mixed routes after terrain-only behavior is useful and independently testable.

These are not blanket runtime acceptance claims. Both providers now have request-local bounded synchronous search and batched door discovery; generation budgets remain separate. Resumable/asynchronous search and richer obstacle diagnostics remain follow-up work.

## NEXT TASK: Wading and Swimming Policy

This remains a separate bounded movement-policy task, **not implemented by the terrain0000 suites or the continuous-LAND rise-cap fix**. The user observes that Morrowind permits walking through shallow water and swimming through deep water, and considers water a likely explanation for the disconnected `initial0000` walking component. This is a plausible user-observed explanation, not instrumented proof of which edges caused those failures. Neither the old results nor the pre-fix Addamasartus `no_path` prove physical unreachability or an incorrect A* search; the [measured terrain0000 cut](server-integration-testing.md#terrain0000-addamasartus-failure-diagnosis) instead identified rise-cap rejections at the goal.

The current walking grid excludes **any submerged terrain**, including shallow ground below the cell water level. It does not distinguish wading from swimming. Before changing that contract:

1. Measure depth from `cell.waterLevel - terrainHeight`, respecting whether the cell has water, and independently observe when the engine changes from grounded walking to swimming. No depth threshold has been measured or selected.
2. Define permitted locomotion from player state, collision dimensions and abilities, including swimming availability, water-walking effects and relevant fatigue/breathing constraints. Decide whether callers may prohibit water or swimming. Do not silently reinterpret the existing walking-only request.
3. Model land-to-shallow-water-to-deep-water connectivity, entry and exit, shoreline sampling and exterior seams. Distinguish terrain support height from the swimming movement surface; enabling water nodes alone cannot produce valid navigation while the controller is still a walking controller.
4. Define traversal costs, bounded search/movement limits, failure reasons and cleanup for mode changes. Preserve obstacle, normal/segment slope and provider boundaries unless separately authorized; do not make water a cheap shortcut without a tested movement policy. Reserved `maxClimb` metadata is not an implemented discrete-step policy.
5. Add independent runtime saves for dry land, shallow wading, deep swimming, both shoreline directions and a water-spanning exterior boundary, with observed depth/state and actual arrival evidence. Keep `initial0000` historical negatives and `terrain0000` fixed entrance fixtures unchanged; do not choose replacement reachable endpoints to make them pass.

Completion requires agreed depth/state rules, matching planner and controller behavior, focused boundary regressions and physical runtime proof. This documentation task does not enable swimming, water nodes, automatic provider fallback or new navigation diagnostics.

## Remote Exterior Travel

Completed resident exterior grids are now searchable across the active-area boundary when retention is enabled. Unknown or discarded grids remain unavailable. A future coarse/hierarchical graph could plan toward the next known frontier and replan after activation, but must not claim detailed passability for unobserved cells. Async/resumable jobs, hierarchical search and partial-route publication are not implemented; measure worst-case expansions, memory and elapsed time before selecting them.

## Pathgrid Integration

Pathgrids may provide preferred corridors, authored links, and teleport-door topology. Terrain grids may provide destination coverage and alternatives. Future integration could merge both into one hierarchical graph or compare route costs from independent providers.

### Comparable Route Costs

Do not compare provider-internal `cost` values directly. Although both current searches include horizontal and elevation terms, their movement policies, sampling density, endpoint attachment, and obstacle-validation status differ. Sparse authored edges can omit intermediate terrain variation; terrain excludes water rather than modeling swimming costs.

A future comparison should first require routes to satisfy the same movement/support conditions, then evaluate the complete routes, including actual-position attachments, using a common metric at comparable spatial precision. Possible metrics are route length plus weighted cumulative ascent/descent, or calibrated expected travel time plus failure-recovery time. These are alternatives, not selected weights or probabilities. Do not assign arbitrary source-based bonuses or treat obstacle penetration as merely an expensive edge. If the current route remains valid, a switching threshold could avoid repeated provider changes for insignificant improvements.

### Mixed Graphs

One possible implementation joins pathgrid nodes or split edge locations to nearby terrain samples through validated cross-links, then runs a shared search. This permits routes to switch sources more than once rather than splicing only two independently optimal paths. Terrain neighbors should remain implicit rather than copying all samples and edges into per-node tables.

Distance alone is insufficient to create cross-links. A bridge deck and ground beneath it must retain distinct supporting surfaces; projecting bridge waypoints onto landscape can invent an impossible route. Active-cell boundary availability and lifecycle also need an explicit contract.

A union graph can find a route no worse than either constituent route only when those routes remain represented with the same costs and the search/heuristic is correct. Optimality is limited to that represented graph, not the physical world's shortest or fastest route. A grid-specific octile heuristic is not automatically valid for arbitrary authored links; teleports also invalidate naive world-distance lower bounds. No merged graph is implemented or committed by the explicit route-source selector.

## Travel Nodes

`mw-route-fetch` selects travel discovery by `route_source`, including queries without a destination. Both providers report walk-reachable teleport doors with reference ID, position, destination marker, relation and geometric walking distance. Terrain uses only exterior-to-exterior primitive observations and its own numeric graph; it does not depend on pathgrid coverage. Both providers prioritize walking and return candidates rather than selecting or activating a door. See [search and incomplete semantics](terrain-grid.md#request-search-budget).

Future travel nodes may include NPC travel services. Those services can require dialogue, payment, and time passage, so route tools must continue to report them as candidates rather than using them automatically.

Door action flags are exposed as raw names when set. In `door0000.ess`, no door action flag was observed before, during, or after one open and one close activation, so absent flags do not indicate an open or closed state.

## Storage Optimization

Optional in-memory inactive retention is implemented with ordinary Lua flat arrays and no capacity limit. FFI/packed heights, flags and edge masks remain deferred until profiling establishes their benefit and representation constraints. The storage interface isolates that future change.

Disk persistence, lazy loading, capacity/LRU eviction and cache invalidation are not implemented. Future designs must define schema/resolution versioning and invalidation against the effective plugin load order/landscape overrides, rather than assuming saved coordinates alone establish freshness. No silent capacity eviction or process-memory safety guarantee is implied by today's opt-in retention.

Reactivation currently reuses completed heights, flags and learned blocked directions; only existing door observation refresh runs. A future policy must refresh dynamic observations and learned exclusions separately from deciding whether static terrain requires rebuilding. Add changed-door/landscape/reactivation fixtures before choosing TTLs or resets. Runtime retention changes must continue to release references without forced GC.

The land height grid read during heightfield construction is a second candidate for the same treatment. It is a dense 65 by 65 array of elevations with no per-sample tables, so a packed representation would remove its remaining allocation without changing the sampler contract.

## Static Collision

Static-obstacle handling need not wait for a complete dynamic-avoidance system, but pre-baking every obstacle into terrain is not required. A proposed progression is to validate candidate-route edges, retain exclusions for that query only, and later cache genuinely fixed obstacles with an invalidation policy. Blocked edges can represent a wall between two otherwise walkable samples without declaring both samples unusable. This query-local policy is not yet implemented; the existing default validated manager query learns grid edges, while experimental terrain navigation bypasses it.

Keep base terrain height/slope/water separate from reusable static constraints and transient obstacles. Actors, doors, moving objects, and unattributed hits must not become permanently fixed merely because movement stalled or the same ray hit repeatedly occurred. The current classifier's `static` label means it was not identified as an actor/mobile reference, not that immobility has been proven. Scene-graph geometry and actual player collision can disagree. Initial experimental movement uses the existing finite no-progress stop; temporary waiting, obstacle-driven retries, and local dynamic avoidance remain future work.

Possible improvements beyond route-time multiple rays:

- Extract collision triangles from runtime collision groups or object collision roots.
- Bucket triangles spatially by terrain tile or grid cell.
- Rasterize occupancy and head clearance into the grid.
- Dilate blocked space by the actor radius or calculate a distance field.
- Refine only cells near obstacles with an adaptive grid.
- Layer temporary actor and moving-prop obstacles over immutable static occupancy.

## Bridges and Multiple Floors

A single-height terrain grid cannot represent a bridge deck and terrain below at the same horizontal coordinate. Candidate approaches are:

- Multi-span columns with vertical clearance and climb-qualified links.
- A separate static-surface layer generated from upward-facing collision triangles.
- Authored pathgrid or discovered off-mesh links between terrain and deck layers.
- A local polygon navmesh around bridges, stairs, docks, and other multi-level structures.

## Other Route Representations

- Probabilistic roadmaps for sparse collision-aware local planning.
- Visibility graphs when reliable obstacle contours exist.
- Learned breadcrumb graphs from successfully traversed routes.
- Local navmeshes only where terrain-grid assumptions fail.

## Exact Collision Queries

A capsule cast or swept box matching the player's collision volume would be preferable to multiple rays. MWSE currently exposes scene-graph ray picking but no public shape sweep. A future native or newly exposed API could replace the approximation behind the obstacle-query interface.
