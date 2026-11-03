local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    local query = require("morrowind-mcp.tes3.reference_query")
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local function Reference(id, x, z, activate, kind)
        return { id = id, position = { x = x, y = 0, z = z }, supportsActivate = activate,
            baseObject = { objectType = kind or tes3.objectType.npc }, isValid = function() return true end }
    end
    local function List(values)
        for index, reference in ipairs(values) do
            reference.nextNode = values[index + 1]
        end
        return { size = #values, head = values[1] }
    end
    local function Cell(activators, actors, statics)
        return { id = "Test", activators = List(activators), actors = List(actors), statics = List(statics) }
    end

    unitwind:start("morrowind-mcp.tes3.reference_query")
    unitwind:test("Interactable crosses storage lists and orders by 3D rather than horizontal distance", function()
        local high = Reference("high", 0, 100, true)
        local near = Reference("near", 10, 0, true)
        local item = Reference("item", 20, 0, true, tes3.objectType.container)
        local hidden = Reference("hidden", 1, 0, false)
        local unknown = Reference("unknown", 2, 0, nil)
        local entries, scanned = query.Select({ Cell({ high }, { near }, { item, hidden, unknown }) }, { interactable = true }, { x = 0, y = 0, z = 0 })
        unitwind:expect(scanned).toBe(5)
        unitwind:expect(#entries).toBe(3)
        unitwind:expect(entries[1].reference).toBe(near)
        unitwind:expect(entries[2].reference).toBe(item)
        unitwind:expect(entries[3].reference).toBe(high)
    end)
    unitwind:test("Union deduplicates object identity, not repeated IDs, with stable distance ties", function()
        local first = Reference("same", 10, 0, true)
        local second = Reference("same", 10, 0, true)
        local actor = Reference("actor", 30, 0, false)
        local entries = query.Select({ Cell({ first }, { actor }, { second }), Cell({}, { first }, {}) },
            { interactable = true, actors = true }, { x = 0, y = 0, z = 0 })
        unitwind:expect(#entries).toBe(3)
        unitwind:expect(entries[1].reference).toBe(first)
        unitwind:expect(entries[2].reference).toBe(second)
        unitwind:expect(entries[3].reference).toBe(actor)
    end)
    unitwind:test("Invalid references, activator placeholders and mismatched IDs are excluded", function()
        local invalid = Reference("wanted", 1, 0, true)
        invalid.isValid = function() return false end
        local placeholder = Reference("wanted", 2, 0, true, tes3.objectType.leveledCreature)
        local wanted = Reference("wanted", 3, 0, true)
        local entries = query.Select({ Cell({ placeholder }, { invalid, wanted }, { Reference("other", 4, 0, true) }) },
            { interactable = true }, { x = 0, y = 0, z = 0 }, "wanted")
        unitwind:expect(#entries).toBe(1)
        unitwind:expect(entries[1].reference).toBe(wanted)
        unitwind:expect(#query.Select({ Cell({}, {}, {}) }, { interactable = true }, { x = 0, y = 0, z = 0 })).toBe(0)
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this