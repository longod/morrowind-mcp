# Game Progression Testing

## Purpose

This workflow records how far an agent can progress from a NEW GAME using only the currently exposed Morrowind MCP tools and resources. A successful recording is replayed by `tests/game_progression/run.py` without asking an agent to rediscover the UI.

## Exploration

1. Start the game through `tests/start_server_mo2.ps1`.
2. Run `tests/mcp_discover.ps1 -OutputPath <run-directory>/initial-discovery.json` after the endpoint responds and before the first MCP tool operation. Inspect its independent-session `initialize`, `tools/list`, `resources/list`, and `prompts/list` results with the current menu/state before choosing an operation. Run `tests/prepare_morrowind_input.ps1` once after this initial observation and before the first operation; stop the exploration if input preparation fails. Start a `-WatchSeconds` discovery watcher before a state-changing operation when notification evidence is required; it records `notifications/*/list_changed` and the matching refreshed list. If no watcher is active, take a fresh discovery snapshot after the operation and record that notification evidence was unavailable.
3. Discover the NEW GAME action from the observed UI. Do not use `skipMainMenu`, a selector from an earlier recording, or a preselected wait condition.
4. After every state-changing operation, inspect the resulting menu and game state. Record only operations that succeeded and their observed readiness condition, except for one intentional terminal MCP tool error recorded with `expected_error`.
5. Do not load a save until NEW GAME has completed. A later load is a separately recorded action.
6. Write the recording under `tests/logs/game_progression/`. Copy only stable recordings into a tracked scenario location when one is introduced.

### Observer Lifecycle

Use `tests/mcp_read.ps1 -Uri <published-uri>` for routine one-shot Memory reads. It creates and closes its own session. Do not create a separate subscription-only session: subscriptions do not keep an idle session alive, and reads through other sessions do not refresh it.

When notification evidence is required, run the existing bounded discovery watcher in a background PowerShell job while gameplay continues. Subscribe only to currently published resources needed for that objective:

```powershell
$watchPath = Join-Path $runDirectory 'discovery-watch.json'
$watcher = Start-Job -ArgumentList $PWD.Path,$watchPath -ScriptBlock {
	param($root, $output)
	& (Join-Path $root 'tests/mcp_discover.ps1') -WatchSeconds 90 -OutputPath $output -SubscribeUri 'morrowind://memory/index.json'
}
```

- `-SubscribeUri` is optional and requires positive `-WatchSeconds`. Omit it when only list-change notifications are needed. Resource reads still begin at the live Memory root and follow its published links.
- Before the relevant game action, inspect the output artifact for `watch_ready_at`, no `error`, and no `watch_completed_at`, and confirm the job is running. Starting a job alone does not prove the observer is ready. The artifact is rewritten as evidence arrives; retry a read if it overlaps a write.
- The watcher opens SSE before subscribing and answers server `ping` requests on the same session. It records list-change notifications with refreshed lists, resource-update notifications, subscriptions, and the latest server-request response. Notification arrival does not replace fresh gameplay-state reads.
- Check observer health after consequential actions. On failure or expiry of the bounded watch, take a new discovery snapshot, record the notification coverage gap, and start a new watcher before further actions that need notification evidence. Do not reuse an expired session ID.
- Collect job output and the final artifact with `Receive-Job -Job $watcher -Wait`, then `Remove-Job -Job $watcher`. Choose bounded windows so they can finish before server shutdown; do not leave an hour-long job unattended or force-stop it as normal cleanup.
- With `-OutputPath`, initial discovery and subsequent evidence are checkpointed. Failures remain nonzero and are recorded as `error` in the partial artifact; partial evidence is not a successful watch.
- Watcher cleanup accepts DELETE HTTP 404 as already removed. Other cleanup errors remain failures. `Stop-McpSession` retains strict behavior by default; custom observer callers must explicitly use `-AllowMissing`. One-shot reads and one-shot discovery retain strict cleanup.

### Selective Memory Observation

For multiple related Memory reads, use `tests/mcp_observe.ps1`. The original `mcp_read.ps1 -Uri` contract is unchanged. The observer creates one short-lived session, follows only live published links, reuses common parents within that call, and closes the session. No idle subscription or JSON-RPC batch is created.

```powershell
.\tests\mcp_observe.ps1 -SelectionJson '[[{"rel":"player"}],[{"rel":"player"},{"rel":"journal"}]]' -OutputPath (Join-Path $runDirectory 'observation.json')
```

`SelectionJson` is an array of paths, each an array of selectors with `rel` and optionally a previously observed `uri` identifying one of that parent's current links. `[]` as a path selects the root. No collection names are hard-coded; future Memory links use the same traversal. Multiple matches require an explicit URI; they do not trigger a full recursive read. Never construct actor URIs or parse descriptions to guess an identity.

