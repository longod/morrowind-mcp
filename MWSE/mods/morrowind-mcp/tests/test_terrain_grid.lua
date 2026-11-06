local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    local quality = require("morrowind-mcp.navigation.terrain.quality")
    local raycast = require("morrowind-mcp.navigation.terrain.raycast")

    unitwind:start("morrowind-mcp.navigation.terrain.grid")

    ---@return MCP.TerrainGrid
    local function Grid(width, height, interval)
        return gridModule.new({
            cellId = "exterior:test:0,0",
            gridX = 0,
            gridY = 0,
            originX = 0,
            originY = 0,
            interval = interval or 128,
            width = width,
            height = height,
            maxSlopeDegrees = 46,
            maxClimb = 34,
            waterLevel = 0,
        })
    end

    unitwind:test("A-Star routes around unavailable terrain", function()
        local grid = Grid(3, 3)
        for row = 0, 2 do
            for column = 0, 2 do
                grid:SetSample(column, row, 10, 1)
            end
        end
        grid:SetUnavailable(1, 1)
        local path = grid:FindPath({ x = 0, y = 128, z = 10 }, { x = 256, y = 128, z = 10 })
        unitwind:expect(path ~= nil).toBe(true)
        ---@cast path table
        unitwind:expect(table.size(path.indices)).toBe(5)
        unitwind:expect(table.find(path.indices, grid:Index(1, 1)) == nil).toBe(true)
    end)

    unitwind:test("Diagonal traversal does not cut an unavailable corner", function()
        local grid = Grid(2, 2)
        grid:SetSample(0, 0, 10, 1)
        grid:SetSample(1, 1, 10, 1)
        grid:SetUnavailable(1, 0)
        grid:SetSample(0, 1, 10, 1)
        unitwind:expect(grid:CanTraverse(grid:Index(0, 0), gridModule.directions[5])).toBe(false)
    end)

    unitwind:test("Water and steep samples are not walkable", function()
        local grid = Grid(3, 1)
        grid:SetSample(0, 0, -1, 1)
        grid:SetSample(1, 0, 1, 0.25)
        grid:SetSample(2, 0, 1, 1)
        unitwind:expect(grid:IsWalkable(grid:Index(0, 0))).toBe(false)
        unitwind:expect(grid:IsWalkable(grid:Index(1, 0))).toBe(false)
        unitwind:expect(grid:IsWalkable(grid:Index(2, 0))).toBe(true)
    end)

    unitwind:test("Squared normal threshold preserves slope and water classification", function()
        local grid = Grid(5, 1)
        local threshold = grid.maxSlopeNormalZSquared
        grid:SetSample(0, 0, 1, threshold * 0.5)
        grid:SetSample(1, 0, 1, threshold)
        grid:SetSample(2, 0, 1, (threshold + 1) / 2)
        grid:SetSample(3, 0, 1, 0)
        grid:SetSample(4, 0, -1, 1)
        unitwind:expect(grid:IsWalkable(grid:Index(0, 0))).toBe(false)
        unitwind:expect(grid:IsWalkable(grid:Index(1, 0))).toBe(true)
        unitwind:expect(grid:IsWalkable(grid:Index(2, 0))).toBe(true)
        unitwind:expect(grid:IsWalkable(grid:Index(3, 0))).toBe(false)
        unitwind:expect(grid:IsWalkable(grid:Index(4, 0))).toBe(false)
    end)

    unitwind:test("Path lookup returns nil when no sample is walkable", function()
        local grid = Grid(2, 1)
        grid:SetUnavailable(0, 0)
        grid:SetUnavailable(1, 0)
        unitwind:expect(grid:FindNearestWalkable({ x = 0, y = 0, z = 0 })).toBe(nil)
        unitwind:expect(grid:FindPath({ x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 0 })).toBe(nil)
    end)

    unitwind:test("Blocked edge mask removes and restores traversal", function()
        local grid = Grid(2, 1)
        grid:SetSample(0, 0, 10, 1)
        grid:SetSample(1, 0, 10, 1)
        local first, second = grid:Index(0, 0), grid:Index(1, 0)
        unitwind:expect(grid:SetEdgeBlocked(first, second, true)).toBe(true)
        unitwind:expect(grid:CanTraverse(first, gridModule.directions[1])).toBe(false)
        grid:SetEdgeBlocked(first, second, false)
        unitwind:expect(grid:CanTraverse(first, gridModule.directions[1])).toBe(true)
    end)

    unitwind:test("Continuous LAND ramps are resolution invariant in both directions", function()
        for _, interval in ipairs({ 64, 128, 256 }) do
            local grid = Grid(2, 1, interval)
            local rise = interval / 2
            local normalZSquared = 1 / 1.25
            grid:SetSample(0, 0, 128, normalZSquared)
            grid:SetSample(1, 0, 128 + rise, normalZSquared)
            local first, second = grid:Index(0, 0), grid:Index(1, 0)
            local accepted, reason = grid:CanTraverse(first, gridModule.directions[1], true)
            unitwind:expect(accepted).toBe(true)
            unitwind:expect(reason).toBe(nil)
            unitwind:expect(grid:CanTraverse(second, gridModule.directions[2])).toBe(true)
            unitwind:expect(grid:FindPath(grid:WorldPosition(first), grid:WorldPosition(second)) ~= nil).toBe(true)
            unitwind:expect(grid:FindPath(grid:WorldPosition(second), grid:WorldPosition(first)) ~= nil).toBe(true)
        end
    end)

    unitwind:test("Diagonal LAND ramps keep slope and corner guards without a fixed rise cap", function()
        local grid = Grid(2, 2, 128)
        local normalZSquared = 1 / 1.125
        grid:SetSample(0, 0, 128, normalZSquared)
        grid:SetSample(1, 0, 160, normalZSquared)
        grid:SetSample(0, 1, 160, normalZSquared)
        grid:SetSample(1, 1, 192, normalZSquared)
        local first, second = grid:Index(0, 0), grid:Index(1, 1)
        local function Traversal(expected, expectedReason)
            for _, edge in ipairs({ { first, 5 }, { second, 8 } }) do
                local accepted, reason = grid:CanTraverse(edge[1], gridModule.directions[edge[2]], true)
                unitwind:expect(accepted).toBe(expected)
                unitwind:expect(reason).toBe(expectedReason)
            end
        end
        Traversal(true, nil)
        grid:SetSample(1, 0, 160, 0)
        Traversal(false, "diagonal_corner")
        grid:SetSample(1, 0, 160, normalZSquared)
        grid:SetSample(1, 1, 328, normalZSquared)
        Traversal(false, "slope_between_points")
    end)

    unitwind:test("Edge slope rejects steep segments independently of normal and absolute rise", function()
        for _, interval in ipairs({ 16, 128 }) do
            local grid = Grid(2, 1, interval)
            grid:SetSample(0, 0, 128, 1)
            grid:SetSample(1, 0, 128 + interval * 1.1, 1)
            local first, second = grid:Index(0, 0), grid:Index(1, 0)
            for _, edge in ipairs({ { first, 1 }, { second, 2 } }) do
                local accepted, reason = grid:CanTraverse(edge[1], gridModule.directions[edge[2]], true)
                unitwind:expect(accepted).toBe(false)
                unitwind:expect(reason).toBe("slope_between_points")
            end
        end
    end)

    unitwind:test("Traversal rejection names describe the active continuous LAND predicates", function()
        local grid = Grid(2, 2)
        local first = grid:Index(0, 0)
        local east = gridModule.directions[1]
        grid:SetSample(0, 0, 10, 1)
        local function Rejection(expected)
            local accepted, reason = grid:CanTraverse(first, east, true)
            unitwind:expect(accepted).toBe(false)
            unitwind:expect(reason).toBe(expected)
        end
        Rejection("unsampled")
        grid:SetSample(1, 0, -1, 1)
        Rejection("water")
        grid:SetSample(1, 0, 10, 0)
        Rejection("normal_slope")
        grid:SetSample(1, 0, 143, 1)
        Rejection("slope_between_points")
        grid:SetSample(1, 0, 10, 1)
        grid:SetEdgeBlocked(first, grid:Index(1, 0), true)
        Rejection("learned_blocked")
        grid:SetEdgeBlocked(first, grid:Index(1, 0), false)
        local accepted, reason = grid:CanTraverse(first, east)
        unitwind:expect(accepted).toBe(true)
        unitwind:expect(reason).toBe(nil)
        grid:SetSample(1, 1, 10, 1)
        local diagonalAccepted, diagonalReason = grid:CanTraverse(first, gridModule.directions[5], true)
        unitwind:expect(diagonalAccepted).toBe(false)
        unitwind:expect(diagonalReason).toBe("diagonal_corner")
        local outsideAccepted, outsideReason = grid:CanTraverse(first, gridModule.directions[2], true)
        unitwind:expect(outsideAccepted).toBe(false)
        unitwind:expect(outsideReason).toBe("unavailable")
        grid:Release()
        unitwind:expect(grid:SampleClassification(first)).toBe("unavailable")
    end)

    unitwind:test("Quality evaluator reports interpolation error", function()
        local grid = Grid(2, 2, 10)
        grid:SetSample(0, 0, 0, 1)
        grid:SetSample(1, 0, 10, 1)
        grid:SetSample(0, 1, 0, 1)
        grid:SetSample(1, 1, 10, 1)
        local reference = { Sample = function(_, x) return x + 2, 1 end }
        local metrics = quality.EvaluateHeight(reference, grid, 5)
        unitwind:expect(metrics.compared).toBe(9)
        unitwind:expect(metrics.mae).toBe(2)
        unitwind:expect(metrics.rmse).toBe(2)
        unitwind:expect(metrics.max_error).toBe(2)
    end)

    unitwind:test("Ray volume offsets derive width and height from actor bounds", function()
        local offsets = raycast.BuildVolumeOffsets({ x = 60, y = 40 }, 120)
        unitwind:expect(table.size(offsets)).toBe(9)
        unitwind:expect(offsets[1].lateral).toBe(-30)
        unitwind:expect(offsets[3].lateral).toBe(30)
        unitwind:expect(offsets[8].vertical).toBe(112)
    end)

    unitwind:test("Ray segment ignores actors but rejects static hits", function()
        local actor = { object = { objectType = tes3.objectType.npc } }
        local static = { object = { objectType = tes3.objectType.static } }
        local current = actor
        unitwind:mock(tes3, "rayTest", function() return { reference = current, distance = 10 } end)
        local params = {
            boundSize2D = { x = 10, y = 10 },
            height = 20,
            roots = { { name = "test", node = {} } },
        }
        local clear = raycast.ValidateSegment({ x = 0, y = 0, z = 0 }, { x = 100, y = 0, z = 0 }, params)
        unitwind:expect(clear.clear).toBe(true)
        current = static
        local blocked = raycast.ValidateSegment({ x = 0, y = 0, z = 0 }, { x = 100, y = 0, z = 0 }, params)
        unitwind:expect(blocked.clear).toBe(false)
        unitwind:expect(blocked.classification).toBe("static")
    end)

    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
