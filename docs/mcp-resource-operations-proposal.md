# MCP Resource Operations Proposal

This document is non-normative. It proposes optional scripting support for
one-shot resource requests and bounded resource-update observation. It does
not change the MCP contract or implement any scripts.

This proposal complements
[mcp-client-watcher-proposal.md](mcp-client-watcher-proposal.md), which
covers a separate long-lived notification watcher.

## Purpose

Clarify which resource methods are simple request/response operations and
which require a session that remains active. The goal is to make resource
inspection convenient during progression probes without requiring a resident
process for every request or subscribing to every Memory resource.

## Current State

| Surface | Current behavior | Limitation |
|---|---|---|
| `resources/read` | Reads one URI in one request. The Inspector CLI can issue the request as a one-shot invocation. | There is no dedicated repository helper for a URI read. A raw POST without `MCP-Session-Id` was accepted by the local server during exploration, but this is observed behavior, not a portable client contract. |
| `resources/templates/list` | The server returns static Memory-entity and screenshot URI templates. | `tests/mcp_discover.ps1` does not currently request this list. |
| `tests/mcp_discover.ps1` | Creates one session, captures tools/resources/prompts lists, optionally reads its SSE stream for `-WatchSeconds`, records the session ID, then sends HTTP `DELETE` during cleanup. | It does not subscribe to resource URIs or persist/reuse a session across invocations. |
| `resources/subscribe` / `resources/unsubscribe` | Stores or removes a URI subscription on the active session. | A fresh session cannot alter a subscription belonging to another session. |
| `notifications/resources/updated` | Sent to sessions subscribed to a URI when the resource is republished as updated. The notification identifies the URI; the client reads it separately. | Marking a live Memory cache dirty alone does not necessarily trigger a notification. Coverage depends on the resource module's publish path. |

The malformed `MCP-Session-Id: System.String[]` requests seen during exploration
came from separate ad-hoc PowerShell session handling. They were not generated
by the normal `mcp_discover.ps1` flow, which obtains one header value as a
string. New helpers should reuse a verified client path or validate that a
single scalar session ID was obtained before sending it.

## Method Scope

| Method | Intended use | Session lifetime requirement |
|---|---|---|
| `resources/read` | Read one known URI and finish. | One request is sufficient. Prefer a client such as Inspector that owns its transport lifecycle. |
| `resources/list` | Discover currently published concrete resources. | One list request; already included in initial `mcp_discover.ps1` output. |
| `resources/templates/list` | Discover URI patterns that can be read. | One list request; no resource subscription is needed. |
| `resources/subscribe` | Request update notifications for a specific URI. | Subscription belongs to the current session and requires its active SSE notification path to observe events. |
| `resources/unsubscribe` | Stop notifications for one URI while retaining the session. | Must use the same active session that owns the subscription. |

An `MCP-Session-Id` saved in a discovery artifact is evidence for that run, not
a reusable session handle. The current discovery script deletes its session on
exit. A new invocation creates a new ID. If a bounded watcher exits and sends
`DELETE`, all subscriptions for that session end immediately; the server's
idle-session timeout is not what ends them in that case.

## Proposal

### Discovery Lists

Extend the initial discovery snapshot with `resources/templates/list`, stored
separately from `resources/list` (for example, as `resource_templates`). The
two responses have different meanings: one contains concrete published URIs,
the other URI templates. The current templates are static, so fetching them
does not require SSE monitoring.

If a future `notifications/resources/list_changed` event can affect template
definitions, refresh both `resources/list` and `resources/templates/list`.
Keep the existing `-WatchSeconds` behavior bounded and do not change it into a
resident process.

### One-Shot Reads

Keep one-URI reads independent of the watcher lifecycle. Use the Inspector CLI
for ad-hoc reads. Add a small `-Uri` wrapper only if repeated manual reads
justify maintaining one; if added, prefer reusing a standard client path over
duplicating MCP session and HTTP header handling.

Do not depend on the current server accepting a POST without an MCP session
header as a general interoperability guarantee. When a client initializes a
session, it must keep the returned session ID as a scalar string and use that
same ID for subsequent session-bound requests.

### Optional Bounded Subscriptions

Consider adding an opt-in `-SubscribeUri` string-array parameter to
`mcp_discover.ps1`. Require `-WatchSeconds` to be greater than zero when this
parameter is supplied. For each configured URI, the script would:

