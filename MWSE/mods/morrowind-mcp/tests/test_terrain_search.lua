local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local budgets = require("morrowind-mcp.navigation.search_budget")
    unitwind:start("morrowind-mcp.navigation.terrain.search")

    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    local function Flat(cellX, cellY)
        local cell = { id = "same name", isInterior = false, gridX = cellX, gridY = cellY }
        local grid = gridModule.new({ cellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(cell),
            gridX = cellX, gridY = cellY, originX = cellX * 8192, originY = cellY * 8192,
            width = 3, height = 3, interval = 4096 })
        for row = 0, 2 do for column = 0, 2 do grid:SetSample(column, row, 10, 1) end end
        return grid
    end

    unitwind:test("Cross-cell routes preserve identity and duplicate seams cost zero", function()
        local first, second = Flat(-1, 0), Flat(0, 0)
        local options = { destinationGrid = second, getGrid = function(x, y)
            if y == 0 then return x == -1 and first or (x == 0 and second or nil) end
        end }
        local path = first:FindPath({ x = -4096, y = 4096, z = 10 }, { x = 4096, y = 4096, z = 10 }, options)
        unitwind:expect(path ~= nil).toBe(true)
        assert(path and path.cellIds)
        unitwind:expect(path.cost).toBe(8192)
        unitwind:expect(path.cellIds[1]).toBe(first.cellId)
        unitwind:expect(path.cellIds[#path.cellIds]).toBe(second.cellId)
        second:SetSample(0, 1, 11, 1)
        second:SetUnavailable(0, 0)
        second:SetUnavailable(0, 2)
        unitwind:expect(first:FindPath({ x = -4096, y = 4096, z = 10 },
            { x = 4096, y = 4096, z = 10 }, options)).toBe(nil)
    end)

    unitwind:test("A continuous ramp reaches the formerly rise-isolated goal across a duplicate seam", function()
        local function Ramp(cellX)
            local cell = { id = "ramp", isInterior = false, gridX = cellX, gridY = 0 }
            return gridModule.new({ cellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(cell),
                gridX = cellX, gridY = 0, originX = cellX * 8192, originY = 0,
                width = 65, height = 3, interval = 128 })
        end
        local first, second = Ramp(-1), Ramp(0)
        first:SetSample(63, 1, 104, 0.8)
        first:SetSample(64, 1, 168, 0.8)
        second:SetSample(0, 1, 168, 0.8)
        second:SetSample(1, 1, 232, 0.8)
        local start, goal = first:WorldPosition(first:Index(63, 1)), second:WorldPosition(second:Index(1, 1))
        local function Lookup(cellX, cellY)
            if cellY == 0 then return cellX == -1 and first or (cellX == 0 and second or nil) end
        end
        local forward = first:FindPath(start, goal, { destinationGrid = second, getGrid = Lookup })
        local reverse = second:FindPath(goal, start, { destinationGrid = first, getGrid = Lookup })
        assert(forward and reverse)
        for _, path in ipairs({ forward, reverse }) do
            unitwind:expect(path.cost).toBe(384)
            unitwind:expect(#path.positions).toBe(4)
            local seams = 0
            for _, transition in ipairs(path.transitions) do
                if transition == "seam" then seams = seams + 1 end
            end
            unitwind:expect(seams).toBe(1)
        end
        unitwind:expect(forward.cellIds[1]).toBe(first.cellId)
        unitwind:expect(forward.cellIds[4]).toBe(second.cellId)
        unitwind:expect(reverse.cellIds[1]).toBe(second.cellId)
        unitwind:expect(reverse.cellIds[4]).toBe(first.cellId)
        first:Release(); second:Release()
    end)

    unitwind:test("Bounded search distinguishes exhaustion from no path", function()
        local grid = Flat(0, 0)
        local path, reason = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 8192, z = 10 },
            { budget = budgets.new({ maxExpansions = 1 }, function() return 0 end) })
        unitwind:expect(path).toBe(nil)
        unitwind:expect(reason).toBe("search_limit")
    end)

    unitwind:test("Edge cost multipliers detour around costly edges that remain traversable", function()
        local grid = Flat(0, 0)
        local function Bottom(index)
            local _, row = grid:GridCoordinates(index)
            return row == 0
        end
        local options = { edgeCost = function(_, index, _, neighbor) return Bottom(index) and Bottom(neighbor) and 4 or 1 end }
        local path = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 0, z = 10 }, options)
        assert(path)
        unitwind:expect(#path.positions).toBe(3)
        unitwind:expect(path.positions[2].y).toBe(4096)
        unitwind:expect(math.abs(path.cost - 8192 * math.sqrt(2)) < 0.001).toBe(true)
        local costly = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 0, z = 10 },
            { edgeCost = function() return 4 end })
        assert(costly)
        unitwind:expect(#costly.positions).toBe(3)
        unitwind:expect(costly.positions[2].y).toBe(0)
        unitwind:expect(costly.cost).toBe(4 * 8192)
        grid:Release()
    end)

    unitwind:test("Terrain travel is directed and independent of pathgrid and interiors", function()
        local managerModule = require("morrowind-mcp.navigation.terrain.manager")
        local first, second = Flat(0, 0), Flat(3, 0)
        local snapshot = { sourceCellId = first.cellId, destinationCellId = second.cellId,
            destinationCellName = "same name", referenceId = "exterior-door", kind = "door",
            sourceIsInterior = false, destinationIsInterior = false,
            doorPosition = first:WorldPosition(first:Index(1, 1)), markerPosition = second:WorldPosition(second:Index(1, 1)) }
        local manager = managerModule.new({ getTravelDestinations = function() return { { snapshot } } end })
        manager:RegisterGrid(first); manager:RegisterGrid(second)
        local start, goal = { position = snapshot.doorPosition }, { position = snapshot.markerPosition }
        local state, path, reason = manager:FindPath(start, goal, { validateObstacles = false })
        unitwind:expect(reason).toBe("no_path")
        state, path = manager:FindPath(start, goal, { validateObstacles = false, walkOnly = false })
        unitwind:expect(state).toBe("ready")
        assert(path and path.transitions)
        unitwind:expect(path.cost).toBe(0)
        unitwind:expect(path.transitions[2]).toBe("travel")
        unitwind:expect(manager:FindPath(goal, start, { validateObstacles = false, walkOnly = false })).toBe("unavailable")
        local nodes = manager:FindReachableTravelNodes(start, goal)
        unitwind:expect(#nodes).toBe(1)
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("known_route")
        snapshot.destinationIsInterior = true
        nodes = manager:FindReachableTravelNodes(start, goal)
        unitwind:expect(#nodes).toBe(0)
    end)

    unitwind:test("Exterior door chains and unknown destinations retain walk-only relations", function()
        local first, middle, goal = Flat(0, 0), Flat(3, 0), Flat(6, 0)
        local function Snapshot(source, target, referenceId)
            return { sourceCellId = source.cellId, destinationCellId = target.cellId, destinationCellName = "same name",
                referenceId = referenceId, kind = "door", sourceIsInterior = false, destinationIsInterior = false,
                doorPosition = source:WorldPosition(source:Index(1, 1)), markerPosition = target:WorldPosition(target:Index(1, 1)) }
        end
        local missing = Flat(9, 0)
        local snapshots = { Snapshot(first, middle, "first"), Snapshot(middle, goal, "second"), Snapshot(first, missing, "first") }
        local manager = require("morrowind-mcp.navigation.terrain.manager").new({ getTravelDestinations = function() return { snapshots } end })
        manager:RegisterGrid(first); manager:RegisterGrid(middle); manager:RegisterGrid(goal)
        local start, destination = { position = snapshots[1].doorPosition }, { position = snapshots[2].markerPosition }
        local state, path = manager:FindPath(start, destination, { validateObstacles = false, walkOnly = false })
        unitwind:expect(state).toBe("ready")
        assert(path)
        unitwind:expect(path.cost).toBe(0)
        unitwind:expect(#path.positions).toBe(3)
        local nodes, metadata = manager:FindReachableTravelNodes(start, destination)
        unitwind:expect(metadata.complete).toBe(true)
        unitwind:expect(#nodes).toBe(1)
        unitwind:expect(#nodes[1].destinations).toBe(2)
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("no_known_route")
        unitwind:expect(nodes[1].destinations[2].targetRelation).toBe("unknown")
        local budget = budgets.new({ maxExpansions = 1 }, function() return 0 end)
        nodes, metadata = manager:FindReachableTravelNodes(start, destination, { budget = budget })
        unitwind:expect(metadata.complete).toBe(false)
        unitwind:expect(metadata.reason).toBe("search_limit")
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("unknown")
        missing:Release()
        manager:Clear()
    end)

    unitwind:test("A same-cell route can detour through a neighboring grid", function()
        local first, neighbor = Flat(0, 0), Flat(1, 0)
        first:SetUnavailable(0, 1); first:SetUnavailable(1, 1)
        first:SetUnavailable(2, 1)
        local path = first:FindPath({ x = 0, y = 0, z = 10 }, { x = 0, y = 8192, z = 10 },
            { getGrid = function(x, y)
                if y == 0 then return x == 0 and first or (x == 1 and neighbor or nil) end
            end })
        unitwind:expect(path ~= nil).toBe(true)
        assert(path and path.cellIds)
        unitwind:expect(table.find(path.cellIds, neighbor.cellId) ~= nil).toBe(true)
        unitwind:expect(path.cellIds[#path.cellIds]).toBe(first.cellId)
    end)

    unitwind:test("Diagonal cells require cardinal grids and diagonal corner clearance", function()
        local first, corner, east, north = Flat(0, 0), Flat(1, 1), Flat(1, 0), Flat(0, 1)
        local grids = { [0] = { [0] = first }, [1] = { [1] = corner } }
        local options = { destinationGrid = corner, getGrid = function(x, y) return grids[x] and grids[x][y] end }
        local start, goal = { x = 4096, y = 4096, z = 10 }, { x = 12288, y = 12288, z = 10 }
        unitwind:expect(first:FindPath(start, goal, options)).toBe(nil)
        grids[1][0], grids[0][1] = east, north
        unitwind:expect(first:FindPath(start, goal, options) ~= nil).toBe(true)
        east.interval = 2048
        grids[0][1] = nil
        unitwind:expect(first:FindPath(start, goal, options)).toBe(nil)
    end)

    unitwind:test("Pending start and pending door sources cannot claim complete discovery", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        local first, pending = Flat(0, 0), Flat(1, 0)
        manager:RegisterGrid(first)
        local pendingJob = { gridX = 1, gridY = 0 }
        ---@cast pendingJob MCP.TerrainGridJob
        manager.jobs[pending.cellId] = pendingJob
        manager.gridCellIds[1] = { [0] = pending.cellId }
        local _, metadata = manager:FindReachableTravelNodes({ position = { x = 9000, y = 100, z = 10 } })
        unitwind:expect(metadata.complete).toBe(false)
        unitwind:expect(metadata.reason).toBe("terrain_pending")
        manager.getTravelDestinations = function() return { { { sourceCellId = pending.cellId,
            destinationCellId = first.cellId, sourceIsInterior = false, destinationIsInterior = false,
            referenceId = "pending-door", kind = "door", destinationCellName = "same name",
            doorPosition = { x = 9000, y = 100, z = 10 }, markerPosition = { x = 100, y = 100, z = 10 } } } } end
        _, metadata = manager:FindReachableTravelNodes({ position = { x = 100, y = 100, z = 10 } })
        unitwind:expect(metadata.complete).toBe(false)
        unitwind:expect(metadata.reason).toBe("terrain_pending")
    end)

    unitwind:test("Reverse pending terrain only makes unresolved travel relations incomplete", function()
        local first, marker, goal = Flat(0, 0), Flat(3, 0), Flat(5, 0)
        local pendingCell = { id = "same name", isInterior = false, gridX = 4, gridY = 0 }
        local pendingCellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(pendingCell)
        assert(pendingCellId)
        local pendingJob = { gridX = 4, gridY = 0 }
        ---@cast pendingJob MCP.TerrainGridJob
        local snapshot = { sourceCellId = first.cellId, destinationCellId = marker.cellId,
            destinationCellName = "same name", referenceId = "reverse-pending-door", kind = "door",
            sourceIsInterior = false, destinationIsInterior = false,
            doorPosition = first:WorldPosition(first:Index(1, 1)), markerPosition = marker:WorldPosition(marker:Index(1, 1)) }
        local manager = require("morrowind-mcp.navigation.terrain.manager").new({
            getTravelDestinations = function() return { { snapshot } } end,
        })
        manager:RegisterGrid(first); manager:RegisterGrid(marker); manager:RegisterGrid(goal)
        manager.jobs[pendingCellId] = pendingJob
        manager.gridCellIds[4] = { [0] = pendingCellId }
        local start = { position = snapshot.doorPosition }
        local destination = { position = goal:WorldPosition(goal:Index(0, 1)) }
        local nodes, metadata = manager:FindReachableTravelNodes(start, destination)
        unitwind:expect(#nodes).toBe(1)
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("unknown")
        unitwind:expect(metadata.complete).toBe(false)
        unitwind:expect(metadata.reason).toBe("terrain_pending")

        manager.jobs[pendingCellId], manager.gridCellIds[4] = nil, nil
        nodes, metadata = manager:FindReachableTravelNodes(start, destination)
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("no_known_route")
        unitwind:expect(metadata.complete).toBe(true)
        unitwind:expect(metadata.reason).toBe(nil)

        snapshot.destinationCellId, snapshot.markerPosition = goal.cellId, goal:WorldPosition(goal:Index(2, 1))
        manager.jobs[pendingCellId] = pendingJob
        manager.gridCellIds[4] = { [0] = pendingCellId }
        nodes, metadata = manager:FindReachableTravelNodes(start, destination)
        unitwind:expect(nodes[1].destinations[1].targetRelation).toBe("known_route")
        unitwind:expect(metadata.complete).toBe(true)
        unitwind:expect(metadata.reason).toBe(nil)
        manager.jobs[pendingCellId] = nil
        manager:Clear()
    end)

    unitwind:test("Unsupported interior discovery is a complete empty provider result", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        local cell = { id = "Interior", isInterior = true }
        ---@cast cell tes3cell
        local nodes, metadata = manager:FindReachableTravelNodes({ cell = cell,
            position = { x = 0, y = 0, z = 0 } })
        unitwind:expect(#nodes).toBe(0)
        unitwind:expect(metadata.complete).toBe(true)
        unitwind:expect(metadata.reason).toBe(nil)
    end)

    unitwind:test("Retained batches measure payload separately from bounded query state", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new({ retainInactiveGrids = true })
        -- Controlled collection belongs only to this isolated allocation measurement, never runtime eviction.
        collectgarbage("collect")
        local baseline = collectgarbage("count")
        for cellX = 1, 1000 do
            local cell = { id = "retention measurement", isInterior = false, gridX = cellX, gridY = 0 }
            local grid = gridModule.new({ cellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(cell),
                gridX = cellX, gridY = 0, originX = cellX * 8192, originY = 0, interval = 128, width = 65, height = 65 })
            manager:RegisterGrid(grid)
            if cellX == 100 or cellX == 1000 then
                collectgarbage("collect")
                mwse.log("Terrain retained measurement: cells=%d luaKilobytes=%.3f estimatedPayloadBytes=%d",
                    cellX, collectgarbage("count") - baseline, manager:GetStatus().estimated_retained_bytes)
            end
        end
        unitwind:expect(manager:GetStatus().resident_sample_count).toBe(4225000)
        unitwind:expect(manager:GetStatus().estimated_retained_bytes).toBe(101400000)
        local retained = collectgarbage("count")
        manager:SetRetainInactiveGrids(false)
        collectgarbage("collect")
        unitwind:expect(manager:GetStatus().resident_ready_count).toBe(0)
        unitwind:expect(collectgarbage("count") < retained).toBe(true)
        mwse.log("Terrain retention release measurement: luaKilobytes=%.3f", collectgarbage("count") - baseline)
    end)

    unitwind:test("Reverse terrain reachability tests actual incoming directional masks", function()
        local grid = Flat(0, 0)
        for row = 1, 2 do for column = 0, 2 do grid:SetUnavailable(column, row) end end
        local first, goal = grid:Index(0, 0), grid:Index(2, 0)
        local search = require("morrowind-mcp.navigation.terrain.search")
        local start, target = search.Node(grid, goal), search.Node(grid, first)
        grid.storage:SetDirectionBlocked(goal, 2, true)
        local reached = search.Run(start, { [target.key] = true }, { reverse = true, walkOnly = true,
            directions = gridModule.directions, budget = budgets.new(nil, function() return 0 end) })
        unitwind:expect(reached[target.key] ~= nil).toBe(true)
        grid.storage:SetDirectionBlocked(first, 1, true)
        reached = search.Run(start, { [target.key] = true }, { reverse = true, walkOnly = true,
            directions = gridModule.directions, budget = budgets.new(nil, function() return 0 end) })
        unitwind:expect(reached[target.key]).toBe(nil)
    end)

    unitwind:test("Long and disconnected resident searches remain request bounded", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new({ retainInactiveGrids = true })
        for cellX = 0, 99 do manager:RegisterGrid(Flat(cellX, 0)) end
        local budget = budgets.new({ maxExpansions = 20 }, function() return 0 end)
        local _, path, reason = manager:FindPath({ position = { x = 4096, y = 4096, z = 10 } },
            { position = { x = 99 * 8192 + 4096, y = 4096, z = 10 } }, { validateObstacles = false, budget = budget })
        unitwind:expect(path).toBe(nil)
        unitwind:expect(reason).toBe("search_limit")
        unitwind:expect(budget.expansions).toBe(20)
        unitwind:expect(table.size(budget.terrainCells) < 100).toBe(true)
        manager:Clear()
    end)

    unitwind:test("Deferred diagnostics locate an isolated goal without consuming the request budget", function()
        local grid = Flat(0, 0)
        grid:SetSample(1, 1, 10000, 1)
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        manager:RegisterGrid(grid)
        local clockCalls = 0
        local budget = budgets.new(nil, function() clockCalls = clockCalls + 1; return 0 end)
        local start, goal = { position = grid:WorldPosition(1) }, { position = grid:WorldPosition(5) }
        local _, path, reason = manager:FindPath(start, goal, { validateObstacles = false, budget = budget })
        unitwind:expect(path).toBe(nil)
        unitwind:expect(reason).toBe("no_path")
        unitwind:expect(manager.lastSearch.diagnostics).toBe(nil)
        unitwind:expect(manager.failureTrace ~= nil).toBe(true)
        local operations, expansions, calls = budget.operations, budget.expansions, clockCalls
        local status = manager:GetStatus()
        local details = status.last_search.diagnostics
        unitwind:expect(details.state).toBe("complete")
        unitwind:expect(details.reachable_count).toBe(8)
        unitwind:expect(details.goal_settled).toBe(false)
        unitwind:expect(details.goal_sample.index).toBe(5)
        unitwind:expect(details.goal_sample.position.x).toBe(4096)
        unitwind:expect(details.goal_sample.attachment_delta.distance).toBe(0)
        unitwind:expect(details.goal_component.count).toBe(1)
        unitwind:expect(details.goal_component.complete).toBe(true)
        unitwind:expect(details.goal_component.start_settled_overlap).toBe(0)
        unitwind:expect(details.goal_component.start_settled_rejection_counts.slope_between_points).toBe(8)
        unitwind:expect(details.goal_component.start_settled_rejection_counts.climb_height).toBe(nil)
        unitwind:expect(details.goal_component.frontier.near_goal[1].connects_start_to_goal_component).toBe(true)
        unitwind:expect(details.frontier.accepted_into_unsettled).toBe(0)
        unitwind:expect(details.frontier.rejection_counts.unavailable).toBe(nil)
        for _, edge in ipairs(details.frontier.near_goal) do
            unitwind:expect(edge.to ~= nil or edge.kind == "seam").toBe(true)
        end
        unitwind:expect(details.frontier.rejection_counts.slope_between_points).toBe(8)
        unitwind:expect(details.frontier.rejection_counts.climb_height).toBe(nil)
        unitwind:expect(#details.goal_neighbors).toBe(8)
        unitwind:expect(manager.failureTrace).toBe(nil)
        unitwind:expect(manager:GetStatus().last_search.diagnostics).toBe(details)
        unitwind:expect(budget.operations).toBe(operations)
        unitwind:expect(budget.expansions).toBe(expansions)
        unitwind:expect(clockCalls).toBe(calls)
        manager:Clear()
        unitwind:expect(manager:GetStatus().last_search).toBe(nil)
    end)

    unitwind:test("Diagnostic sample and time caps are independent and storage invalidation is safe", function()
        local search = require("morrowind-mcp.navigation.terrain.search")
        local diagnostics = require("morrowind-mcp.navigation.terrain.diagnostics")
        local grid = Flat(0, 0)
        grid:SetSample(2, 2, 10000, 1)
        local trace = { maxSamples = diagnostics.maxTraceSamples }
        local options = { trace = trace, directions = gridModule.directions, budget = budgets.new(nil, function() return 0 end) }
        search.FindPath(grid, grid:WorldPosition(1), grid:WorldPosition(9), options)
        trace.startPosition, trace.goalPosition = grid:WorldPosition(1), grid:WorldPosition(9)
        local function Lookup() return grid end
        local details = diagnostics.Build(trace, Lookup, { maxExpansions = 1 }, function() return 0 end)
        unitwind:expect(details.state).toBe("diagnostic_limit")
        unitwind:expect(details.samples_examined).toBe(1)
        unitwind:expect(details.truncated).toBe(true)
        local tick = 0
        details = diagnostics.Build(trace, Lookup, { maxMilliseconds = 1, timeCheckInterval = 1 }, function()
            tick = tick + 0.002; return tick
        end)
        unitwind:expect(details.state).toBe("diagnostic_limit")
        grid:Release()
        unitwind:expect(diagnostics.Build(trace, Lookup).state).toBe("invalidated")
    end)

    unitwind:test("Seam diagnostics share all original cardinal boundary predicates", function()
        local search = require("morrowind-mcp.navigation.terrain.search")
        local first, second = Flat(0, 0), Flat(1, 0)
        local index = first:Index(2, 1)
        local function Rejection(other, pending, expected)
            local neighbor, reason = search.Seam(first, index, other, pending)
            unitwind:expect(neighbor).toBe(nil)
            unitwind:expect(reason).toBe(expected)
        end
        Rejection(nil, false, "missing_neighbor")
        Rejection(nil, true, "pending_neighbor")
        second.interval = 128
        Rejection(second, false, "interval_mismatch")
        second.interval = 4096
        second.originY = 1
        Rejection(second, false, "alignment_index")
        second.originY = 0
        second:SetSample(0, 1, 11, 1)
        Rejection(second, false, "seam_height_gap")
        second:SetUnavailable(0, 1)
        Rejection(second, false, "seam_walkability")
        second:SetSample(0, 1, 10, 1)
        unitwind:expect(search.Seam(first, index, second)).toBe(second:Index(0, 1))
    end)

    unitwind:test("Two flat cells have identical paths and budgets with diagnostic tracing enabled or disabled", function()
        local first, second = Flat(-1, 0), Flat(0, 0)
        local start, goal = first:WorldPosition(5), second:WorldPosition(5)
        local function Run(trace)
            local budget = budgets.new(nil, function() return 0 end)
            local path, reason = first:FindPath(start, goal, { destinationGrid = second, trace = trace, budget = budget,
                getGrid = function(x, y) if y == 0 then return x == -1 and first or (x == 0 and second) end end })
            return path, reason, budget
        end
        local path, reason, budget = Run(nil)
        local traced, tracedReason, tracedBudget = Run({ maxSamples = 32768 })
        assert(path and traced)
        unitwind:expect(tracedReason).toBe(reason)
        unitwind:expect(traced.cost).toBe(path.cost)
        unitwind:expect(table.concat(traced.indices, ",")).toBe(table.concat(path.indices, ","))
        unitwind:expect(table.concat(traced.cellIds, ",")).toBe(table.concat(path.cellIds, ","))
        unitwind:expect(tracedBudget.expansions).toBe(budget.expansions)
        unitwind:expect(tracedBudget.operations).toBe(budget.operations)
        for row = 0, 2 do for column = 0, 2 do second:SetSample(column, row, 100, 1) end end
        path, reason, budget = Run(nil)
        traced, tracedReason, tracedBudget = Run({ maxSamples = 32768 })
        unitwind:expect(path).toBe(nil)
        unitwind:expect(traced).toBe(nil)
        unitwind:expect(reason).toBe("no_path")
        unitwind:expect(tracedReason).toBe(reason)
        unitwind:expect(tracedBudget.expansions).toBe(budget.expansions)
        unitwind:expect(tracedBudget.operations).toBe(budget.operations)
    end)

    unitwind:test("Failure traces clear on new queries, removal, deactivation, clear and release", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new({ retainInactiveGrids = true })
        local grid = Flat(0, 0)
        grid:SetSample(1, 1, 10000, 1)
        manager:RegisterGrid(grid)
        local function Fail()
            manager:FindPath({ position = grid:WorldPosition(1) }, { position = grid:WorldPosition(5) }, { validateObstacles = false })
            unitwind:expect(manager.failureTrace ~= nil).toBe(true)
        end
        Fail()
        manager:FindPath({ position = grid:WorldPosition(1) }, { position = grid:WorldPosition(2) }, { validateObstacles = false })
        unitwind:expect(manager.failureTrace).toBe(nil)
        unitwind:expect(manager:GetStatus().last_search.diagnostics).toBe(nil)
        Fail()
        manager:FindPath({ position = grid:WorldPosition(1) }, { position = { x = 20000, y = 0, z = 0 } })
        unitwind:expect(manager.failureTrace).toBe(nil)
        unitwind:expect(manager:GetStatus().last_search).toBe(nil)
        Fail()
        manager:DeactivateCell(grid.cellId)
        unitwind:expect(manager.failureTrace).toBe(nil)
        Fail()
        manager:RemoveCell(grid.cellId)
        unitwind:expect(manager.failureTrace).toBe(nil)
        unitwind:expect(manager:GetStatus().last_search).toBe(nil)
        manager:Release()
    end)

    unitwind:test("Detailed rejection examples remain capped and preserve thresholds and sample flags", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        local grid = gridModule.new({ cellId = "exterior:diagnostic:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, width = 17, height = 17, interval = 128, waterLevel = 0 })
        for row = 0, 16 do for column = 0, 16 do grid:SetSample(column, row, column == 8 and 1000 or 10, 1) end end
        manager:RegisterGrid(grid)
        local start, goal = { position = grid:WorldPosition(grid:Index(1, 8)) }, { position = grid:WorldPosition(grid:Index(8, 8)) }
        goal.position.z = 1005
        manager:FindPath(start, goal, { validateObstacles = false })
        local details = manager:GetStatus().last_search.diagnostics
        unitwind:expect(details.state).toBe("complete")
        unitwind:expect(#details.frontier.near_goal).toBe(24)
        unitwind:expect(#details.frontier.by_reason.slope_between_points).toBe(2)
        unitwind:expect(details.frontier.by_reason.climb_height).toBe(nil)
        local edge = details.frontier.by_reason.slope_between_points[1]
        unitwind:expect(edge.height_difference).toBe(990)
        unitwind:expect(math.abs(edge.allowed_height_difference
            - math.tan(math.rad(46)) * edge.horizontal_distance) < 0.000001).toBe(true)
        unitwind:expect(edge.from.max_climb).toBe(34)
        unitwind:expect(edge.from.max_climb_applied).toBe(false)
        unitwind:expect(edge.from.flags).toBe(3)
        unitwind:expect(edge.to.flags).toBe(3)
        unitwind:expect(edge.from.water_level).toBe(0)
        unitwind:expect(details.goal_sample.attachment_delta.z).toBe(-5)
        manager:Clear()
    end)

    unitwind:test("Sample diagnostics read the complete directional mask through storage", function()
        local diagnostics = require("morrowind-mcp.navigation.terrain.diagnostics")
        local grid = Flat(0, 0)
        grid.storage:SetDirectionBlocked(5, 1, true)
        grid.storage:SetDirectionBlocked(5, 4, true)
        unitwind:expect(grid.storage:GetBlockedDirections(5)).toBe(5)
        unitwind:expect(diagnostics.Sample(grid, 5).blocked_mask).toBe(5)
        grid.storage:SetDirectionBlocked(5, 1, false)
        unitwind:expect(grid.storage:GetBlockedDirections(5)).toBe(4)
        unitwind:expect(diagnostics.Sample(grid, 5).blocked_mask).toBe(4)
        unitwind:expect(grid.storage:GetBlockedDirections(6)).toBe(0)
        grid:Release()
    end)

    unitwind:test("A rejected seam links the exact goal component cut to start-settled samples", function()
        local first, second = Flat(0, 0), Flat(1, 0)
        for row = 0, 2 do for column = 0, 2 do second:SetSample(column, row, 10.01, 1) end end
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        manager:RegisterGrid(first); manager:RegisterGrid(second)
        local pendingJob = { gridX = 2, gridY = 0 }
        ---@cast pendingJob MCP.TerrainGridJob
        manager.jobs["pending-east"] = pendingJob
        manager.gridCellIds[2] = { [0] = "pending-east" }
        manager:FindPath({ position = first:WorldPosition(5) }, { position = second:WorldPosition(5) }, { validateObstacles = false })
        local details = manager:GetStatus().last_search.diagnostics
        unitwind:expect(details.state).toBe("complete")
        unitwind:expect(details.reachable_count).toBe(9)
        unitwind:expect(details.goal_component.count).toBe(9)
        unitwind:expect(details.goal_component.start_settled_rejection_counts.seam_height_gap).toBe(3)
        unitwind:expect(details.goal_component.pending_boundary).toBe(true)
        unitwind:expect(details.goal_component.frontier.near_goal[1].kind).toBe("seam")
        unitwind:expect(details.goal_component.frontier.near_goal[1].connects_start_to_goal_component).toBe(true)
        unitwind:expect(details.goal_component.frontier.near_goal[1].allowed_height_difference).toBe(0.001)
        manager.jobs["pending-east"] = nil
        manager:Clear()
    end)

    unitwind:test("Diagnostic truncation never fabricates a complete goal cut or retains runtime references", function()
        local search = require("morrowind-mcp.navigation.terrain.search")
        local diagnostics = require("morrowind-mcp.navigation.terrain.diagnostics")
        local grid = Flat(0, 0)
        grid:SetSample(1, 1, 10000, 1)
        local function Trace(maxSamples, budget)
            local trace = { maxSamples = maxSamples or 32768 }
            local path = search.FindPath(grid, grid:WorldPosition(1), grid:WorldPosition(5),
                { trace = trace, directions = gridModule.directions, budget = budget or budgets.new(nil, function() return 0 end) })
            unitwind:expect(path).toBe(nil)
            trace.startPosition, trace.goalPosition = grid:WorldPosition(1), grid:WorldPosition(5)
            return trace
        end
        local function Lookup() return grid end
        unitwind:expect(diagnostics.Build(Trace(1), Lookup).state).toBe("trace_limit")
        local trace = Trace()
        local first = diagnostics.Build(trace, Lookup, nil, function() return 0 end)
        local second = diagnostics.Build(trace, Lookup, nil, function() return 0 end)
        local function PrimitiveEqual(left, right, path)
            path = path or "diagnostics"
            if type(left) ~= type(right) then
                error(string.format("Diagnostic field mismatch at %s: %s versus %s", path, type(left), type(right)))
            end
            unitwind:expect(type(left)).toBe(type(right))
            unitwind:expect(type(left) ~= "userdata" and type(left) ~= "function").toBe(true)
            if type(left) == "table" then
                unitwind:expect(left.grid == nil and left.storage == nil).toBe(true)
                unitwind:expect(table.size(left)).toBe(table.size(right))
                for key, value in pairs(left) do PrimitiveEqual(value, right[key], path .. "." .. tostring(key)) end
            else
                unitwind:expect(left).toBe(right)
            end
        end
        PrimitiveEqual(first, second)
        local limited = Trace(nil, budgets.new({ maxExpansions = 1 }, function() return 0 end))
        unitwind:expect(diagnostics.Build(limited, Lookup).original_search_complete).toBe(false)
        grid:SetSample(1, 1, 10, 1)
        grid.storage:SetDirectionBlocked(grid:Index(1, 1), 255, true)
        trace = {}
        trace.maxSamples = 32768
        search.FindPath(grid, grid:WorldPosition(5), grid:WorldPosition(1),
            { trace = trace, directions = gridModule.directions, budget = budgets.new(nil, function() return 0 end) })
        unitwind:mock(diagnostics, "maxReverseSamples", 1)
        local truncated = diagnostics.Build(trace, Lookup)
        unitwind:expect(truncated.state).toBe("reverse_sample_limit")
        unitwind:expect(truncated.goal_component.complete).toBe(false)
        unitwind:expect(table.size(truncated.goal_component.frontier.rejection_counts)).toBe(0)
        for row = 0, 2 do for column = 0, 2 do grid:SetUnavailable(column, row) end end
        local empty = diagnostics.Build(Trace(), Lookup)
        unitwind:expect(empty.state).toBe("no_search")
        unitwind:expect(empty.start_sample).toBe(nil)
        unitwind:expect(empty.goal_sample).toBe(nil)
        grid:Release()
    end)

    unitwind:test("Status postmortems never renew a shared fake-clock request deadline", function()
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        local grid = Flat(0, 0)
        grid:SetSample(1, 1, 10000, 1)
        manager:RegisterGrid(grid)
        local now = 0
        local budget = budgets.new({ maxMilliseconds = 50, timeCheckInterval = 1 }, function() return now end)
        local start, goal = { position = grid:WorldPosition(1) }, { position = grid:WorldPosition(5) }
        manager:FindPath(start, goal, { validateObstacles = false, budget = budget })
        manager:GetStatus()
        now = 0.051
        local _, _, reason = manager:FindPath(start, goal, { validateObstacles = false, budget = budget })
        unitwind:expect(reason).toBe("search_limit")
        unitwind:expect(budget.started).toBe(0)
        unitwind:expect(manager.failureTrace ~= nil).toBe(true)
        manager:RegisterGrid(Flat(1, 0))
        unitwind:expect(manager.failureTrace).toBe(nil)
        manager:FindPath(start, goal, { validateObstacles = false })
        unitwind:expect(manager.failureTrace ~= nil).toBe(true)
        manager:Clear()
        unitwind:expect(manager.failureTrace).toBe(nil)
        local restored = Flat(0, 0)
        restored:SetSample(1, 1, 10000, 1)
        manager:RegisterGrid(restored)
        manager:FindPath(start, goal, { validateObstacles = false })
        unitwind:expect(manager.failureTrace ~= nil).toBe(true)
        manager:Release()
        unitwind:expect(manager.failureTrace).toBe(nil)
        unitwind:expect(manager:GetStatus().last_search).toBe(nil)
    end)

    unitwind:test("A shared budget never resets its expansion allowance", function()
        local budget = budgets.new({ maxExpansions = 2 }, function() return 0 end)
        unitwind:expect(budget:Expand()).toBe(true)
        unitwind:expect(budget:Expand()).toBe(true)
        unitwind:expect(budget:Expand()).toBe(false)
        unitwind:expect(budget:Work()).toBe(false)
        unitwind:expect(budget.expansions).toBe(2)
    end)

    unitwind:test("Scan work checks an injected deadline at the requested interval", function()
        local now = 0
        local budget = budgets.new({ maxMilliseconds = 50, timeCheckInterval = 2 }, function() return now end)
        now = 0.051
        unitwind:expect(budget:Work()).toBe(true)
        unitwind:expect(budget:Work()).toBe(false)
        unitwind:expect(budget.expansions).toBe(0)
        unitwind:expect(budget.limited).toBe(true)
    end)

    unitwind:test("A goal region reaches a supported sample without stepping on the requested origin", function()
        local grid = Flat(0, 0)
        grid:SetUnavailable(2, 0)
        local path = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 0, z = 900 }, { arrivalRadius = 4096 })
        assert(path and path.endpoint)
        unitwind:expect(path.endpoint.x).toBe(4096)
        unitwind:expect(path.endpoint.z).toBe(10)
        unitwind:expect(path.cost).toBe(4096)
    end)
    unitwind:test("A goal region considers alternative reachable samples and crossing cells", function()
        local first, second = Flat(0, 0), Flat(1, 0)
        second:SetUnavailable(1, 1)
        local path = first:FindPath({ x = 4096, y = 4096, z = 10 }, { x = 12288, y = 4096, z = 10 }, {
            arrivalRadius = 4096, destinationGrid = second,
            getGrid = function(column, row)
                if row == 0 then return column == 0 and first or (column == 1 and second or nil) end
            end,
            sampleAllowed = function(grid, index)
                return grid:WorldPosition(index).y == 4096
            end,
        })
        assert(path and path.endpoint)
        unitwind:expect(path.endpoint.x).toBe(8192)
        unitwind:expect(path.cost).toBe(4096)
    end)
    unitwind:test("An unfinished goal-region search remains search_limit, not no_path", function()
        local grid = Flat(0, 0)
        local path, reason = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 8192, z = 10 }, {
            arrivalRadius = 100, budget = budgets.new({ maxExpansions = 1 }, function() return 0 end),
        })
        unitwind:expect(path).toBe(nil)
        unitwind:expect(reason).toBe("search_limit")
    end)
    unitwind:test("A 48-unit region on a 128 grid can end on a supported edge without a sample inside", function()
        local grid = gridModule.new({ cellId = "exterior:small:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, width = 2, height = 2, interval = 128 })
        for row = 0, 1 do for column = 0, 1 do grid:SetSample(column, row, column * 16 + row * 16, 1) end end
        local path = grid:FindPath({ x = 0, y = 0, z = 0 }, { x = 64, y = 64, z = 999 }, { arrivalRadius = 48 })
        assert(path and path.endpoint)
        unitwind:expect(path.endpoint.x).toBe(64)
        unitwind:expect(path.endpoint.y).toBe(64)
        unitwind:expect(path.endpoint.z).toBe(16)
        unitwind:expect(path.positions[#path.positions].x).toBe(0)
        grid:Release()
    end)
    unitwind:test("Reusing search options for a point goal does not retain a previous region predicate", function()
        local grid, options = Flat(0, 0), { arrivalRadius = 4096 }
        local first = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 0, z = 10 }, options)
        assert(first and first.endpoint)
        options.arrivalRadius, options.budget = nil, nil
        local second = grid:FindPath({ x = 0, y = 0, z = 10 }, { x = 8192, y = 0, z = 10 }, options)
        assert(second)
        unitwind:expect(second.positions[#second.positions].x).toBe(8192)
        unitwind:expect(second.endpoint).toBe(nil)
    end)
    unitwind:test("A bounded local detour leaves the parent request budget available for fallback", function()
        local search = require("morrowind-mcp.navigation.terrain.search")
        local grid = Flat(0, 0)
        local start, goal = search.Node(grid, 1), search.Node(grid, 9)
        local budget = budgets.new({ maxExpansions = 100 }, function() return 0 end)
        local options = { budget = budget, directions = gridModule.directions, walkOnly = true, maxAdditionalExpansions = 1 }
        local _, complete = search.Run(start, { [goal.key] = true }, options)
        unitwind:expect(complete).toBe(false)
        unitwind:expect(options.localLimit).toBe(true)
        unitwind:expect(budget.limited).toBe(false)
        options.maxAdditionalExpansions = nil
        local settled
        settled, complete = search.Run(start, { [goal.key] = true }, options)
        unitwind:expect(complete).toBe(true)
        unitwind:expect(settled[goal.key] ~= nil).toBe(true)
        unitwind:expect(budget.expansions > 1).toBe(true)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
