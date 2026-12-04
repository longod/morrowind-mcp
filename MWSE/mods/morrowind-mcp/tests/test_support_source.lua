local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local sourceModule = require("morrowind-mcp.navigation.supports.source")
    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    unitwind:start("morrowind-mcp.navigation.supports.source")
    local function Surface(height, halfWidth, reverse)
        local vertices = { { x = -halfWidth, y = -halfWidth, z = height }, { x = halfWidth, y = -halfWidth, z = height },
            { x = halfWidth, y = halfWidth, z = height }, { x = -halfWidth, y = halfWidth, z = height } }
        return reverse and { { vertices[3], vertices[2], vertices[1] }, { vertices[4], vertices[3], vertices[1] } }
            or { { vertices[1], vertices[2], vertices[3] }, { vertices[1], vertices[3], vertices[4] } }
    end
    local function Source(triangles, height)
        local grid = gridModule.new({ cellId = "exterior:test:0,0", gridX = 0, gridY = 0,
            originX = -128, originY = -128, interval = 128, width = 4, height = 4 })
        for row = 0, 3 do for column = 0, 3 do grid:SetSample(column, row, 0, 1) end end
        ---@diagnostic disable-next-line: missing-fields, missing-return-value
        local source = sourceModule.new({ terrain = { GetGridAt = function() return grid end },
            ---@diagnostic disable-next-line: missing-fields
            service = { records = { { bounds = { min = { x = -128, y = -128, z = 0 }, max = { x = 128, y = 128, z = 300 } },
                referenceId = "rock", triangles = triangles } } },
            profile = { halfWidth = 5, height = height or 100, groundMargin = 4 },
            ---@diagnostic disable-next-line: missing-fields
            parameters = { maxSlopeDegrees = 46, maxClimb = 34, maxDrop = 133 }, work = function() end })
        return source
    end
    unitwind:test("LAND and a rock above it remain separate supports rather than replacing LAND heights", function()
        local source = Source(Surface(150, 100))
        local candidates = source:Candidates({ x = 32, y = 32 })
        unitwind:expect(#candidates).toBe(2)
        unitwind:expect(candidates[1].position.z).toBe(0)
        unitwind:expect(candidates[2].position.z).toBe(150)
        unitwind:expect(source:Standing(candidates[2])).toBe(true)
        unitwind:expect(source:Standing(candidates[1])).toBe(true)
    end)
    unitwind:test("A narrow rock cannot support the complete actor footprint", function()
        local source = Source(Surface(150, 2))
        local candidates = source:Candidates({ x = 0, y = 0 })
        unitwind:expect(source:Standing(candidates[2])).toBe(false)
        unitwind:expect(candidates[2].reason).toBe("support_footprint")
    end)
    unitwind:test("Head clearance uses the actual actor height and never chooses the roof as the lower floor", function()
        local triangles = Surface(150, 100)
        for _, triangle in ipairs(Surface(230, 100, true)) do triangles[#triangles + 1] = triangle end
        local tall = Source(triangles, 100)
        local candidates = tall:Candidates({ x = 32, y = 32 })
        unitwind:expect(#candidates).toBe(2)
        unitwind:expect(tall:Standing(candidates[2])).toBe(false)
        unitwind:expect(tall.rejectionExamples[1].reason).toBe("support_clearance")
        unitwind:expect(tall.rejectionExamples[1].contact.triangle[1].z).toBe(230)
        local short = Source(triangles, 70)
        unitwind:expect(short:Standing(short:Candidates({ x = 32, y = 32 })[2])).toBe(true)
    end)
    unitwind:test("Evictable probe memoization stays bounded without invalidating an existing support node", function()
        local source = Source(Surface(150, 100))
        source.maxSamples = 4
        local original = source:Candidates({ x = 32, y = 32 })[2]
        for offset = 1, 10 do source:Candidates({ x = 32 + offset, y = 32 }) end
        unitwind:expect(source.pointCount).toBe(4)
        unitwind:expect(table.size(source.points)).toBe(4)
        unitwind:expect(source.evictedSamples > 0).toBe(true)
        unitwind:expect(original.position.z).toBe(150)
        unitwind:expect(source:Candidates({ x = 32, y = 32 })[2].position.z).toBe(150)
    end)
    unitwind:test("Covered LAND is not a second standing node below the actual slab", function()
        local source = Source(Surface(20, 100))
        local candidates = source:Candidates({ x = 32, y = 32 })
        unitwind:expect(source:Standing(candidates[1])).toBe(false)
        unitwind:expect(candidates[1].reason).toBe("support_covered")
        local clear, floor = source:Standing(candidates[2])
        unitwind:expect(clear).toBe(true)
        unitwind:expect(floor).toBe(20)
        local tooHigh = Source(Surface(35, 100))
        unitwind:expect(tooHigh:Standing(tooHigh:Candidates({ x = 32, y = 32 })[1])).toBe(false)
    end)
    unitwind:test("Exact swept volumes reuse one generation's clearance result in either direction", function()
        local source = Source(Surface(150, 100))
        local first, last = { x = 20, y = 20, z = 150 }, { x = 30, y = 20, z = 150 }
        unitwind:expect(source:Clear(first, last)).toBe(true)
        local count = source.sweepCount
        unitwind:expect(source:Clear(last, first)).toBe(true)
        unitwind:expect(source.sweepCount).toBe(count)
        unitwind:expect(source.reusedSweeps).toBe(1)
    end)
    unitwind:test("A steep low bump between footprint probes is included in the body floor", function()
        local bump = { { x = 40, y = 34, z = 0 }, { x = 44, y = 34, z = 20 }, { x = 40, y = 38, z = 0 } }
        local source = Source({ bump }, 133)
        source.profile.halfWidth = 29.28
        local support = source:Candidates({ x = 32, y = 32 })[1]
        local clear, floor = source:Standing(support)
        unitwind:expect(clear).toBe(true)
        unitwind:expect(floor).toBe(20)
        bump[2].z = 50
        local high = Source({ bump }, 133)
        high.profile.halfWidth = 29.28
        unitwind:expect(high:Standing(high:Candidates({ x = 32, y = 32 })[1])).toBe(false)
    end)
    unitwind:test("A clearance margin reports tight sweeps, standing and connections without blocking them", function()
        local wall = { { x = 0, y = 12, z = 0 }, { x = 60, y = 12, z = 0 }, { x = 30, y = 12, z = 90 } }
        local first, last = { x = 20, y = 0, z = 0 }, { x = 40, y = 0, z = 0 }
        local exact = Source({ wall })
        local clear, _, _, tight = exact:Clear(first, last)
        unitwind:expect(clear).toBe(true)
        unitwind:expect(tight).toBe(false)
        local source = Source({ wall })
        source.parameters.clearanceMargin = 8
        local reason
        clear, reason, _, tight = source:Clear(first, last)
        unitwind:expect(clear).toBe(true)
        unitwind:expect(reason).toBe(nil)
        unitwind:expect(tight).toBe(true)
        _, _, _, tight = source:Clear(last, first)
        unitwind:expect(tight).toBe(true)
        unitwind:expect(source.reusedSweeps).toBe(1)
        _, _, _, tight = source:Clear({ x = 20, y = -40, z = 0 }, { x = 40, y = -40, z = 0 })
        unitwind:expect(tight).toBe(false)
        local near = source:Candidates({ x = 30, y = 0 })[1]
        unitwind:expect(source:Standing(near)).toBe(true)
        unitwind:expect(near.tight).toBe(true)
        local allowed, _, positions, connected = source:Connect(source:Candidates(first)[1], source:Candidates(last)[1])
        unitwind:expect(allowed).toBe(true)
        unitwind:expect(#positions > 0).toBe(true)
        unitwind:expect(connected).toBe(true)
        allowed, _, _, connected = source:Connect(source:Candidates({ x = 20, y = -40 })[1], source:Candidates({ x = 40, y = -40 })[1])
        unitwind:expect(allowed).toBe(true)
        unitwind:expect(connected).toBe(false)
        -- Prepared faces must not pin triangles or grids that scoped invalidation has dropped.
        unitwind:expect(getmetatable(source.triangleInfo).__mode).toBe("k")
        unitwind:expect(getmetatable(source.landFaces).__mode).toBe("k")
    end)
    unitwind:test("Probe cache churn does not discard verified standing decisions", function()
        local source = Source(Surface(150, 100))
        source.maxSamples = 4
        local support = source:Candidates({ x = 32, y = 32 })[2]
        unitwind:expect(source:Standing(support)).toBe(true)
        for offset = 1, 5000 do source:Candidates({ x = 32 + offset / 100, y = 32 }) end
        local queries = source.sampleQueries
        local fresh = source:Candidates({ x = 32, y = 32 })[2]
        queries = source.sampleQueries
        unitwind:expect(source:Standing(fresh)).toBe(true)
        unitwind:expect(source.sampleQueries).toBe(queries)
    end)
    unitwind:test("Pending LAND results are not memoized as an empty permanent support set", function()
        local source = Source({})
        local lookup = source.terrain.GetGridAt
        source.terrain.GetGridAt = function() return nil, true end
        unitwind:expect(#source:Candidates({ x = 32, y = 32 })).toBe(0)
        source.terrain.GetGridAt = lookup
        unitwind:expect(#source:Candidates({ x = 32, y = 32 })).toBe(1)
    end)
    unitwind:test("Retained numeric LAND without observed object coverage is not standing clearance", function()
        local source = Source({})
        source.service.records.coverage = {}
        unitwind:expect(#source:Candidates({ x = 32, y = 32 })).toBe(0)
        unitwind:expect(source.unknown).toBe(true)
    end)
    unitwind:test("Real-width step connections lift before crossing a riser and preserve head clearance", function()
        local function Step(height, ceiling)
            local triangles = {
                { { x = 40, y = 0, z = height }, { x = 120, y = 0, z = height }, { x = 120, y = 100, z = height } },
                { { x = 40, y = 0, z = height }, { x = 120, y = 100, z = height }, { x = 40, y = 100, z = height } },
                { { x = 40, y = 0, z = 0 }, { x = 40, y = 100, z = 0 }, { x = 40, y = 0, z = height } },
                { { x = 40, y = 100, z = 0 }, { x = 40, y = 100, z = height }, { x = 40, y = 0, z = height } },
            }
            if ceiling then
                triangles[#triangles + 1] = { { x = -100, y = 0, z = 150 }, { x = 30, y = 100, z = 150 }, { x = 30, y = 0, z = 150 } }
            end
            local source = Source(triangles, 133)
            source.profile.halfWidth = 29.28
            local first = source:Candidates({ x = 0, y = 50 })[1]
            local candidates = source:Candidates({ x = 80, y = 50 })
            local last = candidates[#candidates]
            return source:Connect(first, last)
        end
        unitwind:expect(Step(20, false)).toBe(true)
        unitwind:expect(Step(40, false)).toBe(false)
        unitwind:expect(Step(20, true)).toBe(false)
    end)
    unitwind:test("A grid line retains its flat neighboring LAND face when the other quad is steep", function()
        local source = Source({})
        local grid = assert(source.terrain:GetGridAt(0, 0))
        for row = 0, 3 do grid:SetSample(2, row, 300, 1) end
        local support = source:Land({ x = 0, y = 32 })
        assert(support)
        unitwind:expect(support.position.z).toBe(0)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
