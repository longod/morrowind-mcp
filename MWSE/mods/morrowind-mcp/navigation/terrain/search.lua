local budgets = require("morrowind-mcp.navigation.search_budget")
local this = {}

--- Goal records carry only `node`, `cost`, `previous` and the goal fields; they are never expanded.
---@class MCP.TerrainSearchRecord
---@field node table Grid node from `Node`, or a caller-defined node such as `MCP.SupportNode`.
---@field cost number Routing cost, including tight multipliers.
---@field distance number Geometric length, independent of routing cost.
---@field count integer
---@field previous MCP.TerrainSearchRecord? Kept only when `route` is set.
---@field kind string? walk, seam, travel, support or goal.
---@field connection MCP.PathfindingPosition[]? Verified positions after the previous record.
---@field tight boolean?
---@field goalPosition MCP.PathfindingPosition? Region endpoint; present only on goal records.
---@field goalDirection MCP.TerrainGridDirection? Partial final edge from `node`.

--- One table is shared by `FindPath`, `Run`, `Neighbors` and `GoalAt`; outputs are written back into it.
---@class MCP.TerrainSearchOptions
---@field budget MCP.SearchBudget?
---@field searchLimits MCP.SearchLimits?
---@field clock (fun(): number)?
---@field directions MCP.TerrainGridDirection[]? Required for grid neighbor expansion.
---@field walkOnly boolean?
---@field travel table<string, table[]>? Directed travel edges by node key.
---@field getGrid (fun(x: integer, y: integer): MCP.TerrainGrid?, boolean)? Neighbor-cell lookup for seams.
---@field destinationGrid MCP.TerrainGrid?
---@field arrivalRadius number? Region goal radius; absent searches for a point goal.
---@field sampleAllowed (fun(grid: MCP.TerrainGrid, index: integer, position: MCP.PathfindingPosition): boolean)?
---@field goalAllowed (fun(position: MCP.PathfindingPosition): boolean)?
---@field edgeAllowed (fun(grid: MCP.TerrainGrid, index: integer, other: MCP.TerrainGrid, target: integer, direction: MCP.TerrainGridDirection?): boolean)?
---@field edgeCost (fun(grid: MCP.TerrainGrid, index: integer, other: MCP.TerrainGrid, target: integer, direction: MCP.TerrainGridDirection?): number)? Multiplier of at least one.
---@field onAttachments (fun(firstGrid: MCP.TerrainGrid, firstIndex: integer?, lastGrid: MCP.TerrainGrid, lastIndex: integer?))?
---@field heuristic (fun(node: table): number)? Replaces the built-in heuristic; must stay admissible.
---@field goalRegion { position: MCP.PathfindingPosition, radius: number }? Settled nodes are tested as region goals.
---@field goalAt (fun(node: table, budget: MCP.SearchBudget): MCP.PathfindingPosition?, number?, MCP.TerrainGridDirection?, MCP.PathfindingPosition[]?, boolean?)? Replaces `GoalAt` for caller-defined nodes.
---@field getNeighbors (fun(node: table, budget: MCP.SearchBudget, settled: table<string, MCP.TerrainSearchRecord>): table[])? Replaces grid neighbor expansion.
---@field onSettled fun(record: MCP.TerrainSearchRecord)?
---@field onTarget fun(key: string, record: MCP.TerrainSearchRecord)?
---@field maxAdditionalExpansions integer? Cap on this run's expansions within a shared budget.
---@field reverse boolean?
---@field route boolean? Keep predecessor links for reconstruction.
---@field goal table? Point-goal node used by the heuristic.
---@field trace table? Bounded failure trace for deferred diagnostics.
---@field isGoal nil Retired field, cleared on every query.
---@field reachedGoal MCP.TerrainSearchRecord? Output: goal record that ended a region search.
---@field localLimit boolean? Output: `maxAdditionalExpansions` stopped the run.
---@field pending boolean? Output: a seam neighbor grid was still pending.

--- Node keys qualify a flat index with the grid's existing cell identity, never an engine lookup.
---@param grid MCP.TerrainGrid
---@param index integer
---@return table
function this.Node(grid, index)
    return { grid = grid, index = index, key = grid.cellId .. "/" .. index }
end