1. Use the session it already created; do not initialize another session.
2. Open the session's SSE stream and send `resources/subscribe` for the URI.
3. Record each `notifications/resources/updated` event.
4. For a matching event, call `resources/read` for that URI on the same
   session and retain either the response or an explicit read error.
5. On graceful exit, close the SSE stream and `DELETE` the session.

The bounded mode observes changes only during that invocation. Because it
deletes the session on exit, a separate `resources/unsubscribe` immediately
before `DELETE` is unnecessary. If a future client keeps the session alive
after stopping one URI, it should explicitly unsubscribe that URI.

Subscriptions must be explicit and limited to the requested URI list; the
script should not subscribe to every published Memory resource or read every
Memory document automatically.

### Memory Notification Coverage

The watcher should treat `notifications/resources/updated` as an invalidation
signal, not as the updated document. It should read the notified URI to obtain
current content. It must also avoid interpreting the absence of a notification
as proof that content is unchanged.

Before promising useful notifications for Memory, classify the modules by
whether their update events republish the resource or only mark its live cache
dirty. Add or adjust publish behavior only in a separate implementation task;
this proposal does not assume that all Memory resources currently notify.

### Long-Lived Observation

The bounded `mcp_discover.ps1 -WatchSeconds` mode is suitable for a short,
explicit observation window. It is not a way to preserve subscriptions across
commands because it deletes its session on exit. Long-lived observation should
use the separate process proposed in
[mcp-client-watcher-proposal.md](mcp-client-watcher-proposal.md). That
process must retain one session, keep one SSE stream, handle server pings, and
reinitialize after a server restart or expired session.

The current server sends pings every 60 seconds, closes an SSE stream when a
ping is unanswered for 30 seconds, and expires a session after 300 idle
seconds. These are server implementation values, not client-configurable
guarantees.

## Proposed Command Surface

The exact parameter names are open. One bounded discovery run could look like:

```powershell
.\tests\mcp_discover.ps1 `
  -WatchSeconds 60 `
  -SubscribeUri @(
    "morrowind://memory/player/index.json",
    "morrowind://memory/player/vitals.json"
  ) `
  -OutputPath .\tests\logs\game_progression\<run-id>\discovery.json
```

Without `-SubscribeUri`, the script would retain its current bounded catalog
watch behavior. A one-shot read remains separate, for example through
`@modelcontextprotocol/inspector` with `--method resources/read --uri <uri>`.

## Validation Plan

Before implementation, focused tests should establish:

1. Initial discovery captures `resources/templates/list` separately from
   `resources/list`.
2. A one-shot Inspector `resources/read` returns the requested URI content
   without relying on a session ID from a previous process.
3. A subscribed URI receives `notifications/resources/updated` after a
   confirmed republish, and the follow-up `resources/read` returns current
   content.
4. An unrelated URI does not produce a notification for the subscription.
5. `resources/unsubscribe` stops notifications for that URI while the session
   remains active; deleting the session removes all its subscriptions.
6. The bounded watcher closes its stream and deletes its session on normal exit
   and on error.
7. Resource-specific Memory tests distinguish republished updates from
   dirty-only cache invalidations.
8. Session IDs are validated as one non-empty scalar value before use in a
   header.

No full replay or persistent watcher is required to validate the one-shot
`resources/read` helper. Live SSE coverage should use the existing
[tests/sse_test.ps1](../tests/sse_test.ps1) and verify actual resource-update
notifications, not only the generic `notifications/message` path.

## Open Decisions

| ID | Decision | Evidence needed |
|---|---|---|
| MRO-01 | Add `resources/templates/list` to `mcp_discover.ps1`. | Confirm consumers want template metadata in the initial discovery artifact. |
| MRO-02 | Add opt-in bounded `-SubscribeUri` support to `mcp_discover.ps1`, or keep it catalog-only. | A real progression workflow that benefits from observing a specific resource during `-WatchSeconds`. |
| MRO-03 | Add a dedicated one-shot `resources/read` wrapper, or rely on Inspector CLI. | Frequency of manual reads and whether a thin repository wrapper materially improves use. |
| MRO-04 | Which Memory resources should emit update notifications on each meaningful state change? | Event-by-event review and focused tests of publish versus dirty-only behavior. |
| MRO-05 | Should `resources/list_changed` refresh the templates list as well as concrete resources? | Whether template definitions can change at runtime. |

Until these decisions are resolved and implemented separately, Inspector remains
the one-shot resource-read path, `mcp_discover.ps1` remains bounded discovery,
and the long-lived watcher remains an independent proposal.
