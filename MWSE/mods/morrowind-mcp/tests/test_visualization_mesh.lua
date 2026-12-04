local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    local visualizationMesh = require("morrowind-mcp.navigation.visualization_mesh")

    unitwind:start("morrowind-mcp.navigation.visualization_mesh")

    unitwind:test("BuildRibbonBatch generates an offset two-triangle ribbon", function()
        local color = { r = 10, g = 20, b = 30, a = 255 }
        local mesh = visualizationMesh.BuildRibbonBatch({
            { from = { x = 0, y = 0, z = 4 }, to = { x = 10, y = 0, z = 8 }, color = color },
        }, 4, 2)

        unitwind:expect(table.size(mesh.vertices)).toBe(4)
        unitwind:expect(table.size(mesh.colors)).toBe(4)
        unitwind:expect(table.size(mesh.triangles)).toBe(2)
        unitwind:expect(mesh.vertices[1].x).toBe(0)
        unitwind:expect(mesh.vertices[1].y).toBe(2)
        unitwind:expect(mesh.vertices[1].z).toBe(6)
        unitwind:expect(mesh.vertices[3].x).toBe(10)
        unitwind:expect(mesh.vertices[3].y).toBe(-2)
        unitwind:expect(mesh.vertices[3].z).toBe(10)
        unitwind:expect(mesh.triangles[1][1]).toBe(0)
        unitwind:expect(mesh.triangles[2][3]).toBe(3)
    end)

    unitwind:test("BuildRibbonBatch skips zero-length edges", function()
        local mesh = visualizationMesh.BuildRibbonBatch({
            { from = { x = 1, y = 1, z = 1 }, to = { x = 1, y = 1, z = 1 }, color = { r = 1, g = 2, b = 3, a = 255 } },
        }, 8)

        unitwind:expect(table.size(mesh.vertices)).toBe(0)
        unitwind:expect(table.size(mesh.triangles)).toBe(0)
    end)

    unitwind:test("BuildWalkableGridRibbonBatch emits each walkable cardinal edge once", function()
        local grid = {
            width = 2,
            height = 2,
            interval = 100,
            Index = function(_, column, row)
                if column < 0 or row < 0 or column >= 2 or row >= 2 then
                    return nil
                end
                return row * 2 + column + 1
            end,
            IsWalkable = function(_, index)
                return index ~= 4
            end,
            WorldPosition = function(_, index)
                local column = (index - 1) % 2
                local row = math.floor((index - 1) / 2)
                return { x = column * 100, y = row * 100, z = 10 }
            end,
        }
        local mesh = visualizationMesh.BuildWalkableGridRibbonBatch(grid, { r = 1, g = 2, b = 3, a = 255 }, 5)

        unitwind:expect(table.size(mesh.vertices)).toBe(8)
        unitwind:expect(table.size(mesh.triangles)).toBe(4)
        unitwind:expect(mesh.vertices[1].z).toBe(15)
    end)

    unitwind:test("BuildWalkableGridRibbonBatch colors only perimeter edges in both directions", function()
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({
            cellId = "exterior:0:0", gridX = 0, gridY = 0,
            originX = 0, originY = 0, width = 4, height = 3, interval = 100,
        })
        for row = 0, grid.height - 1 do
            for column = 0, grid.width - 1 do
                grid:SetSample(column, row, 10, 1)
            end
        end
        local interiorColor = { r = 72, g = 255, b = 128, a = 255 }
        local borderColor = { r = 255, g = 255, b = 255, a = 255 }
        local mesh = visualizationMesh.BuildWalkableGridRibbonBatch(grid, interiorColor, 5, 4, borderColor)
        local borderCount, interiorCount = 0, 0
        unitwind:expect(table.size(mesh.triangles)).toBe(34)
        for triangleIndex = 1, table.size(mesh.triangles), 2 do
            local first = mesh.triangles[triangleIndex]
            local second = mesh.triangles[triangleIndex + 1]
            local fromLeft = mesh.vertices[first[1] + 1]
            local fromRight = mesh.vertices[first[2] + 1]
            local toRight = mesh.vertices[first[3] + 1]
            local toLeft = mesh.vertices[second[3] + 1]
            local fromX, fromY = (fromLeft.x + fromRight.x) / 2, (fromLeft.y + fromRight.y) / 2
            local toX, toY = (toLeft.x + toRight.x) / 2, (toLeft.y + toRight.y) / 2
            local isBorder = (fromY == toY and (fromY == 0 or fromY == 200))
                or (fromX == toX and (fromX == 0 or fromX == 300))
            local expectedColor = isBorder and borderColor or interiorColor
            if isBorder then
                borderCount = borderCount + 1
            else
                interiorCount = interiorCount + 1
            end
            for _, triangle in ipairs({ first, second }) do
                for _, vertexIndex in ipairs(triangle) do
                    unitwind:expect(mesh.colors[vertexIndex + 1]).toBe(expectedColor)
                    unitwind:expect(mesh.vertices[vertexIndex + 1].z).toBe(15)
                end
            end
        end
        unitwind:expect(borderCount).toBe(10)
        unitwind:expect(interiorCount).toBe(7)
        grid:Release()
    end)

    unitwind:test("IndexSharedVertices preserves triangles while reusing matching vertices", function()
        local mesh = visualizationMesh.IndexSharedVertices({
            vertices = {
                { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 },
                { x = 0, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = -1, y = 0, z = 0 },
            },
            colors = {
                { r = 1, g = 2, b = 3, a = 255 }, { r = 1, g = 2, b = 3, a = 255 }, { r = 1, g = 2, b = 3, a = 255 },
                { r = 1, g = 2, b = 3, a = 255 }, { r = 1, g = 2, b = 3, a = 255 }, { r = 1, g = 2, b = 3, a = 255 },
            },
            triangles = { { 0, 1, 2 }, { 3, 4, 5 } }, ---@diagnostic disable-line: missing-fields
        })
        unitwind:expect(table.size(mesh.vertices)).toBe(4)
        unitwind:expect(table.size(mesh.triangles)).toBe(2)
        unitwind:expect(mesh.triangles[2][1]).toBe(0)
        unitwind:expect(mesh.triangles[2][2]).toBe(2)
    end)

    unitwind:test("BuildPointQuadBatch batches one horizontal quad per point", function()
        local mesh = visualizationMesh.BuildPointQuadBatch({ { x = 10, y = 20, z = 30 } }, { r = 1, g = 2, b = 3, a = 255 }, 8, 4)

        unitwind:expect(table.size(mesh.vertices)).toBe(4)
        unitwind:expect(table.size(mesh.triangles)).toBe(2)
        unitwind:expect(mesh.vertices[1].x).toBe(6)
        unitwind:expect(mesh.vertices[3].y).toBe(24)
        unitwind:expect(mesh.vertices[1].z).toBe(34)
    end)

    unitwind:test("BuildObstacleMeshes draws tight LAND and support edges orange", function()
        local origin, east = { x = 0, y = 0, z = 0 }, { x = 100, y = 0, z = 0 }
        ---@diagnostic disable-next-line: missing-fields
        local meshes = visualizationMesh.BuildObstacleMeshes({ tiles = { { cell_id = "source", state = "ready",
            unknown_count = 0, min = origin, max = { x = 100, y = 100, z = 0 }, blocked_edges = {}, blocked_nodes = {},
            tight_edges = { { from = origin, to = east } } } },
            ---@diagnostic disable-next-line: missing-fields
            supports = { samples = {}, path = {}, edges = { { from = origin, to = east, tight = true },
                { from = origin, to = { x = 0, y = 100, z = 0 } } } } }, { source = true }, 4, 0)
        local function Orange(color) return color.r == 255 and color.g == 144 and color.b == 32 end
        -- Four tile-border ribbons precede the tight ribbon.
        unitwind:expect(#meshes.edges.colors).toBe(20)
        unitwind:expect(Orange(meshes.edges.colors[1])).toBe(false)
        unitwind:expect(Orange(meshes.edges.colors[17])).toBe(true)
        unitwind:expect(Orange(meshes.support_edges.colors[1])).toBe(true)
        unitwind:expect(Orange(meshes.support_edges.colors[5])).toBe(false)
    end)

    local testsPassed, testsFailed = unitwind.testsPassed, unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