The helper returns `complete`, `generation`, `documents`, `missing_links`, and `errors`. Unpublished and ambiguous links are distinguished. It verifies document generations and re-reads the root at the end; a scope change invalidates the observation set. Reads are sequential, not an atomic game snapshot. Independent branches can retain partial results, but incomplete requests exit nonzero. `TimeoutSeconds` bounds HTTP observation work; strict DELETE cleanup is attempted afterward with a bounded HTTP timeout. `OutputPath` preserves raw responses, request IDs, and observation timestamps; console output omits the raw duplicate and displays data and links without silently shortening dialogue text.

Choose evidence according to the current intent, not a fixed full-tree sweep. UI decisions need the relevant menu and player state; conversations need that actor's dialogue and relevant journal; travel needs navigation state, player, and destination reference. Read one document with the original helper when that is sufficient. Avoid heavy reads between aiming at an NPC and activating the freshly verified target.

### Navigation and Reference Discovery

- `mw-route-fetch` defaults to `mode=routes`, preserving existing discovery. `mode=navigation` reads the latest server-wide attempt even in menu mode, with no destination arguments. `navigation.status` is `idle`, `moving`, `paused_menu`, `completed`, `cancelled`, or `failed`. The start response and state share `navigation_id`, including identified server-side start failures. The ID does not grant session ownership. A new attempt replaces the result; game load and shutdown clear it.
- `remaining_distance_xy` is horizontal game-unit distance, not route length or 3D distance. The existing waypoint arrival and no-progress thresholds are unchanged. Completion does not guarantee target range, vertical alignment, or line of sight. A menu pause must not be interpreted as a stall. Failure reasons distinguish `no_progress`, `input_unavailable`, `waypoint_unavailable`, and start failures; they do not identify a particular physical obstacle.
- `mw-reference-fetch category=["interactable"]` selects references reporting `supportsActivate=true` across all MWSE lists. It returns a single `references` array sorted by 3D distance. Combining it with legacy categories selects their union, deduplicating only the same reference object. No radius or item-count cutoff is applied. Missing objects may be outside scope or currently non-interactable; absence does not establish nonexistence.
- Without `interactable`, the original three-array output and omitted/empty-category semantics are unchanged. The published output schema explicitly defines the two forms using `oneOf`. Prefer `interactable` for unknown interaction targets and `actors` for people rather than routinely fetching every category. `nearby` still describes the current and relevant neighboring cells, not a metric radius.
- Only `detail_level=full` includes available reference `bounds.kind=scene_sphere`, numeric `center` and `radius` from already loaded scene bounds. Full actor references also include available `collisionBounds` with the current mobile foot position, raw `bound_size_2d`, and `height`. Minimal and standard omit both; there is no separate `include_bounds` argument. Neither snapshot recalculates scene geometry. Missing or invalid dimensions are omitted. Upright live NPC look prefers the movement-collision center (foot X/Y and foot Z plus half height), reporting `npc_collision_center`, independently of fetch detail. This is a mesh-agnostic aiming proxy, not a guaranteed mesh intersection. Dead, knocked-down, and knocked-out NPCs retain posed scene/head fallbacks; those candidates also remain fallbacks when dimensions are unavailable. No continuous tracking or occlusion switching is added.
- Bounds verification uses four actor snapshots from `initial0000`; `merchant0000` is a supplementary save. Compare scene center minus collision foot position against the measured horizontal dimensions and height, as well as reference movement, facing, and radius. Treat `boundSize2D` as the documented full sizes and use half the horizontal diagonal as an orientation-independent enclosing radius; preserve the per-axis diagnostic separately. An outdoor run had 3 of 40 scene centers at horizontal offsets of 67.3-70.8 units, outside the 40.85-unit half-diagonal envelope; an indoor run had 0 of 8. Unconditional scene-center aiming was rejected. The correction uses the midpoint of existing movement-collision dimensions, not an empirically chosen torso-height ratio. The merchant suite includes one immediate `playerTarget` acquisition check. Data integrity is a separate verdict. Collision dimensions are not the rendered hit mesh, and sparse snapshots plus a single acquisition do not prove indefinite retention, line of sight in other scenes, or acquisition after future NPC motion. Client timings include Inspector startup; server `elapsed_ms` diagnostics measure selection/serialization separately.

### Lightweight Recording

Keep each assessment's required situation, evidence, candidates, and decision concise. Detail unexpected effects and decisions, rather than rewriting full histories after every action. Use observer artifacts to preserve raw reads without a second save-only request. Format longer narrative and the scenario JSON at safe boundaries or at termination. Direct MCP tool calls are not automatically captured by this helper; preserve their actual arguments and results, not reconstructed guesses. Do not change schema version 1, required effect checks, screenshot obligations, or the live terminal gate to reduce recording work.