--- Goal points can lie on a traversable LAND edge, so a small arrival disc need not contain a grid vertex.
--- The point's Z is interpolated along that supported edge, never copied from the requested origin.
---@param node table Grid node from `Node`.
---@param destination MCP.PathfindingPosition Region center; only XY is used.
---@param radius number
---@param options MCP.TerrainSearchOptions
---@param budget MCP.SearchBudget
---@return MCP.PathfindingPosition? position
---@return number? cost Additional cost from `node`.
---@return MCP.TerrainGridDirection? direction Edge holding the endpoint; nil when `node` itself is inside the region.
function this.GoalAt(node, destination, radius, options, budget)
    local grid, index = node.grid, node.index
    if not grid:IsWalkable(index) or (options.sampleAllowed and not options.sampleAllowed(grid, index, destination)) then return nil end
    local first = grid:WorldPosition(index)
    local radiusSquared = radius * radius
    local function Accepted(position)
        return (position.x - destination.x) ^ 2 + (position.y - destination.y) ^ 2 <= radiusSquared
            and (not options.goalAllowed or options.goalAllowed(position))
    end
    if Accepted(first) then return first, 0 end
    for _, direction in ipairs(options.directions) do
        if not budget:Work() then return nil end
        local neighbor = grid:GetNeighborIndex(index, direction)
        if neighbor and grid:CanTraverse(index, direction) then
            local second = grid:WorldPosition(neighbor)
            local deltaX, deltaY = second.x - first.x, second.y - first.y
            local fraction = math.max(0, math.min(1, ((destination.x - first.x) * deltaX + (destination.y - first.y) * deltaY)
                / (deltaX * deltaX + deltaY * deltaY)))
            local position = { x = first.x + fraction * deltaX, y = first.y + fraction * deltaY,
                z = first.z + fraction * (second.z - first.z) }
            -- A full obstacle edge can be blocked beyond a valid early stop. Partial connectors are validated separately.
            if Accepted(position) and (fraction < 1 or not options.edgeAllowed
                or options.edgeAllowed(grid, index, grid, neighbor, direction)) then
                local multiplier = options.edgeCost and options.edgeCost(grid, index, grid, neighbor, direction) or 1
                return position, fraction * (grid.interval * direction.distance + math.abs(second.z - first.z)) * multiplier,
                    direction
            end
        end
    end
    return nil
end

local function Push(heap, entry)
    local index = #heap + 1
    while index > 1 do
        local parent = math.floor(index / 2)
        if heap[parent].score <= entry.score then break end
        heap[index] = heap[parent]
        index = parent
    end
    heap[index] = entry
end

local function Pop(heap)
    local first = heap[1]
    local last = table.remove(heap)
    if #heap > 0 then
        local index = 1
        while index * 2 <= #heap do
            local child = index * 2
            if child < #heap and heap[child + 1].score < heap[child].score then child = child + 1 end
            if last.score <= heap[child].score then break end
            heap[index] = heap[child]
            index = child
        end
        heap[index] = last
    end
    return first
end

--- Share the exact duplicate-boundary predicate with deferred diagnostics.
---@return integer? index
---@return string? rejection
function this.Seam(grid, index, other, pending)
    if not other then return nil, pending and "pending_neighbor" or "missing_neighbor" end
    if other.interval ~= grid.interval then return nil, "interval_mismatch" end
    local position = grid:WorldPosition(index)
    local column = (position.x - other.originX) / other.interval
    local row = (position.y - other.originY) / other.interval
    local otherIndex = other:Index(column, row)
    if column % 1 ~= 0 or row % 1 ~= 0 or not otherIndex then return nil, "alignment_index" end
    if not grid:IsWalkable(index) or not other:IsWalkable(otherIndex) then return nil, "seam_walkability" end
    if math.abs(grid.storage:GetHeight(index) - other.storage:GetHeight(otherIndex)) > 0.001 then
        return nil, "seam_height_gap"
    end
    return otherIndex
end

