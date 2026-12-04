local sourceModule = require("morrowind-mcp.navigation.supports.source")
local graphModule = require("morrowind-mcp.navigation.supports.graph")
local search = require("morrowind-mcp.navigation.terrain.search")
local budgets = require("morrowind-mcp.navigation.search_budget")
local defaults = require("morrowind-mcp.navigation.terrain.parameters")

---@class MCP.SupportPath
---@field positions MCP.PathfindingPosition[]
---@field indices integer[] Support node indices parallel to `positions`.
---@field cellIds MCP.CellIdentityKey[]
---@field transitions string[] Always `support`.
---@field cost number
---@field endpoint MCP.PathfindingPosition
---@field supportStaticNodes integer Nodes standing on static geometry rather than LAND.
---@field tightEdges integer
---@field tightLength number Horizontal length of tight connections.

---@class MCP.SupportRouteParams
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field start { position: MCP.PathfindingPosition } Verified LAND entry or the actual start.
---@field destination { position: MCP.PathfindingPosition }
---@field exit MCP.PathfindingPosition? Exact LAND anchor to reach; absent targets the destination region.
---@field scope MCP.PathfindingPosition[]? LAND-unverified span; absent searches without a scope.
---@field margins number[]? Scope margins tried in order.
---@field parameters MCP.TerrainParameters?
---@field arrivalRadius number? Default 48.
---@field clock (fun(): number)?
---@field maxSeconds number?
---@field maxExpansions integer?
---@field maxSearches integer?
---@field maxBakeOperations integer?
---@field maxSearchMilliseconds number? Active search time, excluding cold geometry indexing.
---@field sliceOperations integer?
---@field sliceMilliseconds number?

---@class MCP.SupportRoute
---@field service MCP.ObstacleService
---@field terrain MCP.TerrainGridManager
---@field start { position: MCP.PathfindingPosition }
---@field destination { position: MCP.PathfindingPosition }
---@field exit MCP.PathfindingPosition?
---@field scope MCP.PathfindingPosition[]?
---@field margins number[]
---@field arrivalRadius number
---@field state MCP.RouteAttemptState
---@field reason string?
---@field searchComplete boolean?
---@field generation integer Service generation this attempt reads.
---@field revision integer Service revision last reconciled against the scope.
---@field clock fun(): number
---@field started number
---@field maxSeconds number
---@field maxExpansions integer
---@field maxSearches integer
---@field maxBakeOperations integer
---@field maxSearchMilliseconds number
---@field sliceOperations integer
---@field sliceMilliseconds number
---@field parameters MCP.SupportParameters
---@field searches integer
---@field expansions integer
---@field workOperations integer Resumes and budget work, bounded by `maxBakeOperations`.
---@field activeSeconds number Work time inside frame slices.
---@field geometrySeconds number Share of `activeSeconds` spent on cold geometry indexing.
---@field active boolean
---@field geometryRequest MCP.ObstacleJob
---@field geometryStarted number?
---@field sliceStarted number?
---@field sliceWorkStarted integer?
---@field thread thread?
---@field budget MCP.SearchBudget?
---@field source MCP.SupportSource?
---@field graph MCP.SupportGraph?
---@field scopeCells table<integer, table<integer, boolean>>? 128-unit squares the current pass may read.
---@field scopeMargin number?
---@field best MCP.TerrainSearchRecord? Settled record closest to the goal.
---@field bestDistance number? Squared horizontal goal distance of `best`.
---@field path MCP.SupportPath?
---@field partialPath MCP.SupportPath? Verified chain to `best` after a partial-eligible failure.
---@field completedAt number?
---@field completedBakeOperations integer?
---@field error string?
---@field visibleSignature string?
local this = {}

