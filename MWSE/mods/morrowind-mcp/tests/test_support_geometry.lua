local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local geometry = require("morrowind-mcp.navigation.supports.geometry")
    local limits = { maxSlopeDegrees = 46, maxClimb = 34, maxDrop = 133 }
    unitwind:start("morrowind-mcp.navigation.supports.geometry")
    unitwind:test("Only upward walkable faces supply heights, including ramps above LAND", function()
        local triangle = { { x = 0, y = 0, z = 150 }, { x = 128, y = 0, z = 214 }, { x = 0, y = 128, z = 150 } }
        local support = geometry.SampleTriangle(triangle, { x = 32, y = 32 }, 46)
        assert(support)
        unitwind:expect(support.position.z).toBe(166)
        unitwind:expect(support.slopeX).toBe(0.5)
        local prepared = geometry.PrepareTriangle(triangle, 46)
        assert(prepared)
        unitwind:expect(geometry.SamplePrepared(prepared, { x = 32, y = 32 }).position.z).toBe(166)
        unitwind:expect(geometry.SampleTriangle({ triangle[3], triangle[2], triangle[1] }, { x = 32, y = 32 }, 46)).toBe(nil)
        unitwind:expect(geometry.SampleTriangle(triangle, { x = 200, y = 200 }, 46)).toBe(nil)
    end)
    unitwind:test("Continuous ramps are not limited to 34 units per sampled edge", function()
        for _, interval in ipairs({ 64, 128, 256 }) do
            local first, last = { x = 0, y = 0, z = 0 }, { x = interval, y = 0, z = interval / 2 }
            unitwind:expect(geometry.CanConnect(first, last, limits, true)).toBe(true)
            unitwind:expect(geometry.CanConnect(last, first, limits, true)).toBe(true)
        end
    end)
    unitwind:test("Steps and drops are directed and bounded without jumping", function()
        local first = { x = 0, y = 0, z = 0 }
        unitwind:expect(geometry.CanConnect(first, { x = 16, y = 0, z = 34 }, limits, false)).toBe(true)
        unitwind:expect(geometry.CanConnect(first, { x = 16, y = 0, z = 35 }, limits, false)).toBe(false)
        unitwind:expect(geometry.CanConnect(first, { x = 16, y = 0, z = -133 }, limits, false)).toBe(true)
        unitwind:expect(geometry.CanConnect(first, { x = 16, y = 0, z = -134 }, limits, false)).toBe(false)
    end)
    unitwind:test("A selected support plane clips its floor but preserves a wall and low ceiling", function()
        local support = { position = { x = 0, y = 0, z = 150 }, slopeX = 0.5, slopeY = 0 }
        local floor = { { x = 0, y = 0, z = 150 }, { x = 100, y = 0, z = 200 }, { x = 0, y = 100, z = 150 } }
        unitwind:expect(#geometry.AbovePlane(floor, support, 4)).toBe(0)
        local wall = { { x = 10, y = 0, z = 150 }, { x = 10, y = 20, z = 150 }, { x = 10, y = 0, z = 250 } }
        unitwind:expect(#geometry.AbovePlane(wall, support, 4) > 0).toBe(true)
        local ceiling = { { x = 0, y = 0, z = 250 }, { x = 100, y = 0, z = 300 }, { x = 0, y = 100, z = 250 } }
        unitwind:expect(#geometry.AbovePlane(ceiling, support, 4)).toBe(1)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
