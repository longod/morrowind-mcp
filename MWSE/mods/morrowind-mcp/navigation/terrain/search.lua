local budgets = require("morrowind-mcp.navigation.search_budget")
local this = {}

--- Node keys qualify a flat index with the grid's existing cell identity, never an engine lookup.
---@param grid MCP.TerrainGrid
---@param index integer
---@return table
function this.Node(grid, index)
    return { grid = grid, index = index, key = grid.cellId .. "/" .. index }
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
---@param options table
---@param budget MCP.SearchBudget
---@param reverse boolean?
---@return table[]
function this.Neighbors(node, options, budget, reverse)
    local result = table.new(12, 0)
    local grid, index = node.grid, node.index
    for _, direction in ipairs(options.directions) do
        if not budget:Work() then return result end
        local neighbor = grid:GetNeighborIndex(index, direction)
        local allowed = false
        if neighbor then
            if reverse then
                for _, opposite in ipairs(options.directions) do
                    if opposite.dx == -direction.dx and opposite.dy == -direction.dy then
                        allowed = grid:CanTraverse(neighbor, opposite)
                        break
                    end
                end
            else
                allowed = grid:CanTraverse(index, direction)
            end
        end
        if allowed then
            local height = math.abs(grid.storage:GetHeight(index) - grid.storage:GetHeight(neighbor))
            local distance = grid.interval * direction.distance
            result[#result + 1] = { node = this.Node(grid, neighbor), cost = distance + height,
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
                if otherIndex then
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
---@param start table
---@param targets table<string, boolean>
---@param options table
---@return table settled
---@return boolean complete
function this.Run(start, targets, options)
    local budget = options.budget or budgets.new(options.searchLimits, options.clock)
    options.budget = budget
    local open, settled, best = {}, {}, {}
    local remaining = table.size(targets)
    local function Heuristic(node)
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
        local key = record.node.key
        if not settled[key] then
            if not budget:Expand() then return settled, false end
            settled[key] = record
            budget.terrainCells = budget.terrainCells or {}
            budget.terrainCells[record.node.grid.cellId] = true
            if targets[key] then
                if options.onTarget then options.onTarget(key, record) end
                remaining = remaining - 1
                if remaining == 0 then return settled, true end
            end
            for _, edge in ipairs(this.Neighbors(record.node, options, budget, options.reverse)) do
                local nextKey = edge.node.key
                local nextCost = record.cost + edge.cost
                if not settled[nextKey] and (not best[nextKey] or nextCost < best[nextKey].cost) then
                    local nextRecord = { node = edge.node, cost = nextCost, distance = record.distance + edge.distance,
                        count = record.count + (edge.kind == "seam" and 0 or 1),
                        previous = options.route and record or nil, kind = edge.kind }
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
---@param options table?
---@return MCP.TerrainGridPath?
---@return string?
function this.FindPath(grid, start, destination, options)
    options = options or {}
    options.budget = options.budget or budgets.new(options.searchLimits, options.clock)
    local destinationGrid = options.destinationGrid or grid
    local startIndex = grid:FindNearestWalkable(start, options.budget)
    local destinationIndex = destinationGrid:FindNearestWalkable(destination, options.budget)
    local trace = options.trace
    if trace then
        trace.startGrid, trace.goalGrid = grid, destinationGrid
        trace.startIndex, trace.goalIndex = startIndex, destinationIndex
    end
    if options.budget.limited then return nil, "search_limit" end
    if not startIndex or not destinationIndex then return nil, "no_path" end
    local first, goal = this.Node(grid, startIndex), this.Node(destinationGrid, destinationIndex)
    options.goal, options.route = goal, true
    if options.walkOnly == nil then options.walkOnly = true end
    local beforeExpansions = options.budget.expansions
    local settled, complete = this.Run(first, { [goal.key] = true }, options)
    if trace then
        trace.complete, trace.goalSettled = complete, settled[goal.key] ~= nil
        trace.sampleCount = options.budget.expansions - beforeExpansions
        -- Keep only the latest bounded failed query; no postmortem work runs on its shared deadline.
        if not settled[goal.key] and trace.sampleCount <= trace.maxSamples then trace.settled = settled end
    end
    if not complete then return nil, "search_limit" end
    local record = settled[goal.key]
    if not record then return nil, options.pending and "terrain_pending" or "no_path" end
    local path = { indices = {}, cellIds = {}, positions = {}, transitions = {}, cost = record.cost }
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