--- Local support search between LAND-verified anchors. Geometry and support data belong to spatial services.
--- `exit` is an exact LAND anchor; without it the destination region is the goal. `scope` points bound the search.
---@param params MCP.SupportRouteParams
---@return MCP.SupportRoute
function this.new(params)
    local clock = params.clock or require("socket").gettime
    local tuning = params.parameters or params.terrain.parameters or defaults
    local instance = { service = params.service, terrain = params.terrain, start = params.start, destination = params.destination,
        exit = params.exit, scope = params.scope, margins = params.margins or tuning.supportScopeMargins or { 256, 512, 1024 },
        arrivalRadius = params.arrivalRadius or 48, state = "planning", generation = params.service.generation,
        revision = params.service.revision or 0,
        clock = clock, started = clock(), maxSeconds = params.maxSeconds or 60,
        maxExpansions = params.maxExpansions or 200000, maxSearches = params.maxSearches or 32,
        maxBakeOperations = params.maxBakeOperations or 2000000,
        maxSearchMilliseconds = params.maxSearchMilliseconds or tuning.supportSearchMilliseconds or 1000,
        sliceOperations = params.sliceOperations or 512, sliceMilliseconds = params.sliceMilliseconds or 2,
        parameters = { maxSlopeDegrees = tuning.maxSlopeDegrees, maxClimb = tuning.maxClimb, maxDrop = tuning.maxDrop or 133,
            clearanceMargin = params.service.clearanceMargin or 0, tightCostMultiplier = tuning.tightCostMultiplier or 1 },
        searches = 0, expansions = 0, workOperations = 0, activeSeconds = 0, geometrySeconds = 0, active = false }
    setmetatable(instance, { __index = this })
    instance.geometryRequest = instance.service:RequestGeometry(instance)
    return instance
end

--- Work seconds inside frame slices, including the slice in progress.
---@return number
function this:ActiveTime()
    return self.activeSeconds + self.clock() - (self.sliceStarted or self.clock())
end

--- Active seconds excluding cold geometry indexing, which must not consume the search deadline.
---@return number
function this:SearchTime()
    local now = self:ActiveTime()
    return now - self.geometrySeconds - (self.geometryStarted and now - self.geometryStarted or 0)
end

--- Cold mesh acquisition/indexing is generation work, still bounded by the same frame and attempt quotas.
function this:BeginGeometry() self.geometryStarted = self:ActiveTime() end
function this:EndGeometry()
    self.geometrySeconds = self.geometrySeconds + self:ActiveTime() - self.geometryStarted
    self.geometryStarted = nil
end

local partialReasons = { no_path = true, search_limit = true, obstacle_limit = true }

--- Fail the attempt and release its reads and demand.
---@param reason string
function this:Finish(reason)
    self.reason, self.state = reason, "failed"
    self.searchComplete = (reason == "no_path" and not self.scope) or reason == "terrain_unsupported"
    -- The closest settled chain is verified support, valid only within the generation that produced it.
    if partialReasons[reason] and self.best and self.generation == self.service.generation then
        local ok, path = pcall(self.Reconstruct, self, self.best, true)
        if ok then self.partialPath = path end
    end
    self.service:ReleaseRead(self)
    self.service:ReleaseDemand(self)
    self.thread = nil
end

--- Stop without a failure reason; no partial chain is kept.
function this:Cancel()
    self.state = "cancelled"
    self.service:ReleaseRead(self)
    self.service:ReleaseDemand(self)
    self.thread = nil
end

