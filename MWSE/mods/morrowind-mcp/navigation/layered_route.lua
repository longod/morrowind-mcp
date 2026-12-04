local obstacleRoute = require("morrowind-mcp.navigation.obstacles.route")
local supportRoute = require("morrowind-mcp.navigation.supports.route")
local budgets = require("morrowind-mcp.navigation.search_budget")
local gridModule = require("morrowind-mcp.navigation.terrain.grid")
local defaults = require("morrowind-mcp.navigation.terrain.parameters")

---@class MCP.LayeredRouteParams
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field start { position: MCP.PathfindingPosition }
---@field destination { position: MCP.PathfindingPosition }
---@field arrivalRadius number?
---@field parameters MCP.TerrainParameters?
---@field allowPartial boolean? Publish a verified partial route when the complete route fails.
---@field clock (fun(): number)?
---@field maxSeconds number?
---@field maxExpansions integer?
---@field maxSearches integer?
---@field maxBakeOperations integer?
---@field maxSearchMilliseconds number?
---@field maxSupportMilliseconds number? Active support search time across all patches.
---@field margins number[]?
---@field landSearches integer?
---@field partialReserve number?
---@field sliceOperations integer?
---@field sliceMilliseconds number?

---@class MCP.LayeredRouteCandidate
---@field positions MCP.PathfindingPosition[] Verified positions from the actual start.
---@field scope string[] Verification layers the candidate consists of, in route order.

---@class MCP.LayeredRoutePartial: MCP.NavigatorPartialRoute
---@field endpoint MCP.PathfindingPosition
---@field remainingDistanceXY number
---@field generation integer Service generation the partial route was verified against.
---@field profile MCP.ObstacleProfile?

--- Indices refer to `path`, the coarse LAND line.
---@class MCP.LayeredRouteSpan
---@field entry integer? Last obstacle-verified sample before the unverified span; nil when the span begins at the start.
---@field exit integer? First sample of the verified suffix to the goal; nil when the goal itself is unverified.
---@field path MCP.TerrainGridPath
---@field verifiedPrefix integer Samples verified from the start along the line.
---@field tightEdges integer? Tight edges of the suffix from `exit`.
---@field tightLength number?

---@class MCP.LayeredRouteFailedPatch
---@field path MCP.SupportPath? Verified chain toward the closest settled support.
---@field span MCP.LayeredRouteSpan
---@field closest MCP.PathfindingPosition?

---@class MCP.LayeredRoutePath
---@field positions MCP.PathfindingPosition[]
---@field endpoint MCP.PathfindingPosition?
---@field supportStaticNodes integer
---@field supportPatches integer
---@field tightEdges integer
---@field tightLength number

---@alias MCP.LayeredRouteStage "land"|"coarse"|"bake"|"support"|"partial"

