local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local visualizerModule = require("morrowind-mcp.navigation.visualizer")

    unitwind:start("morrowind-mcp.navigation.visualizer")

    local displayShapes = {
        walkEnabled = "walk", waterEnabled = "water", blockedEnabled = "blocked", travelEnabled = "travel",
        nodeEnabled = "points", travelDoorEnabled = "travelDoors", terrainEnabled = "terrain",
    }

    local function NewNode()
        return {
            children = {},
            attachChild = function(self, child) table.insert(self.children, child) end,
            detachChild = function(self, child)
                for index, existing in ipairs(self.children) do
                    if existing == child then
                        table.remove(self.children, index)
                        break
                    end
                end
            end,
            detachAllChildren = function(self) self.children = {} end,
            update = function() end,
        }
    end

    local function CreateRenderFixture()
        local graph = {
            nodes = {
                [1] = { cellId = "source", position = { x = 0, y = 0, z = 0 } },
                [2] = { cellId = "source", position = { x = 100, y = 0, z = 0 } },
                [3] = { cellId = "source", position = { x = 0, y = 100, z = 0 } },
                [4] = { cellId = "source", position = { x = 100, y = 100, z = 0 } },
            },
            edges = {
                [1] = { fromId = 1, toId = 2, kind = "walk", surface = "ground" },
                [2] = { fromId = 1, toId = 3, kind = "walk", surface = "water" },
                [3] = { fromId = 1, toId = 4, kind = "walk", surface = "water", blocked = true },
            },
            nodeIdsByCellId = { source = { 1, 2, 3, 4 } },
            edgeIdByNeighborId = { [1] = { [2] = 1, [3] = 2, [4] = 3 } },
            edgeKind = { travel = "travel" },
            edgeSurface = { water = "water" },
            travelDestinationsByCellId = { source = { { doorPosition = { x = 50, y = 50, z = 0 } } } },
            FindNearestNodeByPosition = function(self) return self.nodes[1] end,
        }
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({
            cellId = "source", gridX = 0, gridY = 0, originX = 0, originY = 0, interval = 100, width = 3, height = 3,
        })
        for row = 0, 2 do
            for column = 0, 2 do
                grid:SetSample(column, row, 0, 1)
            end
        end
        local terrain = { grids = { source = grid }, activeCellIds = { source = true } }
        unitwind:mock(niNode, "new", NewNode)
        unitwind:mock(tes3, "game", { worldRoot = NewNode() })
        unitwind:mock(tes3, "getActiveCells", function() return { {} } end)
        unitwind:mock(require("morrowind-mcp.tes3.cell"), "GetIdentityKey", function() return "source" end)
        return visualizerModule.new(graph, terrain), grid
    end

    local function GetRenderedShapes(visualizer)
        local shapes = {}
        local graphRoot = visualizer.graphRoots.source
        for _, shape in ipairs(graphRoot and graphRoot.children or {}) do
            shapes[shape.name] = true
        end
        if visualizer.terrainShapes.source then
            shapes.terrain = true
        end
        return shapes
    end

    for option, shapeName in pairs(displayShapes) do
        unitwind:test("Display option " .. option .. " hides only its own geometry and restores it", function()
            local visualizer, grid = CreateRenderFixture()
            visualizer:SetDisplayOptions({ [option] = false })
            visualizer:Tick()
            local shapes = GetRenderedShapes(visualizer)
            for otherOption, otherShapeName in pairs(displayShapes) do
                local name = otherShapeName == "terrain" and "terrain" or "MorrowindMCP:Graph:source:" .. otherShapeName
                unitwind:expect(shapes[name] == true).toBe(otherOption ~= option)
            end
            visualizer:SetDisplayOptions({ [option] = true })
            visualizer:Tick()
            local name = shapeName == "terrain" and "terrain" or "MorrowindMCP:Graph:source:" .. shapeName
            unitwind:expect(GetRenderedShapes(visualizer)[name]).toBe(true)
            visualizer:Remove()
            grid:Release()
        end)
    end

    unitwind:test("All display items can be disabled and enabled after root cleanup", function()
        local visualizer, grid = CreateRenderFixture()
        visualizer:Tick()
        local worldRoot = assert(visualizer.parent)
        local options = {}
        for key in pairs(displayShapes) do
            options[key] = false
        end
        visualizer:SetDisplayOptions(options)
        visualizer:Tick()
        unitwind:expect(visualizer.root == nil).toBe(true)
        unitwind:expect(table.size(worldRoot.children)).toBe(0)
        for key in pairs(displayShapes) do
            options[key] = true
        end
        visualizer:SetDisplayOptions(options)
        visualizer:Tick()
        unitwind:expect(table.size(worldRoot.children)).toBe(1)
        unitwind:expect(table.size(GetRenderedShapes(visualizer))).toBe(7)
        visualizer:Remove()
        grid:Release()
    end)

    unitwind:test("Unchanged display options do not refresh or override debug-menu layers", function()
        local graph = {} ---@cast graph MCP.Pathfinding
        local terrain = {} ---@cast terrain MCP.TerrainGridManager
        local visualizer = visualizerModule.new(graph, terrain)
        visualizer:SetGraphEnabled(false)
        visualizer.refreshRequested = false
        visualizer.graphRefreshRequested = false
        visualizer.terrainRefreshAll = false
        visualizer:SetDisplayOptions({ walkEnabled = true, terrainEnabled = true })
        unitwind:expect(visualizer.refreshRequested).toBe(false)
        unitwind:expect(visualizer.options.graphEnabled).toBe(false)
        visualizer:SetDisplayOptions({ terrainEnabled = false })
        unitwind:expect(visualizer.options.graphEnabled).toBe(false)
        unitwind:expect(visualizer.graphRefreshRequested).toBe(false)
        unitwind:expect(visualizer.terrainRefreshAll).toBe(true)
    end)

    unitwind:test("Partial legacy options retain enabled display defaults and white terrain borders", function()
        local visualizer = visualizerModule.new({}, {}, { graphEnabled = false }) ---@diagnostic disable-line: missing-fields
        for key in pairs(displayShapes) do
            unitwind:expect(visualizer.options[key]).toBe(true)
        end
        unitwind:expect(visualizer.options.graphEnabled).toBe(false)
        unitwind:expect(visualizer.options.terrainBorderColor.r).toBe(255)
        unitwind:expect(visualizer.options.terrainBorderColor.g).toBe(255)
        unitwind:expect(visualizer.options.terrainBorderColor.b).toBe(255)
        unitwind:expect(visualizer.options.terrainBorderColor.a).toBe(255)
    end)

    unitwind:test("Layer toggles request one deferred refresh", function()
        local graph = { edges = {}, nodes = {} } ---@cast graph MCP.Pathfinding
        local terrain = { grids = {} } ---@cast terrain MCP.TerrainGridManager
        local visualizer = visualizerModule.new(graph, terrain)
        visualizer.refreshRequested = false
        visualizer.graphRefreshRequested = false
        visualizer.terrainRefreshAll = false
        visualizer:SetGraphEnabled(false)
        unitwind:expect(visualizer.options.graphEnabled).toBe(false)
        unitwind:expect(visualizer.refreshRequested).toBe(true)
        unitwind:expect(visualizer.graphRefreshRequested).toBe(true)
        unitwind:expect(visualizer.terrainRefreshAll).toBe(false)
        visualizer.refreshRequested = false
        visualizer.graphRefreshRequested = false
        visualizer:SetTerrainEnabled(false)
        unitwind:expect(visualizer.options.terrainEnabled).toBe(false)
        unitwind:expect(visualizer.refreshRequested).toBe(true)
        unitwind:expect(visualizer.graphRefreshRequested).toBe(false)
        unitwind:expect(visualizer.terrainRefreshAll).toBe(true)
    end)

    unitwind:test("Global disable requests cleanup refresh", function()
        local graph = { edges = {}, nodes = {} } ---@cast graph MCP.Pathfinding
        local terrain = { grids = {} } ---@cast terrain MCP.TerrainGridManager
        local visualizer = visualizerModule.new(graph, terrain, { enabled = true }) ---@diagnostic disable-line: missing-fields
        visualizer.refreshRequested = false
        visualizer:SetEnabled(false)
        unitwind:expect(visualizer.options.enabled).toBe(false)
        unitwind:expect(visualizer.refreshRequested).toBe(true)
    end)

    unitwind:test("Graph refresh includes cells connected to the changed cell", function()
        local graph = {
            nodes = {
                [1] = { id = 1, cellId = "source", position = { x = 0, y = 0, z = 0 } },
                [2] = { id = 2, cellId = "neighbor", position = { x = 100, y = 0, z = 0 } },
            },
            edges = {
                [10] = { id = 10, fromId = 1, toId = 2 },
            },
            nodeIdsByCellId = { source = { 1 }, neighbor = { 2 } },
            edgeIdByNeighborId = { [1] = { [2] = 10 }, [2] = { [1] = 10 } },
        } ---@cast graph MCP.Pathfinding
        local affectedCellIds = visualizerModule.GetGraphRefreshCellIds(graph, "source")

        unitwind:expect(affectedCellIds.source).toBe(true)
        unitwind:expect(affectedCellIds.neighbor).toBe(true)
        unitwind:expect(table.size(affectedCellIds)).toBe(2)
    end)

    unitwind:test("Resident inactive terrain is never sent to the mesh builder", function()
        local active, inactive = {}, {}
        local terrain = { grids = { active = active, inactive = inactive }, activeCellIds = { active = true } }
        local graph = { edges = {}, nodes = {} }
        local options = { graphEnabled = false }
        ---@cast options MCP.NavigationVisualizerOptions
        local visualizer = visualizerModule.new(graph, terrain, options)
        local root = { update = function() end, detachAllChildren = function() end, detachChild = function() end }
        unitwind:mock(visualizer, "root", root)
        unitwind:mock(visualizer, "parent", root)
        unitwind:mock(visualizer, "terrainRoot", root)
        unitwind:mock(visualizer, "vertexColor", {})
        unitwind:mock(visualizer, "stencil", {})
        unitwind:mock(visualizer, "zBuffer", { setFlag = function() end })
        local meshes = 0
        unitwind:mock(require("morrowind-mcp.navigation.visualization_mesh"), "BuildWalkableGridRibbonBatch", function(grid)
            unitwind:expect(grid).toBe(active)
            meshes = meshes + 1
            return { vertices = {}, triangles = {} }
        end)
        visualizer:Refresh()
        unitwind:expect(meshes).toBe(1)
        terrain.activeCellIds.active = nil
        visualizer:RequestRefresh("terrain", "active")
        visualizer:Refresh()
        unitwind:expect(meshes).toBe(1)
    end)

    unitwind:test("MCM obstacle display is independent, deferred and never requests baking", function()
        local visualizer, grid = CreateRenderFixture()
        local snapshots = 0
        ---@diagnostic disable-next-line: missing-fields
        visualizer.obstacleService = { GetSnapshot = function()
            snapshots = snapshots + 1
            return { tiles = { { cell_id = "source", state = "ready", unknown_count = 0,
                min = { x = 0, y = 0, z = 0 }, max = { x = 100, y = 100, z = 0 },
                blocked_edges = { { from = { x = 0, y = 0, z = 0 }, to = { x = 100, y = 0, z = 0 } } },
                blocked_nodes = { { x = 100, y = 0, z = 0 } } } } }
        end, RequestTile = function() error("Rendering must not request baking") end }
        local options = { staticObstacleEnabled = true }
        for key in pairs(displayShapes) do options[key] = false end
        visualizer:SetDisplayOptions(options)
        visualizer:Tick()
        unitwind:expect(snapshots).toBe(1)
        unitwind:expect(#visualizer.obstacleRoot.children).toBe(2)
        unitwind:expect(visualizer.options.terrainEnabled).toBe(false)
        visualizer:SetDisplayOptions({ staticObstacleEnabled = false })
        unitwind:expect(snapshots).toBe(1)
        visualizer:Tick()
        unitwind:expect(visualizer.root).toBe(nil)
        visualizer:SetDisplayOptions({ staticObstacleEnabled = true })
        visualizer:Tick()
        unitwind:expect(snapshots).toBe(2)
        unitwind:expect(#visualizer.obstacleRoot.children).toBe(2)
        visualizer:Remove()
        grid:Release()
    end)

    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