--- Reconstruct only verified predecessor connections; no diagnostic frontier or raw target origin is appended.
---@param record MCP.TerrainSearchRecord Goal or settled record.
---@param immediate boolean? Run without yielding, outside the search coroutine.
---@return MCP.SupportPath
function this:Reconstruct(record, immediate)
    local yield = immediate and function() end or coroutine.yield
    local records = {}
    while record do
        if #records >= 4096 then error({ reason = "search_limit", message = "Support reconstruction limit reached." }) end
        records[#records + 1] = record
        record = record.previous
        yield()
    end
    local positions, indices, cellIds, transitions = {}, {}, {}, {}
    local staticNodes, tightEdges, tightLength = 0, 0, 0
    ---@param position MCP.PathfindingPosition
    ---@param node MCP.SupportNode Node whose connection contains `position`.
    local function Append(position, node)
        local previous = positions[#positions]
        if not previous or previous.x ~= position.x or previous.y ~= position.y or previous.z ~= position.z then
            positions[#positions + 1] = { x = position.x, y = position.y, z = position.z }
            indices[#indices + 1], cellIds[#cellIds + 1], transitions[#transitions + 1] = node.index, node.grid.cellId, "support"
        end
    end
    for index = #records, 1, -1 do
        local entry = records[index]
        if entry.node.support.kind == "static" then staticNodes = staticNodes + 1 end
        if index == #records then Append(entry.node.position, entry.node) end
        if entry.tight then
            local previous = positions[#positions]
            tightEdges = tightEdges + 1
            for _, position in ipairs(entry.connection or {}) do
                tightLength = tightLength + math.sqrt((position.x - previous.x) ^ 2 + (position.y - previous.y) ^ 2)
                previous = position
            end
        end
        for _, position in ipairs(entry.connection or {}) do Append(position, entry.node) end
        yield()
    end
    return { positions = positions, indices = indices, cellIds = cellIds, transitions = transitions,
        cost = records[1].cost, endpoint = positions[#positions], supportStaticNodes = staticNodes,
        tightEdges = tightEdges, tightLength = tightLength }
end

--- Local scopes widen around the span LAND could not verify; they never fall back to an unrestricted route.
---@param margin number
---@return fun(position: { x: number, y: number }): boolean allowed
function this:Scope(margin)
    local cells, size = {}, 128
    ---@param x number
    ---@param y number
    ---@param radius number
    local function Mark(x, y, radius)
        for column = math.floor((x - radius) / size), math.floor((x + radius) / size) do
            local rows = cells[column] or {}
            cells[column] = rows
            for row = math.floor((y - radius) / size), math.floor((y + radius) / size) do rows[row] = true end
        end
    end
    Mark(self.start.position.x, self.start.position.y, margin)
    for _, point in ipairs(self.scope) do Mark(point.x, point.y, margin) end
    local goal = self.exit or self.destination.position
    Mark(goal.x, goal.y, margin + (self.exit and 0 or self.arrivalRadius))
    self.scopeCells = cells
    return function(position)
        local rows = cells[math.floor(position.x / size)]
        return rows ~= nil and rows[math.floor(position.y / size)] == true
    end
end

--- Body of the search coroutine. Each scope margin is one pass with a fresh graph over the shared source cache.
function this:Search()
    self.searches = self.searches + 1
    self.budget = budgets.new({ maxExpansions = self.maxExpansions, maxMilliseconds = self.maxSearchMilliseconds }, function()
        return self:SearchTime()
    end)
    local originalWork = self.budget.Work
    self.budget.Work = function(current)
        self.workOperations = self.workOperations + 1
        if not originalWork(current) then return false end
        if current.operations % math.min(32, self.sliceOperations) == 0
            and (self.workOperations - self.sliceWorkStarted >= self.sliceOperations
                or (self.clock() - self.sliceStarted) * 1000 >= self.sliceMilliseconds) then
            coroutine.yield()
        end
        return true
    end
    local work = function()
        if not self.budget:Work() then error("Support search budget exhausted.") end
    end
    local source = self.service.supportSource
    local policy = self.parameters
    if not source or source.generation ~= self.generation or source.parameters.maxClimb ~= policy.maxClimb
        or source.parameters.maxDrop ~= policy.maxDrop or source.parameters.maxSlopeDegrees ~= policy.maxSlopeDegrees
        or source.parameters.clearanceMargin ~= policy.clearanceMargin
        or source.parameters.tightCostMultiplier ~= policy.tightCostMultiplier then
        source = sourceModule.new({ terrain = self.terrain, service = self.service, parameters = policy, work = work,
            beginGeometry = function() self:BeginGeometry() end, endGeometry = function() self:EndGeometry() end })
        source.generation = self.generation
        self.service.supportSource = source
    else
        source.work = work
        source.beginGeometry = function() self:BeginGeometry() end
        source.endGeometry = function() self:EndGeometry() end
    end
    source.pending, source.unavailable, source.unknown = false, false, false
    source.rejected, source.rejectionExamples, source.selected = {}, {}, {}
    source.sampleQueries = 0
    self.source = source
    local goal = self.exit or self.destination.position
    local reached
    for pass, margin in ipairs(self.scope and self.margins or { false }) do
        if pass > 1 then self.searches = self.searches + 1 end
        if self.searches > self.maxSearches then self:Finish("search_limit"); return end
        self.scopeMargin = margin or nil
        self.graph = graphModule.new({ source = source, adaptive = true, allowedPosition = margin and self:Scope(margin) or nil })
        self.service.supportGraph = self.graph
        local start = self.graph:Start(self.start.position)
        if not start then
            self:Finish(source.pending and "terrain_pending" or (source.unavailable and "terrain_unavailable"
                or "support_start_unavailable"))
            return
        end
        local options = { budget = self.budget, walkOnly = true, route = true,
            goalRegion = { position = goal, radius = self.exit and 0 or self.arrivalRadius },
            getNeighbors = function(node, budget, settled) return self.graph:Neighbors(node, budget, settled) end,
            goalAt = function(node)
                if self.exit then return self.graph:Reach(node, self.exit) end
                return self.graph:Goal(node, self.destination.position, self.arrivalRadius)
            end,
            onSettled = function(record)
                local position = record.node.position
                local distance = (position.x - goal.x) ^ 2 + (position.y - goal.y) ^ 2
                if not self.bestDistance or distance < self.bestDistance then self.best, self.bestDistance = record, distance end
            end }
        local _, complete = search.Run(start, {}, options)
        self.expansions = self.budget.expansions
        if not complete then self:Finish("search_limit"); return end
        if options.reachedGoal then reached = options.reachedGoal; break end
    end
    if not reached then
        self:Finish(source.pending and "terrain_pending" or (source.unknown and "support_unavailable"
            or (source.unavailable and "terrain_unavailable" or "no_path")))
        return
    end
    self.path = self:Reconstruct(reached)
    self.service.supportPath = self.path
    self.state, self.searchComplete = "ready", true
    self.completedAt = self.clock()
    self.completedBakeOperations = self.workOperations
    self.service:ReleaseRead(self)
    self.service:ReleaseDemand(self)
end

--- A scoped source change matters only where this search reads: its 128-unit scope squares, padded by the body.
--- An unscoped search that has started reads anywhere, so any change ends it.
---@param bounds MCP.ObstaclePlanarBounds
---@return boolean
function this:ScopeOverlaps(bounds)
    local cells = self.scopeCells
    if not cells then return self.thread ~= nil end
    local profile, size = self.service.profile, 128
    local padding = (profile and profile.halfWidth or 0) + (self.service.clearanceMargin or 0)
    for column = math.floor((bounds.min.x - padding) / size), math.floor((bounds.max.x + padding) / size) do
        local rows = cells[column]
        if rows then
            for row = math.floor((bounds.min.y - padding) / size), math.floor((bounds.max.y + padding) / size) do
                if rows[row] then return true end
            end
        end
    end
    return false
end

--- All geometry yields and search checkpoints are resumed inside the same bounded frame slice.
function this:Step()
    if self.state ~= "planning" then return end
    if self.generation ~= self.service.generation then self:Finish("obstacle_invalidated"); return end
    if self.service.revision and self.revision ~= self.service.revision then
        if self.service:ChangedSince(self.revision, function(bounds) return self:ScopeOverlaps(bounds) end) then
            self:Finish("obstacle_invalidated")
            return
        end
        self.revision = self.service.revision
    end
    if self.clock() - self.started >= self.maxSeconds or self.workOperations >= self.maxBakeOperations then self:Finish("obstacle_limit"); return end
    if self.geometryRequest.state == "unavailable" then self:Finish("support_unavailable"); return end
    if self.geometryRequest.state ~= "ready" then return end
    if not self.thread then
        self.service:AcquireRead(self)
        self.thread = coroutine.create(function() self:Search() end)
    end
    self.sliceStarted = self.clock()
    self.sliceWorkStarted = self.workOperations
    local thread = self.thread
    for _ = 1, self.sliceOperations do
        local ok, message = coroutine.resume(thread)
        self.workOperations = self.workOperations + 1
        if not ok then
            self.error = type(message) == "table" and message.message or tostring(message)
            self:Finish(type(message) == "table" and message.reason
                or (self.budget and self.budget.limited and "search_limit" or "support_unavailable"))
            break
        end
        if coroutine.status(thread) == "dead" then self.thread = nil; break end
        if self.workOperations - self.sliceWorkStarted >= self.sliceOperations
            or (self.clock() - self.sliceStarted) * 1000 >= self.sliceMilliseconds then break end
    end
    self.activeSeconds = self.activeSeconds + self.clock() - self.sliceStarted
    if self.source and self.service.onChanged then
        local signature = self.state .. "/" .. math.floor(#self.source.selected / 32)
            .. "/" .. math.floor(#(self.graph and self.graph.connections or {}) / 64)
        if signature ~= self.visibleSignature then
            self.visibleSignature = signature
            self.service.onChanged("obstacles")
        end
    end
end

--- Detached diagnostic state for route polling and evidence; reading it never requests work.
---@return table
function this:GetState()
    return { state = self.state, route_planner = "support", generation = self.generation,
        arrival_radius = self.arrivalRadius, requested_position = self.destination.position,
        selected_goal_position = self.path and self.path.endpoint, body_profile = self.service.profile,
        searches = self.searches, expansions = self.budget and self.budget.expansions or self.expansions,
        bake_operations = self.workOperations, pending = #self.service.queue,
        blocked_edges = self.graph and self.graph.blockedEdges or 0, unknown_edges = self.source and self.source.unknown and 1 or 0,
        validated_connections = self.graph and #self.graph.connections or 0,
        support_static_nodes = self.path and self.path.supportStaticNodes or 0,
        path_tight_edges = self.path and self.path.tightEdges or 0, path_tight_length = self.path and self.path.tightLength or 0,
        clearance_margin = self.parameters.clearanceMargin,
        entry_position = self.start.position, exit_position = self.exit, scope_margin = self.scopeMargin,
        closest_verified_position = self.best and self.best.node.position,
        closest_support_kind = self.best and self.best.node.support.kind,
        closest_support_reference = self.best and self.best.node.support.reference_id,
        rejected_connections = self.graph and self.graph.rejected or {},
        rejection_examples = self.graph and self.graph.rejectionExamples or {},
        remaining_distance_xy = self.bestDistance and math.sqrt(self.bestDistance),
        cached_samples = self.source and self.source.pointCount or 0,
        support_queries = self.source and self.source.sampleQueries or 0,
        support_queries_per_expansion = self.source and self.source.sampleQueries / math.max(1, self.budget and self.budget.expansions or 0) or 0,
        evicted_samples = self.source and self.source.evictedSamples or 0,
        rejected_supports = self.source and self.source.rejected or {},
        rejected_support_examples = self.source and self.source.rejectionExamples or {},
        reason = self.reason, search_complete = self.searchComplete, error = self.error,
        last_search_milliseconds = (self.activeSeconds - self.geometrySeconds) * 1000,
        geometry_build_milliseconds = self.geometrySeconds * 1000, total_work_milliseconds = self.activeSeconds * 1000,
        max_expansions = self.maxExpansions, max_searches = self.maxSearches }
end

return this
