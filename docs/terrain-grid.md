# Terrain Grid Specification

This document defines the normative contract for terrain-grid navigation. Statements in [Terrain Navigation Proposals](terrain-navigation-proposals.md) are non-normative until moved here by an implementation decision.

## Purpose

Terrain-grid navigation provides walking candidates through active exterior cells, including cells whose pathgrid is absent or does not cover the requested destination. It complements the existing pathgrid graph through an explicit experimental opt-in. Automatic selection and merging between the two route sources remain undefined.

Open design decisions and implementation follow-up are tracked in [Terrain Navigation Proposals](terrain-navigation-proposals.md#open-decisions-and-follow-up-work). They are non-normative until an implementation decision moves the resulting contract into this document.

## Scope

- Support walking across completed neighboring exterior grids, including retained inactive grids when enabled.
- Completed inactive grids may be retained by `development.retainInactiveTerrainGrids` (default `false`).
- Do not support interiors, swimming, levitation, jumping, bridges, or overlapping floors initially.
- Use terrain height and normal data without reading terrain texture pixels.
- Support observed exterior-to-exterior teleport doors as explicit travel candidates independently of pathgrid coverage. Never activate them automatically or transit interiors.

## Experimental Tool Integration

`mw-route-navigate` and `mw-route-fetch` accept `route_source` with values `pathgrid` and `terrain`. The default remains `pathgrid`; existing callers retain their previous behavior. The descriptions identify terrain navigation as experimental.

- `mw-route-navigate action=navigate route_source=terrain` searches completed neighboring exterior grids. Coordinate-only destinations select resident data by `floor(x/8192), floor(y/8192)`, including negative coordinates and exact boundaries. Explicit interiors remain unsupported. Unknown cells are not forced to load. There is no pathgrid fallback.
- `mw-route-fetch mode=routes route_source=terrain` uses the same terrain-only search for an optional destination's `destination_walkable` result. This Boolean means a candidate is currently known, not that object obstacles have been checked. Pending, unavailable, and disconnected grids cannot provide a candidate.
- `route_source` selects destination and travel-node queries, including discovery without a destination. Terrain uses primitive exterior-to-exterior door observations and terrain attachments, never pathgrid nodes. Walk-only navigation has priority; a known full route requiring travel returns `requires_travel_activation`, `movement_started=false` and reachable candidates. Directed teleports charge attachment distance rather than world endpoint distance. Activation remains a separate client action.
- Terrain discovery from an explicit interior start returns an empty complete provider result; unsupported navigation still fails with `terrain_unsupported`. Unsupported input is not a search-budget exhaustion.
- Cancellation ignores the selected source. `mw-route-fetch mode=navigation` reports the latest actual attempt, including its `route_source`, regardless of the query's selector.
- Start responses, start failures, and retained navigation state identify `route_source`. Terrain startup distinguishes `terrain_pending`, `terrain_unavailable`, `terrain_unsupported`, `no_path` and `search_limit`. Existing navigation IDs, replacement, cancellation, and load/reset behavior are unchanged.

The navigator copies terrain samples into waypoints without pathgrid edge metadata, removes consecutive seam duplicates, appends the requested destination when it differs from the last kept sample, and follows them using the existing `StartRoute` controller. `route_node_count` counts deduplicated samples, not the appended endpoint. The nearest walkable sample is selected using the existing grid algorithm; proximity does not prove that the attachment from the actual position is physically traversable.

This mode does not perform object-obstacle raycasts, learn blocked edges, or reroute during route search. It calls the manager with the internal option `validateObstacles=false`. Existing learned blocked-edge constraints are still respected if another query previously changed that grid. Disabling route-search validation does not disable terrain height-source fallback rays or the existing navigator's movement-time ray.

The movement loop, menu behavior, Escape cancellation, and input cleanup are reused unchanged. The timer resets after at least 16 horizontal units of movement; five simulated seconds without that progress terminate navigation with `no_progress`. Arrival retains the 48-unit horizontal waypoint criterion. `completed` does not guarantee height, visibility, or interaction range. Terrain waypoints do not enable the pathgrid-edge-specific recovery branch, so walls, rocks, or actors may stop a candidate route. There is no obstacle-driven retry.

## Runtime Feasibility Gate

Before implementing grid generation, the outdoor server test must establish that:

1. Active exterior cells and their `tes3land.sceneNode` are accessible.
2. Land scene roots expose pickable `NiTriShape` terrain surfaces.
3. The experimental collision group can be inspected without crashing the runtime.
4. Root-filtered `tes3.rayTest` calls can distinguish landscape, static-object, and pick-object scene graphs.

If terrain geometry or height cannot be read safely, implementation stops until an alternative source is selected. Ray picking is scene-graph triangle testing, not a swept player collision shape, so any disagreement with movement collision must be recorded. MWSE exposes each triangle's three 0-based indices through `niTriangle.vertices`. Direct height-grid sampling is preferred, with triangle mesh sampling and then downward rays restricted to the cell landscape root retained as fallbacks.

## Height Sampling

A sampler is selected once per cell at construction and returns elevation and the squared upward component of the surface unit normal for a world-space point. Three implementations exist, tried in order:

1. `heightfield`: reads the land record's regular height grid directly. This is the default.
2. `mesh`: precomputes triangle plane coefficients and a spatial bucket index. Used when heightfield preconditions fail, and selectable explicitly for measurement.
3. `ray`: downward `tes3.rayTest` against the cell landscape root. Used only when triangle indices are unavailable.

### Heightfield Preconditions

Heightfield sampling assumes the land record's fixed 65 by 65 grid at 128 game units. Construction rejects the cell and falls back to mesh sampling when any of the following holds:

- A transformed vertex does not land on a grid point within tolerance.
- Two patches disagree on the elevation of a shared grid point.
- The grid is not fully covered.
- A verified quad does not follow the checkerboard diagonal split.
- Triangle indices are unavailable.

Each rejection carries a reason. The manager logs it as a warning with the cell identity so a rejected cell can be investigated. `mw-debug-action` action `terrain:ProbeLandGridAlignment` then reports alignment, coverage, duplicate agreement, diagonal orientation, and the leading violating quad coordinates for that cell.

### Quad Diagonal Rule

Each grid quad is split by one diagonal. The orientation follows the parity of `quadColumn + quadRow`: even parity splits from the lower-left corner to the upper-right corner, odd parity splits the other way. The rule is not assumed. Construction verifies it against the leading triangles of every land patch, and the probe verifies every triangle in the cell.

Because the containing triangle is known, the sampler evaluates that triangle's plane. The resulting normal is the exact face normal rather than a finite-difference approximation, so heightfield and mesh sampling classify walkability identically.

## Module Layout

Terrain navigation lives under `MWSE/mods/morrowind-mcp/navigation/terrain/`:

- `source.lua`: MWSE terrain and collision access, including every height sampling implementation.
- `storage.lua`: replaceable flat-array storage.
- `grid.lua`: cell-local coordinates, traversal rules and a search adapter.
- `search.lua`: lazy multi-cell A*, walk-only candidate trees and reverse reachability.
- `diagnostics.lua`: deferred, bounded failure reachability/frontier summaries, separate from request search work.
- `builder.lua`: resumable generation jobs.
- `manager.lua`: active jobs, resident snapshots, coordinate lookup, travel attachments and lifecycle.
- `parameters.lua`: private terrain-navigation tuning constants.
- `raycast.lua`: candidate-edge validation and hit classification.
- `quality.lua`: resolution and approximation measurements.

## Grid Model

- One grid owns one exterior cell's completed numeric snapshot; activation and residence are distinct.
- Samples are stored in flat arrays; per-sample tables and explicit edge tables are prohibited.
- Neighbor relationships are derived from coordinates when queried.
- Eight-direction movement is allowed, with diagonal corner cutting prohibited.
- Continuous LAND traversal requires walkable sampled normals and a segment slope at most 46 degrees. There is no fixed absolute rise cap between samples. `maxClimb` remains reserved compatibility metadata (default 34), not an active LAND constraint or a detector of actual steps.
- Water classification uses the cell water level. The current walking grid excludes **any submerged terrain**, even shallow ground the game may permit the player to wade across. Wading/swimming depth, abilities and controller transitions are not modeled; see [NEXT TASK: Wading and Swimming Policy](terrain-navigation-proposals.md#next-task-wading-and-swimming-policy). No water policy is enabled by the new integration fixtures.
- Completed grids contain only data needed for route queries. Builder-only data is released.

Node identity is the existing `cellutil.GetIdentityKey(cell)` plus a flat sample index. A numeric grid-coordinate index resolves neighbors and inactive endpoints without reacquiring engine cell userdata. Native tool locator resolution reuses `tes3.getCell({position=...})`; it does not invent or parse cell identity strings. Same-cell goals may detour through neighboring grids.

Cardinal neighboring grids connect only at duplicate, walkable samples with identical XY, equal intervals and heights agreeing within 0.001 units. These links cost zero, not one interval, and cannot perform vertical jumps. Diagonal cells never connect directly at a corner. Local diagonal motion still requires both orthogonal samples and preserves normal/segment slope, water and learned direction restrictions. Raw paths retain per-sample cell identity and incoming transition kind; navigator waypoints are copied numeric positions.

## Request Search Budget

Both providers share `navigation/search_budget.lua`: provisional defaults are 100,000 expansions, 50 milliseconds and a clock check every 128 operations. Limits and a seconds clock are injectable on the search/provider side, not in grid data or MCM. One MCP request shares consumption across nearest scans, walking, full travel classification, candidate attachments, forward/reverse discovery and reroutes. Neighbor work and reconstruction also check the clock. Checks are batched; 50 ms is not a hard real-time frame guarantee and is not the builder frame budget.

Search state is allocated lazily for visited samples, never for every resident world sample. Walking uses an octile lower bound; terrain travel searches use zero heuristic. Pathgrid retains ordinary point-to-point A*. Door discovery uses a shared walk-only shortest-path tree (pathgrid keeps point-to-point for one candidate and no traversal for zero), stopping once its targets settle. Reverse walk-only reachability respects actual edge direction. Weighted route cost remains distinct from reported geometric `walk_distance`; candidate routes are not materialized individually and query results are not cached persistently.

`search_limit` is incomplete, not exhaustive `no_path`, and cannot start movement. `mw-route-fetch` marks incomplete discovery with `search_complete=false` and a reason; unresolved target relations stay `unknown` and unresolved `destination_walkable` is omitted, never coerced to false. Pending terrain endpoints/frontiers are unresolved (`terrain_pending`); unavailable start or destination data reports `terrain_unavailable`. Reverse discovery also reports incomplete `terrain_pending` if a requested marker remains unresolved at a pending frontier; an irrelevant pending frontier does not invalidate already settled marker relations. Complete queries preserve explicit false/true semantics, including exhaustive `no_path`, unsupported terrain and reasonless pathgrid misses. A previously proven `requires_travel_activation` remains valid if only candidate discovery runs out of budget; its `search_complete` is false. `no_path` describes only the completed known graph, not physical unreachability in unobserved terrain.

`terrain:GetGridStatus.last_search` separates request expansions, work, elapsed time, settled cells, considered seam edges and sampled whole-Lua-heap peak delta from resident payload estimates. Heap sampling is not an allocation total or process-memory measurement.

### Deferred Failure Diagnostics

Failed queries retain only the latest bounded query trace. The **next** existing `terrain:GetGridStatus` request builds `last_search.diagnostics`, caches the primitive summary and releases that trace. No postmortem traversal runs inside `FindPath`, before walking/full-route/discovery finish sharing their original wall-clock deadline. Repeated status polls reuse the summary. New searches, grid registration/removal/deactivation, load/clear and release invalidate the trace; early locator failures leave `last_search` absent rather than publishing an older failure. No engine cells, userdata, manager closure, permanent per-sample graph or world snapshot are retained by the trace.

- `last_search.start_position` / `goal_position` copy the actual query coordinates. Diagnostic `start_sample` / `goal_sample` identify the **nearest walkable attachments**, not the player or door: cell identity, flat index, zero-based column/row, XYZ, signed sample-minus-query delta and 3D distance, packed flags, classification, learned mask, water level, interval and slope limit. `max_climb` is retained metadata with `max_climb_applied=false`, not an active constraint. An endpoint without a walkable sample remains absent; `no_search` does not reuse an old attachment. Stored flags explain normal-slope classification; the original numeric surface normal is not retained.
- `reachable_count`, `reachable_cells` (counts and XYZ bounds), `goal_settled` and `closest_reached` describe the original settled set. `frontier` counts first-failing predicates on real local/seam edges toward unsettled samples, separately from `accepted_into_settled`, `accepted_into_unsettled` and `rejected_into_settled`. Out-of-cell local directions are not imaginary rejected edges; actual crossings use cardinal seams. Forward `near_goal` holds the nearest 24 representative rejections, with two more per reason in `by_reason`. These are examples, not an assertion that every rejection causes the target failure.
- Local reasons are `unsampled`, `water`, `normal_slope`, `learned_blocked`, `slope_between_points` and `diagonal_corner`. Current LAND edges never report `climb_height`; older artifacts retain that pre-fix reason. `unavailable` is used for absent endpoint/neighbor samples. Seam reasons distinguish `missing_neighbor`, `pending_neighbor`, `interval_mismatch`, `alignment_index`, `seam_walkability` and `seam_height_gap`. Both sides' available samples retain heights/flags; edges report actual height difference, horizontal distance and allowed height difference (`tan(maxSlopeRadians) * horizontalDistance`, or 0.001 for a seam), learned direction and diagonal side samples. All predicates are the same functions used by live routing.
- `goal_neighbors` reports all eight **incoming** local edges, source reachability, classification, heights and corner guards. `goal_component` is an independent reverse BFS over actual incoming walk/seam edges, not A* or a relaxed graph. Only after that component completes are its incoming rejection examples populated. `start_settled_rejection_counts` and examples marked `connects_start_to_goal_component=true` connect a concrete cut to the original reachable set. `start_settled_overlap=0` alone is not a physical-world impossibility proof. Completion is scoped to the resident graph; `pending_boundary` reports unfinished neighboring grids.
- Bounds: at most 32,768 retained settled samples, 8,192 reverse-component samples, 16 reported cells per set (`cells_truncated` separately), 24 nearest edges per frontier and two forward examples per reason; goal neighbors always have eight entries. A separate private 250 ms budget checks every 128 operations. It is batched, not a hard real-time deadline; bounded sorting and JSON encoding are not preempted. `duration_milliseconds`, `samples_examined`, `operations`, `state` and `truncated` belong only to diagnostics. `trace_limit`, `reverse_sample_limit`, `diagnostic_limit`, `no_search` and `invalidated` never alter the original `reason`, expansions, elapsed time or search budget. A truncated postmortem is not a complete cut proof.

Each built failure emits one concise INFO summary; details remain in the existing debug action response regardless of logger level. No extra MCM settings, tools, resources, screenshots or movement are needed. The entrance suite already saves the entire status after each route query; client latency and original server last-search time are not overwritten by diagnostic duration. See the [measured terrain0000 Addamasartus cut](server-integration-testing.md#terrain0000-addamasartus-failure-diagnosis) for saved-run evidence and its limits.

`goal_component.frontier` is a rejection-only boundary report, not a second forward-edge census: its `rejection_counts` and `near_goal` include local and seam cut edges; its supplementary `by_reason` currently covers seams only. The shared-shaped `accepted_into_settled`, `accepted_into_unsettled` and `rejected_into_settled` fields are unused zeros in this component report. Use the original forward `frontier` for those counters, and the component's `near_goal` plus `start_settled_rejection_counts` for local goal-cut evidence.

The former independent 34-unit rise cap restricted cardinal edges at interval 128 to approximately 14.9 degrees even when their sampled normals satisfied the 46-degree limit. That resolution-dependent rejection is removed for continuous LAND: a 26.565-degree ramp with matching normals is traversable in both directions at intervals 64, 128 and 256, including a duplicated cardinal seam. Normal classification and segment slope remain independent requirements, not alternatives. Two endpoint heights cannot identify a discrete vertical discontinuity; actual step detection and its policy remain future work. This change adds no jumping, swimming, bridge support or endpoint/controller changes.

The fixed `initial0000` northern and Addamasartus routes historically returned `no_path` before the rise-cap fix; those results are not current-policy reachability guarantees. Water was a plausible separating feature, but rejected-edge depth measurements did not establish the cause. Submerged-ground exclusion and normal/segment slope checks can still omit physically traversable game routes; historical failures neither establish true physical unreachability nor show that A* is wrong. The independent `terrain0000` entrance results are recorded [separately](server-integration-testing.md#terrain0000-named-entrances), retaining the original fixtures and pre-fix evidence.

## Resolution

No default sampling interval is normative until the quality comparison is complete. The implementation must compare at least 64, 128, and 256 game-unit intervals on the same active terrain.

Quality measurements include:

- Height MAE, RMSE, maximum error, and 95th-percentile absolute error.
- Surface-normal angular error.
- Walkable-slope classification disagreement.
- Climb false-pass and false-block rates.
- Connected-component count and fixed route-pair reachability.
- Route length and direction-change count.
- Total generation time, maximum frame slice, sample count, and Lua memory delta. The current memory delta is a signed heap snapshot difference, so garbage collection may make it negative; it is diagnostic rather than an allocation total.

The reference surface is a finer set of downward ray samples against the active land root. Measurements include points between coarse grid samples, not only grid vertices.

The debug quality comparison builds the player's active cell at 64, 128, and 256 units for each measured height source, using the finest grid as the temporary reference surface. It records build and height-error metrics, then releases every comparison grid. Height sources are compared at the same intervals so a source change can be separated from a resolution change. By default, `tests/terrain_benchmark.ps1` starts the server, continues the saved game from the main menu, runs the measurement, and stops the server. Pass `-UseRunningServer` after moving a running game to the intended outdoor location to preserve its current state; it writes the structured result and logs under `tests/logs/terrain_benchmark/`.

In the default lifecycle, TCP readiness alone does not trigger foreground activation or clicking. The benchmark polls `mw-menu-fetch` until it observes the main menu's actionable `Pete_ContinueButton`, bounded by `ServerReadyTimeoutSeconds` and paced by `PollIntervalSeconds`. Temporary tool-unavailable responses may be retried; invalid JSON, protocol, and transport failures remain errors. Only after menu readiness does the input helper run, followed by Continue. `-NoForeground` skips the helper but not the readiness wait. `-UseRunningServer` bypasses menu discovery, activation, clicking, and Continue entirely, preserving the existing game state. Helper foreground/coverage checks are diagnostic and do not suppress its click; exterior-cell readiness is checked separately after loading.

The timestamped artifact and MWSE severity contract is defined in [Test Run Summaries](test-run-summaries.md).

## Incremental Generation

A builder transitions through `queued`, `sampling`, and `ready`, or terminates as `cancelled` or `failed`. Sampling classifies each point immediately, so no separately observable `classifying` state exists.

Runtime budget modes are:

- `time`: stop a frame step at the configured elapsed-time limit.
- `samples`: stop at the configured processed-sample limit.
- `hybrid`: stop at whichever limit is reached first.

Time checks may be batched after several samples to reduce clock-call overhead. Tests inject deterministic limits and do not rely on wall-clock timing.

## Active-Cell Lifecycle

- `cellActivated`: queue an exterior-cell build.
- `cellDeactivated`: always cancel incomplete builds. Release completed data by default; retain numeric snapshots when the retention option is enabled.
- `loaded`: release all state, then discover the current active exterior cells again.
- `simulate`: spend one bounded generation step.
- shutdown: unregister callbacks and release all jobs, safe handles, and grids.

The player's current cell has highest build priority. Other active exterior cells are ordered by grid distance from it. Queries distinguish `pending`, `ready`, and `unavailable`.

The Development MCM toggle **Retain Inactive Terrain Grids** uses the existing saved configuration and applies before queries on the next safe frame, without restarting. Enabling it cannot restore discarded data. Disabling it releases every inactive grid and coordinate-index entry, preserving active grids, active jobs and copied navigator waypoints. Loading, clearing and shutdown release everything regardless of the option. Runtime operations never force garbage collection. Completed snapshots retain learned blocked directions until released; reactivation reuses them without refreshing terrain.

Diagnostics distinguish active cells, active-ready grids and resident-ready grids, with resident sample count and an estimated dense-array payload of 24 bytes per sample (three LuaJIT TValue arrays). This is not process memory: at interval 128, 4,225 samples cost 101,400 bytes before tables, identities, indexes and allocator overhead. Retention has no capacity limit or eviction; memory can grow substantially in the 32-bit game.

The manager accepts an optional internal `onChanged("terrain", cellId)` callback. It fires when a grid becomes `ready`, when a completed grid is removed, and when static-obstacle learning changes a grid edge. The callback is notification-only and must not mutate manager or grid state; consumers such as debug visualization defer their refresh work until a later frame. It is not an MCP client notification.

## Obstacle Validation

The manager's default internal query validates candidate route edges with bounded, root-filtered `tes3.rayTest` calls. The experimental public terrain mode explicitly bypasses this validation as described above. Because a ray has no radius, multiple rays approximate the player's width and height using `tes3.mobilePlayer.boundSize2D` and `height`.

- Object and pick roots are queried separately; landscape height sampling is a separate operation.
- Every ray specifies `maxDistance` and the smallest practical root.
- Actor or moving-object hits do not become persistent blocked edges.
- Grid edges are validated as single segments; subdivided and slope-following obstacle validation remains deferred.
- A blocked candidate edge causes route recomputation.
- Validated queries perform at most eight attempts with the same request budget. Walk edges are learned on their owning active grid; inactive object geometry is never claimed validated. Seam and teleport transitions are not raycast walk segments.

## Storage

The first implementation uses ordinary Lua flat arrays. Grid algorithms access data only through the storage module so a later LuaJIT FFI implementation does not alter traversal or builder contracts.

Numerical terrain/search tuning remains private in `navigation/terrain/parameters.lua`. The sole authorized user-facing exception is the retention policy described above.

## Testing

- Server tests are the feasibility gate for MWSE scene graph, collision group, ray classification, and runtime lifecycle.
- UnitWind covers storage, grid traversal, A*, quality aggregation, builder budgets, cancellation, manager event ownership, height sampling, and the quad diagonal rule.
- Runtime measurements are logged with cell identity, height source, resolution, samples, elapsed time, maximum step time, and memory delta.
- A rejected heightfield source is logged as a warning with its reason so a fallback is never silent.
- UnitWind verifies that terrain-only queries perform one A* search without obstacle validation or learning, and that terrain navigation never falls back to pathgrid while retaining existing stopping and cleanup behavior.
- The `terrain-navigate` server integration suite uses the fixed `initial0000` exterior fixture to verify the opt-in contract, physical same-cell arrival, retained source/attempt identity, cancellation, and unsupported locators. See [Server Integration Testing](server-integration-testing.md#terrain-navigation).
- The independent `terrain-draren-thiralas` and `terrain-addamasartus` suites fresh-load `terrain0000` and require fixed outdoor arrival before one explicitly authorized named-door activation. The house additionally prohibits sampled exterior detours; the cave requires physical exterior crossing. These are test-specific policies, not restrictions on general same-cell searches. The recorded house run passed; the cave returned planning `no_path`, so it does not prove a successful terrain crossing or cave entry.

## Measured Parameters

The Pelagiad outdoor server scene produced nine ready active-cell grids at the provisional 128-unit interval. Each grid contained 4,225 samples. Generation used the hybrid budget, and heightfield sampling accumulated 7-13 milliseconds of work per grid with a maximum measured step of 4-7 milliseconds.

The player cell exposed 256 land shapes, 8,192 land triangles, and 6,400 transformed vertices resolving to 4,225 distinct grid points across 4,096 quads. Every quad followed the checkerboard diagonal rule, and every grid point reproduced its mesh face normal exactly.

The player-cell comparison used the 64-unit grid as its temporary reference. Height error is identical for both measured height sources at every interval:

| Interval | Samples | Height MAE | Height RMSE | 95th percentile | Maximum error |
|---:|---:|---:|---:|---:|---:|
| 64 | 16,641 | 0 | 0 | 0 | 0 |
| 128 | 4,225 | 0.4140 | 1.2250 | 2 | 20 |
| 256 | 1,089 | 3.9017 | 5.8939 | 12 | 50 |

Construction cost differs substantially between the two sources:

| Interval | Mesh construction | Heightfield construction | Mesh total work | Heightfield total work |
|---:|---:|---:|---:|---:|
| 64 | 19 ms | 5 ms | 27 ms | 20 ms |
| 128 | 16 ms | 5 ms | 21 ms | 11 ms |
| 256 | 17 ms | 4 ms | 21 ms | 5 ms |

Mesh values use the structure-of-arrays layout, which measured faster than array-of-structures at every interval. That layout choice now affects only the fallback source.

These values are the builder's accumulated Step work duration from [result_20260819_224150.json](../tests/logs/terrain_benchmark/result_20260819_224150.json); they exclude inter-frame wait. They support 128 game units as the provisional default: its height error remained small while using roughly one quarter of the 64-unit samples. Route-quality and obstacle-classification measurements remain necessary before treating the default as final.

## Decision Log

- Establish terrain-only navigation through explicit experimental tool arguments before automatic provider selection or graph fusion. Default pathgrid navigation remains unchanged.
- Reuse the existing navigator and stopping conditions; defer route-search obstacle validation and obstacle-driven replanning in the experimental mode.
- Completed neighboring exterior grids are searchable; inactive retention is opt-in and defaults OFF.
- Ordinary Lua flat arrays precede FFI optimization.
- Time, sample-count, and hybrid generation budgets are runtime options.
- Scene-graph ray picking is an approximation for player-volume collision.
- Normative behavior and future proposals are maintained in separate documents.
- The Pelagiad outdoor server scene exposed 256 land shapes and 8,192 land triangles in the player cell. Its experimental collision group exposed zero `collidees` and 31 referenced `NiNode` records under `colliders`; code must not infer static or dynamic semantics from the array names alone.
- `niTriangle.vertices` contains three 0-based indices. Grid generation uses these indices and retains root-filtered downward rays as a fallback.
- Land height-grid sampling is the default height source. It reproduces mesh sampling exactly on the measured scene while removing triangle coefficient and spatial bucket construction.
- The quad diagonal rule is verified at construction rather than assumed, and any rejection falls back to triangle mesh sampling with a logged reason.
