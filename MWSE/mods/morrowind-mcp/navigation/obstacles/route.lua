local budgets = require("morrowind-mcp.navigation.search_budget")
local gridModule = require("morrowind-mcp.navigation.terrain.grid")

---@alias MCP.RouteAttemptState "planning"|"ready"|"failed"|"cancelled"

---@class MCP.ObstacleRouteParams
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field start { position: MCP.PathfindingPosition }
---@field destination { position: MCP.PathfindingPosition }
---@field arrivalRadius number? Region goal radius; absent requires a collision-clear attachment to the exact destination.
---@field tightCostMultiplier number? Defaults to the terrain parameter.
---@field clock (fun(): number)?
---@field maxSeconds number?
---@field maxSearches integer?
---@field maxExpansions integer?
---@field maxBakeOperations integer?
---@field sliceOperations integer?
---@field sliceMilliseconds number?
---@field maxSearchMilliseconds number?

--- Positions keyed by exact X then Y.
---@alias MCP.ObstacleRoutePositionSet table<number, table<number, boolean>>

---@class MCP.ObstacleRoute
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field start { position: MCP.PathfindingPosition }
---@field destination { position: MCP.PathfindingPosition }
---@field state MCP.RouteAttemptState
---@field reason string?
---@field searchComplete boolean? True only for reasons that prove no route exists under current sources.
---@field searches integer
---@field expansions integer
---@field arrivalRadius number?
---@field tightMultiplier number
---@field clock fun(): number
---@field started number
---@field maxSeconds number
---@field maxSearches integer
---@field maxExpansions integer
---@field maxBakeOperations integer
---@field sliceOperations integer
---@field sliceMilliseconds number
---@field maxSearchMilliseconds number
---@field generation integer Service generation this attempt reads.
---@field initialOperations integer Service operations when the attempt began.
---@field rejectedStart table<MCP.CellIdentityKey, table<integer, boolean>> Start samples whose attachment failed.
---@field rejectedGoal table<MCP.CellIdentityKey, table<integer, boolean>> Goal samples whose attachment failed.
---@field blockedStanding MCP.ObstacleRoutePositionSet Samples whose standing placement failed.
---@field rejectedEndpoints MCP.ObstacleRoutePositionSet Region endpoints whose placement failed.
---@field blockedEdges table<MCP.CellIdentityKey, table<integer, table<integer, boolean>>> Rejected partial final edges by direction mask.
---@field travelNodes table
---@field path MCP.TerrainGridPath? Candidate under verification, or the verified route once ready.
---@field required (MCP.ObstacleTile|MCP.ObstacleSegment)[]? Jobs the candidate depends on.
---@field startAttachment MCP.ObstacleSegment?
---@field goalAttachment MCP.ObstacleSegment? Point goals: sweep from the last sample to the destination.
---@field goalPlacement MCP.ObstacleSegment? Region goals: standing check at the endpoint.
---@field goalConnector MCP.ObstacleSegment? Region goals: partial final edge to an off-sample endpoint.
---@field waitingGoalTile MCP.ObstacleTile? Tile that must bake before a rejected endpoint is searched again.
---@field waitingTerrain table<MCP.CellIdentityKey, MCP.TerrainGridJob>? Terrain jobs seen when the search reported pending.
---@field selectedAttachments table? Attachment diagnostics from the latest search.
---@field searchWork thread?
---@field liveBudget MCP.SearchBudget?
---@field searchWorkSeconds number?
---@field sliceStarted number?
---@field unresolved boolean? An unknown obstacle state was read; `no_path` then becomes `obstacle_unavailable`.
---@field lastSearchMilliseconds number?
---@field lastSearchExpansions integer?
---@field lastSearchLimited boolean?
---@field completedAt number?
---@field completedBakeOperations integer?
---@field error string?
local this = {}

