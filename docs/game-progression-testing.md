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

Replay launches through the existing PowerShell entry point, resolves configuration through `mwmcp_config.ps1`, and runs `prepare_morrowind_input.ps1` once after the MCP endpoint becomes reachable before executing recorded operations. Use `--no-foreground` only when input preparation is intentionally unavailable. The runner stops Morrowind with `stop_server.ps1` unless `--no-stop` is specified. After shutdown, the runner copies the configured `MWSE.log` into the run directory. A scenario whose recorded `outcome` is `failed` can still return success when its terminal `expected_error` is observed. Run artifacts, including `run.json` and `MWSE.log` when available, are saved below `tests/logs/game_progression/`; missing or failed log copies are reported as warnings.
