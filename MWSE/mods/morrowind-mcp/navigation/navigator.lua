local playerController = require("morrowind-mcp.util.player_controller")
local budgets = require("morrowind-mcp.navigation.search_budget")
local obstacleRoute = require("morrowind-mcp.navigation.obstacles.route")
local layeredRoute = require("morrowind-mcp.navigation.layered_route")

-- Keep the player near pathgrid turns before advancing to the next route segment.
-- player boudning box is roughly 59x57.
local waypointReachedDistance = 32 + 16
local edgeRecoveryDistance = 192
local obstaclePadding = 32
local cancelKeyCode = tes3.scanCode.escape
-- Treat persistent obstruction as a terminal failure instead of holding synthetic movement indefinitely.
local stuckTimeoutSeconds = 5
local stuckMovementDistance = 16

---@alias MCP.RouteSource "pathgrid"|"terrain"

---@class MCP.NavigatorWaypoint
---@field position MCP.PathfindingPosition
---@field edge MCP.PathfindingEdge?

---@class MCP.NavigatorResult
---@field status "completed"|"cancelled"|"failed"|"planned"|"partial"
---@field message string

---@class MCP.NavigatorStartResult
---@field routeNodeCount integer? Absent while a terrain route is still being planned.
---@field waypointCount integer? Absent while a terrain route is still being planned.
---@field navigationId string?
---@field routeSource MCP.RouteSource
---@field status string?
---@field movementStarted boolean?
---@field arrivalRadius number?

---@class MCP.NavigatorStartFailure
---@field searchComplete boolean?
---@field navigationId string?
---@field reason "requires_travel_activation"|"plan_unsupported"|MCP.TerrainPathFailureReason
---@field travelNodes MCP.PathfindingTravelNode[]
---@field routeSource MCP.RouteSource?

---@class MCP.NavigatorStartOptions
---@field planOnly boolean? Plan and publish a terrain route without acquiring input.
---@field allowPartial boolean? Move along a verified partial terrain route when the complete route fails.

---@class MCP.NavigatorCrossTrackTracking
---@field count integer
---@field max number
---@field bins table<integer, integer> Sample counts by whole-unit offset; the last bin pools larger offsets.

---@class MCP.NavigatorCrossTrack
---@field max number
---@field p95 number
---@field p95_saturated boolean? True when p95 falls in the pooled last bin and is reported as `max`.
---@field samples integer

---@class MCP.NavigatorStallObstacle
---@field reference_id string? Nearest collected obstacle above the feet.
---@field distance_xy number? Horizontal distance to its conservative bounds.
---@field unmodeled { reference_id: string, center_distance_xy: number, object_type: string? }[] Up to four nearby collidable references the obstacle model does not collect.

---@class MCP.Navigator
---@field logger mwseLogger
---@field pathfinding MCP.Pathfinding
---@field terrainGridManager MCP.TerrainGridManager?
---@field obstacleService MCP.ObstacleService?
---@field obstaclePlan MCP.ObstacleRoute|MCP.LayeredRoute|nil Current terrain attempt; replaced on every replan.
---@field supportSurfaces boolean Plan with layered support search instead of LAND+obstacle routing alone.
---@field routeSource MCP.RouteSource
---@field controller MCP.PlayerController
---@field waypoints MCP.NavigatorWaypoint[]
---@field waypointIndex integer
---@field isActive boolean
---@field result MCP.NavigatorResult?
---@field onFinished fun(result: MCP.NavigatorResult)?
---@field simulateCallback fun(e: simulateEventData)?
---@field keyDownCallback fun(e: keyDownEventData)?
---@field lastProgressPosition MCP.PathfindingPosition?
---@field stuckElapsedSeconds number
---@field terminalState table?
---@field planOnly boolean?
---@field allowPartial boolean?
---@field partialRoute MCP.NavigatorPartialRoute? Verified partial route being followed; its end never reports completion.
---@field arrivalRadius number? Terrain goal radius; nil for pathgrid routes.
---@field requestedPosition MCP.PathfindingPosition? Requested destination, kept separate from the selected endpoint.
---@field planPending boolean? A terrain attempt is still planning or waiting to publish.
---@field seenRevision integer? Obstacle revision the current route was reconciled against.
---@field restartRequested boolean? A scoped change overlapped the remaining route.
---@field restartPosition MCP.PathfindingPosition? Last observed position while waiting for the player to come to rest.
---@field obstacleRestarts integer? Replans within this attempt; capped to stop endless source churn.
---@field obstacleHistory table[]? States of superseded plans within this attempt.
---@field obstacleVerifiedStats table? Plan state captured when the route was published.
---@field crossTrack MCP.NavigatorCrossTrackTracking? Accumulates across replans within one attempt.
---@field stallObstacle MCP.NavigatorStallObstacle? Diagnostics captured when movement stalled.
local this = {}

