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
| TD-04 | Define persistent-obstacle policy for stateful references. | Runtime terrain tools no longer learn blocked edges from ray hits; the legacy ray validator remains only behind `validateObstacles`. The demand-baked layer collects statics, activators and containers (including collidable flora), not doors, lights or actors. A closed local door was observed through open and close activation without any exposed action flags. | Runtime captures for additional doors, activators, moving platforms, and actors across state changes. | Classification and invalidation rules prevent stateful obstacles from being permanently learned as static. |

### Implementation and Validation Follow-Up

| ID | Work | Current limitation | Acceptance check |
|---|---|---|---|
| TF-01 | Replace the temporary 64-unit grid reference with independent downward land-root ray samples. | The 64-unit result self-compares to zero height error. | Measurements include between-vertex samples and produce non-self-referential metrics for all three resolutions. |
| TF-02 | Add route-quality metrics after TD-03 defines their corpus and thresholds. | Normal angular error, slope disagreement, climb false-pass/false-block, components, reachability, path length, and direction changes are not reported. | The debug comparison returns each approved metric for the fixed scene and route pairs. |
| TF-03 | Add detailed non-moving route diagnostics. | `mw-route-fetch mode=navigation` reports planner diagnostics (stages, searches, expansions, blocked edges, support patches) and `terrain:GetGridStatus` reports bounded obstacle tiles. Route mode still returns obstacle-free LAND candidates with no per-route obstacle validation. | A non-moving query reports obstacle-validated route diagnostics without moving the player. |
| TF-04 | Measure and remove fallback player dimensions. | Obstacle planning rejects unavailable or nonpositive live dimensions. Only the legacy ray validator, unused by runtime tools, still falls back to hard-coded bounds. | The legacy fallback is removed or documented with a measured source. |
| TF-06 | Confirm the checkerboard quad diagonal rule outside the Pelagiad scene. | The rule is verified exhaustively on one cell and, at construction, only against the leading triangles of each land patch. A landscape that conforms in the verified triangles but deviates elsewhere is not detected. | Representative cells from other regions report a full `terrain:ProbeLandGridAlignment` match, or the construction verification budget is raised to cover the observed deviation. |
| TF-07 | Decide whether incremental height-source construction is still needed. | Construction runs in one frame step. Heightfield sampling reduced it to 4-7 milliseconds, but that remains above the per-frame budget. | Either the measured step fits the budget across representative cells, or construction is split across frames with the same completion contract. |

## Staged Terrain Development

