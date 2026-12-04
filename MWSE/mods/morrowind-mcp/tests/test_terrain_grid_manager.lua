local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local managerModule = require("morrowind-mcp.navigation.terrain.manager")

    unitwind:start("morrowind-mcp.navigation.terrain.manager")
    local releasedGridCount = 0
    local releasedIntervals = {}
    local builderParams = {}

    local function Cell(id, x, y)
        return { id = id, isInterior = false, gridX = x, gridY = y, valid = true }
    end

    local function Handle(object)
        return {
            valid = function() return object.valid end,
            getObject = function() return object end,
        }
    end

    local function Builder(params)
        table.insert(builderParams, params)
        return {
            state = "sampling",
            processedSamples = 0,
            samplerMetrics = {
                mode = "mesh",
                bucket_size = params.bucketSize,
                triangle_storage_mode = params.triangleStorageMode,
                triangle_count = params.interval,
            },
            grid = {
                cellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(params.cell),
                gridX = params.cell.gridX,
                gridY = params.cell.gridY,
                interval = params.interval,
                Release = function()
                    releasedGridCount = releasedGridCount + 1
                    table.insert(releasedIntervals, params.interval)
                end,
                InterpolateHeight = function() return 0 end,
            },
            Step = function(self)
                self.processedSamples = self.processedSamples + 1
                self.state = "ready"
                return self.state
            end,
            Cancel = function(self)
                self.state = "cancelled"
                self.grid:Release()
            end,
        }
    end

    unitwind:test("Player cell is prioritized and completed grid becomes ready", function()
        local playerCell = Cell("player", 0, 0)
        local neighbor = Cell("neighbor", 1, 0)
        unitwind:mock(tes3, "player", { cell = playerCell })
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({
            builderFactory = Builder,
            qualityEvaluator = function() return { mae = 0 } end,
        })
        manager:QueueCell(neighbor)
        manager:QueueCell(playerCell)
        manager:Step()
        local state, grid = manager:GetCellState(playerCell)
        unitwind:expect(state).toBe("ready")
        unitwind:expect(grid ~= nil).toBe(true)
        unitwind:expect(builderParams[table.size(builderParams)].triangleStorageMode).toBe("soa")
        unitwind:expect(manager:GetCellState(neighbor)).toBe("pending")
    end)

    unitwind:test("Ready and removed grids notify observers", function()
        local cell = Cell("changes", 0, 0)
        local changes = 0
        unitwind:mock(tes3, "player", { cell = cell })
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({ builderFactory = Builder, onChanged = function() changes = changes + 1 end })
        manager:QueueCell(cell)
        manager:Step()
        manager:RemoveCell("exterior:changes:0,0")
        unitwind:expect(changes).toBe(2)
    end)

    unitwind:test("Removing a cell cancels its job and releases completed data", function()
        local releasesBefore = releasedGridCount
        local cell = Cell("remove", 0, 0)
        unitwind:mock(tes3, "player", { cell = cell })
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({ builderFactory = Builder })
        manager:QueueCell(cell)
        local builder = manager.jobs["exterior:remove:0,0"].builder
        manager:RemoveCell("exterior:remove:0,0")
        unitwind:expect(builder.state).toBe("cancelled")
        unitwind:expect(table.size(manager.queue)).toBe(0)

        manager:QueueCell(cell)
        manager:Step()
        manager:RemoveCell("exterior:remove:0,0")
        unitwind:expect(releasedGridCount - releasesBefore).toBe(2)
    end)

    unitwind:test("Event lifecycle queues, removes, rebuilds, and releases callbacks", function()
        local callbacks = {}
        local cell = Cell("events", 0, 0)
        unitwind:mock(tes3, "player", { cell = cell })
        unitwind:mock(tes3, "getActiveCells", function() return { cell } end)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        unitwind:mock(event, "register", function(eventId, callback) callbacks[eventId] = callback end)
        unitwind:mock(event, "unregister", function(eventId, callback)
            if callbacks[eventId] == callback then callbacks[eventId] = nil end
        end)
        local manager = managerModule.new({ builderFactory = Builder })
        manager:RegisterEventHandlers()
        unitwind:expect(manager:GetCellState(cell)).toBe("pending")
        callbacks[tes3.event.cellDeactivated]({ cell = cell })
        unitwind:expect(manager:GetCellState(cell)).toBe("unavailable")
        callbacks[tes3.event.loaded]({})
        unitwind:expect(manager:GetCellState(cell)).toBe("pending")
        manager:Release()
        unitwind:expect(callbacks[tes3.event.simulate] == nil).toBe(true)
        unitwind:expect(table.size(manager.jobs)).toBe(0)
    end)

    unitwind:test("Retention preserves completed inactive grids but never builders", function()
        local cell, neighbor = Cell("retain", -1, 0), Cell("pending", 0, 0)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({ builderFactory = Builder, retainInactiveGrids = true })
        manager:QueueCell(cell)
        manager:Step()
        local _, grid = manager:GetCellState(cell)
        assert(grid)
        manager:DeactivateCell(grid.cellId)
        unitwind:expect(manager:GetGridAt(-1, 0)).toBe(grid)
        unitwind:expect(manager:QueueCell(cell)).toBe(false)
        unitwind:expect(manager:GetStatus().active_ready_count).toBe(1)
        manager:QueueCell(neighbor)
        manager:DeactivateCell("exterior:pending:0,0")
        unitwind:expect(table.size(manager.jobs)).toBe(0)
        local before = releasedGridCount
        manager:SetRetainInactiveGrids(false)
        unitwind:expect(manager:GetGridAt(-1, 0)).toBe(grid)
        manager:DeactivateCell(grid.cellId)
        unitwind:expect(manager:GetGridAt(-1, 0)).toBe(nil)
        manager:SetRetainInactiveGrids(false)
        manager:SetRetainInactiveGrids(true)
        unitwind:expect(manager:GetGridAt(-1, 0)).toBe(nil)
        unitwind:expect(releasedGridCount - before).toBe(1)
    end)

    unitwind:test("Disabling retention releases every inactive grid and preserves active work", function()
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({ builderFactory = Builder, retainInactiveGrids = true })
        for index = 1, 3 do manager:QueueCell(Cell("resident", index, 0)); manager:Step() end
        manager:DeactivateCell("exterior:resident:1,0")
        manager:DeactivateCell("exterior:resident:2,0")
        manager:QueueCell(Cell("job", 4, 0))
        manager:SetRetainInactiveGrids(false)
        unitwind:expect(manager:GetStatus().ready_count).toBe(1)
        unitwind:expect(manager:GetStatus().pending_count).toBe(1)
        unitwind:expect(manager:GetGridAt(1, 0)).toBe(nil)
        manager:SetRetainInactiveGrids(true)
        manager:Clear()
        unitwind:expect(table.size(manager.gridCellIds)).toBe(0)
        unitwind:expect(table.size(manager.activeCellIds)).toBe(0)
        unitwind:expect(table.size(manager.jobs)).toBe(0)
    end)

    unitwind:test("FindPath blocks a static edge and returns the replanned route", function()
        local cell = Cell("route", 0, 0)
        local calls = 0
        local blockedEdges = 0
        local grid = {
            FindPath = function()
                calls = calls + 1
                if calls == 1 then
                    return {
                        indices = { 1, 2 },
                        positions = { { x = 0, y = 0, z = 0 }, { x = 10, y = 0, z = 0 } },
                    }
                end
                return {
                    indices = { 1, 3, 2 },
                    positions = {
                        { x = 0, y = 0, z = 0 },
                        { x = 5, y = 5, z = 0 },
                        { x = 10, y = 0, z = 0 },
                    },
                }
            end,
            SetEdgeBlocked = function()
                blockedEdges = blockedEdges + 1
            end,
        }
        local validationCalls = 0
        local manager = managerModule.new({
            segmentValidator = function()
                validationCalls = validationCalls + 1
                return { clear = validationCalls > 1 }
            end,
        })
        manager.grids["exterior:route:0,0"] = grid
        local state, path = manager:FindPath(
            { cell = cell, position = { x = 0, y = 0, z = 0 } },
            { cell = cell, position = { x = 10, y = 0, z = 0 } }
        )
        unitwind:expect(state).toBe("ready")
        ---@cast path MCP.TerrainGridPath
        unitwind:expect(blockedEdges).toBe(1)
        unitwind:expect(table.size(path.positions)).toBe(3)
    end)

    unitwind:test("FindPath distinguishes pending and unavailable cells and honors reroute limit", function()
        local cell = Cell("route-state", 0, 0)
        local manager = managerModule.new({ segmentValidator = function() return { clear = false } end })
        unitwind:expect(manager:FindPath(
            { cell = cell, position = { x = 0, y = 0, z = 0 } },
            { cell = cell, position = { x = 1, y = 0, z = 0 } }
        )).toBe("unavailable")
        local pendingJob = {}
        ---@cast pendingJob MCP.TerrainGridJob
        manager.jobs["exterior:route-state:0,0"] = pendingJob
        unitwind:expect(manager:FindPath(
            { cell = cell, position = { x = 0, y = 0, z = 0 } },
            { cell = cell, position = { x = 1, y = 0, z = 0 } }
        )).toBe("pending")

        local attempts = 0
        manager.jobs["exterior:route-state:0,0"] = nil
        local grid = {
            FindPath = function()
                attempts = attempts + 1
                return { indices = { 1, 2 }, positions = { { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 } } }
            end,
            SetEdgeBlocked = function() return true end,
        }
        ---@cast grid MCP.TerrainGrid
        manager.grids["exterior:route-state:0,0"] = grid
        unitwind:expect(manager:FindPath(
            { cell = cell, position = { x = 0, y = 0, z = 0 } },
            { cell = cell, position = { x = 1, y = 0, z = 0 } }, { maxReroutes = 2 }
        )).toBe("unavailable")
        unitwind:expect(attempts).toBe(2)
    end)

    unitwind:test("Terrain-only FindPath performs one search without obstacle validation or learning", function()
        local cell = Cell("candidate", 0, 0)
        local searches, validations, blocks, changes = 0, 0, 0, 0
        local candidate = {
            indices = { 1, 2 },
            positions = { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 0 } },
            cost = 128,
        }
        local manager = managerModule.new({
            segmentValidator = function()
                validations = validations + 1
                return { clear = false }
            end,
            onChanged = function() changes = changes + 1 end,
        })
        local grid = {
            FindPath = function()
                searches = searches + 1
                return candidate
            end,
            SetEdgeBlocked = function() blocks = blocks + 1; return true end,
        }
        ---@cast grid MCP.TerrainGrid
        manager.grids["exterior:candidate:0,0"] = grid
        local state, path, reason = manager:FindPath(
            { cell = cell, position = candidate.positions[1] },
            { cell = cell, position = candidate.positions[2] }, { validateObstacles = false })
        unitwind:expect(state).toBe("ready")
        unitwind:expect(path).toBe(candidate)
        unitwind:expect(reason == nil).toBe(true)
        unitwind:expect(searches).toBe(1)
        unitwind:expect(validations + blocks + changes).toBe(0)
    end)

    unitwind:test("Terrain-only queries distinguish readiness, no path, and unsupported locators", function()
        local cell = Cell("candidate-state", -1, 0)
        local manager = managerModule.new()
        local start = { cell = cell, position = { x = -128, y = 128, z = 0 } }
        local destination = { cell = cell, position = { x = -256, y = 128, z = 0 } }
        local options = { validateObstacles = false }
        local state, _, reason = manager:FindPath(start, destination, options)
        unitwind:expect(state).toBe("unavailable")
        unitwind:expect(reason).toBe("terrain_unavailable")
        local pendingJob = {}
        ---@cast pendingJob MCP.TerrainGridJob
        manager.jobs["exterior:candidate-state:-1,0"] = pendingJob
        state, _, reason = manager:FindPath(start, destination, options)
        unitwind:expect(state).toBe("pending")
        unitwind:expect(reason).toBe("terrain_pending")
        manager.jobs["exterior:candidate-state:-1,0"] = nil
        local searches = 0
        local grid = {
            FindPath = function()
                searches = searches + 1
                return nil
            end,
        }
        ---@cast grid MCP.TerrainGrid
        manager.grids["exterior:candidate-state:-1,0"] = grid
        state, _, reason = manager:FindPath(start, destination, options)
        unitwind:expect(reason).toBe("no_path")
        unitwind:expect(searches).toBe(1)
        for _, position in ipairs({ { x = 0, y = 128, z = 0 }, { x = -8193, y = 128, z = 0 },
            { x = -128, y = -1, z = 0 }, { x = -128, y = 8192, z = 0 } }) do
            state, _, reason = manager:FindPath(start, { cell = cell, position = position }, options)
            unitwind:expect(reason).toBe("terrain_unavailable")
        end
        state, _, reason = manager:FindPath(start,
            { cell = Cell("neighbor", 0, 0), position = { x = 128, y = 128, z = 0 } }, options)
        unitwind:expect(reason).toBe("terrain_unavailable")
        local interior = { id = "Interior", isInterior = true }
        state, _, reason = manager:FindPath({ cell = interior, position = start.position },
            { cell = interior, position = destination.position }, options)
        unitwind:expect(reason).toBe("terrain_unsupported")
        unitwind:expect(searches).toBe(1)
    end)

    unitwind:test("Coordinate-only queries use resident grids without native cell lookup", function()
        local gridModule = require("morrowind-mcp.navigation.terrain.grid")
        local manager = managerModule.new()
        for cellX = -1, 0 do
            local cell = Cell("same", cellX, 0)
            local grid = gridModule.new({ cellId = require("morrowind-mcp.tes3.cell").GetIdentityKey(cell),
                gridX = cellX, gridY = 0, originX = cellX * 8192, originY = 0, width = 3, height = 3, interval = 4096 })
            for row = 0, 2 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
            manager:RegisterGrid(grid)
        end
        unitwind:mock(tes3, "getCell", function() error("Cache queries must not acquire cells") end)
        local state, path = manager:FindPath({ position = { x = -4096, y = 4096, z = 0 } },
            { position = { x = 4096, y = 4096, z = 0 } }, { validateObstacles = false })
        unitwind:expect(state).toBe("ready")
        assert(path)
        unitwind:expect(path.cost).toBe(8192)
        local exact = manager:Locate({ position = { x = 0, y = 4096, z = 0 } })
        assert(exact)
        unitwind:expect(exact.gridX).toBe(0)
        unitwind:expect(manager:GetStatus().last_search ~= nil).toBe(true)
        manager:FindPath({ position = { x = -4096, y = 4096, z = 0 } },
            { position = { x = 40960, y = 4096, z = 0 } }, { validateObstacles = false })
        unitwind:expect(manager:GetStatus().last_search).toBe(nil)
    end)

    ---@param warnings string[] Receives every formatted warning raised while a test runs.
    local function CapturingLogger(warnings)
        return {
            debug = function() end,
            warn = function(_, format, ...) table.insert(warnings, string.format(format, ...)) end,
        }
    end

    unitwind:test("Heightfield rejection is reported for the affected cell", function()
        local cell = Cell("fallback", 2, -3)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({
            builderFactory = function(params)
                local builder = Builder(params)
                builder.samplerMetrics.heightfield_fallback_reason = "Landscape height grid is incomplete."
                return builder
            end,
            qualityEvaluator = function() return { mae = 0 } end,
        })
        local warnings = {}
        manager.logger = CapturingLogger(warnings) ---@diagnostic disable-line: assign-type-mismatch, missing-fields
        manager:QueueCell(cell)
        manager:Step()
        unitwind:expect(table.size(warnings)).toBe(1)
        unitwind:expect(warnings[1]).toBe(
            "Terrain heightfield sampling rejected: cell=exterior:fallback:2,-3 reason=Landscape height grid is incomplete.")
    end)

    unitwind:test("Ready grids without a rejection reason stay silent", function()
        local cell = Cell("accepted", 0, 0)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({
            builderFactory = Builder,
            qualityEvaluator = function() return { mae = 0 } end,
        })
        local warnings = {}
        manager.logger = CapturingLogger(warnings) ---@diagnostic disable-line: assign-type-mismatch, missing-fields
        manager:QueueCell(cell)
        manager:Step()
        unitwind:expect(table.size(warnings)).toBe(0)
    end)

    unitwind:test("Quality comparison builds resolutions sequentially and releases temporary grids", function()        local cell = Cell("quality", 0, 0)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local evaluated = 0
        local manager = managerModule.new({
            builderFactory = Builder,
            qualityEvaluator = function(reference, grid, interval)
                evaluated = evaluated + 1
                return { mae = grid.interval - interval }
            end,
        })
        local started = manager:StartQualityComparison(cell, { 64, 128, 256 })
        unitwind:expect(started).toBe(true)
        manager:Step()
        manager:Step()
        manager:Step()
        local releaseCountBeforeEvaluation = releasedGridCount
        manager:Step()
        local status = manager:GetQualityStatus()
        unitwind:expect(status.state).toBe("ready")
        unitwind:expect(evaluated).toBe(3)
        unitwind:expect(status.results["128"].height.mae).toBe(64)
        unitwind:expect(status.results["128"].sampler.triangle_count).toBe(128)
        unitwind:expect(status.results["128"].sampler.triangle_storage_mode).toBe("soa")
        unitwind:expect(releasedGridCount - releaseCountBeforeEvaluation).toBe(3)
        unitwind:expect(releasedIntervals[releaseCountBeforeEvaluation + 1]).toBe(64)
        unitwind:expect(releasedIntervals[releaseCountBeforeEvaluation + 2]).toBe(128)
        unitwind:expect(releasedIntervals[releaseCountBeforeEvaluation + 3]).toBe(256)
    end)

    unitwind:test("Quality comparison retains distinct bucket-size cases at one resolution", function()
        local cell = Cell("quality-buckets", 0, 0)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({
            builderFactory = Builder,
            qualityEvaluator = function() return { mae = 0 } end,
        })
        local started = manager:StartQualityComparison(cell, {
            { key = "128-64", resolution = 128, bucketSize = 64, triangleStorageMode = "aos" },
            { key = "128-256", resolution = 128, bucketSize = 256, triangleStorageMode = "aos" },
        })
        unitwind:expect(started).toBe(true)
        manager:Step()
        manager:Step()
        manager:Step()
        local status = manager:GetQualityStatus()
        unitwind:expect(status.state).toBe("ready")
        unitwind:expect(status.results["128-64"].sampler.bucket_size).toBe(64)
        unitwind:expect(status.results["128-256"].sampler.bucket_size).toBe(256)
        unitwind:expect(table.size(status.case_keys)).toBe(2)
    end)

    unitwind:test("Quality comparison forwards its triangle storage mode", function()
        local cell = Cell("quality-soa", 0, 0)
        unitwind:mock(tes3, "makeSafeObjectHandle", Handle)
        local manager = managerModule.new({
            builderFactory = Builder,
            qualityEvaluator = function() return { mae = 0 } end,
        })
        manager:StartQualityComparison(cell, {
            { key = "128-soa", resolution = 128, bucketSize = 128, triangleStorageMode = "soa" },
        })
        manager:Step()
        manager:Step()
        local status = manager:GetQualityStatus()
        unitwind:expect(status.results["128-soa"].sampler.triangle_storage_mode).toBe("soa")
    end)

    unitwind:test("A goal region can reach resident data even when its center is unavailable", function()
        local gridModule = require("morrowind-mcp.navigation.terrain.grid")
        local grid = gridModule.new({ cellId = "exterior:edge:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, interval = 4096, width = 3, height = 3 })
        for row = 0, 2 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
        local manager = managerModule.new()
        manager:RegisterGrid(grid)
        local state, path = manager:FindPath({ position = { x = 4096, y = 4096, z = 0 } },
            { position = { x = 8200, y = 4096, z = 1000 } }, { validateObstacles = false, arrivalRadius = 16 })
        unitwind:expect(state).toBe("ready")
        assert(path)
        assert(path.endpoint)
        unitwind:expect(path.endpoint.x).toBe(8192)
        local _, _, reason = manager:FindPath({ position = { x = 4096, y = 4096, z = 0 } },
            { position = { x = 8300, y = 4096, z = 1000 } }, { validateObstacles = false, arrivalRadius = 16 })
        unitwind:expect(reason).toBe("terrain_unavailable")
    end)
    unitwind:test("Missing, pending and unsupported regional goals return before any A star expansions", function()
        local gridModule = require("morrowind-mcp.navigation.terrain.grid")
        local budgets = require("morrowind-mcp.navigation.search_budget")
        local grid = gridModule.new({ cellId = "exterior:early:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, interval = 4096, width = 3, height = 3 })
        for row = 0, 2 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
        local manager = managerModule.new()
        manager:RegisterGrid(grid)
        local start = { position = { x = 4096, y = 4096, z = 0 } }
        local goal = { position = { x = 20000, y = 4096, z = 0 } }
        local budget = budgets.new(nil, function() return 0 end)
        local _, _, reason = manager:FindPath(start, goal, { arrivalRadius = 48, validateObstacles = false, budget = budget })
        unitwind:expect(reason).toBe("terrain_unavailable")
        unitwind:expect(budget.expansions).toBe(0)
        manager.gridCellIds[2] = { [0] = "pending" }
        -- Only the job's presence marks the cell pending.
        ---@diagnostic disable-next-line: missing-fields
        local pending = {} ---@type MCP.TerrainGridJob
        manager.jobs.pending = pending
        budget = budgets.new(nil, function() return 0 end)
        _, _, reason = manager:FindPath(start, goal, { arrivalRadius = 48, validateObstacles = false, budget = budget })
        unitwind:expect(reason).toBe("terrain_pending")
        unitwind:expect(budget.expansions).toBe(0)
        for row = 0, 2 do for column = 0, 2 do grid:SetUnavailable(column, row) end end
        budget = budgets.new(nil, function() return 0 end)
        _, _, reason = manager:FindPath(start, start, { arrivalRadius = 48, validateObstacles = false, budget = budget })
        unitwind:expect(reason).toBe("no_path")
        unitwind:expect(budget.expansions).toBe(0)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