---@class MCP.NavigatorPartialRoute
---@field positions MCP.PathfindingPosition[]
---@field reason string Planner failure reason preserved by the partial terminal state.
---@field remainingLineDistance number?
---@field scope string[]?
---@field frontier table?

--- Copy a position so navigation remains valid if the graph is refreshed during movement.
---@param position MCP.PathfindingPosition|tes3vector3
---@return MCP.PathfindingPosition
local function CopyPosition(position)
    return { x = position.x, y = position.y, z = position.z }
end

--- Return horizontal distance without allocating temporary vectors.
---@param first MCP.PathfindingPosition|tes3vector3
---@param second MCP.PathfindingPosition|tes3vector3
---@return number
local function HorizontalDistance(first, second)
    local dx = first.x - second.x
    local dy = first.y - second.y
    return math.sqrt(dx * dx + dy * dy)
end

--- Project a point onto an edge segment for the lightweight obstacle recovery target.
---@param point MCP.PathfindingPosition|tes3vector3
---@param first MCP.PathfindingPosition
---@param second MCP.PathfindingPosition
---@return MCP.PathfindingPosition
local function ProjectOntoSegment(point, first, second)
    local dx = second.x - first.x
    local dy = second.y - first.y
    local lengthSquared = dx * dx + dy * dy
    if lengthSquared <= 0.000001 then
        return CopyPosition(first)
    end
    local scale = ((point.x - first.x) * dx + (point.y - first.y) * dy) / lengthSquared
    scale = math.clamp(scale, 0, 1)
    return { x = first.x + dx * scale, y = first.y + dy * scale, z = first.z + (second.z - first.z) * scale }
end

--- Cross-track error is kept as a 1-unit histogram so long routes stay bounded while p95 stays exact to one unit.
--- Offsets beyond the last bin are pooled; a p95 inside that pool is reported as the maximum and marked saturated.
local crossTrackBins = 256

---@param tracking MCP.NavigatorCrossTrackTracking?
---@return MCP.NavigatorCrossTrack?
local function CrossTrackSummary(tracking)
    if not tracking or tracking.count == 0 then return nil end
    local target, total = math.ceil(tracking.count * 0.95), 0
    for bin = 0, crossTrackBins - 2 do
        total = total + (tracking.bins[bin] or 0)
        if total >= target then return { max = tracking.max, p95 = math.min(bin + 1, tracking.max), samples = tracking.count } end
    end
    return { max = tracking.max, p95 = tracking.max, p95_saturated = true, samples = tracking.count }
end

--- Create a navigator that uses a shared pathfinding graph but owns its controller and event handlers.
---@param params { pathfinding: MCP.Pathfinding, terrainGridManager: MCP.TerrainGridManager?, obstacleService: MCP.ObstacleService?, supportSurfaces: boolean?, onFinished: fun(result: MCP.NavigatorResult)? }
---@return MCP.Navigator
function this.new(params)
    local instance = {
        logger = require("morrowind-mcp.logger").Get({ moduleName = "navigator" }),
        pathfinding = params.pathfinding,
        terrainGridManager = params.terrainGridManager,
        obstacleService = params.obstacleService,
        supportSurfaces = params.supportSurfaces == true,
        routeSource = "pathgrid",
        controller = playerController.new(),
        waypoints = {},
        waypointIndex = 1,
        isActive = false,
        result = nil,
        onFinished = params.onFinished,
        simulateCallback = nil,
        keyDownCallback = nil,
        lastProgressPosition = nil,
        stuckElapsedSeconds = 0,
    }
    setmetatable(instance, { __index = this })
    return instance
end

--- Stop navigation and remove every event callback before returning a terminal result.
---@param status "completed"|"cancelled"|"failed"|"planned"|"partial"
---@param message string
---@param reason string?
function this:Finish(status, message, reason)
    self.terminalState = self:GetState(false)
    self.terminalState.status = status
    self.terminalState.active = false
    self.terminalState.message = message
    self.terminalState.reason = reason or status
    if self.obstaclePlan then self.terminalState.search_complete = self.obstaclePlan.searchComplete end
    if self.obstaclePlan and self.obstaclePlan.state == "planning" then self.obstaclePlan:Cancel() end
    if self.simulateCallback then
        event.unregister(tes3.event.simulate, self.simulateCallback)
        self.simulateCallback = nil
    end
    if self.keyDownCallback then
        event.unregister(tes3.event.keyDown, self.keyDownCallback)
        self.keyDownCallback = nil
    end
    self.controller:Release()
    self.isActive = false
    self.planPending = nil
    self.restartPosition = nil
    self.lastProgressPosition = nil
    self.stuckElapsedSeconds = 0
    self.result = { status = status, message = message }
    self.logger:info("Navigation %s: %s", status, message)
    -- The owner handles terminal side effects after Navigator has released its game input and callbacks.
    if self.onFinished then
        self.onFinished(self.result)
    end
end

