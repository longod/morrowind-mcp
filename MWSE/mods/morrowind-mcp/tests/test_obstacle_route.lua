local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local routeModule = require("morrowind-mcp.navigation.obstacles.route")
    local serviceModule = require("morrowind-mcp.navigation.obstacles.service")
    local managerModule = require("morrowind-mcp.navigation.terrain.manager")
    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    unitwind:start("morrowind-mcp.navigation.obstacles.route")
    local function Fixture(records, options)
        options = options or {}
        local grid = gridModule.new({ cellId = "exterior:test:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, interval = 10, width = 3, height = 3 })
        for row = 0, 2 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
        local manager = managerModule.new()
        manager:RegisterGrid(grid)
        local service = serviceModule.new({ sourceFactory = function() return records end,
            profile = { halfWidth = 1, height = 10, groundMargin = 1 }, clock = function() return 0 end,
            clearanceMargin = options.clearanceMargin })
        local plan = routeModule.new({ terrain = manager, service = service,
            start = { position = { x = 0, y = 0, z = 0 } }, destination = { position = { x = 20, y = 0, z = 0 } },
            clock = function() return 0 end, tightCostMultiplier = options.tightCostMultiplier })
        return plan, service
    end
    local function Complete(plan, service)
        for _ = 1, 200 do
            plan:Step(); service:Step()
            if plan.state ~= "planning" then return end
        end
        error("Plan did not finish within the deterministic test work bound")
    end
    unitwind:test("A candidate waits for baking, then replans around a static wall", function()
        local plan, service = Fixture({ { bounds = { min = { x = 5, y = -3, z = 0 }, max = { x = 5, y = 3, z = 20 } },
            triangles = { { { x = 5, y = -3, z = 0 }, { x = 5, y = 3, z = 0 }, { x = 5, y = 0, z = 30 } } },
            referenceId = "wall" } })
        plan:Step()
        unitwind:expect(plan.state).toBe("planning")
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches > 1).toBe(true)
        unitwind:expect(plan.path.cost > 20).toBe(true)
        local detoured = false
        for _, position in ipairs(plan.path.positions) do if position.y > 0 then detoured = true end end
        unitwind:expect(detoured).toBe(true)
        unitwind:expect(service.blocked > 0).toBe(true)
    end)
    unitwind:test("A short detour avoids a tight gap, and a tight-only gap stays passable", function()
        -- A post 3 units beside the middle sample: exactly clear for half-width 1, tight within a 4-unit margin.
        local post = { { bounds = { min = { x = 9, y = -3, z = 0 }, max = { x = 11, y = -3, z = 30 } },
            triangles = { { { x = 9, y = -3, z = 0 }, { x = 11, y = -3, z = 0 }, { x = 10, y = -3, z = 30 } } },
            referenceId = "post" } }
        local function Detoured(path)
            for _, position in ipairs(path.positions) do if position.y > 0 then return true end end
            return false
        end
        local plan, service = Fixture(post, { clearanceMargin = 4, tightCostMultiplier = 2 })
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(Detoured(plan.path)).toBe(true)
        unitwind:expect(plan.path.tightEdges).toBe(0)
        -- The cold first search could not see tight costs, so the baked tight route is searched once more.
        unitwind:expect(plan.searches).toBe(2)
        unitwind:expect(service.tight > 0).toBe(true)
        unitwind:expect(service.blocked).toBe(0)
        plan, service = Fixture(post, { clearanceMargin = 4, tightCostMultiplier = 1 })
        Complete(plan, service)
        unitwind:expect(Detoured(plan.path)).toBe(false)
        unitwind:expect(plan.path.tightEdges).toBe(2)
        unitwind:expect(plan.path.tightLength).toBe(20)
        unitwind:expect(plan.searches).toBe(1)
        plan, service = Fixture(post, { clearanceMargin = 4, tightCostMultiplier = 2 })
        local grid = plan.terrain.grids["exterior:test:0,0"]
        for column = 0, 2 do grid:SetUnavailable(column, 1) end
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(Detoured(plan.path)).toBe(false)
        unitwind:expect(plan.path.tightEdges).toBe(2)
        unitwind:expect(plan:GetState().path_tight_edges).toBe(2)
    end)
    unitwind:test("A scoped change replans only an attempt that required a dropped result", function()
        local plan, service = Fixture({})
        plan:Step()
        unitwind:expect(plan.path ~= nil).toBe(true)
        service:Invalidate({ min = { x = 5000, y = 5000 }, max = { x = 6000, y = 6000 } })
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches).toBe(1)
        plan, service = Fixture({})
        plan:Step()
        local required = plan.required[1]
        service:Invalidate({ min = { x = 9, y = -1 }, max = { x = 11, y = 1 } })
        unitwind:expect(required.state).toBe("invalidated")
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches).toBe(2)
        unitwind:expect(service.generation).toBe(0)
    end)
    unitwind:test("Exclusions learned from dropped results expire with them", function()
        local plan, service = Fixture({})
        plan:Step()
        plan.blockedEdges["exterior:test:0,0"] = { [1] = { [1] = true } }
        plan.rejectedEndpoints[5] = { [5] = true }
        service:Invalidate({ min = { x = 9, y = -1 }, max = { x = 11, y = 1 } })
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(next(plan.blockedEdges)).toBe(nil)
        unitwind:expect(next(plan.rejectedEndpoints)).toBe(nil)
    end)
    unitwind:test("A tight partial final edge is costed, reported and reconciled like a full edge", function()
        local post = { { bounds = { min = { x = 9, y = -3, z = 0 }, max = { x = 11, y = -3, z = 30 } },
            triangles = { { { x = 9, y = -3, z = 0 }, { x = 11, y = -3, z = 0 }, { x = 10, y = -3, z = 30 } } },
            referenceId = "post" } }
        local plan, service = Fixture(post, { clearanceMargin = 4, tightCostMultiplier = 2 })
        plan.start.position = { x = 10, y = 0, z = 0 }
        plan.destination.position = { x = 15, y = 0, z = 0 }
        plan.arrivalRadius = 3
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(#plan.path.positions).toBe(1)
        unitwind:expect(plan.goalConnector.result).toBe("tight")
        unitwind:expect(plan.path.tightEdges).toBe(1)
        unitwind:expect(math.abs(plan.path.tightLength - 5) < 0.01).toBe(true)
        unitwind:expect(plan.searches).toBe(2)
    end)
    unitwind:test("Rootless coverage cannot become exhaustive no_path", function()
        local plan, service = Fixture({ { unavailable = true,
            bounds = { min = { x = -2, y = -2, z = 0 }, max = { x = 30, y = 30, z = 20 } } } })
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("failed")
        unitwind:expect(plan.reason).toBe("obstacle_unavailable")
        unitwind:expect(plan.searchComplete).toBe(false)
    end)
    unitwind:test("Travel classification cannot bypass the walking obstacle filter", function()
        local plan, service = Fixture({ { bounds = { min = { x = 5, y = -100, z = 0 }, max = { x = 5, y = 100, z = 200 } },
            triangles = { { { x = 5, y = -100, z = 0 }, { x = 5, y = 100, z = 0 }, { x = 5, y = 0, z = 200 } } } } })
        Complete(plan, service)
        unitwind:expect(plan.reason).toBe("no_path")
        unitwind:expect(plan.state).toBe("failed")
        unitwind:expect(plan.searchComplete).toBe(true)
    end)
    unitwind:test("A finished blocking tile abandons obsolete queued tiles before waiting for them", function()
        local plan, service = Fixture({ { bounds = { min = { x = 5, y = -3, z = 0 }, max = { x = 5, y = 3, z = 20 } },
            triangles = { { { x = 5, y = -3, z = 0 }, { x = 5, y = 3, z = 0 }, { x = 5, y = 0, z = 30 } } } } })
        service.tileSize, service.maxOperations = 1, 1
        plan:Step()
        local tile = plan.required[1]
        for _ = 1, 200 do if tile.state == "ready" then break end; service:Step() end
        unitwind:expect(tile.state).toBe("ready")
        unitwind:expect(#service.queue > 0).toBe(true)
        plan:Step()
        unitwind:expect(plan.path).toBe(nil)
        unitwind:expect(#service.queue).toBe(0)
    end)
    unitwind:test("Cancellation removes only this consumer's unfinished demands", function()
        local plan, service = Fixture({})
        plan:Step()
        unitwind:expect(#service.queue > 0).toBe(true)
        plan:Cancel()
        unitwind:expect(#service.queue).toBe(0)
        plan:Step()
        unitwind:expect(plan.state).toBe("cancelled")
    end)
    unitwind:test("Source invalidation fails without silently resetting attempt budgets", function()
        local plan, service = Fixture({})
        plan:Step()
        service:Clear()
        plan:Step()
        unitwind:expect(plan.reason).toBe("obstacle_invalidated")
        unitwind:expect(plan.searchComplete).toBe(false)
    end)
    unitwind:test("One immutable search shares node decisions between endpoint scans and neighbor expansion", function()
        local plan, service = Fixture({})
        local original, calls = service.GetNode, 0
        unitwind:mock(service, "GetNode", function(self, grid, index)
            calls = calls + 1
            return original(self, grid, index)
        end)
        plan:Step()
        unitwind:expect(calls).toBe(9)
        plan:Cancel()
    end)
    unitwind:test("Search yields deterministically, polling does not resume it, and cancellation releases its read lease", function()
        local plan, service = Fixture({})
        plan.sliceOperations = 1
        plan:Step()
        unitwind:expect(plan.state).toBe("planning")
        unitwind:expect(plan.searchWork ~= nil).toBe(true)
        unitwind:expect(next(service.readers) ~= nil).toBe(true)
        local operations = plan.liveBudget.operations
        plan:GetState()
        plan:GetState()
        unitwind:expect(plan.liveBudget.operations).toBe(operations)
        plan:Cancel()
        unitwind:expect(next(service.readers)).toBe(nil)
        unitwind:expect(plan.searchWork).toBe(nil)
    end)
    unitwind:test("A yielded search reaches the same verified path without resetting expansion consumption", function()
        local plan, service = Fixture({})
        plan.sliceOperations = 16
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches).toBe(1)
        unitwind:expect(plan.expansions > 0).toBe(true)
        unitwind:expect(next(service.readers)).toBe(nil)
    end)
    unitwind:test("A disconnected nearest goal does not hide a farther connected attachment", function()
        local plan, service = Fixture({})
        local grid = plan.terrain.grids["exterior:test:0,0"]
        grid:SetUnavailable(1, 0)
        grid:SetUnavailable(1, 1)
        grid:SetUnavailable(2, 1)
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches > 1).toBe(true)
        unitwind:expect(plan.goalAttachment.result).toBe("clear")
    end)
    unitwind:test("Unrelated unknown tiles do not contaminate an exhausted known graph", function()
        local plan, service = Fixture({ { bounds = { min = { x = 5, y = -100, z = 0 }, max = { x = 5, y = 100, z = 200 } },
            triangles = { { { x = 5, y = -100, z = 0 }, { x = 5, y = 100, z = 0 }, { x = 5, y = 0, z = 200 } } } } })
        service.unknown = 100
        Complete(plan, service)
        unitwind:expect(plan.reason).toBe("no_path")
    end)
    unitwind:test("Pending terrain waits for readiness changes without consuming repeated search budgets", function()
        local plan, service = Fixture({})
        local original, calls = plan.terrain.FindPath, 0
        ---@diagnostic disable-next-line: missing-fields
        plan.terrain.jobs.pending = {}
        unitwind:mock(plan.terrain, "FindPath", function(manager, start, destination, options)
            calls = calls + 1
            if calls == 1 then return "pending", nil, "terrain_pending" end
            return original(manager, start, destination, options)
        end)
        for _ = 1, 20 do plan:Step() end
        unitwind:expect(plan.searches).toBe(1)
        unitwind:expect(calls).toBe(1)
        plan.terrain.jobs.pending = nil
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
    end)
    unitwind:test("A goal region stops outside the origin collider without an origin attachment", function()
        local plan, service = Fixture({ { bounds = { min = { x = 20, y = -100, z = 0 }, max = { x = 20, y = 100, z = 200 } },
            triangles = { { { x = 20, y = -100, z = 0 }, { x = 20, y = 100, z = 0 }, { x = 20, y = 0, z = 200 } } } } })
        plan.arrivalRadius = 10
        plan.destination.position.z = 100
        local generation = service.generation
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        assert(plan.path.endpoint)
        unitwind:expect(plan.path.endpoint.x).toBe(10)
        unitwind:expect(plan.path.endpoint.z).toBe(0)
        unitwind:expect(plan.goalAttachment).toBe(nil)
        unitwind:expect(plan.goalPlacement.result).toBe("clear")
        unitwind:expect(plan.goalPlacement.to.x).toBe(10)
        unitwind:expect(service.generation).toBe(generation)
        for _, segment in pairs(service.segments) do unitwind:expect(segment.to.x ~= 20).toBe(true) end
    end)
    unitwind:test("Changing only the arrival radius reuses the same body-profile tile cache", function()
        local first, service = Fixture({})
        first.arrivalRadius = 10
        Complete(first, service)
        local completed, operations, generation = service.completed, service.operations, service.generation
        local second = routeModule.new({ terrain = first.terrain, service = service, start = first.start,
            destination = first.destination, arrivalRadius = 5, clock = function() return 0 end })
        Complete(second, service)
        unitwind:expect(second.state).toBe("ready")
        unitwind:expect(service.generation).toBe(generation)
        unitwind:expect(service.completed).toBe(completed + 2)
        unitwind:expect(service.operations).toBe(operations + 2)
        unitwind:expect(table.size(service.tiles)).toBe(1)
        local candidates = second:GetState().region_candidates
        unitwind:expect(candidates.truncated).toBe(false)
        unitwind:expect(#candidates.samples).toBe(1)
    end)
    unitwind:test("Standing rejection finishes the endpoint tile and prunes several blocked candidates within three searches", function()
        local plan, service = Fixture({})
        plan.destination.position = { x = 20, y = 10, z = 100 }
        plan.arrivalRadius, plan.maxSearches, service.maxOperations = 15, 3, 1
        local function Blocked(position) return position.x >= 9 and position.y < 15 end
        unitwind:mock(require("morrowind-mcp.navigation.obstacles.geometry"), "CheckSegment", function(_, first, last)
            return (Blocked(first) or Blocked(last)) and "blocked" or "clear", "standing_wall"
        end)
        for _ = 1, 2000 do
            plan:Step(); service:Step()
            if plan.state ~= "planning" then break end
        end
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.searches <= 3).toBe(true)
        for _, position in ipairs(plan.path.positions) do unitwind:expect(Blocked(position)).toBe(false) end
        unitwind:expect(Blocked(plan.path.endpoint)).toBe(false)
        local blockedNodes = 0
        for _, tile in pairs(service.tiles) do blockedNodes = blockedNodes + #tile.blocked_nodes end
        unitwind:expect(blockedNodes >= 3).toBe(true)
    end)
    unitwind:test("Standing rejections are shared by both seam duplicates and intermediate nodes", function()
        local plan, service = Fixture({})
        plan.terrain:Clear()
        for column = -1, 0 do
            local grid = gridModule.new({ cellId = "exterior:seam:" .. column .. ",0", gridX = column, gridY = 0,
                originX = column * 8192, originY = 0, width = 3, height = 3, interval = 4096 })
            for row = 0, 2 do for sampleColumn = 0, 2 do grid:SetSample(sampleColumn, row, 0, 1) end end
            plan.terrain:RegisterGrid(grid)
        end
        plan.start.position, plan.destination.position = { x = -4096, y = 4096, z = 0 }, { x = 4096, y = 4096, z = 0 }
        plan.arrivalRadius = 48
        plan.blockedStanding[0] = { [4096] = true }
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        for _, position in ipairs(plan.path.positions) do
            unitwind:expect(position.x == 0 and position.y == 4096).toBe(false)
        end
    end)
    unitwind:test("Unknown regional candidates stay incomplete and never become complete no_path", function()
        local plan, service = Fixture({ { unavailable = true, referenceId = "unsupported", bounds = {
            min = { x = -5, y = -5, z = 0 }, max = { x = 30, y = 30, z = 20 } } } })
        plan.destination.position = { x = 10, y = 10, z = 0 }
        plan.arrivalRadius = 1
        Complete(plan, service)
        unitwind:expect(plan.reason).toBe("obstacle_unavailable")
        unitwind:expect(plan.searchComplete).toBe(false)
        unitwind:expect(plan.terrain.lastSearch.expansions).toBe(0)
        unitwind:expect(plan.expansions > 0).toBe(true)
    end)
    unitwind:test("A cached full edge blocked beyond the goal does not reject a clear partial connector", function()
        local plan, service = Fixture({ { bounds = { min = { x = 8, y = -100, z = 0 }, max = { x = 8, y = 100, z = 200 } },
            triangles = { { { x = 8, y = -100, z = 0 }, { x = 8, y = 100, z = 0 }, { x = 8, y = 0, z = 200 } } } } })
        local grid = plan.terrain.grids["exterior:test:0,0"]
        service:RequestTile(grid, 1)
        for _ = 1, 200 do if #service.queue == 0 then break end; service:Step() end
        unitwind:expect(service:GetEdge(grid, grid:Index(0, 1), gridModule.directions[1])).toBe("blocked")
        plan.destination.position = { x = 5, y = 10, z = 100 }
        plan.arrivalRadius = 1
        Complete(plan, service)
        unitwind:expect(plan.state).toBe("ready")
        unitwind:expect(plan.path.endpoint.x).toBe(5)
        unitwind:expect(plan.path.endpoint.y).toBe(10)
        unitwind:expect(plan.goalConnector.result).toBe("clear")
        unitwind:expect(plan.goalPlacement.result).toBe("clear")
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
