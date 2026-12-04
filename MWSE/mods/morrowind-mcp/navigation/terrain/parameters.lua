--- Internal terrain-navigation tuning parameters.
--- These values are implementation details and must not be persisted in the user-facing mod configuration.
---@class MCP.TerrainParameters
---@field interval number Distance in world units between adjacent terrain samples.
---@field maxSlopeDegrees number Steepest terrain normal accepted for walking.
---@field maxClimb number Maximum upward discontinuity between support surfaces; not a continuous-slope rise cap.
---@field maxDrop number Provisional maximum downward support transition; not a measured damage-free guarantee.
---@field supportSearchMilliseconds number Active-work limit for frame-resumable support search, distinct from synchronous requests.
---@field supportScopeMargins number[] Widening horizontal margins around a LAND-unverified span for local support search.
---@field landSearchShare integer LAND+obstacle searches per layered stage before the span is escalated to local support search.
---@field partialReserveFraction number Share of attempt work and wall time withheld from support search when a partial route is requested.
---@field clearanceMargin number Horizontal margin added to the body half-width; geometry inside it marks a clear edge tight.
---@field tightCostMultiplier number Routing cost multiplier for tight edges; tight edges stay passable.
---@field budgetMode MCP.TerrainGridBudgetMode Per-frame builder stopping policy.
---@field maxSamplesPerFrame integer Sample limit used by samples and hybrid modes.
---@field maxMillisecondsPerFrame number Time limit used by time and hybrid modes.
---@field timeCheckInterval integer Samples processed between elapsed-time checks.
---@field searchLimits MCP.SearchLimits? Request-wide search limits, independent of builder slices.
---@field clock (fun(): number)? Injectable search clock in seconds.

---@type MCP.TerrainParameters
local parameters = {
    interval = 128,
    maxSlopeDegrees = 46,
    maxClimb = 34,
    maxDrop = 133,
    supportSearchMilliseconds = 5000,
    supportScopeMargins = { 256, 512, 1024 },
    landSearchShare = 8,
    partialReserveFraction = 0.1,
    clearanceMargin = 0,
    tightCostMultiplier = 2,
    budgetMode = "hybrid",
    maxSamplesPerFrame = 64,
    maxMillisecondsPerFrame = 2,
    timeCheckInterval = 16,
    searchLimits = require("morrowind-mcp.navigation.search_budget").defaults,
}

return parameters