--- Bounded route summary; a partial route exists only after an opted-in planner failure in the current generation.
---@return table?
function this:RouteSummary()
    local plan = self.obstaclePlan
    if not plan then return nil end
    local partial = plan.state == "failed" and plan.partial or nil
    local path = plan.state == "ready" and plan.path or partial
    if not path or not path.positions or #path.positions == 0 then return nil end
    local positions = path.positions
    local stop = partial and positions[#positions] or path.endpoint or positions[#positions]
    local waypoints, stride = {}, math.max(1, math.ceil((#positions - 1) / 511))
    for index = 1, #positions - 1, stride do waypoints[#waypoints + 1] = CopyPosition(positions[index]) end
    waypoints[#waypoints + 1] = CopyPosition(positions[#positions])
    return { kind = partial and "partial" or "complete", waypoints = waypoints, waypoint_total = #positions,
        stop_position = CopyPosition(stop),
        remaining_distance_xy = self.requestedPosition and HorizontalDistance(stop, self.requestedPosition) or nil,
        remaining_line_distance = partial and partial.remainingLineDistance or nil,
        verification_scope = partial and partial.scope or nil, frontier = partial and partial.frontier or nil,
        generation = plan.generation, body_profile = self.obstacleService and self.obstacleService.profile or nil }
end

--- True when changed bounds touch the not-yet-walked route, padded by the body and its clearance margin.
---@param bounds MCP.ObstaclePlanarBounds
---@return boolean
function this:RemainingRouteOverlaps(bounds)
    ---@type (MCP.PathfindingPosition|tes3vector3)[]
    local points = { tes3.player and tes3.player.position or nil }
    for index = math.max(1, self.waypointIndex), #self.waypoints do points[#points + 1] = self.waypoints[index].position end
    return self:RouteOverlaps(points, bounds)
end

--- Consecutive route points form swept boxes padded by the body half-width and clearance margin.
---@param points (MCP.PathfindingPosition|tes3vector3)[]
---@param bounds MCP.ObstaclePlanarBounds
---@return boolean
function this:RouteOverlaps(points, bounds)
    local service = self.obstacleService
    if not service then return false end
    local padding = (service.profile and service.profile.halfWidth or 0) + (service.clearanceMargin or 0)
    for index = 1, #points do
        local first, last = points[math.max(1, index - 1)], points[index]
        if math.min(first.x, last.x) - padding <= bounds.max.x and math.max(first.x, last.x) + padding >= bounds.min.x
            and math.min(first.y, last.y) - padding <= bounds.max.y and math.max(first.y, last.y) + padding >= bounds.min.y then
            return true
        end
    end
    return false
end

--- Collidable reference types the static obstacle model does not collect.
local unmodeledTypes = { tes3.objectType.door, tes3.objectType.light, tes3.objectType.npc, tes3.objectType.creature }

--- Nearest collected collision reference above the feet, by horizontal distance to its conservative bounds,
--- plus nearby active references of types the obstacle model does not collect.
---@param position MCP.PathfindingPosition|tes3vector3
---@return MCP.NavigatorStallObstacle?
function this:NearestObstacle(position)
    local service = self.obstacleService
    local records, profile = service and service.records, service and service.profile
    if not profile then return nil end
    local nearest, best
    for _, record in ipairs(records or {}) do
        local bounds = record.bounds
        if bounds.max.z > position.z + (profile.groundMargin or 0) and bounds.min.z < position.z + profile.height then
            local dx = math.max(bounds.min.x - position.x, 0, position.x - bounds.max.x)
            local dy = math.max(bounds.min.y - position.y, 0, position.y - bounds.max.y)
            local distance = math.sqrt(dx * dx + dy * dy)
            if not best or distance < best then nearest, best = record, distance end
        end
    end
    local unmodeled = {}
    for _, cell in ipairs(tes3.getActiveCells() or {}) do
        for reference in cell:iterateReferences(unmodeledTypes) do
            if reference ~= tes3.player and not reference.disabled and not reference.hasNoCollision then
                local distance = HorizontalDistance(reference.position, position)
                if distance <= 256 then
                    unmodeled[#unmodeled + 1] = { reference_id = reference.id, center_distance_xy = distance,
                        object_type = table.find(tes3.objectType, reference.object.objectType) }
                end
            end
        end
    end
    table.sort(unmodeled, function(first, last) return first.center_distance_xy < last.center_distance_xy end)
    for index = #unmodeled, 5, -1 do unmodeled[index] = nil end
    return { reference_id = nearest and nearest.referenceId, distance_xy = best, unmodeled = unmodeled }
end

--- Return a detached snapshot; terminal progress is frozen before input and counters are released.
---@param inMenu boolean?
---@return table
function this:GetState(inMenu)
    if self.terminalState then
        local output = {}
        for key, value in pairs(self.terminalState) do
            output[key] = key == "destination_position" and CopyPosition(value) or value
        end
        return output
    end
    local count = table.size(self.waypoints)
    if self.obstaclePlan and self.planPending and self.isActive then
        return { status = "planning", active = true, movement_started = false, route_source = self.routeSource,
            arrival_radius = self.arrivalRadius, requested_position = CopyPosition(self.obstaclePlan.destination.position),
            destination_position = CopyPosition(self.obstaclePlan.destination.position),
            plan_only = self.planOnly, allow_partial = self.allowPartial,
            obstacles = self.obstaclePlan:GetState(), paused_menu = inMenu == true }
    end
    local destination = self.waypoints[count]
    local player = tes3.player
    return {
        status = self.isActive and (inMenu and "paused_menu" or "moving") or "idle",
        active = self.isActive,
        route_source = self.routeSource,
        waypoint_index = count > 0 and math.min(self.waypointIndex, count) or nil,
        waypoint_count = count > 0 and count or nil,
        destination_position = destination and CopyPosition(destination.position) or nil,
        arrival_radius = self.arrivalRadius,
        requested_position = self.requestedPosition and CopyPosition(self.requestedPosition) or nil,
        selected_goal_position = destination and self.arrivalRadius and CopyPosition(destination.position) or nil,
        remaining_distance_xy = destination and player and HorizontalDistance(player.position, destination.position) or nil,
        stalled_seconds = self.stuckElapsedSeconds,
        cross_track = CrossTrackSummary(self.crossTrack),
        stall_obstacle = self.stallObstacle,
        movement_started = self.isActive and not self.planOnly and (not self.obstaclePlan
            or self.obstaclePlan.state == "ready" or self.partialRoute ~= nil),
        plan_only = self.planOnly, allow_partial = self.allowPartial,
        route = self:RouteSummary(),
        obstacles = self.obstaclePlan and self.obstaclePlan:GetState() or nil,
        obstacle_history = self.obstacleHistory,
    }
end

--- Cancel the active route because a caller or the player interrupted it.
---@param message string
function this:Cancel(message)
    if self.isActive then
        self:Finish("cancelled", message)
    end
end

--- Return true when the dedicated local cancel key should stop navigation.
---@param keyCode number
---@return boolean
function this:IsCancelKey(keyCode)
    return keyCode == cancelKeyCode
end

--- Prepare a terrain attempt without acquiring movement input. Bake ownership remains in the service.
--- A replan inherits only the limits the previous attempt left unused.
---@param destination MCP.PathfindingLocator
---@return boolean
---@return string?
---@return MCP.NavigatorStartResult?
---@return MCP.NavigatorStartFailure?
function this:StartTerrainPlan(destination)
    local player, mobile = tes3.player, tes3.mobilePlayer
    local bounds = mobile and mobile.boundSize2D
    if not player or not bounds or bounds.x <= 0 or bounds.y <= 0 or not mobile.height or mobile.height <= 4 then
        return false, "Player collision dimensions are unavailable."
    end
    if player.cell.isInterior or (destination.cell and destination.cell.isInterior) then
        return false, "terrain_unsupported", nil, { reason = "terrain_unsupported", routeSource = "terrain", travelNodes = {} }
    end
    self.obstacleService:SetProfile({ halfWidth = math.max(bounds.x, bounds.y) / 2, height = mobile.height, groundMargin = 4 })
    local previous = self.obstaclePlan
    if previous then
        self.obstacleHistory = self.obstacleHistory or {}
        self.obstacleHistory[#self.obstacleHistory + 1] = self.obstacleVerifiedStats or previous:GetState()
        previous:Cancel()
    end
    local planner = self.supportSurfaces and layeredRoute or obstacleRoute
    self.partialRoute = nil
    self.restartRequested = nil
    self.planPending = true
    -- Changes after this point are checked against the route this attempt produces.
    self.seenRevision = self.obstacleService.revision
    self.obstaclePlan = planner.new({ terrain = self.terrainGridManager, service = self.obstacleService,
        arrivalRadius = self.arrivalRadius, allowPartial = self.planOnly or self.allowPartial,
        start = { position = CopyPosition(player.position) }, destination = { position = CopyPosition(destination.position) },
        maxExpansions = previous and math.max(0, previous.maxExpansions - previous.expansions) or nil,
        maxSearches = previous and math.max(0, previous.maxSearches - previous.searches) or nil,
        maxSeconds = previous and math.max(0, previous.maxSeconds - ((previous.completedAt or previous.clock()) - previous.started)) or nil,
        maxBakeOperations = previous and math.max(0, previous.maxBakeOperations - (previous.completedBakeOperations or 0)) or nil })
    self.isActive = true
    self.keyDownCallback = function(arguments)
        if self:IsCancelKey(arguments.keyCode) then self:Cancel("Cancelled by local Escape key.") end
    end
    self.simulateCallback = function(arguments) self:OnSimulate(arguments) end
    event.register(tes3.event.keyDown, self.keyDownCallback, { filter = cancelKeyCode })
    event.register(tes3.event.simulate, self.simulateCallback)
    return true, nil, { routeSource = "terrain", status = "planning", movementStarted = false, arrivalRadius = self.arrivalRadius }
end

--- Transfer a completely verified numeric route to movement without cancelling the navigation attempt.
function this:AdvanceTerrainPlan()
    local plan = self.obstaclePlan
    if not plan or not tes3.player then return end
    if HorizontalDistance(tes3.player.position, plan.start.position) > 1 then
        self:Finish("failed", "Player moved while the terrain route was being verified.", "start_moved")
        return
    end
    plan:Step()
    local partial = plan.state == "failed" and (self.planOnly or self.allowPartial)
        and plan.generation == self.obstacleService.generation and plan.partial or nil
    if plan.state == "failed" and not partial then
        self:Finish("failed", "Terrain obstacle planning stopped: " .. tostring(plan.reason), plan.reason)
        if self.terminalState then self.terminalState.search_complete = plan.searchComplete end
        return
    end
    if plan.state ~= "ready" and not partial then return end
    -- Publish only against a reconciled source: queued scoped changes are applied first, and a change since this
    -- attempt began that overlaps the result replans from the same resting start.
    local service = self.obstacleService --[[@as MCP.ObstacleService]]
    if service.updates and #service.updates > 0 then return end
    -- A ready plan always carries its path.
    local result = partial or plan.path --[[@as MCP.TerrainGridPath|MCP.LayeredRoutePath]]
    if service.revision and service:ChangedSince(self.seenRevision or 0, function(bounds)
        return self:RouteOverlaps(result.positions, bounds)
    end) then
        self.obstacleRestarts = (self.obstacleRestarts or 0) + 1
        if self.obstacleRestarts > 8 then self:Finish("failed", "Obstacle source changed repeatedly.", "obstacle_limit"); return end
        event.unregister(tes3.event.simulate, self.simulateCallback)
        event.unregister(tes3.event.keyDown, self.keyDownCallback)
        self.simulateCallback, self.keyDownCallback, self.isActive = nil, nil, false
        local ok, message = self:StartTerrainPlan(plan.destination)
        if not ok then self:Finish("failed", message, "obstacle_unavailable") end
        return
    end
    self.seenRevision, self.planPending = service.revision, false
    self.obstacleVerifiedStats = plan:GetState()
    if self.planOnly then
        self:Finish("planned", partial and "A verified partial route was planned; movement was not started."
            or "A verified route was planned; movement was not started.", partial and plan.reason or nil)
        return
    end
    self.partialRoute = partial
    local path = result
    local waypoints = {}
    for _, position in ipairs(path.positions) do
        local previous = waypoints[#waypoints]
        if not previous or previous.position.x ~= position.x or previous.position.y ~= position.y
            or previous.position.z ~= position.z then
            waypoints[#waypoints + 1] = { position = CopyPosition(position) }
        end
    end
    local routeNodeCount = #waypoints
    if routeNodeCount == 0 then self:Finish("failed", "Verified route has no waypoints.", "no_path"); return end
    local last, target = waypoints[#waypoints].position, plan.destination.position
    if partial then
        self.logger:info("Moving along a verified partial route: reason=%s remainingLine=%.1f", tostring(partial.reason),
            partial.remainingLineDistance or -1)
    elseif self.arrivalRadius and plan.path.endpoint and (last.x ~= plan.path.endpoint.x
        or last.y ~= plan.path.endpoint.y or last.z ~= plan.path.endpoint.z) then
        waypoints[#waypoints + 1] = { position = CopyPosition(plan.path.endpoint) }
    elseif not self.arrivalRadius and (last.x ~= target.x or last.y ~= target.y or last.z ~= target.z) then
        waypoints[#waypoints + 1] = { position = CopyPosition(target) }
    end
    event.unregister(tes3.event.simulate, self.simulateCallback)
    event.unregister(tes3.event.keyDown, self.keyDownCallback)
    self.simulateCallback, self.keyDownCallback, self.isActive = nil, nil, false
    self:StartRoute(waypoints, routeNodeCount)
end

--- Build independent walking waypoints from the explicitly selected route source.
---@param destination MCP.PathfindingLocator
---@param routeSource MCP.RouteSource?
---@param budget MCP.SearchBudget? Request-local budget for synchronous route searches.
---@param arrivalRadius number? Terrain goal radius; default 48, ignored for pathgrid.
---@param options MCP.NavigatorStartOptions?
---@return boolean
---@return string?
---@return MCP.NavigatorStartResult?
---@return MCP.NavigatorStartFailure?
function this:Start(destination, routeSource, budget, arrivalRadius, options)
    self:Cancel("replaced by a new navigation request")
    self.terminalState = nil
    self.routeSource = routeSource or "pathgrid"
    self.arrivalRadius = self.routeSource == "terrain" and (arrivalRadius or 48) or nil
    self.requestedPosition = destination.position and CopyPosition(destination.position) or nil
    self.obstaclePlan = nil
    self.obstacleHistory, self.obstacleVerifiedStats, self.obstacleRestarts = nil, nil, nil
    self.restartPosition = nil
    self.crossTrack, self.stallObstacle = nil, nil
    options = options or {}
    self.planOnly, self.allowPartial, self.partialRoute = options.planOnly == true, options.allowPartial == true, nil
    local player = tes3.player
    if not player or not player.cell then
        return false, "Player or current cell is unavailable."
    end

    local start = { cell = player.cell, position = player.position }
    local provider = self.routeSource == "terrain" and self.terrainGridManager or self.pathfinding
    local tuning = provider and (provider.parameters or provider) or {}
    budget = budget or budgets.new(tuning.searchLimits, tuning.clock)
    local function Reject(reason, nodes, metadata)
        local complete = reason ~= "search_limit" and reason ~= "terrain_pending"
            and (not metadata or metadata.complete ~= false)
        local message = string.format("Navigation did not start: %s. See travel_nodes or call mw-route-fetch; travel activation remains explicit.", reason)
        self.terminalState = { status = "failed", active = false, route_source = self.routeSource,
            reason = reason, message = message, search_complete = complete }
        return false, message, nil, { reason = reason, travelNodes = nodes or {}, routeSource = self.routeSource,
            searchComplete = complete }
    end
    if (self.planOnly or self.allowPartial) and (self.routeSource ~= "terrain" or not self.obstacleService) then
        return Reject("plan_unsupported")
    end
    if self.routeSource == "terrain" then
        if self.obstacleService then return self:StartTerrainPlan(destination) end
        local _, path, reason
        if self.terrainGridManager then
            _, path, reason = self.terrainGridManager:FindPath(start, destination,
                { validateObstacles = false, budget = budget, arrivalRadius = self.arrivalRadius })
        end
        if not path or table.size(path.positions) == 0 then
            reason = reason or "terrain_unavailable"
            if reason == "search_limit" then return Reject(reason) end
            if self.terrainGridManager and reason == "no_path" then
                local _, fullPath, fullReason = self.terrainGridManager:FindPath(start, destination,
                    { validateObstacles = false, walkOnly = false, budget = budget, arrivalRadius = self.arrivalRadius })
                reason = fullPath and "requires_travel_activation" or (fullReason or reason)
            end
            local nodes, metadata = {}, nil
            if self.terrainGridManager and reason ~= "terrain_unsupported" then
                nodes, metadata = self.terrainGridManager:FindReachableTravelNodes(start, destination, { budget = budget })
            end
            return Reject(reason, nodes, metadata)
        end
        local count = table.size(path.positions)
        local waypoints = table.new(count + 1, 0)
        for index, position in ipairs(path.positions) do
            if not budget:Work() then return Reject("search_limit") end
            local previous = waypoints[#waypoints]
            if previous and path.transitions and path.transitions[index] == "seam" then
                previous.position = CopyPosition(position)
            elseif not previous or previous.position.x ~= position.x or previous.position.y ~= position.y
                or previous.position.z ~= position.z then
                waypoints[#waypoints + 1] = { position = CopyPosition(position) }
            end
        end
        count = #waypoints
        local last = waypoints[count].position
        local target = path.endpoint
        if target and (last.x ~= target.x or last.y ~= target.y or last.z ~= target.z) then
            table.insert(waypoints, { position = CopyPosition(target) })
        end
        return self:StartRoute(waypoints, count)
    end
    local path, reason = self.pathfinding:FindPath(start, destination, { walkOnly = true, budget = budget })
    if not path then
        if reason == "search_limit" then return Reject(reason) end
        local fullPath, fullReason = self.pathfinding:FindPath(start, destination, { budget = budget })
        reason = fullPath and "requires_travel_activation" or (fullReason or "no_path")
        local travelNodes, metadata = {}, nil
        if self.pathfinding.FindReachableTravelNodes then
            travelNodes, metadata = self.pathfinding:FindReachableTravelNodes(start, destination, { budget = budget })
        end
        return Reject(reason, travelNodes, metadata)
    end

    local waypoints = table.new(table.size(path.nodeIds) + 1, 0)
    for index, nodeId in ipairs(path.nodeIds) do
        if not budget:Work() then return Reject("search_limit") end
        local node = self.pathfinding.nodes[nodeId]
        local edge = index > 1 and self.pathfinding.edges[path.edgeIds[index - 1]] or nil
        if node then
            table.insert(waypoints, { position = CopyPosition(node.position), edge = edge })
        end
    end
    table.insert(waypoints, { position = CopyPosition(destination.position) })
    if table.size(waypoints) == 0 then
        self.logger:warn("Navigation start rejected: path had no usable waypoints")
        return false, "The path did not contain usable waypoints."
    end

    return self:StartRoute(waypoints, table.size(path.nodeIds))
end

--- Start following a copied waypoint route supplied by any route provider.
---@param waypoints MCP.NavigatorWaypoint[]
---@param routeNodeCount integer?
---@return boolean
---@return string?
---@return MCP.NavigatorStartResult?
function this:StartRoute(waypoints, routeNodeCount)
    self:Cancel("replaced by a new navigation request")
    local player = tes3.player
    if not player or not player.cell then
        return false, "Player or current cell is unavailable."
    end
    if table.size(waypoints) == 0 then
        return false, "The route did not contain usable waypoints."
    end
    local copiedWaypoints = table.new(table.size(waypoints), 0)
    for index, waypoint in ipairs(waypoints) do
        if not waypoint.position then
            return false, "The route contains a waypoint without a position."
        end
        copiedWaypoints[index] = { position = CopyPosition(waypoint.position), edge = waypoint.edge }
    end

    self.waypoints = copiedWaypoints
    self.waypointIndex = 1
    -- Restarts within one attempt keep accumulating; Start clears tracking for a new attempt.
    self.crossTrack = self.crossTrack or { count = 0, max = 0, bins = {} }
    self.stallObstacle = nil
    self.result = nil
    self.terminalState = nil
    self.lastProgressPosition = CopyPosition(player.position)
    self.stuckElapsedSeconds = 0
    self.isActive = true
    self.keyDownCallback = function(e)
        if self:IsCancelKey(e.keyCode) then
            self:Cancel("Cancelled by local Escape key.")
        end
    end
    self.simulateCallback = function(e)
        self:OnSimulate(e)
    end
    event.register(tes3.event.keyDown, self.keyDownCallback, { filter = cancelKeyCode })
    event.register(tes3.event.simulate, self.simulateCallback)
    if not self.controller:StartForward() then
        self:Finish("failed", "Unable to hold the configured forward action.", "input_unavailable")
        return false, "Unable to hold the configured forward action."
    end
    local destination = copiedWaypoints[table.size(copiedWaypoints)].position
    self.logger:info("Navigation route started: routeNodes=%d waypoints=%d destination=(%.1f, %.1f, %.1f)",
        routeNodeCount or table.size(copiedWaypoints), table.size(copiedWaypoints), destination.x, destination.y,
        destination.z)
    return true, nil, {
        routeNodeCount = routeNodeCount or table.size(copiedWaypoints),
        waypointCount = table.size(copiedWaypoints),
        routeSource = self.routeSource,
    }
end

--- Advance the active route, keeping a horizontal look target and performing one bounded obstacle test.
---@param e simulateEventData
function this:OnSimulate(e)
    if not self.isActive then
        return
    end
    if self.obstaclePlan then
        if not tes3.player then self:Finish("failed", "Player is unavailable.", "player_unavailable"); return end
        if tes3.menuMode() then return end
        local mobile = tes3.mobilePlayer
        local bounds = mobile and mobile.boundSize2D
        local profile = self.obstacleService.profile --[[@as MCP.ObstacleProfile]]
        if not bounds or mobile.height ~= profile.height or math.max(bounds.x, bounds.y) / 2 ~= profile.halfWidth then
            self:Finish("failed", "Player collision dimensions changed.", "obstacle_invalidated")
            return
        end
        if self.planPending then self:AdvanceTerrainPlan(); return end
        local service = self.obstacleService
        if service and service.revision and self.seenRevision ~= service.revision then
            if service:ChangedSince(self.seenRevision or 0, function(bounds) return self:RemainingRouteOverlaps(bounds) end) then
                self.restartRequested = true
            end
            self.seenRevision = service.revision
        end
        if self.restartPosition or self.restartRequested or self.obstaclePlan.generation ~= self.obstacleService.generation then
            local position = tes3.player.position
            if not self.restartPosition then
                self.obstacleRestarts = (self.obstacleRestarts or 0) + 1
                if self.obstacleRestarts > 8 then self:Finish("failed", "Obstacle source changed repeatedly.", "obstacle_limit"); return end
                self.controller:Release()
            end
            -- Released input still carries the player for a few frames; replan only from where the player comes to rest.
            if not self.restartPosition or HorizontalDistance(position, self.restartPosition) > 0.01 then
                self.restartPosition = CopyPosition(position)
                return
            end
            self.restartPosition = nil
            event.unregister(tes3.event.simulate, self.simulateCallback)
            event.unregister(tes3.event.keyDown, self.keyDownCallback)
            self.simulateCallback, self.keyDownCallback, self.isActive = nil, nil, false
            local ok, message = self:StartTerrainPlan(self.obstaclePlan.destination)
            if not ok then self:Finish("failed", message, "obstacle_unavailable") end
            return
        end
    end
    local player = tes3.player
    local waypoint = self.waypoints[self.waypointIndex]
    if not player or not waypoint then
        self:Finish("failed", "Player or waypoint became unavailable.", "waypoint_unavailable")
        return
    end

    local lastProgressPosition = self.lastProgressPosition
    if lastProgressPosition and HorizontalDistance(player.position, lastProgressPosition) >= stuckMovementDistance then
        self.lastProgressPosition = CopyPosition(player.position)
        self.stuckElapsedSeconds = 0
    else
        self.stuckElapsedSeconds = self.stuckElapsedSeconds + (e.delta or 0)
        if self.stuckElapsedSeconds >= stuckTimeoutSeconds then
            self.stallObstacle = self:NearestObstacle(player.position)
            if self.stallObstacle then
                local unmodeled = self.stallObstacle.unmodeled[1]
                self.logger:info("Navigation stalled: model reference %s at %.1f, unmodeled %s at %.1f",
                    tostring(self.stallObstacle.reference_id), self.stallObstacle.distance_xy or -1,
                    tostring(unmodeled and unmodeled.reference_id), unmodeled and unmodeled.center_distance_xy or -1)
            end
            self:Finish("failed", "Navigation stopped because the player position did not change enough.", "no_progress")
            return
        end
    end

    local tracking = self.crossTrack
    if tracking and self.waypointIndex > 1 then
        local offset = HorizontalDistance(player.position,
            ProjectOntoSegment(player.position, self.waypoints[self.waypointIndex - 1].position, waypoint.position))
        tracking.count, tracking.max = tracking.count + 1, math.max(tracking.max, offset)
        local bin = math.min(crossTrackBins - 1, math.floor(offset))
        tracking.bins[bin] = (tracking.bins[bin] or 0) + 1
    end

    local waypointDistance = HorizontalDistance(player.position, waypoint.position)
    local threshold = self.supportSurfaces and self.obstaclePlan and math.min(waypointReachedDistance, 12) or waypointReachedDistance
    local reached = waypointDistance <= threshold
    if self.arrivalRadius and self.waypointIndex == #self.waypoints and self.requestedPosition and not self.partialRoute then
        reached = reached and HorizontalDistance(player.position, self.requestedPosition) <= self.arrivalRadius
    end
    if reached then
        local mobilePlayer = tes3.mobilePlayer
        local boundSize = mobilePlayer and mobilePlayer.boundSize2D or nil
        local velocity = mobilePlayer and mobilePlayer.velocity or nil
        local nextWaypoint = self.waypoints[self.waypointIndex + 1]
        local nextWaypointDistance = nextWaypoint and HorizontalDistance(waypoint.position, nextWaypoint.position) or 0
        local edgeKind = waypoint.edge and waypoint.edge.kind or nil
        -- Log the physical margin at each waypoint so collision size and route geometry can calibrate the threshold.
        self.logger:debug(
            "Navigation waypoint reached: index=%d/%d distance=%.2f threshold=%.2f player=(%.2f, %.2f, %.2f) waypoint=(%.2f, %.2f, %.2f) boundSize2D=(%.2f, %.2f) velocity=(%.2f, %.2f, %.2f) nextDistance=%.2f edgeKind=%s final=%s",
            self.waypointIndex,
            table.size(self.waypoints),
            waypointDistance,
            waypointReachedDistance,
            player.position.x,
            player.position.y,
            player.position.z,
            waypoint.position.x,
            waypoint.position.y,
            waypoint.position.z,
            boundSize and boundSize.x or 0,
            boundSize and boundSize.y or 0,
            velocity and velocity.x or 0,
            velocity and velocity.y or 0,
            velocity and velocity.z or 0,
            nextWaypointDistance,
            tostring(edgeKind),
            tostring(nextWaypoint == nil)
        )
        self.waypointIndex = self.waypointIndex + 1
        waypoint = self.waypoints[self.waypointIndex]
        if not waypoint then
            if self.partialRoute then
                self:Finish("partial", "Reached the end of the verified partial route; the destination was not reached.",
                    self.partialRoute.reason)
                return
            end
            self:Finish("completed", "Reached the requested destination.")
            return
        end
    end

    local lookTarget = waypoint.position
    local distance = HorizontalDistance(player.position, waypoint.position)
    if distance > obstaclePadding then
        local rayOrigin = tes3vector3.new(player.position.x, player.position.y,
            (player.position.z + waypoint.position.z) * 0.5)
        local direction = tes3vector3.new(waypoint.position.x - rayOrigin.x, waypoint.position.y - rayOrigin.y, 0)
        local hit = tes3.rayTest({ position = rayOrigin, direction = direction, maxDistance = distance, ignore = { player } })
        if hit and hit.distance and hit.distance < distance - obstaclePadding and waypoint.edge and self.waypointIndex > 1 then
            local previous = self.waypoints[self.waypointIndex - 1]
            local recovery = ProjectOntoSegment(hit.intersection or waypoint.position, previous.position, waypoint.position)
            if HorizontalDistance(player.position, recovery) > edgeRecoveryDistance then
                lookTarget = recovery
            end
        end
    end
    self.controller:LookAtHorizontal(lookTarget)
end

--- Release callbacks and synthetic input when the server discards this navigator.
function this:Release()
    if self.isActive then
        self:Finish("cancelled", "Navigation owner was released.")
    else
        self.controller:Release()
    end
end

return this
