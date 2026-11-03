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

Read-only suites may use `--no-foreground`. Navigation suites require foreground activation and explicitly request client input capture immediately before movement begins. They must cancel navigation in cleanup and must not select or activate travel nodes automatically.

Lua writes `server-integration-status.json` beside the logical test context after the matching `loaded` event and one-frame delay. Its physical runtime location is `<Paths.modDataDir>/tests/`. It is retained intentionally; each run replaces it with a new `run_id` before launch.

## Terrain Navigation

Run the experimental terrain-only suite in the foreground:

```powershell
.\tests\server_integration_test.ps1 -Suite terrain-navigate
```

The suite uses `initial0000`, starts at approximately `(-10253.1, -71442.1, 154)` in `exterior:Seyda Neen:-2,-9`, and targets the fixed ground position `(-10176.919, -70903.391, 163.634)`. The destination was measured during a single controlled preflight movement and a landscape-only downward probe, not selected from pathgrid nodes. The measured segment was approximately 544 horizontal units. `exterior0000` is another user-supplied outdoor-on-terrain fixture, but the suite does not silently substitute it or search for a different endpoint.

The three cases verify:

- Both route tools expose the `pathgrid | terrain` selector, default to pathgrid, identify terrain as experimental, and reject an invalid selector.
- The expected cell's grid becomes ready within a bounded wait; the fixed destination has a terrain candidate; startup and subsequent state identify `route_source=terrain` under the same navigation ID.
- The player physically moves at least 100 horizontal units, remains in the same exterior cell, reaches within the existing 48-unit horizontal destination tolerance, and retains `completed` independently of the position assertion.
- Cancellation retains the terrain attempt even when the cancellation/read selector is pathgrid. An out-of-cell locator fails with `terrain_unsupported`, `movement_started=false`, and a retained terrain start-failure ID.

The suite records grid readiness, initial/target/final positions, displacement, source, and terminal state. It always attempts cancellation in cleanup. A changed fixture fails rather than weakening assertions, skipping prerequisites, changing obstacles, teleporting, or retrying different destinations. Nearby NPCs may still interfere; obstacle avoidance is deliberately not part of this initial contract. Height is retained as evidence, not added to the navigator's horizontal completion criterion.

UnitWind separately verifies absence of planning obstacle validation/learning and pathgrid fallback; movement or waypoint counts alone cannot prove those properties. Continue running `initial-navigate` as the unchanged default-pathgrid regression suite. Summary and matching Inspector/result/MWSE artifacts use the common timestamped evidence contract above.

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
