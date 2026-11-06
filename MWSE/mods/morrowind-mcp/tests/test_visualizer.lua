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

    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