--- Navigation adapter, not a bake owner. Attempts share completed tiles but own their demands and limits.
---@param params MCP.ObstacleRouteParams
---@return MCP.ObstacleRoute
function this.new(params)
    return setmetatable({ terrain = params.terrain, service = params.service, start = params.start,
        destination = params.destination, state = "planning", searches = 0, expansions = 0,
        arrivalRadius = params.arrivalRadius,
        tightMultiplier = params.tightCostMultiplier or (params.terrain.parameters or {}).tightCostMultiplier or 1,
        clock = params.clock or require("socket").gettime, started = (params.clock or require("socket").gettime)(),
        maxSeconds = params.maxSeconds or 60, maxSearches = params.maxSearches or 32,
        maxExpansions = params.maxExpansions or 200000, maxBakeOperations = params.maxBakeOperations or 2000000,
        sliceOperations = params.sliceOperations or 2048, sliceMilliseconds = params.sliceMilliseconds or 2,
        maxSearchMilliseconds = params.maxSearchMilliseconds or 1000,
        generation = params.service.generation, initialOperations = params.service.operations,
        rejectedStart = {}, rejectedGoal = {}, blockedStanding = {}, rejectedEndpoints = {}, blockedEdges = {}, travelNodes = {} }, { __index = this })
end

--- Unbaked states are usable while searching; the candidate is verified once its tiles bake.
---@param state MCP.ObstacleClearance|false|nil
---@return boolean
local function Usable(state) return state ~= "blocked" and state ~= "unknown" end
---@param result MCP.ObstacleClearance?
---@return boolean
local function Passable(result) return result == "clear" or result == "tight" end
---@param values MCP.ObstacleRoutePositionSet
---@param position MCP.PathfindingPosition
---@return boolean?
local function HasPosition(values, position) return values[position.x] and values[position.x][position.y] end
---@param values MCP.ObstacleRoutePositionSet
---@param position MCP.PathfindingPosition
local function AddPosition(values, position)
    values[position.x] = values[position.x] or {}
    values[position.x][position.y] = true
end

--- Exclusions were learned from baked results; once one of those results is dropped they are re-learned.
function this:ForgetExclusions()
    self.rejectedStart, self.rejectedGoal, self.blockedStanding = {}, {}, {}
    self.rejectedEndpoints, self.blockedEdges = {}, {}
end

--- Fail the attempt and release its demand and read lease.
---@param reason string
function this:Finish(reason)
    self.state, self.reason = "failed", reason
    self.searchComplete = reason == "no_path" or reason == "terrain_unsupported" or reason == "requires_travel_activation"
    self.service:ReleaseDemand(self)
    self.service:ReleaseRead(self)
    self.searchWork, self.liveBudget = nil, nil
end

--- Stop without a failure reason; shared completed tiles survive.
function this:Cancel()
    self.state = "cancelled"
    self.service:ReleaseDemand(self)
    self.service:ReleaseRead(self)
    self.searchWork, self.liveBudget = nil, nil
end