---@class MCP.LayeredRoute
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field start { position: MCP.PathfindingPosition }
---@field destination { position: MCP.PathfindingPosition }
---@field arrivalRadius number?
---@field parameters MCP.TerrainParameters?
---@field allowPartial boolean
---@field prefixes MCP.LayeredRouteCandidate[] Obstacle-verified prefixes of coarse lines.
---@field state MCP.RouteAttemptState
---@field stage MCP.LayeredRouteStage
---@field generation integer
---@field clock fun(): number
---@field started number
---@field initialOperations integer Service operations when the attempt began.
---@field maxSeconds number
---@field maxExpansions integer
---@field maxSearches integer
---@field maxBakeOperations integer
---@field maxSearchMilliseconds number
---@field maxSupportMilliseconds number
---@field margins number[]
---@field coarseLevel integer Index into `margins` that widens the coarse goal region; 0 uses the target radius alone.
---@field landSearches integer LAND+obstacle searches allowed per land stage.
---@field partialReserve number
---@field sliceOperations integer
---@field sliceMilliseconds number
---@field searches integer
---@field expansions integer
---@field supportOperations integer
---@field supportMilliseconds number
---@field supportStaticNodes integer
---@field tightEdges integer Tight edges of verified suffix pieces.
---@field tightLength number
---@field validatedConnections integer
---@field target { position: MCP.PathfindingPosition, radius: number? } Current LAND target; moves back to each patch entry.
---@field suffix MCP.PathfindingPosition[][] Verified pieces from the current target to the goal, in route order.
---@field patches table[] At most 8 patch summaries.
---@field child MCP.ObstacleRoute|MCP.SupportRoute|nil
---@field work thread? Coarse LAND search.
---@field coarseBudget MCP.SearchBudget?
---@field searchSeconds number?
---@field sliceStarted number?
---@field coarse MCP.TerrainGridPath? Latest coarse LAND line.
---@field destinationLine MCP.TerrainGridPath? First coarse line; partial candidates are ranked along it.
---@field lineCache { points: MCP.PathfindingPosition[], lengths: number[], gap: number }?
---@field jobs (MCP.ObstacleTile|MCP.ObstacleSegment)[]?
---@field startSegment MCP.ObstacleSegment?
---@field placementSegment MCP.ObstacleSegment?
---@field connectorSegment MCP.ObstacleSegment?
---@field span MCP.LayeredRouteSpan?
---@field failedPatch MCP.LayeredRouteFailedPatch?
---@field failure { reason: string, complete: boolean }? Failure reported once partial candidates are collected.
---@field candidates MCP.LayeredRouteCandidate[]?
---@field partialSelected boolean?
---@field partial MCP.LayeredRoutePartial?
---@field endpoint MCP.PathfindingPosition? Region endpoint fixed by the first verified piece that reaches the goal.
---@field path MCP.LayeredRoutePath?
---@field landState table?
---@field supportState table?
---@field landReason string? LAND failure that caused the first escalation.
---@field reason string?
---@field searchComplete boolean?
---@field completedAt number?
---@field completedBakeOperations integer?
---@field error string?
local this = {}
local partialReasons = { support_scope_exhausted = true, search_limit = true, obstacle_limit = true }

---@param first { x: number, y: number }
---@param last { x: number, y: number }
---@return number
local function Horizontal(first, last)
    return math.sqrt((first.x - last.x) ^ 2 + (first.y - last.y) ^ 2)
end

--- LAND+obstacle routing owns every stretch it can verify. Support search runs only on spans it cannot,
--- working backward from the destination so that LAND detours are tried before any earlier static crossing.
---@param params MCP.LayeredRouteParams
---@return MCP.LayeredRoute
function this.new(params)
    local clock = params.clock or require("socket").gettime
    local tuning = params.parameters or params.terrain.parameters or defaults
    return setmetatable({ terrain = params.terrain, service = params.service, start = params.start,
        destination = params.destination, arrivalRadius = params.arrivalRadius, parameters = params.parameters,
        allowPartial = params.allowPartial == true, prefixes = {},
        state = "planning", stage = "land", generation = params.service.generation,
        clock = clock, started = clock(), initialOperations = params.service.operations,
        maxSeconds = params.maxSeconds or 60, maxExpansions = params.maxExpansions or 200000,
        maxSearches = params.maxSearches or 32, maxBakeOperations = params.maxBakeOperations or 2000000,
        maxSearchMilliseconds = params.maxSearchMilliseconds or 1000,
        maxSupportMilliseconds = params.maxSupportMilliseconds or tuning.supportSearchMilliseconds or 1000,
        margins = params.margins or tuning.supportScopeMargins or { 256, 512, 1024 }, coarseLevel = 0,
        landSearches = params.landSearches or tuning.landSearchShare or 8,
        partialReserve = params.partialReserve or tuning.partialReserveFraction or 0.1,
        sliceOperations = params.sliceOperations or 2048, sliceMilliseconds = params.sliceMilliseconds or 2,
        searches = 0, expansions = 0, supportOperations = 0, supportMilliseconds = 0, supportStaticNodes = 0,
        tightEdges = 0, tightLength = 0,
        validatedConnections = 0, target = { position = params.destination.position, radius = params.arrivalRadius },
        suffix = {}, patches = {} }, { __index = this })
