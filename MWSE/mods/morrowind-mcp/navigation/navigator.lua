local playerController = require("morrowind-mcp.util.player_controller")
local budgets = require("morrowind-mcp.navigation.search_budget")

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
---@field status "completed"|"cancelled"|"failed"
---@field message string

---@class MCP.NavigatorStartResult
---@field routeNodeCount integer
---@field waypointCount integer
---@field navigationId string?
---@field routeSource MCP.RouteSource

---@class MCP.NavigatorStartFailure
---@field searchComplete boolean?
---@field navigationId string?
---@field reason "requires_travel_activation"|MCP.TerrainPathFailureReason
---@field travelNodes MCP.PathfindingTravelNode[]
---@field routeSource MCP.RouteSource?

---@class MCP.Navigator
---@field logger mwseLogger
---@field pathfinding MCP.Pathfinding
---@field terrainGridManager MCP.TerrainGridManager?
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
local this = {}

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

--- Create a navigator that uses a shared pathfinding graph but owns its controller and event handlers.
---@param params { pathfinding: MCP.Pathfinding, terrainGridManager: MCP.TerrainGridManager?, onFinished: fun(result: MCP.NavigatorResult)? }
---@return MCP.Navigator
function this.new(params)
    local instance = {
        logger = require("morrowind-mcp.logger").Get({ moduleName = "navigator" }),
        pathfinding = params.pathfinding,
        terrainGridManager = params.terrainGridManager,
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
---@param status "completed"|"cancelled"|"failed"
---@param message string
---@param reason string?
function this:Finish(status, message, reason)
    self.terminalState = self:GetState(false)
    self.terminalState.status = status
    self.terminalState.active = false
    self.terminalState.message = message
    self.terminalState.reason = reason or status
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
    self.lastProgressPosition = nil
    self.stuckElapsedSeconds = 0
    self.result = { status = status, message = message }
    self.logger:info("Navigation %s: %s", status, message)
    -- The owner handles terminal side effects after Navigator has released its game input and callbacks.
    if self.onFinished then
        self.onFinished(self.result)
    end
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
    local destination = self.waypoints[count]
    local player = tes3.player
    return {
        status = self.isActive and (inMenu and "paused_menu" or "moving") or "idle",
        active = self.isActive,
        route_source = self.routeSource,
        waypoint_index = count > 0 and math.min(self.waypointIndex, count) or nil,
        waypoint_count = count > 0 and count or nil,
        destination_position = destination and CopyPosition(destination.position) or nil,
        remaining_distance_xy = destination and player and HorizontalDistance(player.position, destination.position) or nil,
        stalled_seconds = self.stuckElapsedSeconds,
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

--- Build independent walking waypoints from the explicitly selected route source.
---@param destination MCP.PathfindingLocator
---@param routeSource MCP.RouteSource?
---@return boolean
---@return string?
---@return MCP.NavigatorStartResult?
---@return MCP.NavigatorStartFailure?
function this:Start(destination, routeSource, budget)
    self:Cancel("replaced by a new navigation request")
    self.terminalState = nil
    self.routeSource = routeSource or "pathgrid"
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
    if self.routeSource == "terrain" then
        local _, path, reason
        if self.terrainGridManager then
            _, path, reason = self.terrainGridManager:FindPath(start, destination, { validateObstacles = false, budget = budget })
        end
        if not path or table.size(path.positions) == 0 then
            reason = reason or "terrain_unavailable"
            if reason == "search_limit" then return Reject(reason) end
            if self.terrainGridManager and reason == "no_path" then
                local _, fullPath, fullReason = self.terrainGridManager:FindPath(start, destination,
                    { validateObstacles = false, walkOnly = false, budget = budget })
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
        local target = destination.position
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
            self:Finish("failed", "Navigation stopped because the player position did not change enough.", "no_progress")
            return
        end
    end

    local waypointDistance = HorizontalDistance(player.position, waypoint.position)
    if waypointDistance <= waypointReachedDistance then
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
