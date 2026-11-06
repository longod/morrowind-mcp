local search = require("morrowind-mcp.navigation.terrain.search")
local budgets = require("morrowind-mcp.navigation.search_budget")
local gridModule = require("morrowind-mcp.navigation.terrain.grid")
local this = { maxTraceSamples = 32768, maxReverseSamples = 8192, maxEdges = 24, maxCells = 16 }
local offsets = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }

local function DistanceSquared(first, second)
    return (first.x - second.x) ^ 2 + (first.y - second.y) ^ 2 + (first.z - second.z) ^ 2
end

--- Copy only primitive values; the published summary never exposes grid/storage references.
function this.Sample(grid, index, query)
    if not grid or not grid.storage or grid.storage.count == 0 or not index then return nil end
    local column, row = grid:GridCoordinates(index)
    local position = grid:WorldPosition(index)
    local sample = { cell_id = grid.cellId, index = index, column = column, row = row, position = position,
        flags = grid.storage:GetFlags(index), classification = grid:SampleClassification(index),
        blocked_mask = grid.storage:GetBlockedDirections(index), water_level = grid.waterLevel,
        interval = grid.interval, max_climb = grid.maxClimb, max_climb_applied = false,
        max_slope_degrees = grid.maxSlopeDegrees }
    if query then
        sample.attachment_delta = { x = position.x - query.x, y = position.y - query.y, z = position.z - query.z,
            distance = math.sqrt(DistanceSquared(position, query)) }
    end
    return sample
end

local function Key(grid, index)
    return index and grid.cellId .. "/" .. index or nil
end

local function Bounds(cells, node)
    local grid, index = node.grid, node.index
    local position = grid:WorldPosition(index)
    local cell = cells[grid.cellId]
    if not cell then
        cell = { cell_id = grid.cellId, count = 0, min = { x = position.x, y = position.y, z = position.z },
            max = { x = position.x, y = position.y, z = position.z } }
        cells[grid.cellId] = cell
    end
    cell.count = cell.count + 1
    for _, axis in ipairs({ "x", "y", "z" }) do
        cell.min[axis] = math.min(cell.min[axis], position[axis])
        cell.max[axis] = math.max(cell.max[axis], position[axis])
    end
end

