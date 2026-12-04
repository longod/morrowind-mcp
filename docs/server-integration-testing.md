# Server Integration Testing

`tests/server_integration` runs ordered Inspector cases after Morrowind reaches either the main menu or a selected saved game.

Set `paths.morrowindProfileDir` in `mwmcp.local.json`, or set `MWMCP_MORROWIND_PROFILE_DIR`. The runner lists `saves/*.ess`; save names use the file stem. `quicksave` is never accepted.

```powershell
.\tests\server_integration_test.ps1 -ListSuites
.\tests\server_integration_test.ps1 -ListSaves
.\tests\server_integration_test.ps1 -Suite main-menu
```

After readiness, the runner runs `tests/prepare_morrowind_input.ps1` once to foreground Morrowind and capture client input. Use `--no-foreground` for read-only suites that do not send game input.

The shared helper preserves this order: restore/request activation, inspect foreground ownership, move to the client center and inspect its foreground/coverage state, send the click, restore the cursor, and inspect foreground ownership again. All foreground/coverage checks are diagnostic: a negative result logs a warning but never skips the click or ends preparation. The helper sends the client-center click even when Morrowind is not foreground or another window covers that screen position. This deliberately does not guarantee which window receives the physical click. A successful `AppActivate()` request or a matching `GetForegroundWindow()` is not proof that Morrowind is active and accepting game input. The click requests activation and mouse/input capture; movement and menu-state assertions must verify actual input reception. Missing Morrowind windows and helper execution or coordinate/cursor API errors remain fatal.

The broader `tests/server_test.ps1` does not prepare input immediately after TCP connection. Its read-only `menu fetch` case waits for the main menu's actionable `Pete_ContinueButton`, making at most ten menu queries with three seconds between retries. Only after that readiness observation does it run the helper; it runs the helper again after the continued save's player state becomes available. Failure to observe the main menu or a genuine helper error stops subsequent cases; foreground warnings do not. `-NoForeground` skips both helper calls but retains the main-menu readiness wait. Earlier runs with failed movement followed by cancellation failures, and successful runs after a manual foreground click, show why foreground preparation must be distinguished from navigation behavior. Keep the game foreground throughout input-dependent tests; if automatic activation is denied, tests continue and a manual click can restore input reception. Foreground warnings neither skip cases nor turn failed assertions into passes. This is a test-input prerequisite, not a change to navigation stopping conditions.

Saved artifacts, `summary_<timestamp>.json`, and MWSE log severity handling follow [Test Run Summaries](test-run-summaries.md). This document covers only server integration suite behavior.

The result retains `input_preparation.state` and the shared helper's exit code, stdout and stderr. Foreground warnings remain diagnostic; `prepared` does not prove continued focus or input reception.

After a case/scenario failure is recorded, the runner requests a UI-inclusive `mw-screenshot-save` capture before recording skipped cases. Preparation failures after TCP connection also request a failure capture. A separate final capture is requested before shutdown on success or failure; a failed run therefore requests both images. Without a reachable server, the records report `server_unavailable` rather than attempting MCP calls.

Capture names include the run UUID. The runner waits up to five seconds total for nonempty, size-stable files in `<Paths.modDataDir>/temp/screenshot/` before stopping the game. It copies them alongside the final MWSE log to `tests/logs/server_integration/screenshot_<timestamp>_<kind>_<ordinal>.<jpg|png>` after shutdown, leaving source files intact. `--no-stop` also retains finished images while leaving the MWSE log live and uncopied. `result.screenshots` and summary `evidence` retain kind, case ID, source/destination, state and errors. Capture, missing-file and copy errors do not change case verdicts or exit codes; independent MWSE severity rules remain unchanged.