--- Derive local neighbors and cardinal duplicate-boundary links without storing a world graph.
--- Reverse traversal tests the actual incoming edge, including directional learned masks.
---@param node table
---@param options MCP.TerrainSearchOptions
---@param budget MCP.SearchBudget
---@param reverse boolean?
---@return table[]
function this.Neighbors(node, options, budget, reverse)
    local result = table.new(12, 0)
    local grid, index = node.grid, node.index
    for _, direction in ipairs(options.directions) do
        if not budget:Work() then return result end
        local neighbor = grid:GetNeighborIndex(index, direction)
        local allowed, multiplier = false, 1
        if neighbor then
            if reverse then
                for _, opposite in ipairs(options.directions) do
                    if opposite.dx == -direction.dx and opposite.dy == -direction.dy then
                        allowed = grid:CanTraverse(neighbor, opposite)
                            and (not options.edgeAllowed or options.edgeAllowed(grid, neighbor, grid, index, opposite))
                        multiplier = allowed and options.edgeCost and options.edgeCost(grid, neighbor, grid, index, opposite) or 1
                        break
                    end
                end
            else
                allowed = grid:CanTraverse(index, direction)
                    and (not options.edgeAllowed or options.edgeAllowed(grid, index, grid, neighbor, direction))
                multiplier = allowed and options.edgeCost and options.edgeCost(grid, index, grid, neighbor, direction) or 1
            end
        end
        if allowed then
            local height = math.abs(grid.storage:GetHeight(index) - grid.storage:GetHeight(neighbor))
            local distance = grid.interval * direction.distance
            -- Multipliers are at least one, so the geometric heuristic stays admissible.
            result[#result + 1] = { node = this.Node(grid, neighbor), cost = (distance + height) * multiplier,
                distance = math.sqrt(distance * distance + height * height), kind = "walk" }
        end
    end
    if options.getGrid then
        local column, row = grid:GridCoordinates(index)
        for _, offset in ipairs({ { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }) do
            if not budget:Work() then return result end
            local atBoundary = (offset[1] == -1 and column == 0)
                or (offset[1] == 1 and column == grid.width - 1)
                or (offset[2] == -1 and row == 0) or (offset[2] == 1 and row == grid.height - 1)
            if atBoundary then
                local other, pending = options.getGrid(grid.gridX + offset[1], grid.gridY + offset[2])
                if pending then options.pending = true end
                local otherIndex = this.Seam(grid, index, other, pending)
                if otherIndex and (not options.edgeAllowed or options.edgeAllowed(grid, index, other, otherIndex)) then
                    result[#result + 1] = { node = this.Node(other, otherIndex), cost = 0, distance = 0, kind = "seam" }
                    budget.terrainSeams = (budget.terrainSeams or 0) + 1
                end
            end
        end
    end
    if not options.walkOnly and options.travel then
        for _, edge in ipairs(options.travel[node.key] or {}) do
            if not budget:Work() then return result end
            result[#result + 1] = edge
        end
    end
    return result
end

--- Run lazy A* or a multi-target Dijkstra/reverse reachability tree with a shared budget.
--- Settled entries carry geometric distance separately from the terrain routing cost.
--- With `goalRegion`, the first goal record popped ends the search and is stored in `reachedGoal`.
---@param start table
---@param targets table<string, boolean>
---@param options MCP.TerrainSearchOptions
---@return table<string, MCP.TerrainSearchRecord> settled
---@return boolean complete
function this.Run(start, targets, options)
    local budget = options.budget or budgets.new(options.searchLimits, options.clock)
    options.budget = budget
    local open, settled, best = {}, {}, {}
    local remaining = table.size(targets)
    local initialExpansions = budget.expansions
    local function Heuristic(node)
        if options.heuristic then return options.heuristic(node) end
        if options.goalRegion and options.walkOnly then
            local position = node.position or node.grid:WorldPosition(node.index)
            local goal = options.goalRegion.position
            return math.max(0, math.sqrt((position.x - goal.x) ^ 2 + (position.y - goal.y) ^ 2) - options.goalRegion.radius)
        end
        if not options.goal or not options.walkOnly then return 0 end
        local first, second = node.grid:WorldPosition(node.index), options.goal.grid:WorldPosition(options.goal.index)
        local dx, dy = math.abs(first.x - second.x), math.abs(first.y - second.y)
        return math.max(dx, dy) + (math.sqrt(2) - 1) * math.min(dx, dy)
    end
    best[start.key] = { node = start, cost = 0, distance = 0, count = 1 }
    Push(open, { record = best[start.key], score = Heuristic(start) })
    while #open > 0 do
        if not budget:Work() then return settled, false end
        local record = Pop(open).record
        if record.goalPosition then
            options.reachedGoal = record
            return settled, true
        end
        local key = record.node.key
        if not settled[key] then
            if options.maxAdditionalExpansions and budget.expansions - initialExpansions >= options.maxAdditionalExpansions then
                options.localLimit = true
                return settled, false
            end
            if not budget:Expand() then return settled, false end
            settled[key] = record
            budget.terrainCells = budget.terrainCells or {}
            budget.terrainCells[record.node.grid.cellId] = true
            if options.goalRegion then
                local position, additionalCost, direction, connection, tight
                if options.goalAt then
                    position, additionalCost, direction, connection, tight = options.goalAt(record.node, budget)
                else
                    position, additionalCost, direction = this.GoalAt(record.node, options.goalRegion.position,
                        options.goalRegion.radius, options, budget)
                end
                if budget.limited then return settled, false end
                if position then
                    local endpoint = { node = record.node, goalPosition = position, cost = record.cost + additionalCost,
                        previous = record, kind = "goal", goalDirection = direction, connection = connection, tight = tight }
                    Push(open, { record = endpoint, score = endpoint.cost })
                end
            end
            if targets[key] then
                if options.onTarget then options.onTarget(key, record) end
                remaining = remaining - 1
                if remaining == 0 then return settled, true end
            end
            if options.onSettled then options.onSettled(record) end
            local neighbors = options.getNeighbors and options.getNeighbors(record.node, budget, settled)
                or this.Neighbors(record.node, options, budget, options.reverse)
            for _, edge in ipairs(neighbors) do
                local nextKey = edge.node.key
                local nextCost = record.cost + edge.cost
                if not settled[nextKey] and (not best[nextKey] or nextCost < best[nextKey].cost) then
                    local nextRecord = { node = edge.node, cost = nextCost, distance = record.distance + edge.distance,
                        count = record.count + (edge.kind == "seam" and 0 or 1),
                        previous = options.route and record or nil, kind = edge.kind, connection = edge.connection,
                        tight = edge.tight }
                    best[nextKey] = nextRecord
                    Push(open, { record = nextRecord, score = nextCost + Heuristic(edge.node) })
                end
            end
            if budget.limited then return settled, false end
        end
    end
    return settled, true
end

--- Materialize only a requested route, preserving cell ownership even at duplicated seams.
---@param grid MCP.TerrainGrid
---@param start MCP.PathfindingPosition|tes3vector3
---@param destination MCP.PathfindingPosition|tes3vector3
---@param options MCP.TerrainSearchOptions?
---@return MCP.TerrainGridPath?
---@return string?
function this.FindPath(grid, start, destination, options)
    options = options or {}
    options.budget = options.budget or budgets.new(options.searchLimits, options.clock)
    local radius = options.arrivalRadius
    options.reachedGoal = nil
    options.goalRegion, options.isGoal = nil, nil
    local destinationGrid = options.destinationGrid or grid
    local startIndex = grid:FindNearestWalkable(start, options.budget,
        options.sampleAllowed and function(index) return options.sampleAllowed(grid, index, start) end)
    local destinationIndex
    if not radius then
        destinationIndex = destinationGrid:FindNearestWalkable(destination, options.budget,
            options.sampleAllowed and function(index) return options.sampleAllowed(destinationGrid, index, destination) end)
    end
    if options.onAttachments then options.onAttachments(grid, startIndex, destinationGrid, destinationIndex) end
    local trace = options.trace
    if trace then
        trace.startGrid, trace.goalGrid = grid, destinationGrid
        trace.startIndex, trace.goalIndex = startIndex, destinationIndex
    end
    if options.budget.limited then return nil, "search_limit" end
    if not startIndex or (not radius and not destinationIndex) then return nil, "no_path" end
    local first = this.Node(grid, startIndex)
    local goal = destinationIndex and this.Node(destinationGrid, destinationIndex)
    options.goal, options.route = goal, true
    if options.walkOnly == nil then options.walkOnly = true end
    if radius then
        options.goalRegion = { position = destination, radius = radius }
    end
    local beforeExpansions = options.budget.expansions
    local settled, complete = this.Run(first, goal and { [goal.key] = true } or {}, options)
    local record = options.reachedGoal
    if goal then record = settled[goal.key] end
    if radius and record and options.onAttachments then
        options.onAttachments(grid, startIndex, record.node.grid, record.node.index)
    end
    if trace then
        trace.complete, trace.goalSettled = complete, record ~= nil
        trace.sampleCount = options.budget.expansions - beforeExpansions
        -- Keep only the latest bounded failed query; no postmortem work runs on its shared deadline.
        if not record and trace.sampleCount <= trace.maxSamples then trace.settled = settled end
    end
    if not complete then return nil, "search_limit" end
    if not record then return nil, options.pending and "terrain_pending" or "no_path" end
    local path = { indices = {}, cellIds = {}, positions = {}, transitions = {}, cost = record.cost }
    if record.goalPosition then
        path.endpoint, path.endpointDirection, record = record.goalPosition, record.goalDirection, record.previous
    end
    while record do
        if not options.budget:Work() then return nil, "search_limit" end
        table.insert(path.indices, record.node.index)
        table.insert(path.cellIds, record.node.grid.cellId)
        table.insert(path.positions, record.node.grid:WorldPosition(record.node.index))
        table.insert(path.transitions, record.kind or "walk")
        record = record.previous
    end
    for _, array in ipairs({ path.indices, path.cellIds, path.positions, path.transitions }) do
        for index = 1, math.floor(#array / 2) do
            array[index], array[#array - index + 1] = array[#array - index + 1], array[index]
        end
    end
    return path
end

return this
