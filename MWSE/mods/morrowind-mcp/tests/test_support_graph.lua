local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local sourceModule = require("morrowind-mcp.navigation.supports.source")
    local graphModule = require("morrowind-mcp.navigation.supports.graph")
    local search = require("morrowind-mcp.navigation.terrain.search")
    local budgets = require("morrowind-mcp.navigation.search_budget")
    unitwind:start("morrowind-mcp.navigation.supports.graph")
    local function Graph()
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({ cellId = "exterior:test:0,0",
            gridX = 0, gridY = 0, originX = -128, originY = -128, interval = 128, width = 4, height = 4 })
        for row = 0, 3 do for column = 0, 3 do grid:SetSample(column, row, 0, 1) end end
        local triangles = { { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 64 }, { x = 128, y = 128, z = 64 } },
            { { x = 0, y = 0, z = 0 }, { x = 128, y = 128, z = 64 }, { x = 0, y = 128, z = 0 } } }
        ---@diagnostic disable-next-line: missing-fields, missing-return-value
        local source = sourceModule.new({ terrain = { GetGridAt = function() return grid end },
            ---@diagnostic disable-next-line: missing-fields
            service = { records = { { bounds = { min = { x = 0, y = 0, z = 0 }, max = { x = 128, y = 128, z = 64 } },
                referenceId = "ramp", triangles = triangles } } },
            profile = { halfWidth = 2, height = 40, groundMargin = 4 },
            ---@diagnostic disable-next-line: missing-fields
            parameters = { maxSlopeDegrees = 46, maxClimb = 34, maxDrop = 133 }, work = function() end })
        return graphModule.new({ source = source, interval = 16 })
    end
    unitwind:test("A graph retains layered identity and climbs a continuous static ramp without jumping", function()
        local graph = Graph()
        local start = graph:Start({ x = 0, y = 64, z = 0 })
        assert(start)
        local budget = budgets.new({ maxExpansions = 1000 }, function() return 0 end)
        local goal = { x = 96, y = 64, z = 999 }
        local options = { budget = budget, route = true, walkOnly = true, goalRegion = { position = goal, radius = 8 },
            getNeighbors = function(node, current) return graph:Neighbors(node, current) end,
            goalAt = function(node) return graph:Goal(node, goal, 8) end }
        local _, complete = search.Run(start, {}, options)
        unitwind:expect(complete).toBe(true)
        assert(options.reachedGoal)
        unitwind:expect(options.reachedGoal.goalPosition.z > 40).toBe(true)
        unitwind:expect(graph.source.parameters.maxClimb).toBe(34)
    end)
    unitwind:test("Refinement is local to static geometry and does not change support predicates", function()
        local flat = Graph()
        flat.adaptive = true
        ---@diagnostic disable-next-line: missing-fields
        flat.source.service.records = {}
        local land = flat:Start({ x = 0, y = 64, z = 0 })
        assert(land)
        unitwind:expect(flat:StepSize(land)).toBe(128)
        local detailed = Graph()
        detailed.adaptive = true
        local start = detailed:Start({ x = 0, y = 64, z = 0 })
        assert(start)
        unitwind:expect(detailed:StepSize(start)).toBe(16)
    end)
    unitwind:test("Already settled targets do not run expensive support connection tests", function()
        local graph = Graph()
        local start = graph:Start({ x = 0, y = 64, z = 0 })
        assert(start)
        local budget = budgets.new(nil, function() return 0 end)
        local neighbors = graph:Neighbors(start, budget)
        local settled = {}
        for _, edge in ipairs(neighbors) do settled[edge.node.key] = true end
        graph.edges[start.key] = nil
        local connections = 0
        unitwind:mock(graph.source, "Connect", function() connections = connections + 1; return false, "unexpected" end)
        local filtered = graph:Neighbors(start, budget, settled)
        unitwind:expect(connections).toBe(0)
        unitwind:expect(#filtered).toBe(0)
    end)
    unitwind:test("Small arrival regions on open LAND use the active 128-unit edge reach", function()
        local graph = Graph()
        graph.adaptive = true
        ---@diagnostic disable-next-line: missing-fields
        graph.source.service.records = {}
        local start = graph:Start({ x = 0, y = 0, z = 0 })
        assert(start)
        local goal = { x = 64, y = 64, z = 999 }
        local position = graph:Goal(start, goal, 8)
        assert(position)
        unitwind:expect(math.sqrt((position.x - goal.x) ^ 2 + (position.y - goal.y) ^ 2) <= 8).toBe(true)
        unitwind:expect(position.z).toBe(0)
    end)
    unitwind:test("An exact LAND exit is reached on LAND, never on the static edge stacked above it", function()
        local graph = Graph()
        local start = graph:Start({ x = 192, y = 64, z = 0 })
        assert(start)
        local candidates = graph.source:Candidates({ x = 120, y = 64 })
        unitwind:expect(candidates[#candidates].position.z > 55).toBe(true)
        local position, cost, _, connection = graph:Reach(start, { x = 120, y = 64, z = 0 })
        assert(position)
        unitwind:expect(position.x).toBe(120)
        unitwind:expect(position.y).toBe(64)
        unitwind:expect(math.abs(position.z) < 1).toBe(true)
        unitwind:expect(cost > 0).toBe(true)
        unitwind:expect(#connection > 0).toBe(true)
        unitwind:expect(graph:Reach(start, { x = 128, y = 640, z = 0 })).toBe(nil)
    end)
    unitwind:test("Tight support connections stay usable at a multiplied routing cost", function()
        local graph = Graph()
        ---@diagnostic disable-next-line: missing-fields
        graph.source.service.records = { { bounds = { min = { x = 30, y = -128, z = 0 }, max = { x = 30, y = 256, z = 100 } },
            referenceId = "wall", triangles = {
                { { x = 30, y = -128, z = 0 }, { x = 30, y = 256, z = 0 }, { x = 30, y = 256, z = 100 } },
                { { x = 30, y = -128, z = 0 }, { x = 30, y = 256, z = 100 }, { x = 30, y = -128, z = 100 } } } } }
        graph.source.parameters.clearanceMargin = 16
        graph.source.parameters.tightCostMultiplier = 2
        local start = graph:Start({ x = 0, y = 64, z = 0 })
        assert(start)
        local east, west
        for _, edge in ipairs(graph:Neighbors(start, budgets.new(nil, function() return 0 end))) do
            if edge.node.position.y == 64 and edge.node.position.x == 16 then east = edge end
            if edge.node.position.y == 64 and edge.node.position.x == -16 then west = edge end
        end
        assert(east and west)
        unitwind:expect(east.tight).toBe(true)
        unitwind:expect(east.distance).toBe(16)
        unitwind:expect(east.cost).toBe(32)
        unitwind:expect(west.tight).toBe(false)
        unitwind:expect(west.cost).toBe(16)
        local tightConnections = 0
        for _, connection in ipairs(graph.connections) do if connection.tight then tightConnections = tightConnections + 1 end end
        unitwind:expect(tightConnections > 0).toBe(true)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