Other callers use the same helper after their own UI readiness checks: [game progression replay](game-progression-testing.md#replay) waits for an actionable NEW GAME control, and [terrain benchmark](terrain-grid.md#resolution) waits for actionable Continue before preparing input. Neither uses TCP readiness alone as permission to click. The saved-game integration runner instead waits for its matching `loaded`-event status plus one frame; main-menu integration suites wait for the corresponding main-menu status.

Add one suite per file under `tests/server_integration/suites/`.

```python
from case_api import Run, Suite, Wait

SUITE = Suite(
    id="seyda-neen",
    save_name="Seyda Neen Integration",
    cases=(Run("tools-available"), Wait(2), Run("menu-fetch")),
)
```

Reusable Inspector operations belong in `tests/server_integration/cases/`. `CaseDefinition` declares operation templates, required parameters, and JSON-pointer assertions. `Run` supplies parameters for each reuse.

`main-menu-read-only` covers discovery and menu-safe cases. `initial-read-only` covers player, world, player Memory, prompt retrieval, and read-only route discovery. `door0000` verifies door travel-node data and non-moving unavailable-route responses. `initial-navigate` verifies walking routes, including an exterior cell boundary crossing, without activating a discovered door. Prompts and tools that require an active loaded game, such as `mw-role`, belong in a saved-game suite rather than a main-menu suite.

Read-only suites may use `--no-foreground`. Navigation suites require foreground activation and explicitly request client input capture immediately before movement begins. They must cancel navigation in cleanup and must not select or activate travel nodes automatically. The four named entrance suites below (`initial-addamasartus`, `initial-addamasartus-pathgrid`, `terrain-draren-thiralas`, `terrain-addamasartus`) are the narrow, explicitly authorized exception: they activate only their verified named entrance, once, after walking arrival. They do not enable automatic door navigation.

Lua writes `server-integration-status.json` beside the logical test context after the matching `loaded` event and one-frame delay. Its physical runtime location is `<Paths.modDataDir>/tests/`. It is retained intentionally; each run replaces it with a new `run_id` before launch.

## Fixed Addamasartus Entrance

Run these independent suites sequentially, keeping Morrowind in the foreground:

```powershell
.\tests\server_integration_test.ps1 -Suite initial-addamasartus -CaseTimeout 30
.\tests\server_integration_test.ps1 -Suite initial-addamasartus-pathgrid -CaseTimeout 30
```

Each invocation loads a fresh `initial0000`, not the state left by the other provider. `initial-addamasartus` uses terrain only; `initial-addamasartus-pathgrid` is the independent pathgrid baseline. `CaseTimeout` bounds each Inspector invocation; the scenario separately bounds grid readiness (30 seconds), walking (180 seconds), target acquisition (10 seconds), and activation/entry (30 seconds). Inspector call time contributes to those observed durations. The suites do not modify runtime config, retention, search budgets, obstacles, saves, the existing northern corpus, or production navigation.

The fixed initial player position is `(-10253.1, -71442.1, 154)` in `exterior:Seyda Neen:-2,-9`. The only permitted target is exterior reference `ex_cave_door_01` at `(-6650.55, -66865.6, 390.869)` in `exterior:Bitter Coast Region:-1,-9`, whose destination is interior `Addamasartus`. The [read-only preflight](../tests/logs/server_integration/result_20261103_222954.json) measured this fixture. Reference discovery requires exactly one exterior door with that exact interior destination and checks its fixed ID, cell and coordinates; it does not select a convenient reachable substitute. The standard reference API exposes the destination marker as a string, not an interior position object. Terrain plans to the observed exterior door position independently of pathgrid; interior transitions are excluded from terrain travel-node candidates, so discovery uses `mw-reference-fetch`, not terrain `travel_nodes`.

Before movement, three identical read-only `mw-route-fetch` calls retain responses, completeness/failure diagnostics, grid status and retention state, with client latency count/median/min/max. Client latency includes Inspector process startup, transport and server work; it is **not server A* time**. Terrain separately records `terrain:GetGridStatus.last_search` and elapsed-time count/median/min/max. This is the last server search, not an entire request measurement or necessarily the destination A* alone. Equivalent server-side pathgrid timing is not exposed and is reported as unavailable. Walking duration starts at the navigate call, and activation duration starts at the single activation submission, including the subsequent entry check. No arbitrary timing threshold determines success.

Successful walking requires sampled player grids `(-2,-9)` then `(-1,-9)` while still exterior, a stable navigation ID/source, terminal `completed`/inactive, and final distance at most 48 XY units from the fixed door. Search seam counts are diagnostic, never physical crossing evidence. Only after arrival does the suite look at the fixed reference, verify `playerTarget` ID/cell/position/destination, tap `activate` once, and independently require interior `Addamasartus`. This named activation is the narrow authorized exception above, not navigator auto-door behavior, terrain/interior fusion, or permission for other gameplay. Failure retains diagnostics without changing target/provider or retrying activation. Cleanup cancels active navigation; the runner stops the game/server.

### Recorded Results

Both fresh-save runs failed honestly with **0 passed, 1 failed, 0 skipped** and zero MWSE failure/warning events:

| Suite | Summary / Structured Result | Observed outcome |
| --- | --- | --- |
| `initial-addamasartus` | [summary_20261103_224304.json](../tests/logs/server_integration/summary_20261103_224304.json) / [result](../tests/logs/server_integration/result_20261103_224304.json) | All three plans returned `destination_walkable=false`; terrain diagnostics reported exhaustive `no_path`, 1,592 expansions and 52 seam edges per call. Player stayed at the initial position; movement and activation were not submitted. Nine grids were ready; retention was false. |
| `initial-addamasartus-pathgrid` | [summary_20261103_224429.json](../tests/logs/server_integration/summary_20261103_224429.json) / [result](../tests/logs/server_integration/result_20261103_224429.json) | Physically crossed into `exterior:Bitter Coast Region:-1,-9` at 29.697 seconds, retaining navigation ID `1` / source `pathgrid`. Failed `no_progress` at waypoint 15/15 after 5.004 stalled seconds, at `(-7046.57, -67008.5, 215.601)`, approximately 421.013 XY units from the door. No activation or interior entry. |

| Provider | Client planning latency ms (median / min / max, 3 calls) | Server last-search ms (median / min / max) | Walking seconds | Activation seconds |
| --- | --- | --- | --- | --- |
| terrain | 1194.802 / 1191.388 / 1196.783 | 12.825 / 12.516 / 13.502 | Not started | Not submitted |
| pathgrid | 1224.662 / 1207.037 / 1233.761 | Unavailable | 39.894 | Not submitted |

In these historical `initial0000` runs, only the pathgrid outdoor crossing is proven. Terrain physical crossing, both 48-unit arrivals, and explicit door passage remain unmet gates. The pathgrid blocker is observed physical `no_progress` short of the fixed entrance, not a passed door baseline. The authored pathgrid does not reach that destination; the user accepts this as the current coverage limitation, not a reason to change the destination or navigation rules. The user's plausible water explanation for the initial terrain disconnection is recorded as [future policy work](terrain-navigation-proposals.md#next-task-wading-and-swimming-policy), not a measured rejected-edge diagnosis. No terrain policy, endpoint or obstacle was changed to obtain a pass. Runtime config remained byte-identical throughout (661 bytes, SHA256 `844905B091D2B03E2C551AD348443D50A1B5A2722D3A6C6F86E029C8A8027E8F`); game/server/Inspector cleanup completed with no remaining listener. These suites and negative/partial results are retained unchanged as historical coverage; they neither replace the northern/cache acceptance gates below nor establish exterior-to-exterior terrain-door support.

## terrain0000 Named Entrances

Run the new terrain-only suites sequentially, with the existing foreground/input helper and bounded Inspector calls:

```powershell
.\tests\server_integration_test.ps1 -Suite terrain-draren-thiralas -CaseTimeout 30
.\tests\server_integration_test.ps1 -Suite terrain-addamasartus -CaseTimeout 30
```

Definitions: [terrain_draren_thiralas.py](../tests/server_integration/suites/terrain_draren_thiralas.py) and [terrain_addamasartus.py](../tests/server_integration/suites/terrain_addamasartus.py), reusing the default-compatible [entrance helper](../tests/server_integration/suites/initial_addamasartus.py). Each invocation independently fresh-loads **terrain0000**, never `initial0000`, `exterior0000`, or the other suite's resulting state. Missing or changed saves/fixtures fail; no substitute endpoint/provider is allowed. The [read-only preflight summary](../tests/logs/server_integration/summary_20261104_002119.json) and [full fixed observations](../tests/logs/server_integration/observations_20261104_002119.json) established these fixtures without movement:

| Fixture | Cell identity / grid | Position XYZ | Reference / destination |
| --- | --- | --- | --- |
| Fresh start | `exterior:Seyda Neen:-2,-9` | `(-12633.2, -66858.3, 142.991)` | `terrain0000`, exterior |
| House entrance | `exterior:Seyda Neen:-2,-9` | `(-11007.3, -67859.5, 426.604)` | `ex_nord_door_01` -> interior `Seyda Neen, Draren Thiralas' House` |
| Cave entrance | `exterior:Bitter Coast Region:-1,-9` | `(-6650.55, -66865.6, 390.869)` | `ex_cave_door_01` -> interior `Addamasartus` |

The canonical house ID contains the ASCII apostrophe shown above. Exactly one exterior reference must match each exact destination, then ID, source cell/grid and position are checked (1-unit XY and Z tolerances). The start is checked within 8 XY and Z units. Destination markers may be strings or objects; neither is a prerequisite for walking to the outdoor reference.

Both suites retain three read-only plans and immediate `terrain:GetGridStatus.last_search` snapshots, stable navigation ID/source `terrain`, and independent terminal `completed`/inactive plus at most **48 XY** units to the actual door. The house requires **every pre-activation player sample to remain exterior in the initial grid**, with no sampled outdoor detour or outdoor-crossing claim. The cave requires actual sampled exterior movement from `(-2,-9)` to the fixed door grid `(-1,-9)`; A* seam counts or an eventual interior transition do not satisfy it. Only then may look/standard `playerTarget` verification of ID/cell/XYZ/destination precede **one** `activate` tap. Final player state must be interior with the exact canonical destination ID. The house's final interior transition is distinct from exterior crossing.

Grid/walk/target/entry waits retain the 30/180/10/30-second bounds described above. Failures retain full planning/navigation evidence and actual player state; cleanup records inactive navigation or cancels an active attempt and confirms it stopped. The runner owns game/server shutdown. No held inputs, config tuning, force-load, teleport, fallback, alternate endpoint, water/slope/climb/obstacle change or interior-graph fusion is authorized by these suites.

### Recorded terrain0000 Results

The initial executions below ran once each, sequentially. These results are separate from all historical `initial0000` failures and the later diagnostic rerun below. Each summary has zero MWSE failure/warning events; each run had nine active ready grids and no pending work before planning.

| Suite | Summary / Structured Result | Actual outcome |
| --- | --- | --- |
| `terrain-draren-thiralas` | [summary_20261104_002812.json](../tests/logs/server_integration/summary_20261104_002812.json) / [result](../tests/logs/server_integration/result_20261104_002812.json) | **1 passed, 0 failed, 0 skipped.** All five walking samples stayed in `exterior:Seyda Neen:-2,-9`; no exterior transitions. Navigation `1` / `terrain` completed inactive. Final outdoor player `(-11029.2, -67825.6, 318.813)`, 40.359 XY units from the door (earlier navigation snapshot: 44.198). Fixed look/target verification and exactly one activation entered interior `Seyda Neen, Draren Thiralas' House` at `(-101.46, -30.3805, -122.816)`. Cleanup confirmed inactive. |
| `terrain-addamasartus` | [summary_20261104_002917.json](../tests/logs/server_integration/summary_20261104_002917.json) / [result](../tests/logs/server_integration/result_20261104_002917.json) | **0 passed, 1 failed, 0 skipped.** All three plans returned `destination_walkable=false`, exhaustive `no_path`, not `search_limit`. Each last search had 9,650 expansions and 448 seam edges and settled the target grid among six cells; that is search evidence, not physical crossing or arrival. No navigate/look/activation was submitted. Actual player remained at the fixed initial XYZ/cell; cleanup confirmed idle/inactive. Cave crossing, 48-unit arrival and interior entry remain unmet. |

| Suite | Client planning ms median / min / max (3 calls) | Server last-search ms median / min / max | Walking seconds | Activation/entry seconds |
| --- | --- | --- | --- | --- |
| `terrain-draren-thiralas` | 1192.274 / 1172.153 / 1204.584 | 2.998 / 2.998 / 3.000 | 11.133 | 2.295 |
| `terrain-addamasartus` | 1207.229 / 1205.875 / 1226.701 | 40.045 / 38.128 / 43.402 | Not started | Not submitted |

Client latency includes Inspector startup and transport, **not server A***. Server timing is the actual last search immediately after the route query, not whole-request time. House search expansions were 64/64/63, with no seam edges, settling only the start grid. Cave searches settled `Seyda Neen (-2,-9)` and `Bitter Coast Region (-1,-10), (-1,-9), (-2,-8), (-3,-8), (-3,-9)`; those initial artifacts did not contain rejected-edge measurements. Walking and activation durations are separate and have no latency-based pass threshold.

The runtime config remained byte-identical (661 bytes, SHA256 `844905B091D2B03E2C551AD348443D50A1B5A2722D3A6C6F86E029C8A8027E8F`), and the user's visualizer was untouched. Owned game/server/Inspector processes and port listener were stopped. A passing house entry does not resolve cave reachability, the historical northern/inactive-cache gates, swimming, or exterior-to-exterior teleport-door coverage.

### terrain0000 Addamasartus Failure Diagnosis

**Pre-fix evidence:** this section records the diagnostic-only revision, before the separately approved continuous-LAND rise-cap removal. Its `climb_height` reasons and component counts are historical, not the current traversal policy. The original measurements below are preserved.

The later pre-instrumentation [summary_20261104_114311.json](../tests/logs/server_integration/summary_20261104_114311.json), [result](../tests/logs/server_integration/result_20261104_114311.json) and [Inspector](../tests/logs/server_integration/inspector_20261104_114311.log) remain the baseline (`d83d6753-7561-402e-a1df-b082fdac1956`, 0 passed / 1 failed). They already showed 9,650 expansions, 448 seam edges and the target cell among six settled cells. The older `initial0000` 1,592/52 results are a different fixture, not evidence for this diagnosis.

After adding [deferred numerical diagnostics](terrain-grid.md#deferred-failure-diagnostics), the **same** `-Suite terrain-addamasartus -CaseTimeout 30` fresh-loaded `terrain0000`, run `cbaa9e24-0eaf-4803-a913-9b67b95e3ed4`: [summary_20261104_121225.json](../tests/logs/server_integration/summary_20261104_121225.json), [result](../tests/logs/server_integration/result_20261104_121225.json), [Inspector](../tests/logs/server_integration/inspector_20261104_121225.log), [same-run MWSE](../tests/logs/server_integration/mwse_20261104_121225.log). Status remains **failed, 0 passed / 1 failed / 0 skipped**, intentionally not turned green by changing the graph. The three exhaustive `no_path` calls all retained 9,650 expansions / 448 seams. No navigate, look, activation or manual movement was submitted. All nine grids were ready; pending/queued counts were zero. Saved readiness is `ready`, loaded filename/save name `terrain0000`, quickload/new-game false. This finding uses only these saved-run artifacts, not the user's manual play or live MWSE log.

| Endpoint | Actual query XYZ | Selected sample (zero-based column / row) | Signed attachment delta XYZ / 3D distance |
| --- | --- | --- | --- |
| Start, `exterior:Seyda Neen:-2,-9` | `(-12633.1748,-66858.2578,142.9910)` | #3540, 29/54, `(-12672,-66816,128)` | `(-38.8252,42.2578,-14.9910)` / 59.3115 |
| Door, `exterior:Bitter Coast Region:-1,-9` | `(-6650.5498,-66865.6016,390.8690)` | #3522, 11/54, `(-6784,-66816,296)` | `(-133.4502,49.6016,-94.8690)` / 171.0830 |

Both selected samples have flags 3 (sampled/walkable), blocked mask 0, water level 0, interval 128, max climb 34 and max slope 46 degrees. The door's world coordinate and its nearest walkable terrain attachment are **not the same point**. Changing that attachment or step policy was not part of this logging task.

**Measured cut:** the target cell contains 2,057 start-reached samples, but exact goal #3522 is not settled. Its complete reverse walk component contains **one sample**, with zero overlap with the original reachable set and no pending boundary. The original frontier has `accepted_into_unsettled=0`, consistent with exhaustive traversal of the reachable component. The closest reached sample is #3521, column 10 / row 54, `(-6912,-66816,232)`, 143.1084 units in 3D from goal. Two incoming goal-component edges connect directly to the start-reached set:

| Start-reached source -> goal #3522 | Flags / masks | Horizontal / absolute height difference / allowed height | First rejection |
| --- | --- | --- | --- |
| #3521, 10/54, `(-6912,-66816,232)` -> `(-6784,-66816,296)` | 3 -> 3; both masks 0 | 128 / **64** / **34**; point slope 26.5651 degrees < 46 | `climb_height` |
| #3456, 10/53, `(-6912,-66944,232)` -> `(-6784,-66816,296)` | 3 -> 3; both masks 0 | 181.0193 / **64** / **34**; point slope 19.4712 degrees < 46 | `climb_height`; orthogonal #3457 is also normal-slope classified |

All eight incoming neighbors to #3522 are rejected. The following are in the same target cell; flags 1 mean sampled but normal-slope classified, flags 3 mean sampled/walkable. Every learned mask is zero. Heights are terrain samples, not player/door Z:

| Source index (column,row), XYZ | Flags | Start settled | Height difference | First rejection |
| --- | --- | --- | --- | --- |
| #3523 (12,54), `(-6656,-66816,288)` | 1 | No | 8 | `normal_slope` |
| #3521 (10,54), `(-6912,-66816,232)` | 3 | Yes | 64 | `climb_height` |
| #3587 (11,55), `(-6784,-66688,392)` | 1 | No | 96 | `normal_slope` |
| #3457 (11,53), `(-6784,-66944,256)` | 1 | No | 40 | `normal_slope` |
| #3588 (12,55), `(-6656,-66688,512)` | 1 | No | 216 | `normal_slope` |
| #3586 (10,55), `(-6912,-66688,336)` | 3 | No | 40 | `climb_height`; orthogonal #3587 is also normal-slope classified |
| #3458 (12,53), `(-6656,-66944,152)` | 1 | No | 144 | `normal_slope` |
| #3456 (10,53), `(-6912,-66944,232)` | 3 | Yes | 64 | `climb_height`; orthogonal #3457 is also normal-slope classified |

Thus the measured failure is a **locally isolated nearest-goal attachment under existing climb and normal-classification rules**, not a missing target cell, absence of cross-cell links, pending generation or search timeout. Water rejections occur elsewhere in the large frontier (1,417), but none of these eight neighbors is water-classified; those unrelated counts do not establish water as this cut's cause. No relaxed traversal, grid mutation, alternative endpoint or physical-unreachability claim follows from this result.

| Planning call | Original search operations / elapsed ms | Separate diagnostic ms / samples / state |
| --- | --- | --- |
| 1 | 145503 / 40.0753 | 52.6428 / 9651 / complete, untruncated |
| 2 | 145485 / 39.0472 | 34.7195 / 9651 / complete, untruncated |
| 3 | 145496 / 35.2402 | 35.8963 / 9651 / complete, untruncated |

The diagnostics are generated on the next status request, **after** the original query deadline is no longer shared with fallback/discovery. Diagnostic operations are 95,295 per call, separate from the original operations above. Reachable counts are identical: Seyda Neen `(-2,-9)` 1,613; Bitter Coast `(-1,-10)` 198, `(-1,-9)` 2,057, `(-2,-8)` 2,005, `(-3,-8)` 2,805, `(-3,-9)` 972. Full XYZ bounds, flags, corner samples and bounded frontier examples remain in `last_search.diagnostics`, already retained by the entrance helper without Python/runner changes. A failed scenario stores its evidence JSON after `; evidence=` in the result's error string and the Inspector evidence record.

The sequential positive regression [terrain-draren-thiralas summary_20261104_121431.json](../tests/logs/server_integration/summary_20261104_121431.json) / [result](../tests/logs/server_integration/result_20261104_121431.json), run `cdabbd1c-cbf5-42fb-9f7a-3b89c93faf51`, **passed 1/0/0**: completed/inactive, 47.3102 XY units remaining, five same-exterior-cell walking samples, then verified activation and exact house interior entry. The required [server gate](../tests/logs/server_test/summary_20261104_211048.json) passed **48/0/32 state-dependent skips**, MWSE 0 fail/0 warn (three known Inspector UV_HANDLE_CLOSING occurrences with usable response JSON). [Focused UnitWind](../tests/logs/unit_test/summary_20261104_210912.json) passed **50/0** across terrain grid/search/manager; the final [search-only equivalence/lifecycle rerun](../tests/logs/unit_test/summary_20261104_213707.json) passed **23/0**, both MWSE 0 fail/0 warn. Only an internal diagnostic constant was mocked by the new tests; no shared MWSE API mock changed, so no additional full `-VerifyRuntimeAfterTests` gate was needed.

The actual config remained byte-identical to this task's start state (661 bytes, hash above); visualizer remained 20,210 bytes, SHA256 `976AB2E0C1CEC0DB8EBF1931955604BEB6EFB9A9283B0862F907E60F8142452B`. Owned Morrowind processes and port 33427 listener were absent after cleanup. The standard server gate ran its pre-existing screenshot-save case; no screenshot-specific changes or additional screenshot operations were added. Cave physical crossing/arrival/entry remain unmet by design; resolving the conservative step/normal/attachment model requires a separate authorized policy decision, not more generic failure hypotheses.

### Continuous LAND Rise-Cap Fix: Same-Fixture Results

The subsequent approved change removes only the fixed `abs(heightDifference) > maxClimb` rejection for continuous LAND neighbors. Sample normal classification **and** segment slope at most 46 degrees remain required, as do water exclusion, learned masks, diagonal corner guards and duplicate-seam rules. Costs, resolution, request budgets, endpoint selection/attachment and movement control are unchanged. `maxClimb` remains compatibility metadata with `max_climb_applied=false`; it does not implement a real-step detector. The preceding diagnostic section remains **pre-fix** evidence.

Both commands below ran sequentially after the public server gate, each with its own fresh `terrain0000` load and default foreground workflow. Both saved readiness records are `ready`, filename/save `terrain0000`, `quickload=false`, `new_game=false`; neither fixture, target, save or assertion was changed.

```powershell
.\tests\server_integration_test.ps1 -Suite terrain-addamasartus -CaseTimeout 30
.\tests\server_integration_test.ps1 -Suite terrain-draren-thiralas -CaseTimeout 30
```

| Suite / run | Result and retained artifacts | Planning after fix | Physical result |
| --- | --- | --- | --- |
| `terrain-addamasartus`, `d8fc32db-9056-4ae0-b0d2-66576b70c63c` | **Failed 0/1/0**, exit 1; [summary](../tests/logs/server_integration/summary_20261104_140741.json), [result](../tests/logs/server_integration/result_20261104_140741.json), [Inspector](../tests/logs/server_integration/inspector_20261104_140741.log), [MWSE](../tests/logs/server_integration/mwse_20261104_140741.log) | All three `destination_walkable=true`, no failure reason; 299 expansions / 10 considered seams each; settles Seyda Neen `(-2,-9)` and Bitter Coast `(-1,-9)` | Navigation `1`, source `terrain`, 47 route nodes / 48 waypoints; fails `no_progress` at 10/48 after 14.0073 s walking (5.003 s stalled). Six physical samples remain in `(-2,-9)`, maximum observed displacement about 1,018.07 XY units. Final `(-11637.4,-67069.6,192.957)`, **4,991.0208 XY** from door. |
| `terrain-draren-thiralas`, `5aa08b2c-5d58-4445-8325-0c12fab12c7a` | **Failed 0/1/0**, exit 1; [summary](../tests/logs/server_integration/summary_20261104_141028.json), [result](../tests/logs/server_integration/result_20261104_141028.json), [Inspector](../tests/logs/server_integration/inspector_20261104_141028.log), [MWSE](../tests/logs/server_integration/mwse_20261104_141028.log) | All three `destination_walkable=true`; 64 expansions / 0 seams each, only start cell settled | Navigation `1`, source `terrain`, 14 route nodes / 15 waypoints; fails `no_progress` at 1/15 after 8.5818 s walking (5.004 s stalled). Four physical samples show unchanged initial `(-12633.2,-66858.3,142.991)`, **1,909.4377 XY** from house door. |

The cave's **planning** failure is resolved in this run: the same query previously exhausted its start component at 9,650 expansions / 448 seams with `no_path`, including the measured 64-rise/128-horizontal edge rejected solely by the old rise cap. Post-fix planning reaches the target cell and returns a candidate; considered seams and settled cells are search observations, **not physical crossing proof**. Successful searches do not retain the failure-only selected-sample/component postmortem, so no new runtime sample-component census is claimed. UnitWind separately proves both-direction continuous ramps at 64/128/256 intervals and a 128-interval duplicate-seam ramp.

| Suite | Original server search ms, calls 1/2/3 | Original work operations, calls 1/2/3 | Client query ms, calls 1/2/3 |
| --- | --- | --- | --- |
| Cave | 15.0032 / 8.5239 / 5.9986 | 12795 / 12797 / 12797 | 1198.8313 / 1190.9670 / 1213.6025 |
| House | 5.0106 / 2.9984 / 3.0079 | 9358 / 9360 / 9359 | 1189.3546 / 1194.3591 / 1189.2372 |

Client latency includes Inspector startup and transport, not A* alone. The server-default request budget remains 100,000 expansions / 50 ms / 128-operation checks; neither run returned `search_limit`. No threshold/budget/cache/debug adjustment, forced GC, teleport, alternate endpoint or obstacle-policy relaxation was used.

In these two initial post-fix runs, neither fixture reached 48 XY units, submitted activation or verified an interior transition. Cave outdoor `(-2,-9) -> (-1,-9)` crossing was **not observed**, and Addamasartus entry was **not verified**. The house's `141028` run failed without movement, but the later [house summary_20261104_143736](../tests/logs/server_integration/summary_20261104_143736.json) passed **1/0/0**, including arrival and verified entry. The [cave summary_20261104_143837](../tests/logs/server_integration/summary_20261104_143837.json) again failed **0/1/0** at waypoint 10/48. The one-off house failure is not proof of a rise-cap regression; its cause remains unconfirmed.

The initial retained results do not contain explicit foreground/input-preparation failures or stopped-segment obstacle details. The user subsequently identified the cave stop as a static obstacle and accepted it as an expected limitation of terrain-only navigation; Reviewer R2 is withdrawn, not a requirement to change movement control or add obstacle-driven replanning. The cave's physical arrival/activation gate remains unmet, and its assertions remain unchanged.

Validation through Test Runner was sequential:

- First substantive edit, immediately followed by `.\tests\unit_test.ps1 test_terrain_grid.lua`: **12/0**, [summary](../tests/logs/unit_test/summary_20261104_225949.json), MWSE 0/0.
- After cross-cell/diagnostic changes, grid/search/manager: **52/0**, [summary](../tests/logs/unit_test/summary_20261104_230152.json), MWSE 0/0. The supplied `test_terrain_builder.lua` basename was unmatched; it is not counted as tested in that run.
- `.\tests\server_test.ps1`: exit 0, **48/0/32 state-dependent skips**, [summary](../tests/logs/server_test/summary_20261104_230554.json), MWSE 0/0; four known Inspector `UV_HANDLE_CLOSING` occurrences retained usable responses.
- Accepted Reviewer R1 added diagonal rise-over-34 acceptance in both directions plus independent corner/slope rejections. Final `.\tests\unit_test.ps1 test_terrain_grid.lua test_terrain_search.lua test_terrain_grid_manager.lua test_terrain_grid_builder.lua`: **59/0**, [summary](../tests/logs/unit_test/summary_20261104_231743.json), MWSE 0/0. No shared MWSE API mock changed, so no additional full `-VerifyRuntimeAfterTests` gate was needed.

The actual protected runtime config remains 661 bytes, SHA256 `844905B091D2B03E2C551AD348443D50A1B5A2722D3A6C6F86E029C8A8027E8F`; the user's untouched visualizer remains 20,210 bytes, SHA256 `976AB2E0C1CEC0DB8EBF1931955604BEB6EFB9A9283B0862F907E60F8142452B`. Game/server/listener cleanup completed, and test context was removed. All prior dirty-tree changes are retained; no fixture/input-helper/customization/FEATURES edits or commits/branches were made for this fix.

### Screenshot and Review Follow-Up (2026-11-05)

Test Runner executed the following suites sequentially after the screenshot changes, with fresh saves, default foreground preparation and unchanged fixtures/assertions:

| Suite | Summary / result | Cases passed/failed/skipped | Retained screenshots |
| --- | --- | --- | --- |
| `initial-read-only` | [summary](../tests/logs/server_integration/summary_20261105_002524.json), [result](../tests/logs/server_integration/result_20261105_002524.json) | **27/0/0** | Final 1 |
| `terrain-navigate` | [summary](../tests/logs/server_integration/summary_20261105_002722.json), [result](../tests/logs/server_integration/result_20261105_002722.json) | **2/1/0** | Failure 1 + final 1 |
| `terrain-addamasartus` | [summary](../tests/logs/server_integration/summary_20261105_002908.json), [result](../tests/logs/server_integration/result_20261105_002908.json) | **0/1/0** | Failure 1 + final 1 |
| `terrain-draren-thiralas` | [summary](../tests/logs/server_integration/summary_20261105_003029.json), [result](../tests/logs/server_integration/result_20261105_003029.json) | **1/0/0** | Final 1 |

All six JPEGs are nonempty with matching source/copy hashes and `saved` states; summary image evidence reports `exists=true`. The [cave failure image](../tests/logs/server_integration/screenshot_20261105_002908_failure_1.jpg) shows the static structure at the stop with UI present. The cave again stops at 10/48 without crossing the exterior boundary; the house completes 15/15 and verifies entry. MWSE fail/warn counts are 0/0 except `terrain-navigate` 0/2 (invalid `route_source` enum arguments retained in its log).

Reviewer R1 remains deferred: the unchanged northern `initial0000` target `(-10176.919,-65280,163.634)` still returns complete `no_path` and no movement starts. The read-only negative check passes, whereas the positive northern crossing remains unmet. Resolving their incompatible acceptance expectations requires an independently measured fixed reachable corpus and an agreed fixture contract, not weaker assertions or an automatic substitute. Inactive-retention crossing was not rerun or claimed verified.

Python runner tests passed **62/0**, summary fixtures passed, and focused terrain-search UnitWind passed **25/0**, [summary](../tests/logs/unit_test/summary_20261105_092149.json), MWSE 0/0. No shared MWSE API mocks or public MCP definitions changed. Runtime config and the user's visualizer retained the preceding hashes, and owned game/server processes, listener and test context were cleaned up.

## Terrain Navigation

Run the experimental terrain-only suite in the foreground:

```powershell
.\tests\server_integration_test.ps1 -Suite terrain-navigate
```

The suite uses `initial0000`, starts at approximately `(-10253.1, -71442.1, 154)` in `exterior:Seyda Neen:-2,-9`, and targets the fixed ground position `(-10176.919, -70903.391, 163.634)`. The destination was measured during a single controlled preflight movement and a landscape-only downward probe, not selected from pathgrid nodes. The measured segment was approximately 544 horizontal units. `exterior0000` is another user-supplied outdoor-on-terrain fixture, but the suite does not silently substitute it or search for a different endpoint.

The normal suite verifies:

- Both route tools expose the `pathgrid | terrain` selector, default to pathgrid, identify terrain as experimental, and reject an invalid selector.
- The expected cell's grid becomes ready within a bounded wait; the fixed destination has a terrain candidate; startup and subsequent state identify `route_source=terrain` under the same navigation ID.
- The player physically moves at least 100 horizontal units, remains in the same exterior cell, reaches within the existing 48-unit horizontal destination tolerance, and retains `completed` independently of the position assertion.
- Cancellation retains the terrain attempt even when the cancellation/read selector is pathgrid. The subsequent fixed endpoint `(-10176.919, -65280, 163.634)` must physically enter exterior grid `(-2,-8)`, retain its navigation ID/source and reach within 48 XY units. This replaces the obsolete cross-cell rejection expectation. It is fixed 256 units inside the northern cell, not dynamically selected from successful candidates.

With `development.retainInactiveTerrainGrids=true` saved explicitly, also run:

```powershell
.\tests\server_integration_test.ps1 -Suite terrain-navigate-retained
```

This separate suite reuses the same initial and cross-cell corpus. The cache scenario first waits for adjacent grid `(-2,-8)` to be active and ready and physically walks to its fixed endpoint. Only then does it wait for grid `(-2,-7)` to become active and ready and walk to fixed `(-10176.919, -57088, 163.634)`. It never queries the second destination as though it were part of the initial active neighborhood. A failed first crossing is reported as an inactive-cache prerequisite failure, not a missing far-grid defect. After both crossings it requires the original `exterior:Seyda Neen:-2,-9` to be absent from `active_cell_ids` but present in resident `ready_cell_ids`, and requires a complete terrain candidate back to it. Moving only one cell does not establish deactivation. The suite fails if retention is OFF; it never converts this prerequisite or a failed route into a skip. Restore the user's prior setting after testing. MCM live switching and saved-config loading are separate acceptance observations, not implied by this suite.

The suite records grid readiness, initial/target/final positions, displacement, source, and terminal state. It always attempts cancellation in cleanup. A changed fixture fails rather than weakening assertions, skipping prerequisites, changing obstacles, teleporting, or retrying different destinations. Nearby NPCs may still interfere; obstacle avoidance is deliberately not part of this initial contract. Height is retained as evidence, not added to the navigator's horizontal completion criterion.

UnitWind separately verifies the demand-bake planner, no input before complete verification, and absence of pathgrid fallback or mutation of the older learned edge masks. Legacy manager-only terrain candidates remain obstacle-unvalidated; movement or waypoint counts alone cannot prove either contract. Continue running `initial-navigate` as the unchanged default-pathgrid regression suite. Summary and matching Inspector/result/MWSE artifacts use the common timestamped evidence contract above.

Both tools declare incomplete search metadata. Verify `search_complete=false` and `reason=search_limit` on a bounded incomplete query, omitted unknown `destination_walkable`, unknown unresolved target relations, and no movement. Pending endpoints/frontiers and unavailable endpoint grids are also unresolved, not exhaustive `no_path`. The read-only suite's `terrain-route-readiness` regression queries fixed `(-10176.919, 0, 163.634)` outside the resident grids and requires omitted `destination_walkable`, `search_complete=false` and `reason=terrain_unavailable`; the currently measured exhaustive northern `no_path` must still return explicit false. That negative check is not evidence that the northern endpoint is a valid walking corpus or a successful crossing. UnitWind uses fake clocks and small injected budgets so deadline tests do not depend on wall-clock timing. Continue `initial-read-only`, `initial-navigate`, `door0000` and the normal server test for default pathgrid/public configuration regressions. An exterior-to-exterior terrain-door positive saved-game fixture remains a distinct gate; `door0000` alone does not establish it.

### Recorded Multi-Cell Acceptance

The initial fixed northern cross-cell run did **not** pass: [summary_20261103_153826.json](../tests/logs/server_integration/summary_20261103_153826.json) records 2 passed, 1 failed, 0 skipped. The original same-cell physical arrival and cancellation passed. The northern route returned complete `no_path`, not `search_limit`: diagnostics recorded 3,184 expansions, 104 considered seam edges, about 22 ms, and settled cells `(-2,-9)` and `(-2,-10)`, but not the northern target. No endpoint, terrain rule or obstacle was changed to obtain a pass. These observations establish working seams within that known component, not successful northern arrival or inactive-cache runtime acceptance.

Isolated UnitWind retained-grid measurements used controlled test-only GC: 100 completed default-resolution grids added about 10,003 KiB to the Lua heap, and 1000 added about 99,979 KiB. The corresponding dense-array payload estimates were 10,140,000 and 101,400,000 bytes. After releasing all inactive grids, the measured heap delta was about 376 KiB. Evidence: [mwse_20261104_003139.log](../tests/logs/unit_test/mwse_20261104_003139.log). These are whole-Lua-heap deltas, not process private/virtual memory or exact per-grid allocation measurements; runtime retention never forces GC.

Earlier regression evidence, before the R9/R10 follow-up: [server summary_20261104_005651.json](../tests/logs/server_test/summary_20261104_005651.json) passed 48/0/32 (passed/failed/skipped); [initial-read-only](../tests/logs/server_integration/summary_20261103_154616.json) passed 26/0/0; [initial-navigate](../tests/logs/server_integration/summary_20261103_154733.json) passed 3/0/0; [door0000](../tests/logs/server_integration/summary_20261103_155837.json) passed 4/0/0, including complete-empty interior terrain discovery. State-dependent server skips are not terrain acceptance.

The earlier explicit retention-ON run [summary_20261103_155959.json](../tests/logs/server_integration/summary_20261103_155959.json) reports 1/1/0. Its aggregate case attempted both fixed gates without dependency skips: the northern crossing returned `no_path`; the old cache scenario incorrectly attempted the further endpoint before visiting the adjacent cell. That further endpoint was outside the initial active neighborhood, so `terrain_unavailable` was correct, not evidence of a search defect. The corrected scenario above must first pass the fixed northern crossing. Its suitability as a physically walkable fixture remains unproven; observed southern seam traversal does not establish northern connectivity. No actual inactive-cache arrival was established. The saved retention field was restored to its original absent state, with exact original config bytes verified. Runtime MCM live switching, positive exterior-to-exterior terrain-door activation guidance, process private/virtual-memory measurement and public injected-limit response remain unverified. Unit tests cover setters and deterministic limits; they are not substitutes for those runtime observations.

The R9/R10 follow-up passed [61 focused UnitWind tests](../tests/logs/unit_test/summary_20261104_012939.json), 28 Python helper tests, [48 server checks with 32 state-dependent skips](../tests/logs/server_test/summary_20261104_013304.json), and [27 read-only integration cases](../tests/logs/server_integration/summary_20261103_163604.json), including the missing-destination-grid regression. The reverse-pending fixture also preserves complete `known_route` and `no_known_route` results. The helper tests verify sequential fixed-cell traversal, active-and-ready waits, and stopping at the first failed crossing.

The corrected [retention-ON run](../tests/logs/server_integration/summary_20261103_163853.json) still reports 1 passed, 1 failed, 0 skipped. The adjacent northern grid was active and ready, but the fixed route returned exhaustive `no_path`; the cache scenario correctly reported that crossing as its unmet prerequisite. It did not attempt navigation to the far `y=-57088` destination. Diagnostics again recorded 3,184 expansions, 104 considered seam edges and only the initial/southern settled cells. The original config was restored byte-for-byte, including its absent retention field. These results fix the misleading scenario diagnosis without establishing physical northern crossing or inactive-cache acceptance.

The subsequent bounded [MCM acceptance attempt](../tests/logs/server_integration/mcm_retention_summary_20261103_160616.json) was inconclusive: existing player-action excludes Escape and the inspected inventory/status/magic/map menus exposed no MCM entry. The runtime flag remained false, the original config hash was unchanged, and the game was stopped in cleanup. A separate live process snapshot recorded 752,578,560 private bytes, 1,227,304,960 virtual bytes and 679,477,248 working-set bytes. This is a process snapshot, not an isolated retained-grid allocation delta; such process-delta measurement remains unverified.

## Demand-Baked Static Obstacle Attempt

`terrain-addamasartus` is the required physical obstacle gate, not `terrain-draren-thiralas`. It retains the original `terrain0000` start, fixed cave door, physical exterior crossing and exactly one explicit activation after arrival. Under the approved arrival-region contract, it reads the engine activation distance from the existing target tool and passes that same horizontal radius to planning and navigation; the raw door origin is no longer treated as a standing point. Other fixtures retain their 48-unit policy. It additionally requires nonmoving planning, blocked-edge detection and replanning evidence, physical arrival inside the requested region, the exact activatable `playerTarget`, and actual Addamasartus entry. The helper does not alter runtime budgets, obstacles, target coordinates or support policy to pass.

The [20261110_152713 summary](../tests/logs/server_integration/summary_20261110_152713.json) failed 0/1/0 before movement, with `unknown_edges=0` and `no_path`. The selected LAND goal was `(-7040,-66560,376)`, while the fixed door remained `(-6650.55,-66865.6,390.869)`. Of its incoming local edges, north/east candidates failed normal or diagonal conditions; south and southwest had obstacle-blocked nodes/edges attributed to `terrain_rock_bc_18`. The start attachment was clear; the last goal attachment was cancelled, not verified. Earlier attachment evidence identified `ex_bc_cave_entrance` as blocking the direct LAND-to-door sweep. These observations identify representation/attachment limitations, not physical-world impossibility. No arrival, crossing or activation occurred.

Review subsequently required trying other disconnected goal attachments rather than claiming exhaustive failure from one isolated goal, recovering source failures, filtering invalidation events, waiting on terrain readiness, keeping unknown exclusions request-scoped and prioritizing attachments. The saved run predates those fixes and is not their acceptance evidence. The fixed physical gate must be rerun and remains a required unmet gate until arrival and entry actually pass. Static support, slope/footprint clipping and non-triangle physics are deferred proposals, not permissions to weaken the fixture.

The post-review [20261110_161308 summary](../tests/logs/server_integration/summary_20261110_161308.json) also failed 0/1/0. It reached 32 searches (7410 expansions), 37517 bake operations, no pending jobs and no unknown edges. The start attachment was clear; a goal attachment was blocked by `ex_bc_cave_entrance`. The final reason was incomplete `search_limit`, not a claim that one isolated sample proved world unreachability. Movement and activation remained false, and no cell transition occurred. The [retained overlay screenshot](../tests/logs/server_integration/screenshot_20261110_161308_final_2.jpg) shows visualization, not arrival. The required physical gate is still unmet; neither fixture nor the collision predicate was weakened to pass.

The arrival-region [20261111_002453 run](../tests/logs/server_integration/summary_20261111_002453.json) still failed before movement (`no_path`, `empty_goal_region=true`), with engine-derived radius 192 and the unchanged door at `(-6650.55,-66865.6,390.869)`. The selected LAND-edge endpoint was `(-6784,-66816,296)`, reached from sample `(-6912,-66816,232)`. Its standing actor volume overlapped an actual `terrain_rock_bc_18` collision-root triangle: `(-6776.0835,-66558.4688,727.9794)`, `(-6789.8633,-66795.3516,338.0336)`, `(-6732.8394,-66675.4844,684.0900)`. This is not an AABB-only rejection or a sweep to the door origin. Sample diagnostics show seven vertices inside the disc (six normal-slope rejected, one standing-blocked), but do not claim exhaustive physical-world reachability. No movement, activation or interior entry was recorded. The [failure overlay](../tests/logs/server_integration/screenshot_20261111_002453_failure_1.jpg) is retained; the physical gate remains unmet.

`terrain_navigate.VerifyContract` additionally exercises radius bounds and mode compatibility, the default 48-unit result, selected supported endpoint, structured activation distance, and nonmoving queries. Typed negative requests use the existing `mcp_http_client.ps1` helper so Inspector CLI coercion cannot turn a numeric-looking JSON string into a number or omit it. The [contract-only run](../tests/logs/server_integration/summary_20261111_001633.json) passed without navigation; it is not cave-arrival evidence. UnitWind covers supported edge endpoints for a 48-unit disc on a 128-unit grid, exact placement/connector validation, radius-independent tile reuse, zero-expansion empty regions, tile-wide pruning and seam-duplicate rejection.

## Support-Stage Runtime Attempt

The support-first implementation adds signed static-face sampling, multiple support heights, footprint/head validation, directed step/drop caps, immutable generation/profile caches and bounded visualization. It does not change `terrain0000`, the fixed cave reference/coordinates, the engine-derived 192-unit arrival region or the single explicit activation gate. For a support route, avoidance evidence requires actual clearance rejection plus validated connections and a materialized path using static supports; merely counting layer-selection failures or lying near a travel node is not evidence.

The [20261111_161238 support-stage summary](../tests/logs/server_integration/summary_20261111_161238.json) failed 0/1/0 before movement. The planner used its approved five-second active-work limit: 954 expansions, 101920 support queries, closest verified LAND at `(-11424,-67200,168)` and 4785.15 horizontal units remaining. It reported `search_limit`; no actual exterior crossing, arrival, activation or interior entry occurred. Static support candidates were observed, but `support_static_nodes=0` describes the absence of a completed path, not absence of visited static faces. Later changes concern counters and cache correctness; this run is not physical proof of those changes. The fixed gate remains unmet, so the planned partial-route phase has not started.

A separate nonmoving [dimension observation](../tests/logs/server_integration/result_20261111_161947.json) retained 12 actors. The current Khajiit player had height 133, High Elf `eldafire` 146.28125, and Wood Elf `fargoth` 119.6875, all at scale 1. This confirms that the queried runtime dimension can differ across these actors; it does not validate every race as the player. A corpse-like observation had zero width and is not a valid moving-body profile; navigation now rejects nonpositive width/height. The scenario's observation passed and the player was unchanged, but its wrapper summary was inconclusive because the temporary case omitted the expected Inspector RUN/EXIT blocks. Use the retained numeric result as observation, not as a physical navigation pass.

UnitWind covers signed faces, stacked surfaces/undersides, realistic 29.28-halfwidth footprint bumps and ridges, 20-unit step acceptance, 40-unit step rejection, a low pre-step ceiling, covered-layer rejection, 5000-probe cache churn, pending/unknown/retained coverage, grid-line adjacency, local search limits and lease cleanup. These deterministic cases are not evidence of full 133-unit falling behavior or Addamasartus arrival. Damage-capable drops, general moving doors/containers/lights and non-triangle collision semantics remain unverified.

## LAND-First Layered Acceptance

The [LAND-first layered planner](terrain-grid.md#land-first-layering) replaced whole-route support search. The fixture, body profile, collision predicates, 192-unit region and budgets were unchanged.

The first layered runs planned in five searches with one local support patch in about 150 ms, but did not arrive:

- [20261111_222949](../tests/logs/server_integration/summary_20261111_222949.json) failed with `start_moved`. Cells `(0,*)` loaded as the player reached the patch entry near `(-7172,-66946)`. The resulting source invalidation replanned immediately while the released player was still moving.
- [20261111_223724](../tests/logs/server_integration/summary_20261111_223724.json) replanned after the player settled. The LAND+obstacle stage then spent all 21 remaining searches rejecting arrival-region endpoints one at a time (`search_limit`).
- [20261111_224527](../tests/logs/server_integration/summary_20261111_224527.json) failed in the harness. Its planning anchor was sampled before the replan began, about 85 units from where the player came to rest.

During these stops the player rested beside the roots of `flora_bc_tree_08`. The logs show input was released for the replan, not a collision-driven `no_progress` stop.

After settle-before-replan, the per-stage `landSearchShare` and the anchor fix, [20261111_225435](../tests/logs/server_integration/summary_20261111_225435.json) **passed 1/0/0**. The route crossed `(-2,-9)` to `(-1,-9)`. It replanned once after the cell load, from rest at `(-7153.9,-66956.7)`, then walked past the tree. It completed 2.5 units from its supported endpoint near `(-6791,-66988,263)`, submitted exactly one activation and entered Addamasartus. Both plans used five searches, one patch, 167 validated connections and `support_static_nodes=0`. The local support search found LAND standing points inside the region that the 128-unit obstacle grid could not represent, so this run does not establish walking on `terrain_rock_bc_18`. Static-surface climbing remains covered only by UnitWind.

### Partial Routes

The `terrain-partial` suite plans three times toward a 1-unit disc at the cave door origin, which lies inside the entrance collider, then walks the opted-in partial route. Before the container and scoped-invalidation fixes, its plan case passed, but the move case failed: a cell-load restart left the second plan without enough budget, and the player then stalled about 48 units short at `(-6960,-67068)`. After both fixes, [20261112_025511](../tests/logs/server_integration/summary_20261112_025511.json) **passed 2/0/0**. All three plans ended with scope `land_route`+`support_patch`, with stops within 45.3 units of each other. The walk moved 5971 units, stopped 8.8 units from the published endpoint with `status=partial`, `reason=search_limit`, and had zero restarts. After the publication gate and other review fixes, [20261112_051342](../tests/logs/server_integration/summary_20261112_051342.json) passed 2/0/0 with the same stops and zero restarts, and Addamasartus [20261112_050600](../tests/logs/server_integration/summary_20261112_050600.json) passed with zero restarts.

### Clearance Margin Calibration

A temporary debug-only `terrain:SetClearanceMargin` override, now removed, set the margin per run. All runs used `terrain0000`.

Before containers were collected, margins 8 and 12 stalled on Addamasartus at `(-6960,-67071)`: [20261112_020909](../tests/logs/server_integration/summary_20261112_020909.json) and [20261112_022130](../tests/logs/server_integration/summary_20261112_022130.json). The clearance cost had moved the route from `y=-67040` to `y=-67072`. The new `stall_obstacle` diagnostic named the unmodeled container `flora_bc_fern_01` 24 units from the player. Margin 0 passed only because it kept the `y=-67040` route ([20261112_021752](../tests/logs/server_integration/summary_20261112_021752.json)). Containers are now collected as obstacles. With containers but still full invalidation, margin 12 failed with `obstacle_limit` after a cell-load restart ([20261112_022740](../tests/logs/server_integration/summary_20261112_022740.json)).

After the container fix and scoped invalidation:

| Suite | Margin | Run | Result | Restarts | Cross-track p95 / max | Path tight edges / length | Bake operations |
|---|---|---|---|---|---|---|---|
| Addamasartus | 0 | [20261112_025021](../tests/logs/server_integration/summary_20261112_025021.json) | pass | 0 | 7 / 22.7 | 0 / 0 | 1,034,962 |
| Addamasartus | 12 | [20261112_024341](../tests/logs/server_integration/summary_20261112_024341.json) | pass | 0 | 8 / 36.9 | 4 / 250.5 | 1,515,939 |
| Addamasartus | 12 | [20261112_043216](../tests/logs/server_integration/summary_20261112_043216.json) | pass | 0 | 8 / 38.9 | 4 / 250.5 | 1,516,292 |
| Draren Thiralas | 0 | [20261112_025252](../tests/logs/server_integration/summary_20261112_025252.json) | pass | 0 | 7 / 9.2 | 0 / 0 | 357,441 |
| Draren Thiralas | 12 | [20261112_024808](../tests/logs/server_integration/summary_20261112_024808.json) | pass | 0 | 7 / 10.4 | 1 / 45.3 | 418,505 |
| Draren Thiralas | 12 | [20261112_043447](../tests/logs/server_integration/summary_20261112_043447.json) | pass | 0 | 13 / 24.8 | 1 / 45.3 | 418,820 |

Margins 0 and 12 were both snag-free, so the smallest-margin rule alone would have chosen 0. The user chose 12 to keep the clearance cost active. It is fixed in `parameters.lua`. Margins 8, 16 and 24 were not re-measured after the fixes. Margin 12 costs about 47% more bake work on Addamasartus. These fixtures show no benefit from it; the benefit is unproven. Each Addamasartus crossing had one cell transition and no restart.

## Proposals

The following items are not implemented. They are proposed to bring reusable saved-game suites closer to the diagnostic coverage of `tests/server_test.ps1` while preserving deterministic suite definitions.

### Priority 1: Reliable Case Execution

- Add `WaitUntil` for a bounded Inspector operation retry until its assertions pass. Prefer it to fixed `Wait` when waiting for post-load UI, Memory, or world state.
- Add an invocation-level condition that reports `[SKIPPED]` when an optional tool, UI target, or save-specific prerequisite is unavailable. A missing required prerequisite should still fail the suite.
- Recognize Inspector `UV_HANDLE_CLOSING` when a usable JSON response is present, matching the existing server test behavior.

Acceptance: a suite can wait for a condition, skip an optional case with its reason recorded, and continue after the known Inspector condition when its response is valid.

### Priority 2: Stateful Reusable Cases

- Add capture values from a case response, such as menu paths, reference IDs, positions, and inventory item identifiers.
- Resolve captured values into later case arguments, with missing captures reported as a clear case failure.
- Extend assertions with absence, item count, regular-expression, numeric range, and small JSON-schema checks.

Acceptance: a suite can fetch an actionable menu item or reference and use the captured identifier in a later action without hand-writing Inspector process handling.

### Priority 3: Read-Only Evidence

- Add a screenshot-save and screenshot-resource case pair that verifies MIME type and PNG/JPEG signature.
- Add a Memory debug-dump case with checks for generated files and expected document fields.
- Add payload-size comparison cases for reference detail levels when profiling serialization changes.

Acceptance: a suite can retain visual and Memory evidence without relying on ad hoc scripts.

### Priority 4: Input and Interaction Cases

- Add reusable wrappers for `mw-menu-action`, `mw-player-action`, `mw-player-look`, and `mw-route-navigate` when their existing scenario-specific handling becomes repetitive.
- Add suite-specific inventory, container, dialogue, merchant, and item-drop probes. These remain opt-in because their prerequisites and state changes vary by save.

Acceptance: input suites require foreground activation, record before/after state, and leave a clear cleanup or expected-state contract.

### Priority 5: Lifecycle Diagnostics

- Attempt supported shutdown when server launch reports an unexpected error, then record whether the runner had started or found an existing process.
- Record `mwse_log.state = missing` with a warning when no log is copied.
- Add an optional stateful Streamable HTTP client only when a suite needs one persistent MCP session, subscriptions, or SSE verification. The current Inspector-per-case execution remains appropriate for stateless cases.

Acceptance: every terminal run records shutdown and MWSE-log outcomes, and session-dependent tests do not rely on the stateless Inspector adapter.
