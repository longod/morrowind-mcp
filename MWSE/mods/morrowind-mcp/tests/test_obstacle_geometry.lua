local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local geometry = require("morrowind-mcp.navigation.obstacles.geometry")
    unitwind:start("morrowind-mcp.navigation.obstacles.geometry")

    unitwind:test("Engine no-collision flag wins, explicit collision roots win over model fallback", function()
        local collision, scene = {}, {}
        ---@diagnostic disable-next-line: missing-fields
        local root, mode = geometry.GetCollisionRoot({ hasNoCollision = true, sceneCollisionRoot = collision, sceneNode = scene })
        unitwind:expect(root).toBe(nil)
        unitwind:expect(mode).toBe("disabled")
        ---@diagnostic disable-next-line: missing-fields
        root, mode = geometry.GetCollisionRoot({ hasNoCollision = false, sceneCollisionRoot = collision, sceneNode = scene })
        unitwind:expect(root).toBe(collision)
        unitwind:expect(mode).toBe("collision_root")
        ---@diagnostic disable-next-line: missing-fields
        root, mode = geometry.GetCollisionRoot({ hasNoCollision = false, sceneNode = scene })
        unitwind:expect(root).toBe(scene)
        unitwind:expect(mode).toBe("scene_fallback")
    end)

    local profile = { halfWidth = 2, height = 10, groundMargin = 1 }
    local start, finish = { x = 0, y = 0, z = 0 }, { x = 20, y = 0, z = 0 }
    unitwind:test("Swept actor volume detects a thin wall between clear endpoints", function()
        local wall = { { x = 10, y = -10, z = 0 }, { x = 10, y = 10, z = 0 }, { x = 10, y = 0, z = 20 } }
        unitwind:expect(geometry.IntersectsSweep(start, start, profile, wall)).toBe(false)
        unitwind:expect(geometry.IntersectsSweep(finish, finish, profile, wall)).toBe(false)
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, wall)).toBe(true)
        unitwind:expect(geometry.IntersectsSweep(finish, start, profile, wall)).toBe(true)
    end)

    unitwind:test("Ground and overhead geometry do not occupy the standing volume", function()
        local function Surface(height)
            return { { x = -10, y = -10, z = height }, { x = 30, y = -10, z = height }, { x = 10, y = 20, z = height } }
        end
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, Surface(0))).toBe(false)
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, Surface(11))).toBe(false)
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, Surface(9))).toBe(true)
    end)

    unitwind:test("Sloped sweeps follow endpoint elevation and preserve lateral clearance", function()
        local highEnd = { x = 20, y = 0, z = 20 }
        local wall = { { x = 18, y = -5, z = 22 }, { x = 18, y = 5, z = 22 }, { x = 18, y = 0, z = 32 } }
        unitwind:expect(geometry.IntersectsSweep(start, highEnd, profile, wall)).toBe(true)
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, wall)).toBe(false)
        local outside = { { x = 10, y = 3, z = 0 }, { x = 10, y = 3, z = 20 }, { x = 11, y = 3, z = 0 } }
        unitwind:expect(geometry.IntersectsSweep(start, finish, profile, outside)).toBe(false)
    end)

    unitwind:test("Clearance margin separates clear, tight and blocked sweeps in one widened-first pass", function()
        local function Run(records, margin)
            local results
            local work = coroutine.create(function()
                results = { geometry.CheckClearance(records, start, finish, profile, margin) }
            end)
            while coroutine.status(work) ~= "dead" do assert(coroutine.resume(work)) end
            return results[1], results[2]
        end
        local function Wall(y, id)
            return { referenceId = id, bounds = { min = { x = -10, y = y, z = 0 }, max = { x = 30, y = y, z = 20 } },
                triangles = { { { x = -10, y = y, z = 0 }, { x = 30, y = y, z = 0 }, { x = 10, y = y, z = 20 } } } }
        end
        local original, tests = geometry.IntersectsSweep, 0
        unitwind:mock(geometry, "IntersectsSweep", function(...)
            tests = tests + 1
            return original(...)
        end)
        unitwind:expect(Run({ Wall(10, "far") }, 3)).toBe("clear")
        unitwind:expect(tests).toBe(0)
        local state, reference = Run({ Wall(4, "near") }, 3)
        unitwind:expect(state).toBe("tight")
        unitwind:expect(reference).toBe("near")
        unitwind:expect(tests).toBe(2)
        unitwind:expect(Run({ Wall(4, "near") }, 0)).toBe("clear")
        unitwind:expect(Run({ Wall(1, "wall") }, 3)).toBe("blocked")
        local unnamed = Wall(4, nil)
        unitwind:expect(Run({ unnamed }, 3)).toBe("tight")
        unitwind:expect(Run({ { unavailable = true, bounds = unnamed.bounds } }, 3)).toBe("tight")
        unitwind:expect(Run({ { unavailable = true, bounds = Wall(1, nil).bounds } }, 3)).toBe("unknown")
    end)

    unitwind:test("Object bounds apply instance translation and scale", function()
        local result = geometry.TransformBounds({ min = { x = -1, y = -2, z = -3 }, max = { x = 1, y = 2, z = 3 } }, {
            rotation = { x = { x = 1, y = 0, z = 0 }, y = { x = 0, y = 1, z = 0 }, z = { x = 0, y = 0, z = 1 } },
            scale = 2, translation = { x = 10, y = 20, z = 30 },
        })
        unitwind:expect(result.min.x).toBe(8)
        unitwind:expect(result.max.y).toBe(24)
        unitwind:expect(result.min.z).toBe(24)
    end)

    unitwind:test("Rotated boxes use every corner rather than just transformed min and max", function()
        local component = math.sqrt(0.5)
        local result = geometry.TransformBounds({ min = { x = -1, y = -2, z = -3 }, max = { x = 1, y = 2, z = 3 } }, {
            rotation = { x = { x = component, y = -component, z = 0 },
                y = { x = component, y = component, z = 0 }, z = { x = 0, y = 0, z = 1 } },
            scale = 1, translation = { x = 0, y = 0, z = 0 },
        })
        unitwind:expect(math.abs(result.max.x - 3 * component) < 0.000001).toBe(true)
        unitwind:expect(math.abs(result.min.y + 3 * component) < 0.000001).toBe(true)
        unitwind:expect(result.max.z).toBe(3)
    end)

    unitwind:test("Collision observation uses the MWSE real timer and releases callbacks on load", function()
        local callbacks, removed = {}, 0
        local options = nil ---@type table?
        unitwind:mock(tes3, "player", {})
        unitwind:mock(tes3, "getActiveCells", function() return {} end)
        unitwind:mock(event, "register", function(name, callback) callbacks[name] = callback end)
        unitwind:mock(event, "unregister", function() removed = removed + 1 end)
        local cancelled = false
        unitwind:mock(timer, "start", function(arguments)
            options = arguments
            return { cancel = function() cancelled = true end }
        end)
        local result = geometry.Probe()
        assert(options)
        unitwind:expect(result.observing_collisions).toBe(true)
        unitwind:expect(options.type).toBe(timer.real)
        unitwind:expect(options.duration).toBe(180)
        callbacks[tes3.event.loaded]()
        unitwind:expect(removed).toBe(2)
        unitwind:expect(cancelled).toBe(true)
    end)

    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