## Scenario Contract

The schema is `tests/game_progression/scenario.schema.json`; the runner performs the stricter validation in `scenario.py`.

- `schema_version` is `1`.
- `bootstrap.start_mode` is always `new_game`.
- `completion_goal` is the current end condition for the exploration.
- `milestones` is an ordered, appendable list. Each item has a unique `id`, an `intent`, a `status` (`pending`, `achieved`, or `blocked`), and non-empty observed `evidence`. Add later progression objectives to the end of this list instead of replacing earlier evidence.
- Every step has an `id`, an agent-readable `intent`, and a replayable MCP `operation`.
- `assertions` use RFC 6901 `pointer` with `exists`, `equals`, or `contains`.
- `wait_until` repeats an observed operation until its assertions pass. It records `timeout_seconds` and `interval_seconds` instead of hard-coding them into the runner.
- `expected_error.message_contains` records an intentional MCP tool error. Replay treats the matching `isError` result as verified behavior instead of an infrastructure failure.
- `observed` and `notes` retain state summaries and reasoning for agent-guided reproduction. They do not make volatile IDs or timestamps into strict assertions.
- `assessment` records the agent's `situation`, observed `evidence`, remaining `candidate_actions`, and `decision`. This is diagnostic context, not a replay assertion.
- `screenshots` records MCP screenshot resource URIs with a `purpose`. Take screenshots after meaningful state changes, before risky or ambiguous actions, and immediately before a `stalled` or `failed` terminal outcome. Use `mw-screenshot-save` with `capture_with_ui=true` for UI diagnosis; capture without UI only when the 3D world state is also relevant. Before a terminal outcome, the runner records at most two related read-only probes: menu action selects menu and player state; player action selects player and target state; player navigation selects player and world state. Probe responses or their errors are saved in `run.json` under `diagnostic_probes`. For `stalled` and `failed` replay outcomes, the runner also obtains a fresh `tools/list`; when it exposes `mw-debug-action`, it invokes `memory:SaveDebugDocuments` once before shutdown. The resulting status, response or error, and resolved `<Paths.modDataDir>/memory-dump` path are saved in `run.json` under `memory_debug_dump`. Its absence or failure is diagnostic evidence, not a change to the outcome.
- When `--scenario` is omitted from `tests/game_progression/run.py`, the runner loads `tests/game_progression/unit/fixtures/scenario.json` as the default completion contract. An explicit `--scenario` path takes precedence.

## Termination Policy

`termination_policy` controls these values:

- `max_elapsed_seconds`: total scenario time limit.
- `max_stalled_cycles`: maximum repeated observations without a milestone.
- `final_wait_seconds`: final action-specific readiness wait.
- `max_retries_per_step`: retry limit for one recorded operation.
- `stop_server_on_stalled`: whether to stop Morrowind after a stalled outcome.

Precedence is CLI override, scenario value, then runner default.

A stalled outcome requires all of the following:

- The operation did not return an error.
- Repeated observations show no milestone or observable state change.
- No new capability became available.
- No reasonable recorded candidate action remains.

Before ending, capture an evidence screenshot and write the final assessment with the observed blockage and rejected candidates. These criteria are intentionally adjustable in JSON.

## Replay

Validate a recording without launching the game:

```powershell
& "$HOME\.local\bin\python3.14.exe" .\tests\game_progression\run.py --scenario <scenario.json> --validate-only
```

When no scenario path is supplied, the same command validates the default completion contract:

```powershell
& "$HOME\.local\bin\python3.14.exe" .\tests\game_progression\run.py --validate-only
```

Replay launches through the existing PowerShell entry point and resolves configuration through `mwmcp_config.ps1`. After TCP connection, it polls the read-only menu actions for up to 60 seconds until the main menu exposes an actionable `MenuOptions_New_container` (NEW GAME). Only then does it run `prepare_morrowind_input.ps1` once before recorded operations. The readiness response is retained as `main_menu_ready` in `run.json`; a timeout retains the last observation as `main_menu_wait_response` and fails without preparing input or executing steps. Readiness does not select NEW GAME or replace the scenario's own observed UI discovery. Use `--no-foreground` only when input preparation is intentionally unavailable; it skips the helper, not the readiness wait. Foreground/coverage checks inside the helper are diagnostic and never suppress its click; recorded game-state effects still verify actual input reception. The runner stops Morrowind with `stop_server.ps1` unless `--no-stop` is specified. After shutdown, the runner copies the configured `MWSE.log` into the run directory. A scenario whose recorded `outcome` is `failed` can still return success when its terminal `expected_error` is observed. Run artifacts, including `run.json` and `MWSE.log` when available, are saved below `tests/logs/game_progression/`; missing or failed log copies are reported as warnings.
