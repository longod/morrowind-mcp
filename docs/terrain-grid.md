# Terrain Grid Specification

This document defines the normative contract for terrain-grid navigation. Statements in [Terrain Navigation Proposals](terrain-navigation-proposals.md) are non-normative until moved here by an implementation decision.

## Purpose

Terrain-grid navigation provides walking candidates through active exterior cells, including cells whose pathgrid is absent or does not cover the requested destination. It complements the existing pathgrid graph through an explicit experimental opt-in. Automatic selection and merging between the two route sources remain undefined.

Open design decisions and implementation follow-up are tracked in [Terrain Navigation Proposals](terrain-navigation-proposals.md#open-decisions-and-follow-up-work). They are non-normative until an implementation decision moves the resulting contract into this document.

## Scope

- Support walking in active exterior cells only.
- Keep no terrain-grid cache for inactive cells.
- Do not support interiors, swimming, levitation, jumping, bridges, or overlapping floors initially.
- Use terrain height and normal data without reading terrain texture pixels.
- Treat pathgrid travel doors and remote-cell planning as separate concerns.

## Experimental Tool Integration

`mw-route-navigate` and `mw-route-fetch` accept `route_source` with values `pathgrid` and `terrain`. The default remains `pathgrid`; existing callers retain their previous behavior. The descriptions identify terrain navigation as experimental.

- `mw-route-navigate action=navigate route_source=terrain` searches one completed active exterior grid. Start and destination must identify the same cell, and their XY coordinates must lie inside that cell's half-open bounds. Interior, cross-cell, and out-of-cell locators are unsupported. There is no pathgrid fallback.
- `mw-route-fetch mode=routes route_source=terrain` uses the same terrain-only search for an optional destination's `destination_walkable` result. This Boolean means a candidate is currently known, not that object obstacles have been checked. Pending, unavailable, and disconnected grids cannot provide a candidate.
- Travel-node discovery remains pathgrid-based regardless of `route_source`. Terrain failures do not discover or activate travel nodes.
- Cancellation ignores the selected source. `mw-route-fetch mode=navigation` reports the latest actual attempt, including its `route_source`, regardless of the query's selector.
- Start responses, start failures, and retained navigation state identify `route_source`. Terrain startup distinguishes `terrain_pending`, `terrain_unavailable`, `terrain_unsupported`, and `no_path`. Existing navigation IDs, replacement, cancellation, and load/reset behavior are unchanged.

The navigator copies terrain samples into waypoints without pathgrid edge metadata, appends the requested destination when it differs from the last sample, and follows them using the existing `StartRoute` controller. `route_node_count` counts terrain samples, not the appended endpoint. The nearest walkable sample is selected using the existing grid algorithm; proximity does not prove that the attachment from the actual position is physically traversable.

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
- `grid.lua`: coordinates, traversal rules, and A*.
- `builder.lua`: resumable generation jobs.
- `manager.lua`: active-cell ownership and lifecycle.
- `parameters.lua`: private terrain-navigation tuning constants.
- `raycast.lua`: candidate-edge validation and hit classification.
- `quality.lua`: resolution and approximation measurements.

## Grid Model

- One grid owns one active exterior cell.
- Samples are stored in flat arrays; per-sample tables and explicit edge tables are prohibited.
- Neighbor relationships are derived from coordinates when queried.
- Eight-direction movement is allowed, with diagonal corner cutting prohibited.
- Initial movement parameters are a maximum slope of 46 degrees and maximum climb of 34 game units, pending measurement against the original engine.
- Water classification uses the cell water level. Initial walking routes do not traverse water unless a later movement policy explicitly allows it.
- Completed grids contain only data needed for route queries. Builder-only data is released.

The current climb check limits the absolute elevation difference of adjacent samples independently of their slope. At interval 128, the 34-unit limit restricts a cardinal edge to approximately 14.9 degrees even when its sampled normal satisfies the 46-degree limit. This resolution-dependent conservatism is unchanged by the experimental integration; distinguishing continuous slopes from discrete steps remains follow-up work.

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
- `cellDeactivated`: cancel its build and release both incomplete and completed data immediately.
- `loaded`: release all state, then discover the current active exterior cells again.
- `simulate`: spend one bounded generation step.
- shutdown: unregister callbacks and release all jobs, safe handles, and grids.

The player's current cell has highest build priority. Other active exterior cells are ordered by grid distance from it. Queries distinguish `pending`, `ready`, and `unavailable`.

The manager accepts an optional internal `onChanged("terrain", cellId)` callback. It fires when a grid becomes `ready`, when a completed grid is removed, and when static-obstacle learning changes a grid edge. The callback is notification-only and must not mutate manager or grid state; consumers such as debug visualization defer their refresh work until a later frame. It is not an MCP client notification.

## Obstacle Validation

The manager's default internal query validates candidate route edges with bounded, root-filtered `tes3.rayTest` calls. The experimental public terrain mode explicitly bypasses this validation as described above. Because a ray has no radius, multiple rays approximate the player's width and height using `tes3.mobilePlayer.boundSize2D` and `height`.

- Object and pick roots are queried separately; landscape height sampling is a separate operation.
- Every ray specifies `maxDistance` and the smallest practical root.
- Actor or moving-object hits do not become persistent blocked edges.
- Grid edges are validated as single segments; subdivided and slope-following obstacle validation remains deferred.
- A blocked candidate edge causes route recomputation.
- Same-cell route queries perform at most eight static-obstacle path attempts by default, including the initial attempt.

## Storage

The first implementation uses ordinary Lua flat arrays. Grid algorithms access data only through the storage module so a later LuaJIT FFI implementation does not alter traversal or builder contracts.

Terrain-navigation parameters are private implementation details in `navigation/terrain/parameters.lua`. They are not part of `settings.defaultConfig`, the saved mod config, or MCM.

## Testing

- Server tests are the feasibility gate for MWSE scene graph, collision group, ray classification, and runtime lifecycle.
- UnitWind covers storage, grid traversal, A*, quality aggregation, builder budgets, cancellation, manager event ownership, height sampling, and the quad diagonal rule.
- Runtime measurements are logged with cell identity, height source, resolution, samples, elapsed time, maximum step time, and memory delta.
- A rejected heightfield source is logged as a warning with its reason so a fallback is never silent.
- UnitWind verifies that terrain-only queries perform one A* search without obstacle validation or learning, and that terrain navigation never falls back to pathgrid while retaining existing stopping and cleanup behavior.
- The `terrain-navigate` server integration suite uses the fixed `initial0000` exterior fixture to verify the opt-in contract, physical same-cell arrival, retained source/attempt identity, cancellation, and unsupported locators. See [Server Integration Testing](server-integration-testing.md#terrain-navigation).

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
- Active exterior cells only; no inactive-cell terrain cache.
- Ordinary Lua flat arrays precede FFI optimization.
- Time, sample-count, and hybrid generation budgets are runtime options.
- Scene-graph ray picking is an approximation for player-volume collision.
- Normative behavior and future proposals are maintained in separate documents.
- The Pelagiad outdoor server scene exposed 256 land shapes and 8,192 land triangles in the player cell. Its experimental collision group exposed zero `collidees` and 31 referenced `NiNode` records under `colliders`; code must not infer static or dynamic semantics from the array names alone.
- `niTriangle.vertices` contains three 0-based indices. Grid generation uses these indices and retains root-filtered downward rays as a fallback.
- Land height-grid sampling is the default height source. It reproduces mesh sampling exactly on the measured scene while removing triangle coefficient and spatial bucket construction.
- The quad diagonal rule is verified at construction rather than assumed, and any rejection falls back to triangle mesh sampling with a logged reason.