--- Drive an attempt inside a resumable search, or inspect a baked candidate between searches.
function this:Advance()
    if self.state ~= "planning" then return end
    if self.clock() - self.started >= self.maxSeconds
        or self.service.operations - self.initialOperations > self.maxBakeOperations then
        self:Finish("obstacle_limit")
        return
    end
    if self.generation ~= self.service.generation then
        self:Finish("obstacle_invalidated")
        return
    end
    if not self.path then
        local startGrid, readiness = self.terrain:Locate(self.start)
        local goalGrid, goalReadiness = self.terrain:Locate(self.destination)
        if readiness == "terrain_pending" or (not self.arrivalRadius and goalReadiness == "terrain_pending") then return end
        if not startGrid or (not goalGrid and (not self.arrivalRadius or goalReadiness == "terrain_unsupported")) then
            self:Finish(readiness or goalReadiness or "terrain_unavailable"); return
        end
        if self.searches >= self.maxSearches or self.expansions >= self.maxExpansions then self:Finish("search_limit"); return end
        self.searchWorkSeconds = 0
        local budget = budgets.new({ maxExpansions = self.maxExpansions - self.expansions,
            maxMilliseconds = self.maxSearchMilliseconds }, function()
            return self.searchWorkSeconds + self.clock() - self.sliceStarted
        end)
        self.liveBudget = budget
        local originalWork, sliceOperations = budget.Work, 0
        budget.Work = function(current)
            if not originalWork(current) then return false end
            sliceOperations = sliceOperations + 1
            if sliceOperations >= self.sliceOperations
                or (sliceOperations % 128 == 0 and (self.clock() - self.sliceStarted) * 1000 >= self.sliceMilliseconds) then
                self.searchWorkSeconds = self.searchWorkSeconds + self.clock() - self.sliceStarted
                coroutine.yield()
                self.sliceStarted, sliceOperations = self.clock(), 0
            end
            return true
        end
        -- The service read lease keeps the generation immutable across frame yields.
        local nodeAllowed = {}
        local function NodeState(grid, index)
            local values = nodeAllowed[grid]
            if not values then values = {}; nodeAllowed[grid] = values end
            local value = values[index]
            if value == nil then
                value = next(self.blockedStanding) and HasPosition(self.blockedStanding, grid:WorldPosition(index))
                    and "blocked" or self.service:GetNode(grid, index) or false
                values[index] = value
                if value == "unknown" then self.unresolved = true end
            end
            return value or nil
        end
        local function Allowed(grid, index) return Usable(NodeState(grid, index)) end
        local queryOptions = {
            validateObstacles = false, budget = budget,
            arrivalRadius = self.arrivalRadius,
            goalAllowed = function(position) return not HasPosition(self.rejectedEndpoints, position) end,
            onAttachments = function(firstGrid, firstIndex, lastGrid, lastIndex)
                self.selectedAttachments = { start = firstIndex and { cell_id = firstGrid.cellId,
                    index = firstIndex, position = firstGrid:WorldPosition(firstIndex) },
                    goal = lastIndex and { cell_id = lastGrid.cellId, index = lastIndex,
                        position = lastGrid:WorldPosition(lastIndex) }, goal_neighbors = {} }
                if lastIndex then
                    for _, direction in ipairs(gridModule.directions) do
                        local neighbor = lastGrid:GetNeighborIndex(lastIndex, direction)
                        if neighbor then
                            local reverse
                            for _, candidate in ipairs(gridModule.directions) do
                                if candidate.mask == direction.oppositeMask then reverse = candidate; break end
                            end
                            local allowed, reason = lastGrid:CanTraverse(neighbor, reverse, true)
                            self.selectedAttachments.goal_neighbors[#self.selectedAttachments.goal_neighbors + 1] = {
                                position = lastGrid:WorldPosition(neighbor), allowed_land = allowed, land_reason = reason,
                                obstacle_node = NodeState(lastGrid, neighbor),
                                obstacle_edge = self.service:GetEdge(lastGrid, neighbor, reverse) }
                        end
                    end
                end
            end,
            sampleAllowed = function(grid, index, position)
                local rejected = position == self.start.position and self.rejectedStart or self.rejectedGoal
                local samples = rejected[grid.cellId]
                return not (samples and samples[index]) and Allowed(grid, index)
            end,
            edgeAllowed = function(grid, index, other, target, direction)
                local edgeState = direction and self.service:GetEdge(grid, index, direction)
                local blocked = self.blockedEdges[grid.cellId]
                if direction and blocked and blocked[index] and blocked[index][direction.mask] then return false end
                if edgeState == "unknown" then self.unresolved = true end
                return Allowed(grid, index) and Allowed(other, target)
                    and (not direction or Usable(edgeState))
            end,
            edgeCost = function(grid, index, other, target, direction)
                if not direction or self.tightMultiplier == 1 then return 1 end
                local tight = self.service:GetEdge(grid, index, direction) == "tight"
                    or NodeState(grid, index) == "tight" or NodeState(other, target) == "tight"
                return tight and self.tightMultiplier or 1
            end,
        }
        local _, path, reason, details = self.terrain:FindPath(self.start, self.destination, queryOptions)
        self.searches = self.searches + 1
        self.lastSearchMilliseconds = (budget.clock() - budget.started) * 1000
        self.lastSearchExpansions = budget.expansions
        self.lastSearchLimited = budget.limited
        self.expansions = self.expansions + budget.expansions
        if not path then
            if reason == "terrain_pending" then
                self.waitingTerrain = {}
                for key, job in pairs(self.terrain.jobs or {}) do self.waitingTerrain[key] = job end
                return
            end
            if reason == "no_path" and not (details and details.emptyGoalRegion) then
                queryOptions.walkOnly = false
                local previousExpansions = budget.expansions
                local _, fullPath = self.terrain:FindPath(self.start, self.destination, queryOptions)
                self.expansions = self.expansions + budget.expansions - previousExpansions
                if fullPath then
                    for _, transition in ipairs(fullPath.transitions or {}) do
                        if transition == "travel" then reason = "requires_travel_activation"; break end
                    end
                end
                if budget.limited and reason ~= "requires_travel_activation" then reason = "search_limit" end
                local goal = self.selectedAttachments and self.selectedAttachments.goal
                if reason == "no_path" and goal and not self.arrivalRadius then
                    self.rejectedGoal[goal.cell_id] = self.rejectedGoal[goal.cell_id] or {}
                    self.rejectedGoal[goal.cell_id][goal.index] = true
                    return
                end
            end
            if reason == "no_path" and self.unresolved then reason = "obstacle_unavailable" end
            self:Finish(reason or "no_path")
            return
        end
        self.path, self.required = path, {}
        -- Unbaked samples cost as clear during the search; a tight result found that way is searched again once baked.
        path.costsKnown = true
        for index, cellId in ipairs(path.cellIds) do
            if NodeState(self.terrain.grids[cellId], path.indices[index]) == nil then path.costsKnown = false; break end
        end
        local seen = {}
        for index, cellId in ipairs(path.cellIds) do
            local grid = self.terrain.grids[cellId]
            local tile = self.service:RequestTile(grid, path.indices[index], self)
            if not seen[tile] then self.required[#self.required + 1] = tile; seen[tile] = true end
        end
        self.startAttachment = self.service:RequestSegment(self.start.position, path.positions[1], self, 1)
        self.required[#self.required + 1] = self.startAttachment
        self.goalAttachment = nil
        self.goalPlacement = nil
        self.goalConnector = nil
        if self.arrivalRadius then
            local source = path.positions[#path.positions]
            local endpoint = path.endpoint or source
            self.goalPlacement = self.service:RequestSegment(endpoint, endpoint, self, 1)
            self.required[#self.required + 1] = self.goalPlacement
            if endpoint.x ~= source.x or endpoint.y ~= source.y or endpoint.z ~= source.z then
                self.goalConnector = self.service:RequestSegment(source, endpoint, self, 1)
                self.required[#self.required + 1] = self.goalConnector
            end
        end
        if not self.arrivalRadius then
            self.goalAttachment = self.service:RequestSegment(path.positions[#path.positions], self.destination.position, self, 1)
            self.required[#self.required + 1] = self.goalAttachment
        end
        return
    end
    local path, rejected = self.path --[[@as MCP.TerrainGridPath]], false
    -- A scoped source change replans only an attempt that depended on a dropped result.
    for _, job in ipairs(self.required) do
        if job.state == "invalidated" then
            self.service:ReleaseDemand(self)
            self:ForgetExclusions()
            self.path = nil
            return
        end
    end
    local tightEdges, tightLength = 0, 0
    for index, cellId in ipairs(path.cellIds) do
        local grid, sample = self.terrain.grids[cellId], path.indices[index]
        local state = self.service:GetNode(grid, sample)
        local nodeTight = state == "tight"
        if state == "blocked" or state == "unknown" then rejected = true end
        if state == "unknown" then self.unresolved = true end
        if index < #path.indices and path.transitions[index + 1] == "walk" then
            local target = path.indices[index + 1]
            for _, direction in ipairs(gridModule.directions) do
                if grid:GetNeighborIndex(sample, direction) == target then
                    state = self.service:GetEdge(grid, sample, direction)
                    if state == "blocked" or state == "unknown" then rejected = true end
                    if state == "unknown" then self.unresolved = true end
                    if state == "tight" or nodeTight or self.service:GetNode(grid, target) == "tight" then
                        local first, last = path.positions[index], path.positions[index + 1]
                        tightEdges = tightEdges + 1
                        tightLength = tightLength + math.sqrt((last.x - first.x) ^ 2 + (last.y - first.y) ^ 2)
                    end
                    break
                end
            end
        end
    end
    -- The partial final edge is charged as tight during search when its full edge is; report it the same way.
    local connector = self.goalConnector
    if connector and connector.state == "ready" and connector.result == "tight" then
        tightEdges = tightEdges + 1
        tightLength = tightLength + math.sqrt((connector.to.x - connector.from.x) ^ 2 + (connector.to.y - connector.from.y) ^ 2)
    end
    path.tightEdges, path.tightLength = tightEdges, tightLength
    for _, attachment in ipairs({ { self.startAttachment, self.rejectedStart, 1 },
        { self.goalAttachment or self.goalPlacement, self.rejectedGoal, #path.indices } }) do
        if attachment[1] and attachment[1].state == "ready" and not Passable(attachment[1].result) then
            local cellId = path.cellIds[attachment[3]]
            if attachment[1] == self.goalPlacement then
                AddPosition(self.rejectedEndpoints, self.goalPlacement.to)
                local source = path.positions[#path.positions]
                if source.x == self.goalPlacement.to.x and source.y == self.goalPlacement.to.y then
                    AddPosition(self.blockedStanding, source)
                end
            else
                attachment[2][cellId] = attachment[2][cellId] or {}
                attachment[2][cellId][path.indices[attachment[3]]] = true
            end
            rejected = true
            if attachment[1].result == "unknown" then self.unresolved = true end
        end
    end
    if self.goalConnector and self.goalConnector.state == "ready" and not Passable(self.goalConnector.result) then
        local cellId, index = path.cellIds[#path.cellIds], path.indices[#path.indices]
        if path.endpointDirection then
            self.blockedEdges[cellId] = self.blockedEdges[cellId] or {}
            self.blockedEdges[cellId][index] = self.blockedEdges[cellId][index] or {}
            self.blockedEdges[cellId][index][path.endpointDirection.mask] = true
        end
        if self.goalConnector.result == "unknown" then self.unresolved = true end
        rejected = true
    end
    if rejected then
        local keep
        if self.goalPlacement and self.goalPlacement.state == "ready" and not Passable(self.goalPlacement.result) then
            keep = self.service:RequestTile(self.terrain.grids[path.cellIds[#path.cellIds]], path.indices[#path.indices], self)
            self.waitingGoalTile = keep
        end
        self.service:ReleaseDemand(self, keep)
        self.path = nil
        return
    end
    for _, job in ipairs(self.required) do
        if job.state == "unavailable" or job.state == "cancelled" then self:Finish("obstacle_unavailable"); return end
        if job.state ~= "ready" then return end
    end
    if tightEdges > 0 and self.tightMultiplier > 1 and not path.costsKnown and self.searches < self.maxSearches
        and self.expansions < self.maxExpansions then
        self.service:ReleaseDemand(self)
        self.path = nil
        return
    end
    self.state = "ready"
    self.completedAt = self.clock()
    self.completedBakeOperations = self.service.operations - self.initialOperations
    self.service:ReleaseDemand(self)
end

--- Only the simulation owner resumes search state; request polling never consumes work or resets a deadline.
function this:Step()
    if self.state ~= "planning" then return end
    if self.generation ~= self.service.generation then self:Finish("obstacle_invalidated"); return end
    if self.clock() - self.started >= self.maxSeconds then self:Finish("obstacle_limit"); return end
    if self.waitingGoalTile then
        if self.waitingGoalTile.state == "unavailable" then self:Finish("obstacle_unavailable"); return end
        if self.waitingGoalTile.state ~= "ready" and self.waitingGoalTile.state ~= "invalidated" then return end
        if self.waitingGoalTile.state == "invalidated" then self:ForgetExclusions() end
        self.waitingGoalTile = nil
    end
    if self.waitingTerrain then
        local changed = table.size(self.waitingTerrain) ~= table.size(self.terrain.jobs or {})
        for key, job in pairs(self.terrain.jobs or {}) do if self.waitingTerrain[key] ~= job then changed = true; break end end
        if not changed then return end
        self.waitingTerrain = nil
    end
    if not self.path then
        if not self.searchWork then
            self.service:AcquireRead(self)
            self.searchWork = coroutine.create(function() self:Advance() end)
        end
        self.sliceStarted = self.clock()
        local work = self.searchWork
        local ok, message = coroutine.resume(work)
        if not ok then self.error = tostring(message); self:Finish("obstacle_unavailable"); return end
        if coroutine.status(work) == "dead" then
            self.service:ReleaseRead(self)
            self.searchWork, self.liveBudget = nil, nil
        end
    else
        self:Advance()
    end
end

--- Compact progress avoids copying bake meshes or triggering work on a navigation poll.
---@return table
function this:GetState()
    ---@param segment MCP.ObstacleSegment?
    ---@return table?
    local function Attachment(segment)
        if not segment then return nil end
        return { state = segment.state, result = segment.result, reference_id = segment.reference_id,
            from = segment.from, to = segment.to, contact = segment.contact }
    end
    local regionCandidates
    if self.arrivalRadius then
        regionCandidates = { samples = {}, truncated = false }
        local goal, radius = self.destination.position, self.arrivalRadius
        for _, grid in pairs(self.terrain.grids) do
            local firstColumn = math.max(0, math.ceil((goal.x - radius - grid.originX) / grid.interval))
            local lastColumn = math.min(grid.width - 1, math.floor((goal.x + radius - grid.originX) / grid.interval))
            local firstRow = math.max(0, math.ceil((goal.y - radius - grid.originY) / grid.interval))
            local lastRow = math.min(grid.height - 1, math.floor((goal.y + radius - grid.originY) / grid.interval))
            for row = firstRow, lastRow do
                for column = firstColumn, lastColumn do
                    local index = grid:Index(column, row)
                    local position = grid:WorldPosition(index)
                    if (position.x - goal.x) ^ 2 + (position.y - goal.y) ^ 2 <= radius * radius then
                        if #regionCandidates.samples < 64 then
                            regionCandidates.samples[#regionCandidates.samples + 1] = { cell_id = grid.cellId,
                                index = index, position = position, land = grid:SampleClassification(index),
                                obstacle_node = self.service:GetNode(grid, index) }
                        else regionCandidates.truncated = true end
                    end
                end
                if regionCandidates.truncated then break end
            end
            if regionCandidates.truncated then break end
        end
    end
    return { state = self.state, generation = self.generation, searches = self.searches,
        arrival_radius = self.arrivalRadius, requested_position = self.destination.position,
        selected_goal_position = self.path and (self.path.endpoint or self.path.positions[#self.path.positions]) or nil,
        body_profile = self.service.profile,
        expansions = self.expansions, bake_operations = self.service.operations - self.initialOperations,
        pending = #self.service.queue, blocked_edges = self.service.blocked, unknown_edges = self.service.unknown,
        tight_edges = self.service.tight, path_tight_edges = self.path and self.path.tightEdges,
        path_tight_length = self.path and self.path.tightLength,
        reason = self.reason, search_complete = self.searchComplete,
        last_search_milliseconds = self.lastSearchMilliseconds, last_search_expansions = self.lastSearchExpansions,
        last_search_limited = self.lastSearchLimited, max_expansions = self.maxExpansions, max_searches = self.maxSearches,
        start_attachment = Attachment(self.startAttachment), goal_attachment = Attachment(self.goalAttachment),
        goal_placement = Attachment(self.goalPlacement),
        goal_connector = Attachment(self.goalConnector),
        region_candidates = regionCandidates,
        selected_attachments = self.selectedAttachments, error = self.error }
end

return this