end

--- Work charged to this attempt: obstacle bakes since it began plus absorbed support work.
---@return number
function this:BakeOperations()
    return self.service.operations - self.initialOperations + self.supportOperations
end

--- Children receive only what remains of this attempt, so escalation never renews a budget.
---@return table limits Shared services and remaining limits; callers add endpoints before creating a child.
function this:Limits()
    return { terrain = self.terrain, service = self.service, clock = self.clock, parameters = self.parameters,
        maxSeconds = math.max(0, self.maxSeconds - (self.clock() - self.started)),
        maxExpansions = math.max(0, self.maxExpansions - self.expansions),
        maxSearches = math.max(0, self.maxSearches - self.searches),
        maxBakeOperations = math.max(0, self.maxBakeOperations - self:BakeOperations()) }
end

--- Charge a finished or abandoned child's searches, expansions and support work to this attempt.
---@param child MCP.ObstacleRoute|MCP.SupportRoute
function this:Absorb(child)
    self.searches = self.searches + child.searches
    self.expansions = self.expansions + (child.budget and child.budget.expansions or child.expansions)
    if child.workOperations then
        self.supportOperations = self.supportOperations + child.workOperations
        self.supportMilliseconds = self.supportMilliseconds + (child.activeSeconds - child.geometrySeconds) * 1000
        self.validatedConnections = self.validatedConnections + (child.graph and #child.graph.connections or 0)
    end
end

--- Cancel any running child after absorbing its work, then release this attempt's demand.
function this:Release()
    if self.child then
        self:Absorb(self.child)
        self.child:Cancel()
        self.child = nil
    end
    self.work = nil
    self.service:ReleaseDemand(self)
end

--- Fail the attempt. With `allowPartial`, the first eligible failure is held while partial candidates are collected.
---@param reason string
---@param complete boolean? The failure proves no route exists under current sources.
function this:Finish(reason, complete)
    local current = self.generation == self.service.generation
    if not current then self.failure, self.candidates = nil, nil end
    if current and self.allowPartial and not self.failure and partialReasons[reason] then
        self.failure = { reason = reason, complete = complete == true }
        if self:CollectPartial() then return end
    end
    if self.failure then
        if not self.partialSelected then self:SelectPartial() end
        reason, complete = self.failure.reason, self.failure.complete
    end
    self.state, self.reason, self.searchComplete = "failed", reason, complete == true
    self:Release()
    -- A partial route may be walked; a later source restart must not charge that walking time to planning.
    self.completedAt, self.completedBakeOperations = self.clock(), self:BakeOperations()
end

--- Remaining distance along the first obstacle-free LAND line, plus lateral offset and the line's gap to the target.
---@param position { x: number, y: number }
---@return number
function this:Remaining(position)
    local cache = self.lineCache
    if not cache then
        local points = {}
        for _, point in ipairs(self.destinationLine.positions) do points[#points + 1] = point end
        if self.destinationLine.endpoint then points[#points + 1] = self.destinationLine.endpoint end
        local lengths = { 0 }
        for index = 2, #points do lengths[index] = lengths[index - 1] + Horizontal(points[index - 1], points[index]) end
        cache = { points = points, lengths = lengths, gap = Horizontal(points[#points], self.destination.position) }
        self.lineCache = cache
    end
    local points, lengths = cache.points, cache.lengths
    local lateral, along = Horizontal(position, points[1]), 0
    for index = 2, #points do
        local first, last = points[index - 1], points[index]
        local dx, dy = last.x - first.x, last.y - first.y
        local squared = dx * dx + dy * dy
        local scale = squared > 0 and math.clamp(((position.x - first.x) * dx + (position.y - first.y) * dy) / squared, 0, 1) or 0
        local offset = Horizontal(position, { x = first.x + dx * scale, y = first.y + dy * scale })
        if offset < lateral then lateral, along = offset, lengths[index - 1] + scale * math.sqrt(squared) end
    end
    return lengths[#lengths] - along + lateral + cache.gap
end

--- Join verified pieces in order, dropping duplicated joints.
---@param pieces MCP.PathfindingPosition[][]
---@param scope string[]
---@return MCP.LayeredRouteCandidate
local function Candidate(pieces, scope)
    local positions = {}
    for _, piece in ipairs(pieces) do
        for _, position in ipairs(piece) do
            local previous = positions[#positions]
            if not previous or previous.x ~= position.x or previous.y ~= position.y or previous.z ~= position.z then
                positions[#positions + 1] = { x = position.x, y = position.y, z = position.z }
            end
        end
    end
    return { positions = positions, scope = scope }
end

--- Gather contiguous verified pieces from the actual start; a failed patch may need one bounded LAND route to its entry.
---@return boolean waiting True when a LAND route to the patch entry was started and the failure is deferred.
function this:CollectPartial()
    self.candidates = {}
    for _, prefix in ipairs(self.prefixes) do self.candidates[#self.candidates + 1] = prefix end
    local patch = self.failedPatch
    if not patch or not patch.path or #patch.path.positions < 2 then return false end
    local span = patch.span
    if not span.entry then
        self.candidates[#self.candidates + 1] = Candidate({ patch.path.positions }, { "support_patch" })
        return false
    end
    local line = {}
    for index = 1, span.entry do line[index] = span.path.positions[index] end
    if span.entry <= span.verifiedPrefix then
        self.candidates[#self.candidates + 1] = Candidate({ line, patch.path.positions }, { "land_line", "support_patch" })
        return false
    end
    local limits = self:Limits()
    if limits.maxSearches == 0 or limits.maxExpansions == 0 or limits.maxSeconds <= 0
        or limits.maxBakeOperations <= 0 then return false end
    limits.start, limits.destination = self.start, { position = span.path.positions[span.entry] }
    limits.maxSearches = math.min(limits.maxSearches, self.landSearches)
    limits.maxSearchMilliseconds = self.maxSearchMilliseconds
    self.child, self.stage = obstacleRoute.new(limits), "partial"
    return true
end

--- Rank by verified progress along the LAND line; a stop that makes no progress is not published.
function this:SelectPartial()
    self.partialSelected = true
    if not self.destinationLine then return end
    local initial = self:Remaining(self.start.position)
    local best, bestScore, bestDistance
    for _, candidate in ipairs(self.candidates or {}) do
        local stop = candidate.positions[#candidate.positions]
        local score, distance = self:Remaining(stop), Horizontal(stop, self.destination.position)
        if score < initial - 1 and (not best or score < bestScore or (score == bestScore and distance < bestDistance)) then
            best, bestScore, bestDistance = candidate, score, distance
        end
    end
    if not best then return end
    local span, patch = self.span, self.failedPatch
    self.partial = { positions = best.positions, endpoint = best.positions[#best.positions], scope = best.scope,
        reason = self.failure.reason, remainingLineDistance = bestScore, remainingDistanceXY = bestDistance,
        generation = self.generation, profile = self.service.profile,
        frontier = { reason = self.failure.reason, land_target = self.target.position,
            span_entry = span and span.entry and span.path.positions[span.entry] or nil,
            span_exit = span and span.exit and span.path.positions[span.exit] or nil,
            closest_support_position = patch and patch.closest or nil } }
end

--- Stop without a failure reason or a partial route.
function this:Cancel()
    self.state = "cancelled"
    self:Release()
end

--- Join a verified LAND prefix with the verified suffix pieces and finish as ready.
---@param prefix MCP.TerrainGridPath? Nil when the first patch starts at the actual start.
function this:Complete(prefix)
    local positions = {}
    ---@param position MCP.PathfindingPosition
    local function Append(position)
        local previous = positions[#positions]
        if not previous or previous.x ~= position.x or previous.y ~= position.y or previous.z ~= position.z then
            positions[#positions + 1] = { x = position.x, y = position.y, z = position.z }
        end
    end
    for _, position in ipairs(prefix and prefix.positions or {}) do Append(position) end
    for _, piece in ipairs(self.suffix) do
        for _, position in ipairs(piece) do Append(position) end
    end
    local endpoint = self.endpoint or (prefix and prefix.endpoint)
    self.path = { positions = positions, endpoint = endpoint and { x = endpoint.x, y = endpoint.y, z = endpoint.z },
        supportStaticNodes = self.supportStaticNodes, supportPatches = #self.suffix,
        tightEdges = self.tightEdges + (prefix and prefix.tightEdges or 0),
        tightLength = self.tightLength + (prefix and prefix.tightLength or 0) }
    self.state, self.searchComplete = "ready", true
    self.completedAt = self.clock()
    self.completedBakeOperations = self:BakeOperations()
    self:Release()
end

--- Finish with a complete LAND route, or move to the coarse stage when only LAND verification failed.
---@param child MCP.ObstacleRoute
function this:Land(child)
    self.landState = child:GetState()
    if child.state == "ready" then self:Complete(child.path); return end
    -- Rejecting region endpoints one search at a time must not consume the escalation's share of the attempt.
    local shareSpent = child.reason == "search_limit" and child.searches >= child.maxSearches
        and self.searches < self.maxSearches
    if child.reason ~= "no_path" and child.reason ~= "requires_travel_activation" and not shareSpent then
        self:Finish(child.reason, child.searchComplete)
        return
    end
    self.landReason = self.landReason or child.reason
    self.stage = "coarse"
end

--- The obstacle-free LAND line marks where LAND verification breaks; it is never followed without verification.
function this:Coarse()
    if not self.work then
        if self.searches >= self.maxSearches then self:Finish("search_limit"); return end
        self.searches = self.searches + 1
        self.searchSeconds, self.sliceStarted = 0, self.clock()
        local budget = budgets.new({ maxExpansions = math.max(0, self.maxExpansions - self.expansions),
            maxMilliseconds = self.maxSearchMilliseconds }, function()
            return self.searchSeconds + self.clock() - self.sliceStarted
        end)
        local work, operations = budget.Work, 0
        budget.Work = function(current)
            if not work(current) then return false end
            operations = operations + 1
            if operations >= self.sliceOperations
                or (operations % 128 == 0 and (self.clock() - self.sliceStarted) * 1000 >= self.sliceMilliseconds) then
                self.searchSeconds = self.searchSeconds + self.clock() - self.sliceStarted
                coroutine.yield()
                self.sliceStarted, operations = self.clock(), 0
            end
            return true
        end
        self.coarseBudget = budget
        -- A region with no LAND entry is approached from the nearest LAND anchor; support search finishes it.
        local radius = self.target.radius and self.target.radius + (self.margins[self.coarseLevel] or 0)
        self.work = coroutine.create(function()
            local _, path, reason, details = self.terrain:FindPath(self.start, { position = self.target.position },
                { validateObstacles = false, arrivalRadius = radius, budget = budget })
            return path, reason, details
        end)
    end
    self.sliceStarted = self.clock()
    local ok, path, reason = coroutine.resume(self.work)
    if not ok then self.error = tostring(path); self:Finish("terrain_unavailable"); return end
    if coroutine.status(self.work) ~= "dead" then return end
    self.work = nil
    self.expansions = self.expansions + self.coarseBudget.expansions
    if not path and reason == "no_path" and self.target.radius and self.coarseLevel < #self.margins then
        self.coarseLevel = self.coarseLevel + 1
        return
    end
    if not path then
        -- LAND-only failure cannot prove that static surfaces offer no route.
        local final = reason == "no_path" and self.landReason or reason or "no_path"
        self:Finish(final, final == "requires_travel_activation")
        return
    end
    self.coarse, self.jobs = path, {}
    self.destinationLine = self.destinationLine or path
    local seen = {}
    ---@param job MCP.ObstacleTile|MCP.ObstacleSegment|false|nil
    local function Require(job)
        if job and not seen[job] then seen[job] = true; self.jobs[#self.jobs + 1] = job end
    end
    for index, cellId in ipairs(path.cellIds) do
        Require(self.service:RequestTile(self.terrain.grids[cellId], path.indices[index], self))
    end
    local last = path.positions[#path.positions]
    local goal = self.target.radius and (path.endpoint or last) or self.target.position
    self.startSegment = self.service:RequestSegment(self.start.position, path.positions[1], self, 1)
    self.placementSegment = self.target.radius and self.coarseLevel == 0 and self.service:RequestSegment(goal, goal, self, 1) or nil
    self.connectorSegment = self.coarseLevel == 0 and (goal.x ~= last.x or goal.y ~= last.y or goal.z ~= last.z)
        and self.service:RequestSegment(last, goal, self, 1) or nil
    Require(self.startSegment)
    Require(self.placementSegment)
    Require(self.connectorSegment)
    self.stage = "bake"
end

--- Wait for the coarse line's tiles and segments, then escalate its last unverified span.
function this:Bake()
    for _, job in ipairs(self.jobs) do
        if job.state == "unavailable" or job.state == "cancelled" then self:Finish("obstacle_unavailable"); return end
        -- A scoped source change dropped a result this line depended on; derive the line again.
        if job.state == "invalidated" then self.stage = "coarse"; return end
        if job.state ~= "ready" then return end
    end
    self:Escalate()
end

--- Escalate only the last unverified span; everything before its entry goes back to LAND+obstacle routing.
function this:Escalate()
    local path, service = self.coarse --[[@as MCP.TerrainGridPath]], self.service
    local count = #path.positions
    local nodeClear, edgeClear, nodeTight, edgeTight = {}, {}, {}, {}
    ---@param state MCP.ObstacleClearance?
    ---@return boolean
    local function Passable(state) return state == "clear" or state == "tight" end
    for index = 1, count do
        local grid, sample = self.terrain.grids[path.cellIds[index]], path.indices[index]
        local nodeState = service:GetNode(grid, sample)
        nodeClear[index], nodeTight[index] = Passable(nodeState), nodeState == "tight"
        edgeClear[index] = true
        if index < count and path.transitions[index + 1] == "walk" then
            edgeClear[index] = false
            for _, direction in ipairs(gridModule.directions) do
                if grid:GetNeighborIndex(sample, direction) == path.indices[index + 1] then
                    local edgeState = service:GetEdge(grid, sample, direction)
                    edgeClear[index], edgeTight[index] = Passable(edgeState), edgeState == "tight"
                    break
                end
            end
        end
    end
    --- Tight walk edges and their horizontal length between two line indices.
    ---@param first integer
    ---@param last integer
    ---@return integer edges
    ---@return number length
    local function LineTight(first, last)
        local edges, length = 0, 0
        for index = first, last - 1 do
            if path.transitions[index + 1] == "walk" and (edgeTight[index] or nodeTight[index] or nodeTight[index + 1]) then
                edges, length = edges + 1, length + Horizontal(path.positions[index], path.positions[index + 1])
            end
        end
        return edges, length
    end
    ---@param segment MCP.ObstacleSegment? Absent segments impose no condition.
    ---@return boolean
    local function Clear(segment) return not segment or Passable(segment.result) end
    local verified = 0
    if Clear(self.startSegment) then
        for index = 1, count do
            if not nodeClear[index] then break end
            verified = index
            if not edgeClear[index] then break end
        end
    end
    if self.allowPartial and verified > 0 then
        local positions = {}
        for index = 1, verified do positions[index] = path.positions[index] end
        self.prefixes[#self.prefixes + 1] = Candidate({ positions }, { "land_line" })
    end
    local exit
    if self.coarseLevel == 0 and nodeClear[count] and Clear(self.placementSegment) and Clear(self.connectorSegment) then
        exit = count
        while exit > 1 and nodeClear[exit - 1] and edgeClear[exit - 1] do exit = exit - 1 end
        if exit == 1 and Clear(self.startSegment) then
            local edges, length = LineTight(1, count)
            self.tightEdges, self.tightLength = self.tightEdges + edges, self.tightLength + length
            self:Complete(path)
            return
        end
    end
    local entry
    for index = (exit or count + 1) - 1, 1, -1 do
        if nodeClear[index] then entry = index; break end
    end
    local scope = {}
    for index = entry or 1, exit or count do scope[#scope + 1] = path.positions[index] end
    if not exit and path.endpoint then scope[#scope + 1] = path.endpoint end
    self.span = { entry = entry, exit = exit, path = path, verifiedPrefix = verified }
    if exit then self.span.tightEdges, self.span.tightLength = LineTight(exit, count) end
    local limits = self:Limits()
    if limits.maxSearches == 0 then self:Finish("search_limit"); return end
    limits.start = { position = entry and path.positions[entry] or self.start.position }
    limits.destination, limits.arrivalRadius = { position = self.target.position }, self.target.radius
    limits.exit = exit and path.positions[exit] or (not self.target.radius and self.target.position or nil)
    limits.scope = scope
    limits.margins = self.margins
    limits.maxSearchMilliseconds = math.max(0, self.maxSupportMilliseconds - self.supportMilliseconds)
    if self.allowPartial then
        -- An exhausted patch must leave work and time to verify a LAND route to its entry.
        limits.maxBakeOperations = math.max(0, limits.maxBakeOperations - self.maxBakeOperations * self.partialReserve)
        limits.maxSeconds = math.max(0, limits.maxSeconds - self.maxSeconds * self.partialReserve)
    end
    self.child, self.stage = supportRoute.new(limits), "support"
end

--- Prepend a verified support patch and route LAND toward its entry; a failed patch ends the attempt.
---@param child MCP.SupportRoute
function this:Patch(child)
    local span = self.span --[[@as MCP.LayeredRouteSpan]]
    self.supportState = child:GetState()
    if #self.patches < 8 then
        self.patches[#self.patches + 1] = { entry = child.start.position, exit = child.exit, state = child.state,
            reason = child.reason, scope_margin = child.scopeMargin,
            expansions = child.budget and child.budget.expansions or child.expansions,
            support_static_nodes = child.path and child.path.supportStaticNodes or 0,
            validated_connections = child.graph and #child.graph.connections or 0,
            search_milliseconds = (child.activeSeconds - child.geometrySeconds) * 1000 }
    end
    if child.state ~= "ready" then
        self.failedPatch = { path = child.partialPath, span = span, closest = child.best and child.best.node.position }
        local reason = child.reason
        if reason == "no_path" then
            reason = self.landReason == "requires_travel_activation" and self.landReason or "support_scope_exhausted"
        end
        self:Finish(reason, reason == "requires_travel_activation")
        return
    end
    local piece = {}
    for _, position in ipairs(child.path.positions) do piece[#piece + 1] = position end
    if span.exit then
        for index = span.exit, #span.path.positions do piece[#piece + 1] = span.path.positions[index] end
    end
    table.insert(self.suffix, 1, piece)
    self.supportStaticNodes = self.supportStaticNodes + child.path.supportStaticNodes
    self.tightEdges = self.tightEdges + (child.path.tightEdges or 0) + (span.tightEdges or 0)
    self.tightLength = self.tightLength + (child.path.tightLength or 0) + (span.tightLength or 0)
    if not self.endpoint and self.target.radius then
        self.endpoint = span.exit and (span.path.endpoint or span.path.positions[#span.path.positions]) or child.path.endpoint
    end
    if not span.entry then self:Complete(nil); return end
    self.target, self.coarseLevel = { position = span.path.positions[span.entry] }, 0
    self.stage = "land"
end

--- Children keep their own frame slices; this owner only sequences them and waits for shared tile bakes.
function this:Step()
    if self.state ~= "planning" then return end
    if self.generation ~= self.service.generation then self:Finish("obstacle_invalidated"); return end
    if self.clock() - self.started >= self.maxSeconds or self:BakeOperations() > self.maxBakeOperations then
        self:Finish("obstacle_limit")
        return
    end
    if not self.child and self.stage == "land" then
        if self.searches >= self.maxSearches then self:Finish("search_limit"); return end
        local limits = self:Limits()
        limits.start, limits.destination = self.start, { position = self.target.position }
        limits.arrivalRadius, limits.maxSearchMilliseconds = self.target.radius, self.maxSearchMilliseconds
        limits.maxSearches = math.min(limits.maxSearches, self.landSearches)
        self.child = obstacleRoute.new(limits)
    end
    local child = self.child
    if child then
        child:Step()
        if child.state == "planning" then return end
        self.child = nil
        self:Absorb(child)
        if self.stage == "partial" then
            if child.state == "ready" then
                self.candidates[#self.candidates + 1] = Candidate({ child.path.positions, self.failedPatch.path.positions },
                    { "land_route", "support_patch" })
            end
            self:Finish(self.failure.reason, self.failure.complete)
        elseif self.stage == "land" then self:Land(child) else self:Patch(child) end
    elseif self.stage == "coarse" then
        self:Coarse()
    elseif self.stage == "bake" then
        self:Bake()
    end
end

--- Detached diagnostic state, including the live child's state; reading it never requests work.
---@return table
function this:GetState()
    local live = self.child and self.child:GetState() or nil
    local span = self.span
    return { state = self.state, route_planner = "layered", stage = self.stage, generation = self.generation,
        arrival_radius = self.arrivalRadius, requested_position = self.destination.position,
        selected_goal_position = self.path and self.path.endpoint, body_profile = self.service.profile,
        searches = self.searches + (self.child and self.child.searches or 0), expansions = self.expansions,
        bake_operations = self:BakeOperations(), pending = #self.service.queue,
        blocked_edges = self.service.blocked, unknown_edges = self.service.unknown,
        tight_edges = self.service.tight, clearance_margin = self.service.clearanceMargin,
        path_tight_edges = self.path and self.path.tightEdges, path_tight_length = self.path and self.path.tightLength,
        support_static_nodes = self.supportStaticNodes, validated_connections = self.validatedConnections,
        support_patches = #self.suffix, patches = self.patches, land_reason = self.landReason,
        land_target = self.target.position, coarse_anchor_margin = self.margins[self.coarseLevel],
        coarse_span = span and { positions = #span.path.positions,
            entry_index = span.entry, exit_index = span.exit,
            entry_position = span.entry and span.path.positions[span.entry] or nil,
            exit_position = span.exit and span.path.positions[span.exit] or nil } or nil,
        land = self.stage == "land" and live or self.landState,
        support = self.stage == "support" and live or self.supportState,
        allow_partial = self.allowPartial, partial = self.partial and { positions = #self.partial.positions,
            stop_position = self.partial.endpoint, scope = self.partial.scope,
            remaining_line_distance = self.partial.remainingLineDistance,
            remaining_distance_xy = self.partial.remainingDistanceXY } or nil,
        support_search_milliseconds = self.supportMilliseconds, max_support_search_milliseconds = self.maxSupportMilliseconds,
        reason = self.reason, search_complete = self.searchComplete, error = self.error,
        max_expansions = self.maxExpansions, max_searches = self.maxSearches }
end

return this