The initial experimental integration is implemented in [Terrain Grid Specification](terrain-grid.md#experimental-tool-integration). Further work should establish terrain-only navigation independently of authored pathgrids before comparing or merging providers. Outdoor pathgrids do not cover every destination, so their presence should not be a prerequisite for validating terrain routing.

Proposed next stages are:

1. The resolution-dependent absolute-rise cap is removed for continuous LAND; sampled normals and segment slope remain required (see [current policy](terrain-grid.md#grid-model)). Matching 26.565-degree ramps at 64/128/256 intervals and a duplicate-seam ramp have focused bidirectional coverage. Actual step/discontinuity detection and endpoint attachment remain separate future work: endpoint heights alone do not identify a vertical step, and a nearest sample does not guarantee a safe direct attachment from/to the actual player or door.
2. Completed neighboring grid connectivity and optional inactive retention are implemented. Continue fixed physical boundary/retention acceptance; same-cell success alone does not establish outdoor travel across cells.
3. Measure route reachability, false-pass/false-block rates, length, physical arrival, and frame cost on fixed representative scenes before finalizing resolution. A 64-unit self-reference does not replace independent land sampling.
4. Obstacle-aware validation and bounded replanning are implemented as demand-baked static obstacles with LAND-first local support search. Consider validated string pulling before replacing eight-neighbor A* with an any-angle algorithm.
5. Evaluate automatic provider selection and mixed routes after terrain-only behavior is useful and independently testable.

These are not blanket runtime acceptance claims. Ordinary provider requests retain bounded synchronous search and batched door discovery. Terrain navigation now has a separately bounded, frame-resumable planning adapter and demand obstacle baking; general asynchronous discovery and richer postmortem diagnostics remain follow-up work.

## NEXT TASK: Wading and Swimming Policy

This remains a separate bounded movement-policy task, **not implemented by the terrain0000 suites or the continuous-LAND rise-cap fix**. The user observes that Morrowind permits walking through shallow water and swimming through deep water, and considers water a likely explanation for the disconnected `initial0000` walking component. This is a plausible user-observed explanation, not instrumented proof of which edges caused those failures. Neither the old results nor the pre-fix Addamasartus `no_path` prove physical unreachability or an incorrect A* search; the [measured terrain0000 cut](server-integration-testing.md#terrain0000-addamasartus-failure-diagnosis) instead identified rise-cap rejections at the goal.

The current walking grid excludes **any submerged terrain**, including shallow ground below the cell water level. It does not distinguish wading from swimming. Before changing that contract:

1. Measure depth from `cell.waterLevel - terrainHeight`, respecting whether the cell has water, and independently observe when the engine changes from grounded walking to swimming. No depth threshold has been measured or selected.
2. Define permitted locomotion from player state, collision dimensions and abilities, including swimming availability, water-walking effects and relevant fatigue/breathing constraints. Decide whether callers may prohibit water or swimming. Do not silently reinterpret the existing walking-only request.
3. Model land-to-shallow-water-to-deep-water connectivity, entry and exit, shoreline sampling and exterior seams. Distinguish terrain support height from the swimming movement surface; enabling water nodes alone cannot produce valid navigation while the controller is still a walking controller.
4. Define traversal costs, bounded search/movement limits, failure reasons and cleanup for mode changes. Preserve obstacle, normal/segment slope and provider boundaries unless separately authorized; do not make water a cheap shortcut without a tested movement policy. `maxClimb` is used only as the static-support step limit; the LAND grid has no discrete-step policy.
5. Add independent runtime saves for dry land, shallow wading, deep swimming, both shoreline directions and a water-spanning exterior boundary, with observed depth/state and actual arrival evidence. Keep `initial0000` historical negatives and `terrain0000` fixed entrance fixtures unchanged; do not choose replacement reachable endpoints to make them pass.

Completion requires agreed depth/state rules, matching planner and controller behavior, focused boundary regressions and physical runtime proof. This documentation task does not enable swimming, water nodes, automatic provider fallback or new navigation diagnostics.

## Remote Exterior Travel

Completed resident exterior grids are now searchable across the active-area boundary when retention is enabled. Unknown or discarded grids remain unavailable. A future coarse/hierarchical graph could plan toward the next known frontier and replan after activation, but must not claim detailed passability for unobserved cells. Terrain navigation planning is already frame-resumable; hierarchical search and partial-route publication are not implemented (see the [implementation plan](#implementation-plan-partial-routes-clearance-cost-scoped-invalidation)). Measure worst-case expansions, memory and elapsed time before selecting a hierarchy.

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

Demand-driven tile baking, independent geometry/service/route modules, in-memory numeric reuse, LAND-first local support search and MCM visualization are implemented in the [current specification](terrain-grid.md#demand-baked-static-obstacles). The fixed Addamasartus gate has passed physically; see [layered acceptance](server-integration-testing.md#land-first-layered-acceptance). The older optional ray validator remains distinct from this layer and is unused by runtime tools.

### Future Prebaking and Persistent Cache

These are proposals, not current runtime behavior. Keep the existing consumer-neutral tile and segment request API; a future prebaker should submit spatial demands and priorities without depending on a navigator, destination, input controller or navigation ID. Idle/full-cell completion must compete under explicit frame/work/memory limits, yield to active route demands and stop on source invalidation. Do not silently schedule it merely because visualization is enabled.

The current arrival-region API is deliberately separate from the fixed engine-body bake profile. Do not add activation range, target identity, per-request clearance or arrival radius to persistent tile identity. If adjustable clearance is later justified, choose bounded profile variants or a separate exact-query layer rather than evicting every tile for each request. Thick/stateful doors and target-surface-based distance remain future work; an origin-centered disc cannot guarantee approach to arbitrary large shapes without a caller-appropriate radius.

Disk persistence needs a schema and validation manifest covering cell coordinates, grid origin/resolution, algorithm/tolerance version, agent dimensions/margin, effective plugin/load order, landscape overrides and loose/BSA mesh fingerprints. Define whether partial tiles can be stored, how validity masks are reconstructed, atomic writes, corruption/stale-data handling, byte limits/eviction and incremental read/decode/write work. Never serialize engine userdata or safe handles. Reusing an old file must not classify an unobserved or changed cell as clear. Neither disk I/O nor manifest hashing may become a new unbounded first-frame pause.

Scoped invalidation (Phase 3 of the implementation plan) drops a deactivated cell's records and tiles. Retaining them would avoid rebakes when the player crosses back and forth and would seed a persistent cache, but changes made while a cell is inactive cannot be observed, reactivation would need revalidation, and memory needs a bound. Decide retention together with this cache work.

### Support Surfaces and False Blocks

An experimental local multi-height static-support search is implemented in the [specification](terrain-grid.md#experimental-local-static-supports) and runs only on spans that LAND+obstacle routing cannot verify. The fixed cave gate passed, but its route ended on LAND standing points without static support nodes. This is not general bridge, stair or multi-floor acceptance, and walking on a static surface still needs a runtime fixture. Preserve the fixed cave endpoint and measure actual locomotion before claiming a mesh is usable support. Do not ignore a whole collider merely because it contains a travel node.

The support adapter now measures footprint contact geometry and rejects covered layers, with a four-unit ground margin and unchanged live body dimensions. Engine-equivalent contact/step behavior is still unproven on the fixed route. In particular, the conservative footprint requirement does not establish unsupported drops up to the provisional `maxDrop=133`. Falling-damage policy, true drop trajectories and unsupported non-triangle geometry remain separate work. Do not shrink the actor or remove collision checks to obtain a pass.

### Detour Versus Climb Cost

The [LAND-first layering](terrain-grid.md#land-first-layering) always prefers a verified LAND detour and escalates to support search only where LAND+obstacle routing fails. A long LAND detour can therefore be chosen where a short static crossing exists. A future change may compare a bounded local support crossing against the LAND detour using a common cost, but it must keep support search local and must not reintroduce whole-route support search.

### Partial Routes After Support Acceptance

The fixed cave gate has passed, so this stage is scheduled as Phase 1 of the [implementation plan](#implementation-plan-partial-routes-clearance-cost-scoped-invalidation). The ordinary `navigate` action must continue to require a complete verified route; the read-only route-fetch poll must not start a bake or movement. Reusing a planned route for a later `navigate` call is future work; until then a later call replans with warm tile and support caches.

Only a contiguous verified path from the actual start, with valid support, complete body clearance and a safe stopping point, can be published. Bind it to geometry generation and actor profile. Availability of a partial path is separate from original `search_complete`/`no_path`/`search_limit`: a bounded or unknown query does not prove physical unreachability, and reaching a partial endpoint must never report final destination completion. Rank usable stopping points by verified progress, not simply Euclidean proximity across walls. Report the stopping position, remaining distance, verification scope and unresolved frontier. Partial movement remains a further explicit opt-in, not an automatic fallback or door activation.

Keep base terrain height/slope/water separate from reusable static constraints and transient obstacles. Actors, doors, moving objects, and unattributed hits must not become permanently fixed merely because movement stalled or the same ray hit repeatedly occurred. The current classifier's `static` label means it was not identified as an actor/mobile reference, not that immobility has been proven. Scene-graph geometry and actual player collision can disagree. Initial experimental movement uses the existing finite no-progress stop; temporary waiting, obstacle-driven retries, and local dynamic avoidance remain future work.

Collision representation status:

- Implemented: collision-root triangles per static/activator/container, spatial triangle buckets for support search, and 32-unit refinement near statics in the local support graph.
- Implemented (Phase 2): a clearance margin that marks near-obstacle samples and edges as `tight` and raises their cost.
- Not implemented: rasterized occupancy/head clearance in the LAND grid, a distance field, collision for doors and lights, and a temporary actor/moving-prop layer over static occupancy.

## Implementation Plan: Partial Routes, Clearance Cost, Scoped Invalidation

Phases run in order. Each phase updates [Terrain Grid Specification](terrain-grid.md) and this plan's status when it lands. Every phase ends with full UnitWind (`-VerifyRuntimeAfterTests`), `tests/server_test.ps1`, the Python runner unit tests and `git diff --check`.

| Phase | Status |
|---|---|
| 1. Partial routes | Implemented; `terrain-partial` plan and move cases pass |
| 2. Clearance cost (`tight`) | Implemented; margin fixed at 12 after calibration |
| 3. Scoped invalidation | Implemented; zero restarts on the Addamasartus crossing |

Out of scope: reusing a planned route in a later `navigate`, retaining deactivated-cell data (decide with [persistent cache](#future-prebaking-and-persistent-cache)), detour-versus-climb cost, and moving obstacles.

### Phase 1: Partial Routes

Contract:

- `mw-route-navigate action=plan` (terrain only, coordinates required) plans without input and ends with status `planned`.
- `mw-route-navigate action=navigate allow_partial=true` (terrain only, default `false`) moves along a partial route when the complete route fails, and ends with status `partial`. Its `reason` keeps the planner's failure reason. It never reports `completed` and never activates a target.
- `allow_partial` is rejected with `plan`, `cancel_navigation` or `pathgrid`. Ordinary `navigate` is unchanged.
- `mw-route-fetch mode=navigation` exposes `route`: `kind` (`complete`/`partial`), `waypoints` (at most 512, strided), `stop_position`, `remaining_line_distance`, `remaining_distance_xy`, `verification_scope`, `frontier`, `generation` and `body_profile`.

Design:

- `supports/route.lua` keeps the closest verified predecessor chain (`self.best`) as a bounded partial path on failure. It runs no extra search.
- `layered_route.lua` assembles a partial route only after `support_scope_exhausted`, `search_limit` or `obstacle_limit`; never after `obstacle_invalidated` or `terrain_*`. Candidates are (a) the verified prefix of the baked obstacle-free LAND line from the actual start, and (b) a failed support patch's best chain joined to a verified LAND route to its entry, using at most one extra bounded LAND search. When partial routes are requested, the support patch receives 10% less work and wall time (`partialReserveFraction`) so that this LAND search can still run after a cold, exhausted patch. Candidates rank by remaining distance along the LAND line, then by horizontal distance; both are reported. The LAND line passes through statics, so this ranking can still favor a point behind a rock.
- `navigator.lua` handles `plan` and `allow_partial`, keeps them across restarts and exposes `route`. The arrival-radius gate is not applied to a partial endpoint.
- `server/http_server.lua` threads `action`/`allow_partial`; tool schemas, validation and `FEATURES.md` are updated.

Tests: UnitWind for support/layered partial assembly, eligibility, ranking and budgets, plus navigator plan/partial terminals. Python typed contract negatives and a new partial-route suite. Its fixed unreachable destination, such as a large roof in the `terrain0000` start area with a small radius, is chosen after `plan` exists and must return the same partial route three times.

### Phase 2: Clearance Cost

- `parameters.lua` adds `clearanceMargin` (initially 12, about the extra half-diagonal of the 29.28-unit square body) and `tightCostMultiplier` (initially 2).
- `geometry.CheckClearance` tests the body widened horizontally by the margin and, only for a triangle that the widened body hits, the exact body, in one pass. It returns `clear`, `tight`, `blocked` or `unknown`. An unverifiable source that only the widened body reaches leaves the result `tight`, not `unknown`.
- The obstacle service stores `tight=4` for samples, edges and segments; the margin is part of profile identity. Every check that currently means usable by comparing with `clear` must also accept `tight`.
- Terrain A* gains an `edgeCost` multiplier hook, including partial goal edges. Unbaked samples cost as clear during a search, so an obstacle route whose baked result contains tight edges that were unknown at search time searches once more while its search budget lasts. Support `Clear`/`Standing`/`Connect` report tight sweeps and the support graph multiplies their cost. Tight edges draw orange.
- Diagnostics add cross-track error (max and p95, from a 1-unit histogram), the nearest obstacle record and nearby unmodeled door/light/actor references on `no_progress` (`stall_obstacle`), and tight edges/length on the final route.
- Calibration used a temporary debug-only `terrain:SetClearanceMargin` override, since removed. The stall it was meant to remove came from an unmodeled container (`flora_bc_fern_01`), so containers are now collected. After that fix and Phase 3, margins 0 and 12 were both snag-free on Addamasartus and Draren Thiralas. The user chose 12 to keep the cost active, and two runs of each suite confirmed it. Measurements are in [server integration testing](server-integration-testing.md#clearance-margin-calibration).

### Phase 3: Scoped Invalidation

- `geometry.CollectCell(cell)` collects one cell resumably; `geometry.CollectReference` builds one record.
- The service keeps full `Clear` for `loaded` and profile changes. Other events queue scoped updates, which `Step` applies before tile work, after the engine has finished the change. `cellActivated` collects and appends that cell's records and coverage. `cellDeactivated` drops that cell's records and tiles. Collected-type reference events and `activate` on a collected target refresh one record; reference events raised by a cell load or unload are superseded by that cell's update. Before the first collection completes, events only restart it. Only tiles, segments and support indexes overlapping changed bounds (padded by interval, half-width and margin) are invalidated (state `invalidated`), the bounded change log advances `revision`, and `onInvalidated(bounds)` is emitted.
- Planners replan only when a job they required was invalidated; support search fails only when its scope overlaps. The navigator restarts movement only when the change overlaps the remaining route; settle-before-replan stays. Partial-route validity uses the same dependency rule. Lost change history counts as overlapping. A finished plan is published only after queued updates are applied, and replans if a change since the attempt began overlaps it, so retained layered pieces cannot be published stale.
- Acceptance: the Addamasartus crossing records zero restarts across its cell transition. Whether script enable/disable always raises reference events remains unverified; scoped invalidation relies on the same events as before, and `activate` on a non-collected target (for example a door) no longer invalidates anything.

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

A capsule cast or swept box matching the engine's own actor collision would be preferable to the current approximation. MWSE exposes scene-graph ray picking but no public shape sweep, so the obstacle layer tests copied collision-root triangles against a swept axis-aligned body box in Lua. A future native or newly exposed API could replace that approximation behind the obstacle-query interface.
