local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local routeModule = require("morrowind-mcp.navigation.layered_route")
    local supportModule = require("morrowind-mcp.navigation.supports.route")
    local serviceModule = require("morrowind-mcp.navigation.obstacles.service")
    local managerModule = require("morrowind-mcp.navigation.terrain.manager")
    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    unitwind:start("morrowind-mcp.navigation.layered_route")
    -- LAND can walk around this wall's ends at y=128 and y=512.
    local wall = { referenceId = "wall", bounds = { min = { x = 320, y = 192, z = 0 }, max = { x = 320, y = 448, z = 200 } },
        triangles = { { { x = 320, y = 192, z = 0 }, { x = 320, y = 448, z = 0 }, { x = 320, y = 448, z = 200 } },
            { { x = 320, y = 192, z = 0 }, { x = 320, y = 448, z = 200 }, { x = 320, y = 192, z = 200 } } } }
    -- The arrival region lies on this ramp and contains no LAND sample, so only support can finish the route.
    local ramp = { referenceId = "ramp", bounds = { min = { x = 640, y = 256, z = 0 }, max = { x = 768, y = 384, z = 64 } },
        triangles = { { { x = 640, y = 256, z = 0 }, { x = 768, y = 256, z = 64 }, { x = 768, y = 384, z = 64 } },
            { { x = 640, y = 256, z = 0 }, { x = 768, y = 384, z = 64 }, { x = 640, y = 384, z = 0 } } } }
    local function Fixture(records, destination, radius)
        local grid = gridModule.new({ cellId = "exterior:test:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, interval = 128, width = 10, height = 7 })
        for row = 0, 6 do for column = 0, 9 do grid:SetSample(column, row, 0, 1) end end
        local manager = managerModule.new()
        manager:RegisterGrid(grid)
        local service = serviceModule.new({ sourceFactory = function() return records end,
            profile = { halfWidth = 2, height = 40, groundMargin = 4 }, clock = function() return 0 end })
        local plan = routeModule.new({ terrain = manager, service = service, clock = function() return 0 end,
            start = { position = { x = 128, y = 384, z = 0 } }, destination = { position = destination }, arrivalRadius = radius })
        return plan, service
    end
    local function Complete(plan, service)
        for _ = 1, 4000 do
            service:Step(); plan:Step()
            if plan.state ~= "planning" then return end
        end
        error("Plan did not finish within the deterministic test work bound")
    end
    local function CrossesWall(path)
        for index = 2, #path.positions do
            local first, last = path.positions[index - 1], path.positions[index]
            if (first.x - 320) * (last.x - 320) <= 0 and first.x ~= last.x then
                local y = first.y + (last.y - first.y) * (320 - first.x) / (last.x - first.x)
                if y >= 190 and y <= 450 then return true end
            end
        end
        return false
    end
    unitwind:test("A route LAND+obstacle can verify never starts support search", function()
        local plan, service = Fixture({ wall }, { x = 640, y = 384, z = 0 }, 48)
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan:GetState().support_patches).toBe(0)
        unitwind:expect(plan.path.supportStaticNodes).toBe(0)
        unitwind:expect(service.supportGraph).toBe(nil)
        unitwind:expect(CrossesWall(plan.path)).toBe(false)
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("Support search covers only the final static span; the earlier wall is detoured on LAND", function()
        local plan, service = Fixture({ wall, ramp }, { x = 736, y = 320, z = 500 }, 8)
        local original, captured = supportModule.new, {}
        unitwind:mock(supportModule, "new", function(params)
            captured[#captured + 1] = params
            return original(params)
        end)
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(#captured).toBe(1)
        local patch = captured[1]
        unitwind:expect(patch.start.position.x >= 384).toBe(true)
        unitwind:expect(patch.start.position.z).toBe(0)
        unitwind:expect(patch.scope ~= nil).toBe(true)
        unitwind:expect(patch.maxSearches < 32).toBe(true)
        unitwind:expect(patch.maxSearchMilliseconds <= 5000).toBe(true)
        local state = plan:GetState()
        unitwind:expect(state.route_planner).toBe("layered")
        unitwind:expect(state.support_patches).toBe(1)
        unitwind:expect(state.support_static_nodes > 0).toBe(true)
        unitwind:expect(state.validated_connections > 0).toBe(true)
        unitwind:expect(state.land_reason).toBe("no_path")
        unitwind:expect(plan.path.endpoint.z > 40).toBe(true)
        unitwind:expect(CrossesWall(plan.path)).toBe(false)
        for _, position in ipairs(plan.path.positions) do
            if position.x < patch.start.position.x then unitwind:expect(position.z).toBe(0) end
        end
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("A spent LAND search share escalates only the blocked span instead of ending the attempt", function()
        local plan, service = Fixture({ wall }, { x = 640, y = 384, z = 0 }, 48)
        plan.landSearches = 1
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        local state = plan:GetState()
        unitwind:expect(state.land_reason).toBe("search_limit")
        unitwind:expect(state.support_patches).toBe(1)
        unitwind:expect(state.coarse_span.exit_index ~= nil).toBe(true)
        unitwind:expect(CrossesWall(plan.path)).toBe(false)
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("Tight LAND stays verified on LAND and reports its tight edges", function()
        -- A post 10 units beside the only open row: exactly clear for half-width 2, tight within a 12-unit margin.
        local post = { referenceId = "post", bounds = { min = { x = 380, y = 394, z = 0 }, max = { x = 388, y = 394, z = 60 } },
            triangles = { { { x = 380, y = 394, z = 0 }, { x = 388, y = 394, z = 0 }, { x = 384, y = 394, z = 60 } } } }
        for _, landSearches in ipairs({ 8, 0 }) do
            local plan, service = Fixture({ post }, { x = 640, y = 384, z = 0 }, 48)
            service.clearanceMargin = 12
            plan.landSearches = landSearches
            local grid = plan.terrain.grids["exterior:test:0,0"]
            for row = 0, 6 do
                if row ~= 3 then for column = 0, 9 do grid:SetUnavailable(column, row) end end
            end
            Complete(plan, service)
            unitwind:expect(plan.state).toBe("ready")
            local state = plan:GetState()
            unitwind:expect(state.support_patches).toBe(0)
            unitwind:expect(service.supportGraph).toBe(nil)
            unitwind:expect(state.land_reason).toBe(landSearches == 0 and "search_limit" or nil)
            unitwind:expect(plan.path.tightEdges).toBe(2)
            unitwind:expect(plan.path.tightLength).toBe(256)
            unitwind:expect(state.path_tight_edges).toBe(2)
            unitwind:expect(state.tight_edges > 0).toBe(true)
        end
    end)
    unitwind:test("Exhausted local support scopes fail incompletely and keep the LAND reason", function()
        local plan, service = Fixture({ wall, ramp }, { x = 736, y = 320, z = 500 }, 8)
        local graphModule = require("morrowind-mcp.navigation.supports.graph")
        local original = graphModule.new
        unitwind:mock(graphModule, "new", function(arguments)
            local graph = original(arguments)
            rawset(graph, "Neighbors", function() return {} end)
            return graph
        end)
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("failed")
        unitwind:expect(plan.reason).toBe("support_scope_exhausted")
        unitwind:expect(plan.searchComplete).toBe(false)
        unitwind:expect(plan:GetState().land_reason).toBe("no_path")
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("Cancellation during support search releases the child lease and demands", function()
        local plan, service = Fixture({ wall, ramp }, { x = 736, y = 320, z = 500 }, 8)
        local original = supportModule.new
        unitwind:mock(supportModule, "new", function(params)
            local child = original(params)
            child.sliceOperations = 1
            return child
        end)
        for _ = 1, 4000 do
            service:Step(); plan:Step()
            if plan.stage == "support" and next(service.readers) ~= nil then break end
        end
        unitwind:expect(plan.stage).toBe("support")
        local child = assert(plan.child)
        plan:Cancel()
        unitwind:expect(plan.state).toBe("cancelled")
        unitwind:expect(child.state).toBe("cancelled")
        unitwind:expect(next(service.readers)).toBe(nil)
        unitwind:expect(plan.searches > 0).toBe(true)
        plan:Step()
        unitwind:expect(plan.path).toBe(nil)
    end)
    -- The ramp region stays unreachable while the patch still settles verified nodes toward it.
    -- Mock once per test: a second mock of the same key would restore the first wrapper instead of the original.
    local function MockUnreachableGoal()
        local graphModule = require("morrowind-mcp.navigation.supports.graph")
        local original = graphModule.new
        unitwind:mock(graphModule, "new", function(arguments)
            local graph = original(arguments)
            rawset(graph, "Goal", function() return nil end)
            return graph
        end)
    end
    local function UnreachablePatch(allowPartial)
        local plan, service = Fixture({ wall, ramp }, { x = 736, y = 320, z = 500 }, 8)
        plan.allowPartial, plan.margins = allowPartial, { 128 }
        return plan, service
    end
    unitwind:test("An opted-in exhausted patch publishes a contiguous verified partial route from the actual start", function()
        MockUnreachableGoal()
        local plan, service = UnreachablePatch(true)
        local original, captured = supportModule.new, nil
        unitwind:mock(supportModule, "new", function(params)
            captured = params
            return original(params)
        end)
        Complete(plan, service)
        assert(captured)
        unitwind:expect(captured.maxBakeOperations <= plan.maxBakeOperations * 0.9).toBe(true)
        unitwind:expect(captured.maxSeconds <= plan.maxSeconds * 0.9).toBe(true)
        unitwind:expect(plan.state).toBe("failed")
        assert(plan.reason == "support_scope_exhausted", "support patch: " .. tostring(plan.supportState and
            (plan.supportState.error or plan.supportState.reason)))
        unitwind:expect(plan.searchComplete).toBe(false)
        local partial = plan.partial
        assert(partial)
        unitwind:expect(partial.scope[1]).toBe("land_route")
        unitwind:expect(partial.scope[2]).toBe("support_patch")
        unitwind:expect(partial.positions[1].x).toBe(128)
        unitwind:expect(partial.positions[1].y).toBe(384)
        unitwind:expect(CrossesWall(partial)).toBe(false)
        unitwind:expect(partial.remainingLineDistance < plan:Remaining(plan.start.position)).toBe(true)
        unitwind:expect(partial.endpoint.x > 512).toBe(true)
        unitwind:expect(partial.generation).toBe(service.generation)
        unitwind:expect(plan:GetState().partial.positions).toBe(#partial.positions)
        unitwind:expect(plan.completedAt).toBe(0)
        unitwind:expect(plan.completedBakeOperations).toBe(plan:BakeOperations())
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("Without opt-in the same failure publishes nothing and runs no extra LAND search", function()
        MockUnreachableGoal()
        local opted, optedService = UnreachablePatch(true)
        Complete(opted, optedService)
        local plan, service = UnreachablePatch(false)
        Complete(plan, service)
        unitwind:expect(plan.reason).toBe("support_scope_exhausted")
        unitwind:expect(plan.partial).toBe(nil)
        unitwind:expect(plan.searches < opted.searches).toBe(true)
    end)
    unitwind:test("Source invalidation during partial assembly publishes nothing", function()
        MockUnreachableGoal()
        local plan, service = UnreachablePatch(true)
        for _ = 1, 4000 do
            service:Step(); plan:Step()
            if plan.stage == "partial" or plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.stage).toBe("partial")
        service:Clear()
        plan:Step()
        unitwind:expect(plan.reason).toBe("obstacle_invalidated")
        unitwind:expect(plan.partial).toBe(nil)
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
