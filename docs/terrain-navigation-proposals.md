# Terrain Navigation Proposals

This document is non-normative. It records possible extensions and alternatives that are not implemented or guaranteed by the current [Terrain Grid Specification](terrain-grid.md).

## Open Decisions and Follow-Up Work

This section tracks work identified during implementation review. A listed item does not change the current terrain-grid contract. When a decision is made, update [Terrain Grid Specification](terrain-grid.md), implementation, and focused tests together.

### Decisions Required Before Implementation

| ID | Decision required | Current state | Evidence needed to decide | Completion condition |
|---|---|---|---|---|
| TD-01 | Define the route-provider policy between pathgrid and terrain grid. | Partially resolved: explicit experimental `route_source=terrain` supports same-cell navigation without fallback; the default is still pathgrid. Automatic selection and fusion remain undecided. | Representative destinations with missing, disconnected, and complete pathgrids; expected automatic-provider and fallback behavior for each. | Any automatic selection, fallback, or fusion contract is normative and covered by server tests. |
| TD-02 | Define active-cell boundary traversal. | Terrain queries reject start and destination locators in different cells. Remote-cell planning is out of scope. | Boundary-crossing route examples, active-cell activation timing, and a rule for unavailable neighbor grids. | The manager can return an ordered multi-cell route or an explicit boundary handoff result, with UnitWind coverage. |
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

1. Improve endpoint attachment and separate continuous-slope limits from discrete step limits. A nearest sample is not necessarily reachable, and the current climb rule depends on resolution.
2. Connect completed active-cell grids at validated boundaries, with explicit pending/unavailable handling and invalidation when a cell is released. Same-cell success does not establish outdoor travel across cells.
3. Measure route reachability, false-pass/false-block rates, length, physical arrival, and frame cost on fixed representative scenes before finalizing resolution. A 64-unit self-reference does not replace independent land sampling.
4. Introduce obstacle-aware candidate validation and bounded replanning only after its reliability is measured. Consider validated string pulling before replacing eight-neighbor A* with an any-angle algorithm.
5. Evaluate automatic provider selection and mixed routes after terrain-only behavior is useful and independently testable.

These are follow-up stages, not capabilities or acceptance claims of the initial integration. Search/validation time budgets and richer route diagnostics also remain open; the builder's frame budget does not bound A* query work.

## Remote Exterior Travel

Use exterior cells as a coarse grid graph outside the active area. Plan to the next active-area boundary, use terrain navigation locally, and replan after cell activation. The coarse graph must not claim detailed terrain passability for unloaded cells.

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

`mw-route-fetch` reports travel nodes that are reachable through walk-only pathgrid edges without moving the player. Current nodes are teleport doors and include a reference ID, position, destination cell, destination marker, and walk distance. Pathgrid navigation returns candidates when the requested destination has no walk-only route, but does not select or activate one. An explicit terrain navigation failure does not query pathgrid travel nodes.

Future travel nodes may include NPC travel services. Those services can require dialogue, payment, and time passage, so route tools must continue to report them as candidates rather than using them automatically.

Door action flags are exposed as raw names when set. In `door0000.ess`, no door action flag was observed before, during, or after one open and one close activation, so absent flags do not indicate an open or closed state.

## Storage Optimization

Replace Lua flat arrays with LuaJIT FFI arrays after profiling. The storage interface is intended to isolate allocation, indexing, and release details. Packed heights, flags, and edge masks may make broader caching feasible, but inactive-cell caching remains outside the initial implementation.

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
