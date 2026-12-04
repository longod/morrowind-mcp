local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self) self:clearSpies(); self:clearMocks() end
    local serviceModule = require("morrowind-mcp.navigation.obstacles.service")
    local gridModule = require("morrowind-mcp.navigation.terrain.grid")
    unitwind:start("morrowind-mcp.navigation.obstacles.service")
    local function Grid()
        local grid = gridModule.new({ cellId = "exterior:test:0,0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, width = 3, height = 2, interval = 10 })
        for row = 0, 1 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
        return grid
    end
    local function Service(records, operations)
        return serviceModule.new({ sourceFactory = function() return records end,
            profile = { halfWidth = 1, height = 10, groundMargin = 1 }, maxOperations = operations or 512,
            clock = function() return 0 end })
    end
    local function Complete(service)
        for _ = 1, 200 do if #service.queue == 0 then return end; service:Step() end
        error("Test job did not finish within deterministic work bound")
    end
    unitwind:test("Demand tiles remain unknown until fully baked and repeated requests share work", function()
        local grid, service = Grid(), Service({}, 1)
        local tile = service:RequestTile(grid, 1)
        unitwind:expect(service:RequestTile(grid, 2)).toBe(tile)
        unitwind:expect(service:GetNode(grid, 1)).toBe(nil)
        service:Step()
        unitwind:expect(tile.state).toBe("baking")
        unitwind:expect(service.operations).toBe(1)
        Complete(service)
        unitwind:expect(service:GetNode(grid, 1)).toBe("clear")
        unitwind:expect(service:GetEdge(grid, 1, gridModule.directions[1])).toBe("clear")
        for _, value in pairs(tile.nodes) do unitwind:expect(type(value)).toBe("number") end
        for _, value in pairs(tile.edges) do unitwind:expect(type(value)).toBe("number") end
    end)
    unitwind:test("A wall blocks edges but does not erase the underlying terrain", function()
        local grid = Grid()
        local service = Service({ { bounds = { min = { x = 5, y = -10, z = 0 }, max = { x = 5, y = 20, z = 20 } },
            triangles = { { { x = 5, y = -10, z = 0 }, { x = 5, y = 20, z = 0 }, { x = 5, y = 0, z = 30 } } },
            referenceId = "wall" } })
        service:RequestTile(grid, 1)
        Complete(service)
        unitwind:expect(service:GetNode(grid, 1)).toBe("clear")
        unitwind:expect(service:GetEdge(grid, 1, gridModule.directions[1])).toBe("blocked")
        unitwind:expect(grid:IsWalkable(1)).toBe(true)
        unitwind:expect(service:GetSnapshot().blocked_edges > 0).toBe(true)
        local snapshot = service:GetSnapshot()
        snapshot.tiles[1].min.x = 9999
        unitwind:expect(service:GetSnapshot().tiles[1].min.x).toBe(0)
    end)
    unitwind:test("Missing collision roots stay unknown and snapshots never schedule baking", function()
        local service, grid = Service({ { unavailable = true, bounds = { min = { x = -2, y = -2, z = 0 },
            max = { x = 30, y = 20, z = 20 } } } }), Grid()
        unitwind:expect(service:GetSnapshot().pending).toBe(0)
        service:RequestTile(grid, 1)
        Complete(service)
        unitwind:expect(service:GetNode(grid, 1)).toBe("unknown")
        unitwind:expect(service:GetSnapshot().pending).toBe(0)
        local generation = service.generation
        service:Clear()
        unitwind:expect(service.generation).toBe(generation + 1)
        unitwind:expect(service:GetNode(grid, 1)).toBe(nil)
    end)
    unitwind:test("Attachments work without navigation and completed results are reusable", function()
        local service = Service({})
        local first, last = { x = 0, y = 0, z = 0 }, { x = 5, y = 5, z = 0 }
        local segment = service:RequestSegment(first, last)
        Complete(service)
        unitwind:expect(segment.result).toBe("clear")
        unitwind:expect(service:RequestSegment(first, last)).toBe(segment)
        unitwind:expect(#service.queue).toBe(0)
    end)
    unitwind:test("Source failure is recoverable and never resumes a dead source coroutine", function()
        local calls = 0
        local service, grid = Service({}), Grid()
        service.sourceFactory = function()
            calls = calls + 1
            if calls == 1 then error("source unavailable") end
            return {}
        end
        local first = service:RequestTile(grid, 1)
        service:Step()
        unitwind:expect(first.state).toBe("unavailable")
        unitwind:expect(first.error).toBe(nil)
        unitwind:expect(service.source).toBe(nil)
        unitwind:expect(service:GetSnapshot().source_error ~= nil).toBe(true)
        local retry = service:RequestTile(grid, 1)
        Complete(service)
        unitwind:expect(retry.state).toBe("ready")
        unitwind:expect(calls).toBe(2)
    end)
    local function FarGrid()
        local grid = gridModule.new({ cellId = "exterior:test:5,0", gridX = 5, gridY = 0,
            originX = 40960, originY = 0, width = 3, height = 2, interval = 10 })
        for row = 0, 1 do for column = 0, 2 do grid:SetSample(column, row, 0, 1) end end
        return grid
    end
    local function Post(cellId)
        return { bounds = { min = { x = 5, y = -3, z = 0 }, max = { x = 5, y = 3, z = 30 } }, referenceId = "post", cellId = cellId,
            triangles = { { { x = 5, y = -3, z = 0 }, { x = 5, y = 3, z = 0 }, { x = 5, y = 0, z = 30 } } } }
    end
    unitwind:test("Reference events refresh one record and invalidate only its bounds", function()
        local callbacks = {}
        unitwind:mock(event, "register", function(name, callback) callbacks[name] = callback end)
        unitwind:mock(event, "unregister", function() end)
        local cell = { id = "test", isInterior = false, gridX = 0, gridY = 0 }
        local reference = { cell = cell, object = { objectType = tes3.objectType.static } }
        local handle = { valid = function() return true end, getObject = function() return reference end }
        unitwind:mock(tes3, "makeSafeObjectHandle", function() return handle end)
        local near, far = Grid(), FarGrid()
        local service = Service({ coverage = { [near.cellId] = true, [far.cellId] = true } })
        service.referenceCollector = function(_, cellId)
            local record = Post(cellId)
            record.handle = handle
            return record
        end
        local nearTile, farTile = service:RequestTile(near, 1), service:RequestTile(far, 1)
        Complete(service)
        service:RegisterEventHandlers()
        for _, objectType in ipairs({ tes3.objectType.npc, tes3.objectType.creature, tes3.objectType.miscItem }) do
            callbacks[tes3.event.referenceActivated]({ reference = { cell = cell, object = { objectType = objectType } } })
        end
        unitwind:expect(#service.updates).toBe(0)
        callbacks[tes3.event.referenceActivated]({ reference = reference })
        unitwind:expect(#service.updates).toBe(1)
        service:Step()
        unitwind:expect(service.generation).toBe(0)
        unitwind:expect(service.revision).toBe(1)
        unitwind:expect(nearTile.state).toBe("invalidated")
        unitwind:expect(farTile.state).toBe("ready")
        unitwind:expect(service:GetNode(near, 1)).toBe(nil)
        unitwind:expect(service:GetNode(far, 1)).toBe("clear")
        service:RequestTile(near, 1)
        Complete(service)
        unitwind:expect(service:GetEdge(near, 1, gridModule.directions[1])).toBe("blocked")
        callbacks[tes3.event.referenceDeactivated]({ reference = reference })
        service:Step()
        unitwind:expect(#service.records).toBe(0)
        unitwind:expect(service.revision).toBe(2)
        unitwind:expect(service.blocked).toBe(0)
        -- Containers include collidable flora, so they belong to the obstacle source.
        callbacks[tes3.event.referenceActivated]({ reference = { cell = cell, object = { objectType = tes3.objectType.container } } })
        unitwind:expect(#service.updates).toBe(1)
        callbacks[tes3.event.loaded]()
        unitwind:expect(service.generation).toBe(1)
        unitwind:expect(#service.updates).toBe(0)
        service:Release()
    end)
    unitwind:test("Cell activation collects only that cell and deactivation drops its records and tiles", function()
        local near, far = Grid(), FarGrid()
        local cell = { id = "test", isInterior = false, gridX = 0, gridY = 0 }
        local service = Service({ coverage = { [far.cellId] = true } })
        local invalidated = {}
        service.onInvalidated = function(bounds) invalidated[#invalidated + 1] = bounds end
        local farTile, nearTile = service:RequestTile(far, 1), service:RequestTile(near, 1)
        Complete(service)
        unitwind:expect(farTile.state).toBe("ready")
        unitwind:expect(nearTile.state).toBe("unavailable")
        service.cellCollector = function(_, records)
            records[#records + 1] = Post(near.cellId)
            coroutine.yield()
            records.coverage[near.cellId] = true
            return records
        end
        -- Reference events raised by the same cell load are superseded by the cell's own collection.
        unitwind:mock(tes3, "makeSafeObjectHandle", function() error("superseded reference events must not be queued") end)
        service:ActivateCell(cell)
        ---@diagnostic disable-next-line: missing-fields
        service:RefreshReference({ cell = cell, object = { objectType = tes3.objectType.static } })
        unitwind:expect(#service.updates).toBe(1)
        service:Step()
        unitwind:expect(service.generation).toBe(0)
        unitwind:expect(service.records.coverage[near.cellId]).toBe(true)
        unitwind:expect(nearTile.state).toBe("invalidated")
        unitwind:expect(farTile.state).toBe("ready")
        unitwind:expect(#invalidated).toBe(1)
        unitwind:expect(invalidated[1].min.x).toBe(0)
        unitwind:expect(invalidated[1].max.x).toBe(8192)
        local rebaked = service:RequestTile(near, 1)
        Complete(service)
        unitwind:expect(rebaked.state).toBe("ready")
        unitwind:expect(service:GetEdge(near, 1, gridModule.directions[1])).toBe("blocked")
        service:DeactivateCell(cell)
        service:Step()
        unitwind:expect(service.records.coverage[near.cellId]).toBe(nil)
        unitwind:expect(#service.records).toBe(0)
        unitwind:expect(rebaked.state).toBe("invalidated")
        unitwind:expect(farTile.state).toBe("ready")
        unitwind:expect(service.generation).toBe(0)
        unitwind:expect(service.revision).toBe(2)
    end)
    unitwind:test("A reference change after a cell collection starts restarts that collection", function()
        local near = Grid()
        local cell = { id = "test", isInterior = false, gridX = 0, gridY = 0 }
        local service = Service({ coverage = {} })
        service:RequestTile(near, 1)
        Complete(service)
        local runs, include = 0, true
        service.cellCollector = function(_, records)
            runs = runs + 1
            coroutine.yield()
            if include then records[#records + 1] = Post(near.cellId) end
            records.coverage[near.cellId] = true
            return records
        end
        local handle = { valid = function() return true end, getObject = function() return {} end }
        unitwind:mock(tes3, "makeSafeObjectHandle", function() return handle end)
        local reference = { cell = cell, object = { objectType = tes3.objectType.static } }
        -- Reference events of the same load arrive first and are superseded in one pass by the cell's update.
        for _ = 1, 100 do service:RefreshReference(reference) end
        unitwind:expect(#service.updates).toBe(100)
        service:ActivateCell(cell)
        unitwind:expect(#service.updates).toBe(1)
        service.maxOperations = 1
        service:Step()
        unitwind:expect(runs).toBe(1)
        include = false
        service:RefreshReference(reference)
        unitwind:expect(#service.updates).toBe(1)
        service.maxOperations = 512
        service:Step()
        unitwind:expect(runs).toBe(2)
        unitwind:expect(#service.updates).toBe(0)
        unitwind:expect(#service.records).toBe(0)
        unitwind:expect(service.records.coverage[near.cellId]).toBe(true)
    end)
    unitwind:test("Cancelled partial bakes leave no counter contributions", function()
        local grid = Grid()
        local service = Service({ Post(nil) }, 1)
        local consumer = {}
        local tile = service:RequestTile(grid, 1, consumer)
        for _ = 1, 30 do service:Step() end
        unitwind:expect(tile.state).toBe("baking")
        unitwind:expect(service.blocked > 0).toBe(true)
        service:ReleaseDemand(consumer)
        unitwind:expect(tile.state).toBe("cancelled")
        unitwind:expect(service.blocked).toBe(0)
        unitwind:expect(service.tight).toBe(0)
        unitwind:expect(service.unknown).toBe(0)
        service:Invalidate({ min = { x = 0, y = 0 }, max = { x = 20, y = 10 } })
        unitwind:expect(service.blocked).toBe(0)
    end)
    unitwind:test("Before the first collection, cell events restart it without invalidating consumers", function()
        local service = Service({})
        ---@diagnostic disable-next-line: missing-fields
        service:ActivateCell({ id = "test", isInterior = false, gridX = 0, gridY = 0 })
        unitwind:expect(#service.updates).toBe(0)
        unitwind:expect(service.generation).toBe(0)
        unitwind:expect(service.revision).toBe(0)
    end)
    unitwind:test("Change history answers overlap queries and treats lost history as overlapping", function()
        local service = Service({})
        service:Invalidate({ min = { x = 0, y = 0 }, max = { x = 1, y = 1 } })
        unitwind:expect(service:ChangedSince(1, function() return true end)).toBe(false)
        unitwind:expect(service:ChangedSince(0, function() return false end)).toBe(false)
        unitwind:expect(service:ChangedSince(0, function(bounds) return bounds.max.x == 1 end)).toBe(true)
        for _ = 1, 70 do service:Invalidate({ min = { x = 0, y = 0 }, max = { x = 1, y = 1 } }) end
        unitwind:expect(service:ChangedSince(0, function() return false end)).toBe(true)
        unitwind:expect(service:ChangedSince(service.revision - 1, function() return false end)).toBe(false)
    end)
    unitwind:test("High priority attachment work finishes before the remaining tile bake", function()
        local service, grid = Service({}, 1), Grid()
        local tile = service:RequestTile(grid, 1)
        local segment = service:RequestSegment({ x = 0, y = 0, z = 0 }, { x = 5, y = 0, z = 0 }, nil, 1)
        service:Step(); service:Step()
        unitwind:expect(segment.state).toBe("ready")
        unitwind:expect(tile.state).toBe("queued")
    end)
    unitwind:test("A retained cell without observed geometry is unavailable, not an empty clear tile", function()
        local service, grid = Service({ coverage = {} }), Grid()
        local tile = service:RequestTile(grid, 1)
        Complete(service)
        unitwind:expect(tile.state).toBe("unavailable")
        unitwind:expect(service:GetNode(grid, 1)).toBe(nil)
    end)
    unitwind:test("Geometry within the clearance margin is stored as tight, never blocked", function()
        local grid = Grid()
        local service = Service({ { bounds = { min = { x = -10, y = -3, z = 0 }, max = { x = 30, y = -3, z = 30 } },
            triangles = { { { x = -10, y = -3, z = 0 }, { x = 30, y = -3, z = 0 }, { x = 10, y = -3, z = 30 } } },
            referenceId = "ledge" } })
        service.clearanceMargin = 4
        service:RequestTile(grid, 1)
        Complete(service)
        local near, far = grid:Index(0, 0), grid:Index(0, 1)
        unitwind:expect(service:GetNode(grid, near)).toBe("tight")
        unitwind:expect(service:GetNode(grid, far)).toBe("clear")
        unitwind:expect(service:GetEdge(grid, near, gridModule.directions[1])).toBe("tight")
        local snapshot = service:GetSnapshot()
        unitwind:expect(snapshot.clearance_margin).toBe(4)
        unitwind:expect(snapshot.tight_edges > 0).toBe(true)
        unitwind:expect(snapshot.blocked_edges).toBe(0)
        unitwind:expect(#snapshot.tiles[1].tight_edges).toBe(service.tight)
        unitwind:expect(#snapshot.tiles[1].tight_nodes).toBe(3)
        local exact = Service(service.records)
        exact:RequestTile(grid, 1)
        Complete(exact)
        unitwind:expect(exact:GetNode(grid, near)).toBe("clear")
        unitwind:expect(exact:GetEdge(grid, near, gridModule.directions[1])).toBe("clear")
    end)
    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
