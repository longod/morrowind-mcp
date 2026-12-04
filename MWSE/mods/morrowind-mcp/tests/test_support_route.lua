local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local routeModule = require("morrowind-mcp.navigation.supports.route")
    local serviceModule = require("morrowind-mcp.navigation.obstacles.service")
    local managerModule = require("morrowind-mcp.navigation.terrain.manager")
    unitwind:start("morrowind-mcp.navigation.supports.route")
    local function Fixture()
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({ cellId = "exterior:test:0,0",
            gridX = 0, gridY = 0, originX = -128, originY = -128, interval = 128, width = 4, height = 4 })
        for row = 0, 3 do for column = 0, 3 do grid:SetSample(column, row, 0, 1) end end
        local terrain = managerModule.new()
        terrain.GetGridAt = function() return grid, false end
        local records = { { bounds = { min = { x = 0, y = 0, z = 0 }, max = { x = 128, y = 128, z = 64 } },
            referenceId = "ramp", triangles = {
                { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 64 }, { x = 128, y = 128, z = 64 } },
                { { x = 0, y = 0, z = 0 }, { x = 128, y = 128, z = 64 }, { x = 0, y = 128, z = 0 } } } } }
        local service = serviceModule.new({ sourceFactory = function() return records end,
            profile = { halfWidth = 2, height = 40, groundMargin = 4 }, clock = function() return 0 end })
        local plan = routeModule.new({ terrain = terrain, service = service, clock = function() return 0 end,
            start = { position = { x = 0, y = 64, z = 0 } }, destination = { position = { x = 96, y = 64, z = 500 } }, arrivalRadius = 8 })
        return plan, service
    end
    unitwind:test("Verified supported routes climb static faces and never append the requested origin height", function()
        local plan, service = Fixture()
        for _ = 1, 200 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.state).toBe("ready")
        assert(plan.path)
        unitwind:expect(plan.path.endpoint.z > 40 and plan.path.endpoint.z < 60).toBe(true)
        unitwind:expect(plan.path.supportStaticNodes > 0).toBe(true)
        unitwind:expect(plan:GetState().validated_connections > 0).toBe(true)
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("Cancellation during support work releases its source lease and cannot resume movement", function()
        local plan, service = Fixture()
        plan.sliceOperations = 1
        service:Step(); plan:Step()
        plan:Cancel()
        unitwind:expect(plan.state).toBe("cancelled")
        unitwind:expect(next(service.readers)).toBe(nil)
        plan:Step()
        unitwind:expect(plan.path).toBe(nil)
    end)
    unitwind:test("A scoped change ends support search only when it overlaps the search scope", function()
        local plan, service = Fixture()
        plan.scope, plan.margins, plan.sliceOperations = { { x = 0, y = 64, z = 0 } }, { 128 }, 1
        service:Step()
        plan:Step()
        unitwind:expect(plan.state).toBe("planning")
        unitwind:expect(plan.scopeCells ~= nil).toBe(true)
        service:Invalidate({ min = { x = 5000, y = 5000 }, max = { x = 6000, y = 6000 } })
        plan:Step()
        unitwind:expect(plan.state).toBe("planning")
        unitwind:expect(plan.revision).toBe(service.revision)
        service:Invalidate({ min = { x = 60, y = 60 }, max = { x = 70, y = 70 } })
        plan:Step()
        unitwind:expect(plan.state).toBe("failed")
        unitwind:expect(plan.reason).toBe("obstacle_invalidated")
        unitwind:expect(next(service.readers)).toBe(nil)
        local unscoped, unscopedService = Fixture()
        unscoped.sliceOperations = 1
        unscopedService:Step()
        unscoped:Step()
        unscopedService:Invalidate({ min = { x = 5000, y = 5000 }, max = { x = 6000, y = 6000 } })
        unscoped:Step()
        unitwind:expect(unscoped.reason).toBe("obstacle_invalidated")
    end)
    unitwind:test("Cold geometry build time is separate from search work without renewing either frame or attempt limits", function()
        local plan = Fixture()
        local now = 0
        plan.clock = function() return now end
        plan.sliceStarted = 0
        plan:BeginGeometry()
        now = 3
        unitwind:expect(plan:SearchTime()).toBe(0)
        plan:EndGeometry()
        unitwind:expect(plan.geometrySeconds).toBe(3)
        now = 3.125
        unitwind:expect(plan:SearchTime()).toBe(0.125)
        unitwind:expect(plan.maxSeconds).toBe(60)
        unitwind:expect(plan.maxBakeOperations).toBe(2000000)
        unitwind:expect(plan.maxSearchMilliseconds).toBe(5000)
        plan:Cancel()
    end)
    unitwind:test("Progress visualization notifications are coalesced rather than rebuilding every search frame", function()
        local plan, service = Fixture()
        local changes = 0
        service.onChanged = function() changes = changes + 1 end
        plan.sliceOperations = 1
        service:Step()
        changes = 0
        for _ = 1, 20 do plan:Step() end
        unitwind:expect(changes > 0).toBe(true)
        unitwind:expect(changes < 20).toBe(true)
        plan:Cancel()
    end)
    unitwind:test("An exact LAND exit is reached without substituting the static surface stacked above it", function()
        local plan, service = Fixture()
        plan.exit = { x = 120, y = 64, z = 0 }
        for _ = 1, 400 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.path.endpoint.x).toBe(120)
        unitwind:expect(plan.path.endpoint.y).toBe(64)
        unitwind:expect(math.abs(plan.path.endpoint.z) < 1).toBe(true)
        unitwind:expect(plan:GetState().exit_position).toBe(plan.exit)
    end)
    unitwind:test("Exhausted local scopes fail incompletely without an unrestricted fallback", function()
        local plan, service = Fixture()
        plan.scope, plan.margins = {}, { 64, 128 }
        local module = require("morrowind-mcp.navigation.supports.graph")
        local original, scopes = module.new, {}
        unitwind:mock(module, "new", function(arguments)
            scopes[#scopes + 1] = arguments.allowedPosition ~= nil
            local graph = original(arguments)
            rawset(graph, "Neighbors", function() return {} end)
            return graph
        end)
        for _ = 1, 200 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.reason).toBe("no_path")
        unitwind:expect(plan.searchComplete).toBe(false)
        unitwind:expect(plan.searches).toBe(2)
        unitwind:expect(#scopes).toBe(2)
        for _, scoped in ipairs(scopes) do unitwind:expect(scoped).toBe(true) end
        local allowed = plan:Scope(64)
        unitwind:expect(allowed({ x = 0, y = 64 })).toBe(true)
        unitwind:expect(allowed({ x = 0, y = 640 })).toBe(false)
    end)
    unitwind:test("An incomplete search keeps only its closest verified chain, and invalidation keeps none", function()
        local plan, service = Fixture()
        plan.maxExpansions = 4
        for _ = 1, 200 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.reason).toBe("search_limit")
        assert(plan.partialPath)
        local positions, goal = plan.partialPath.positions, plan.destination.position
        unitwind:expect(positions[1].x).toBe(0)
        unitwind:expect(positions[1].y).toBe(64)
        local function Distance(position) return math.sqrt((position.x - goal.x) ^ 2 + (position.y - goal.y) ^ 2) end
        unitwind:expect(Distance(positions[#positions]) < Distance(positions[1])).toBe(true)
        local invalidated, invalidatedService = Fixture()
        invalidated.sliceOperations = 1
        invalidatedService:Step(); invalidated:Step(); invalidated:Step()
        invalidatedService:Clear()
        invalidated:Step()
        unitwind:expect(invalidated.reason).toBe("obstacle_invalidated")
        unitwind:expect(invalidated.partialPath).toBe(nil)
    end)
    unitwind:test("A graph node limit is an incomplete search limit with a released read lease", function()
        local plan, service = Fixture()
        local module = require("morrowind-mcp.navigation.supports.graph")
        local original = module.new
        unitwind:mock(module, "new", function(arguments)
            local graph = original(arguments)
            graph.maxNodes = 1
            return graph
        end)
        for _ = 1, 200 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.reason).toBe("search_limit")
        unitwind:expect(plan.searchComplete).toBe(false)
        unitwind:expect(next(service.readers)).toBe(nil)
        unitwind:expect(plan.error).toBe("Support node limit reached.")
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