local function CellList(cells)
    local result = table.new(this.maxCells, 0)
    local keys = table.keys(cells, true)
    for index = 1, math.min(#keys, this.maxCells) do result[index] = cells[keys[index]] end
    return result, #keys > this.maxCells
end

local function Earlier(first, second)
    if (first.connects_start_to_goal_component == true) ~= (second.connects_start_to_goal_component == true) then
        return first.connects_start_to_goal_component == true
    end
    if first.distance_to_goal ~= second.distance_to_goal then return first.distance_to_goal < second.distance_to_goal end
    return first.key < second.key
end

local function Insert(edges, edge, limit)
    local index = #edges + 1
    if index > limit and not Earlier(edge, edges[limit]) then return end
    while index > 1 and Earlier(edge, edges[index - 1]) do
        if index <= limit then edges[index] = edges[index - 1] end
        index = index - 1
    end
    edges[index] = edge
end

local function NewFrontier()
    return { rejection_counts = {}, near_goal = table.new(this.maxEdges, 0), by_reason = {},
        accepted_into_settled = 0, accepted_into_unsettled = 0, rejected_into_settled = 0, edges_examined = 0 }
end

--- Inspect directed local and seam edges through the live predicates, never a counterfactual graph.
local function Inspect(node, getGrid, visit)
    local grid, index = node.grid, node.index
    for _, direction in ipairs(gridModule.directions) do
        local neighbor = grid:GetNeighborIndex(index, direction)
        if neighbor then
            local allowed, reason = grid:CanTraverse(index, direction, true)
            visit(grid, index, grid, neighbor, allowed, reason, "walk", direction)
        end
    end
    local column, row = grid:GridCoordinates(index)
    for _, offset in ipairs(offsets) do
        if (offset[1] == -1 and column == 0) or (offset[1] == 1 and column == grid.width - 1)
            or (offset[2] == -1 and row == 0) or (offset[2] == 1 and row == grid.height - 1) then
            local other, pending = getGrid(grid.gridX + offset[1], grid.gridY + offset[2])
            local otherIndex, reason = search.Seam(grid, index, other, pending)
            local candidateIndex = otherIndex
            if other and not candidateIndex then
                local position = grid:WorldPosition(index)
                local otherColumn = (position.x - other.originX) / other.interval
                local otherRow = (position.y - other.originY) / other.interval
                if otherColumn % 1 == 0 and otherRow % 1 == 0 then candidateIndex = other:Index(otherColumn, otherRow) end
            end
            visit(grid, index, other, candidateIndex, otherIndex ~= nil, reason, "seam", nil,
                { grid_x = grid.gridX + offset[1], grid_y = grid.gridY + offset[2], pending = pending == true })
        end
    end
end

local function Edge(fromGrid, fromIndex, toGrid, toIndex, reason, kind, direction, missing, goal, reached)
    local first, second = this.Sample(fromGrid, fromIndex), this.Sample(toGrid, toIndex)
    assert(first)
    local distance = math.sqrt(math.min(DistanceSquared(first.position, goal),
        second and DistanceSquared(second.position, goal) or math.huge))
    local result = { from = first, to = second, reason = reason, kind = kind, missing_neighbor = missing,
        connects_start_to_goal_component = false,
        from_start_settled = reached[Key(fromGrid, fromIndex)] ~= nil,
        to_start_settled = toGrid and reached[Key(toGrid, toIndex)] ~= nil or false,
        distance_to_goal = distance, key = Key(fromGrid, fromIndex) .. ">" .. (toGrid and Key(toGrid, toIndex) or "missing")
            .. "/" .. (direction and direction.mask or kind) }
    if second then
        local height = math.abs(first.position.z - second.position.z)
        local horizontal = math.sqrt((first.position.x - second.position.x) ^ 2 + (first.position.y - second.position.y) ^ 2)
        result.height_difference, result.horizontal_distance = height, horizontal
        result.allowed_height_difference = kind == "seam" and 0.001
            or math.tan(fromGrid.maxSlopeRadians) * horizontal
        result.slope_degrees = horizontal > 0 and math.deg(math.atan2(height, horizontal)) or nil
    end
    if direction then
        result.direction_mask = direction.mask
        result.learned_blocked = fromGrid.storage:IsDirectionBlocked(fromIndex, direction.mask)
        if direction.dx ~= 0 and direction.dy ~= 0 then
            local column, row = fromGrid:GridCoordinates(fromIndex)
            result.corner_samples = { this.Sample(fromGrid, fromGrid:Index(column + direction.dx, row)),
                this.Sample(fromGrid, fromGrid:Index(column, row + direction.dy)) }
        end
    end
    return result
end

local function Observe(frontier, reached, goal, fromGrid, fromIndex, toGrid, toIndex, allowed, reason, kind, direction, missing)
    frontier.edges_examined = frontier.edges_examined + 1
    local targetSettled = toGrid and reached[Key(toGrid, toIndex)] ~= nil
    if allowed then
        local field = targetSettled and "accepted_into_settled" or "accepted_into_unsettled"
        frontier[field] = frontier[field] + 1
        return
    end
    if targetSettled then frontier.rejected_into_settled = frontier.rejected_into_settled + 1; return end
    frontier.rejection_counts[reason] = (frontier.rejection_counts[reason] or 0) + 1
    local examples = frontier.by_reason[reason]
    if not examples then examples = table.new(2, 0); frontier.by_reason[reason] = examples end
    local function Distance(grid, index)
        if not grid or not index then return math.huge end
        local column, row = grid:GridCoordinates(index)
        return (grid.originX + column * grid.interval - goal.x) ^ 2
            + (grid.originY + row * grid.interval - goal.y) ^ 2 + (grid.storage:GetHeight(index) - goal.z) ^ 2
    end
    local rank = { distance_to_goal = math.sqrt(math.min(Distance(fromGrid, fromIndex), Distance(toGrid, toIndex))),
        connects_start_to_goal_component = false,
        key = Key(fromGrid, fromIndex) .. ">" .. (toGrid and Key(toGrid, toIndex) or "missing")
            .. "/" .. (direction and direction.mask or kind) }
    if #frontier.near_goal >= this.maxEdges and not Earlier(rank, frontier.near_goal[this.maxEdges])
        and #examples >= 2 and not Earlier(rank, examples[2]) then return end
    local edge = Edge(fromGrid, fromIndex, toGrid, toIndex, reason, kind, direction, missing, goal, reached)
    Insert(frontier.near_goal, edge, this.maxEdges)
    Insert(examples, edge, 2)
end

--- Build a bounded postmortem only on the next status request, after all original request searches finish.
--- The private clock/budget cannot consume, reset or overwrite the original search's counters or timings.
function this.Build(trace, getGrid, limits, clock)
    local budget = budgets.new(limits or { maxExpansions = this.maxTraceSamples + this.maxReverseSamples,
        maxMilliseconds = 250, timeCheckInterval = 128 }, clock)
    local result = { state = "complete", truncated = false, sample_limit = this.maxTraceSamples,
        reverse_sample_limit = this.maxReverseSamples, edge_examples_limit = this.maxEdges,
        max_milliseconds = budget.maxMilliseconds, original_search_complete = trace.complete == true,
        goal_settled = trace.goalSettled == true, frontier = NewFrontier() }
    local function Finish(state)
        result.state = state or result.state
        result.truncated = result.state ~= "complete"
        result.duration_milliseconds = (budget.clock() - budget.started) * 1000
        result.samples_examined, result.operations = budget.expansions, budget.operations
        return result
    end
    local function Valid(grid)
        return grid and grid.storage and grid.storage.count > 0 and getGrid(grid.gridX, grid.gridY) == grid
    end
    if not Valid(trace.startGrid) or not Valid(trace.goalGrid) then return Finish("invalidated") end
    result.start_sample = this.Sample(trace.startGrid, trace.startIndex, trace.startPosition)
    result.goal_sample = this.Sample(trace.goalGrid, trace.goalIndex, trace.goalPosition)
    if not trace.settled then return Finish(trace.sampleCount and "trace_limit" or "no_search") end
    local reached, cells, closest, closestDistance = trace.settled, {}, nil, math.huge
    local goalPosition = trace.goalGrid:WorldPosition(trace.goalIndex)
    local keys = table.new(math.min(trace.sampleCount, this.maxTraceSamples), 0)
    for key in pairs(reached) do
        if not budget:Work() then return Finish("diagnostic_limit") end
        keys[#keys + 1] = key
    end
    table.sort(keys)
    result.reachable_count = #keys
    for _, key in ipairs(keys) do
        if not budget:Expand() then return Finish("diagnostic_limit") end
        local node = reached[key].node
        if not Valid(node.grid) then return Finish("invalidated") end
        Bounds(cells, node)
        local distance = DistanceSquared(node.grid:WorldPosition(node.index), goalPosition)
        if distance < closestDistance then closest, closestDistance = node, distance end
        Inspect(node, getGrid, function(...)
            if budget:Work() then Observe(result.frontier, reached, goalPosition, ...) end
        end)
    end
    result.reachable_cells, result.cells_truncated = CellList(cells)
    result.closest_reached = closest and this.Sample(closest.grid, closest.index)
    if result.closest_reached then result.closest_reached.distance_to_goal = math.sqrt(closestDistance) end
    result.goal_neighbors = table.new(8, 0)
    for _, outward in ipairs(gridModule.directions) do
        local grid, index = trace.goalGrid, trace.goalIndex
        local neighbor = grid:GetNeighborIndex(index, outward)
        local incoming
        for _, direction in ipairs(gridModule.directions) do
            if direction.dx == -outward.dx and direction.dy == -outward.dy then incoming = direction; break end
        end
        local allowed, reason = false, "unavailable"
        if neighbor then allowed, reason = grid:CanTraverse(neighbor, incoming, true) end
        local edge = neighbor and Edge(grid, neighbor, grid, index, reason, "walk", incoming, nil, goalPosition, reached)
            or { reason = reason, direction_mask = incoming.mask }
        edge.accepted = allowed
        result.goal_neighbors[#result.goal_neighbors + 1] = edge
    end
    -- Independent reverse BFS uses actual incoming predicates, including asymmetric learned masks.
    local goal = search.Node(trace.goalGrid, trace.goalIndex)
    local queue, seen, reverseCells = { goal }, { [goal.key] = true }, {}
    local component = { count = 0, complete = false, start_settled_overlap = 0, frontier = NewFrontier(),
        start_settled_rejection_counts = {}, graph = "walk_only_actual_incoming_edges", completion_scope = "resident_graph" }
    result.goal_component = component
    local head = 1
    local reverseBudget = { Work = function() return budget:Work() end }
    local reverseOptions = { directions = gridModule.directions, walkOnly = true, getGrid = getGrid }
    while head <= #queue and component.count < this.maxReverseSamples do
        if not budget:Expand() then return Finish("diagnostic_limit") end
        local node = queue[head]
        if not Valid(node.grid) then return Finish("invalidated") end
        head = head + 1
        component.count = component.count + 1
        Bounds(reverseCells, node)
        if reached[node.key] then component.start_settled_overlap = component.start_settled_overlap + 1 end
        local neighbors = search.Neighbors(node, reverseOptions, reverseBudget, true)
        component.pending_boundary = reverseOptions.pending == true
        for _, edge in ipairs(neighbors) do
            if not seen[edge.node.key] then
                if #queue >= this.maxReverseSamples then return Finish("reverse_sample_limit") end
                seen[edge.node.key], queue[#queue + 1] = true, edge.node
            end
        end
    end
    component.complete = head > #queue and not budget.limited
    component.cells, component.cells_truncated = CellList(reverseCells)
    if budget.limited then return Finish("diagnostic_limit") end
    if not component.complete then return Finish("reverse_sample_limit") end
    -- Classify only the completed reverse component boundary, not transient BFS queue membership.
    for _, node in ipairs(queue) do
        for _, outward in ipairs(gridModule.directions) do
            if not budget:Work() then return Finish("diagnostic_limit") end
            local neighbor = node.grid:GetNeighborIndex(node.index, outward)
            if neighbor then
                local incoming
                for _, direction in ipairs(gridModule.directions) do
                    if direction.dx == -outward.dx and direction.dy == -outward.dy then incoming = direction; break end
                end
                local allowed, reason = node.grid:CanTraverse(neighbor, incoming, true)
                if not allowed and not seen[Key(node.grid, neighbor)] then
                    local edge = Edge(node.grid, neighbor, node.grid, node.index, reason, "walk", incoming, nil, goalPosition, reached)
                    edge.connects_start_to_goal_component = reached[Key(node.grid, neighbor)] ~= nil
                    component.frontier.edges_examined = component.frontier.edges_examined + 1
                    component.frontier.rejection_counts[reason] = (component.frontier.rejection_counts[reason] or 0) + 1
                    if edge.connects_start_to_goal_component then
                        component.start_settled_rejection_counts[reason] = (component.start_settled_rejection_counts[reason] or 0) + 1
                    end
                    Insert(component.frontier.near_goal, edge, this.maxEdges)
                end
            end
        end
        Inspect(node, getGrid, function(fromGrid, fromIndex, toGrid, toIndex, allowed, reason, kind, direction, missing)
            if not budget:Work() or kind ~= "seam" or allowed or (toGrid and seen[Key(toGrid, toIndex)]) then return end
            local edge
            if toIndex then
                edge = Edge(toGrid, toIndex, fromGrid, fromIndex, reason, kind, nil, nil, goalPosition, reached)
                edge.connects_start_to_goal_component = reached[Key(toGrid, toIndex)] ~= nil
            else
                edge = Edge(fromGrid, fromIndex, toGrid, toIndex, reason, kind, nil, missing, goalPosition, reached)
                edge.orientation = "goal_side_boundary_missing_source"
            end
            local frontier = component.frontier
            frontier.edges_examined = frontier.edges_examined + 1
            frontier.rejection_counts[reason] = (frontier.rejection_counts[reason] or 0) + 1
            if edge.connects_start_to_goal_component then
                component.start_settled_rejection_counts[reason] = (component.start_settled_rejection_counts[reason] or 0) + 1
            end
            Insert(frontier.near_goal, edge, this.maxEdges)
            local examples = frontier.by_reason[reason]
            if not examples then examples = table.new(2, 0); frontier.by_reason[reason] = examples end
            Insert(examples, edge, 2)
        end)
    end
    if budget.limited then return Finish("diagnostic_limit") end
    return Finish()
end

return this
