local this = {}

---@return MCP.UnitWindResult
function this.Test()
    local unitwind = require("unitwind").new({ enabled = true, highlight = false })
    unitwind.afterEach = function(self)
        self:clearSpies()
        self:clearMocks()
    end
    local navigator = require("morrowind-mcp.navigation.navigator")

    --- Build the minimal graph data used to snapshot a route.
    local function Graph(edgeKind)
        local graph = {
            edgeKind = edgeKind,
            nodes = {
                [1] = { position = { x = 0, y = 0, z = 0 } },
                [2] = { position = { x = 100, y = 0, z = 0 } },
            },
            edges = { [1] = { kind = edgeKind.walk } },
        }
        function graph:FindPath(_, _, options)
            if options and options.walkOnly and self.edges[1].kind ~= self.edgeKind.walk then
                return nil
            end
            return { nodeIds = { 1, 2 }, edgeIds = { 1 } }
        end
        function graph:FindReachableTravelNodes()
            return {
                {
                    referenceId = "door",
                    kind = "door",
                    position = { x = 100, y = 0, z = 0 },
                    destinations = {},
                    walkDistance = 100,
                    routeNodeCount = 2,
                },
            }
        end
        return graph
    end

    unitwind:start("morrowind-mcp.navigation.navigator")

    unitwind:test("Start defaults to pathgrid with a terrain manager and retains its source after cancellation", function()
        local registered = {}
        local unregistered = {}
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(event, "register", function(eventId, callback) registered[eventId] = callback end)
        unitwind:mock(event, "unregister", function(eventId, callback) unregistered[eventId] = callback end)

        local terrainManager = require("morrowind-mcp.navigation.terrain.manager").new()
        unitwind:mock(terrainManager, "FindPath", function() error("Default pathgrid navigation must not query terrain") end)
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }), terrainGridManager = terrainManager })
        local ok, _, navigation = instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })
        unitwind:expect(instance:GetState().route_source).toBe("pathgrid")
        instance:Cancel("test cancellation")
        instance:Release()
        navigation = navigation or {}

        unitwind:expect(ok).toBe(true)
        unitwind:expect(table.size(instance.waypoints)).toBe(3)
        unitwind:expect(navigation.routeNodeCount).toBe(2)
        unitwind:expect(navigation.waypointCount).toBe(3)
        unitwind:expect(navigation.routeSource).toBe("pathgrid")
        unitwind:expect(instance:GetState().status).toBe("cancelled")
        unitwind:expect(instance:GetState().route_source).toBe("pathgrid")
        unitwind:expect(registered[tes3.event.simulate] ~= nil).toBe(true)
        unitwind:expect(unregistered[tes3.event.simulate] ~= nil).toBe(true)
    end)

    unitwind:test("StartRoute copies provider-independent waypoints", function()
        local registered = {}
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(event, "register", function(eventId, callback) registered[eventId] = callback end)
        unitwind:mock(event, "unregister", function() end)
        local route = { { position = { x = 10, y = 20, z = 30 } }, { position = { x = 40, y = 50, z = 60 } } }
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        local ok, _, result = instance:StartRoute(route, 7)
        route[1].position.x = 999
        instance:Release()
        unitwind:expect(ok).toBe(true)
        ---@cast result MCP.NavigatorStartResult
        unitwind:expect(instance.waypoints[1].position.x).toBe(10)
        unitwind:expect(result.routeNodeCount).toBe(7)
        unitwind:expect(result.waypointCount).toBe(2)
    end)

    unitwind:test("Start returns requires_travel_activation without moving when only a travel route exists", function()
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        local graph = Graph({ walk = 1 })
        graph.edges[1].kind = 2
        local instance = navigator.new({ pathfinding = graph })

        local pushed = false
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() pushed = true end)
        local ok, message, _, failure = instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })
        unitwind:expect(ok).toBe(false)
        unitwind:expect(message ~= nil).toBe(true)
        ---@diagnostic disable-next-line: need-check-nil
        unitwind:expect(failure.reason).toBe("requires_travel_activation")
        ---@diagnostic disable-next-line: need-check-nil
        unitwind:expect(table.size(failure.travelNodes)).toBe(1)
        unitwind:expect(instance.isActive).toBe(false)
        unitwind:expect(pushed).toBe(false)
    end)

    unitwind:test("Start returns no_path when no graph route exists", function()
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        local graph = Graph({ walk = 1 })
        graph.FindPath = function() return nil end
        local instance = navigator.new({ pathfinding = graph })

        local ok, _, _, failure = instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })

        unitwind:expect(ok).toBe(false)
        ---@diagnostic disable-next-line: need-check-nil
        unitwind:expect(failure.reason).toBe("no_path")
        ---@diagnostic disable-next-line: need-check-nil
        unitwind:expect(table.size(failure.travelNodes)).toBe(1)
    end)

    unitwind:test("Only Escape cancels an active navigation", function()
        local registered = {}
        local keyDownFilter = nil
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(event, "register", function(eventId, callback, options)
            registered[eventId] = callback
            if eventId == tes3.event.keyDown then
                keyDownFilter = options and options.filter
            end
        end)
        unitwind:mock(event, "unregister", function() end)

        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        unitwind:expect(instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })).toBe(true)
        unitwind:expect(keyDownFilter).toBe(tes3.scanCode.escape)
        registered[tes3.event.keyDown]({ keyCode = 17 })
        unitwind:expect(instance.isActive).toBe(true)
        registered[tes3.event.keyDown]({ keyCode = tes3.scanCode.escape })
        unitwind:expect(instance.isActive).toBe(false)
        unitwind:expect(instance.result.message).toBe("Cancelled by local Escape key.")
    end)

    unitwind:test("Finish reports the terminal result to its owner once", function()
        local finished = {}
        local instance = navigator.new({
            pathfinding = Graph({ walk = 1 }),
            onFinished = function(result)
                table.insert(finished, result)
            end,
        })

        instance.isActive = true
        instance:Finish("completed", "Reached the requested destination.")
        instance:Release()

        unitwind:expect(table.size(finished)).toBe(1)
        unitwind:expect(finished[1].status).toBe("completed")
        unitwind:expect(finished[1].message).toBe("Reached the requested destination.")
    end)

    unitwind:test("StartForward failure reports one terminal failure before Start returns", function()
        local finished = {}
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local instance = navigator.new({
            pathfinding = Graph({ walk = 1 }),
            onFinished = function(result)
                table.insert(finished, result)
            end,
        })
        instance.controller.StartForward = function() return false end

        local ok, message = instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })
        instance:Release()

        unitwind:expect(ok).toBe(false)
        unitwind:expect(message).toBe("Unable to hold the configured forward action.")
        unitwind:expect(table.size(finished)).toBe(1)
        unitwind:expect(finished[1].status).toBe("failed")
        unitwind:expect(instance:GetState().reason).toBe("input_unavailable")
    end)

    unitwind:test("Navigation fails after the configured duration without sufficient movement", function()
        local registered = {}
        local released = 0
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() released = released + 1 end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function(eventId, callback) registered[eventId] = callback end)
        unitwind:mock(event, "unregister", function() end)

        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        unitwind:expect(instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } })).toBe(true)
        registered[tes3.event.simulate]({ delta = 4.99 })
        unitwind:expect(instance.isActive).toBe(true)
        registered[tes3.event.simulate]({ delta = 0.01 })
        unitwind:expect(instance.isActive).toBe(false)
        unitwind:expect(instance.result.status).toBe("failed")
        unitwind:expect(instance.result.message:find("player position", 1, true) ~= nil).toBe(true)
        unitwind:expect(instance:GetState().reason).toBe("no_progress")
        unitwind:expect(released).toBe(1)
    end)

    unitwind:test("State snapshots distinguish menu pause and retain detached terminal progress", function()
        local player = { position = { x = 10, y = 0, z = 0 } }
        unitwind:mock(tes3, "player", player)
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        unitwind:expect(instance:GetState().status).toBe("idle")
        instance.waypoints = { { position = { x = 100, y = 0, z = 20 } } }
        instance.isActive = true
        instance.stuckElapsedSeconds = 4
        unitwind:expect(instance:GetState(false).status).toBe("moving")
        local paused = instance:GetState(true)
        unitwind:expect(paused.status).toBe("paused_menu")
        unitwind:expect(paused.active).toBe(true)
        unitwind:expect(paused.remaining_distance_xy).toBe(90)
        for _, status in ipairs({ "completed", "cancelled", "failed" }) do
            instance.terminalState = nil
            instance.stuckElapsedSeconds = 4
            instance:Finish(status, "test result")
            player.position.x = 999
            local result = instance:GetState(true)
            unitwind:expect(result.status).toBe(status)
            unitwind:expect(result.stalled_seconds).toBe(4)
            result.destination_position.x = -1
            unitwind:expect(instance:GetState().destination_position.x).toBe(100)
        end
    end)

    unitwind:test("Sufficient movement resets the navigation stuck timer", function()
        local registered = {}
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function(eventId, callback) registered[eventId] = callback end)
        unitwind:mock(event, "unregister", function() end)

        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        unitwind:expect(instance:Start({ cell = player.cell, position = { x = 200, y = 0, z = 0 } })).toBe(true)
        registered[tes3.event.simulate]({ delta = 4 })
        player.position.x = 16
        registered[tes3.event.simulate]({ delta = 0.01 })
        registered[tes3.event.simulate]({ delta = 4.99 })
        unitwind:expect(instance.isActive).toBe(true)
    end)

    unitwind:test("Cross-track error and a stall's nearest collision reference are kept in the terminal state", function()
        local registered = {}
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function(eventId, callback) registered[eventId] = callback end)
        unitwind:mock(event, "unregister", function() end)
        local nearby = {
            { id = "lantern", position = { x = 100, y = 10, z = 0 }, object = { objectType = tes3.objectType.light } },
            { id = "ghost", position = { x = 80, y = 10, z = 0 }, hasNoCollision = true,
                object = { objectType = tes3.objectType.creature } },
            { id = "distant", position = { x = 900, y = 10, z = 0 }, object = { objectType = tes3.objectType.npc } } }
        unitwind:mock(tes3, "getActiveCells", function()
            return { { iterateReferences = function()
                local index = 0
                return function() index = index + 1; return nearby[index] end
            end } }
        end)
        local service = { profile = { halfWidth = 29, height = 128, groundMargin = 4 }, records = {
            { referenceId = "ground", bounds = { min = { x = -500, y = -500, z = -50 }, max = { x = 500, y = 500, z = 2 } } },
            { referenceId = "rock", bounds = { min = { x = 90, y = 0, z = 0 }, max = { x = 110, y = 60, z = 80 } } },
            { referenceId = "far", bounds = { min = { x = 400, y = 0, z = 0 }, max = { x = 420, y = 20, z = 80 } } } } }
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }), obstacleService = service })
        unitwind:expect(instance:Start({ cell = player.cell, position = { x = 200, y = 0, z = 0 } })).toBe(true)
        registered[tes3.event.simulate]({ delta = 0.01 })
        player.position = { x = 50, y = 30, z = 0 }
        registered[tes3.event.simulate]({ delta = 0.01 })
        player.position = { x = 70, y = 10, z = 0 }
        registered[tes3.event.simulate]({ delta = 0.01 })
        local moving = instance:GetState()
        unitwind:expect(moving.cross_track.samples).toBe(2)
        unitwind:expect(moving.cross_track.max).toBe(30)
        unitwind:expect(moving.cross_track.p95).toBe(30)
        registered[tes3.event.simulate]({ delta = 5 })
        local state = instance:GetState()
        unitwind:expect(state.reason).toBe("no_progress")
        unitwind:expect(state.cross_track.samples).toBe(2)
        unitwind:expect(state.stall_obstacle.reference_id).toBe("rock")
        unitwind:expect(state.stall_obstacle.distance_xy).toBe(20)
        unitwind:expect(#state.stall_obstacle.unmodeled).toBe(1)
        unitwind:expect(state.stall_obstacle.unmodeled[1].reference_id).toBe("lantern")
        unitwind:expect(state.stall_obstacle.unmodeled[1].object_type).toBe("light")
        unitwind:expect(state.stall_obstacle.unmodeled[1].center_distance_xy).toBe(30)
    end)

    local function TerrainNavigator()
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { id = "Terrain", isInterior = false, gridX = 0, gridY = 0 } }
        local stats = { starts = 0, releases = 0, unregisters = 0, searches = 0 }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() stats.unregisters = stats.unregisters + 1 end)
        local graph = Graph({ walk = 1 })
        unitwind:mock(graph, "FindPath", function() error("Terrain must not fall back to pathgrid") end)
        unitwind:mock(graph, "FindReachableTravelNodes", function() error("Terrain must not discover pathgrid travel nodes") end)
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        local path = { indices = { 1, 2 }, positions = { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 0 } },
            endpoint = { x = 200, y = 0, z = 0 }, cost = 200 }
        unitwind:mock(manager, "FindPath", function(_, _, _, options)
            stats.searches = stats.searches + 1
            unitwind:expect(options.validateObstacles).toBe(false)
            unitwind:expect(options.arrivalRadius).toBe(48)
            if stats.failure and not (stats.fullPath and options.walkOnly == false) then return "unavailable", nil, stats.failure end
            return "ready", path
        end)
        local instance = navigator.new({ pathfinding = graph, terrainGridManager = manager })
        unitwind:mock(instance.controller, "StartForward", function() stats.starts = stats.starts + 1; return true end)
        unitwind:mock(instance.controller, "Release", function() stats.releases = stats.releases + 1 end)
        unitwind:mock(instance.controller, "LookAtHorizontal", function() end)
        return instance, player, path, stats
    end

    unitwind:test("Terrain without a bake service copies supported endpoints instead of the raw requested height", function()
        local instance, player, path, stats = TerrainNavigator()
        local destination = { cell = player.cell, position = { x = 200, y = 0, z = 5 } }
        local ok, _, result = instance:Start(destination, "terrain")
        unitwind:expect(ok).toBe(true)
        ---@cast result MCP.NavigatorStartResult
        unitwind:expect(result.routeNodeCount).toBe(2)
        unitwind:expect(result.waypointCount).toBe(3)
        unitwind:expect(result.routeSource).toBe("terrain")
        unitwind:expect(instance:GetState().route_source).toBe("terrain")
        path.positions[1].x = 999
        destination.position.x = 999
        unitwind:expect(instance.waypoints[1].position.x).toBe(0)
        unitwind:expect(instance.waypoints[2].edge == nil).toBe(true)
        unitwind:expect(instance.waypoints[3].position.x).toBe(200)
        unitwind:expect(instance.waypoints[3].position.z).toBe(0)
        instance:Cancel("test cancellation")
        unitwind:expect(instance:GetState().status).toBe("cancelled")
        unitwind:expect(instance:GetState().route_source).toBe("terrain")
        unitwind:expect(stats.starts).toBe(1)
        unitwind:expect(stats.releases).toBe(1)
        unitwind:expect(stats.unregisters).toBe(2)
    end)

    unitwind:test("Terrain startup failures preserve their reason without fallback or movement", function()
        local instance, player, _, stats = TerrainNavigator()
        for _, reason in ipairs({ "terrain_pending", "terrain_unavailable", "terrain_unsupported", "no_path" }) do
            stats.failure = reason
            local ok, _, _, failure = instance:Start({ cell = player.cell, position = { x = 200, y = 0, z = 0 } }, "terrain")
            unitwind:expect(ok).toBe(false)
            ---@cast failure MCP.NavigatorStartFailure
            unitwind:expect(failure.reason).toBe(reason)
            unitwind:expect(failure.routeSource).toBe("terrain")
            unitwind:expect(table.size(failure.travelNodes)).toBe(0)
        end
        unitwind:expect(stats.searches).toBe(5)
        unitwind:expect(stats.starts + stats.releases).toBe(0)
    end)

    unitwind:test("Terrain seam duplicates do not append a duplicate final waypoint", function()
        local instance, player, path = TerrainNavigator()
        path.positions = { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 0 },
            { x = 128, y = 0, z = 0 }, { x = 256, y = 0, z = 0 } }
        path.endpoint = path.positions[#path.positions]
        local ok, _, result = instance:Start({ cell = player.cell, position = { x = 256, y = 0, z = 0 } }, "terrain")
        unitwind:expect(ok).toBe(true)
        assert(result)
        unitwind:expect(result.routeNodeCount).toBe(3)
        unitwind:expect(result.waypointCount).toBe(3)
        instance:Release()
    end)

    unitwind:test("A tolerated seam height difference never adds a vertical waypoint", function()
        local instance, player, path = TerrainNavigator()
        path.positions = { { x = 0, y = 0, z = 0 }, { x = 128, y = 0, z = 0 }, { x = 128, y = 0, z = 0.0005 } }
        path.endpoint = path.positions[#path.positions]
        path.transitions = { "walk", "walk", "seam" }
        local ok, _, result = instance:Start({ cell = player.cell, position = { x = 128, y = 0, z = 0.0005 } }, "terrain")
        unitwind:expect(ok).toBe(true)
        assert(result)
        unitwind:expect(result.routeNodeCount).toBe(2)
        unitwind:expect(result.waypointCount).toBe(2)
        unitwind:expect(instance.waypoints[2].position.z).toBe(0.0005)
        instance:Release()
    end)

    unitwind:test("Pending terrain navigation remains unresolved even with complete discovery", function()
        local instance, player, _, stats = TerrainNavigator()
        stats.failure = "terrain_pending"
        local ok, _, _, failure = instance:Start({ cell = player.cell, position = { x = 256, y = 0, z = 0 } }, "terrain")
        unitwind:expect(ok).toBe(false)
        assert(failure)
        unitwind:expect(failure.reason).toBe("terrain_pending")
        unitwind:expect(failure.searchComplete).toBe(false)
        unitwind:expect(instance:GetState().search_complete).toBe(false)
        unitwind:expect(stats.starts).toBe(0)
    end)

    unitwind:test("Proven terrain travel classification survives incomplete candidate discovery", function()
        local instance, player, _, stats = TerrainNavigator()
        stats.failure, stats.fullPath = "no_path", true
        unitwind:mock(instance.terrainGridManager, "FindReachableTravelNodes", function(_, _, _, options)
            options.budget.limited = true
            return {}, { complete = false, reason = "search_limit" }
        end)
        local ok, _, _, failure = instance:Start({ cell = player.cell, position = { x = 256, y = 0, z = 0 } }, "terrain")
        unitwind:expect(ok).toBe(false)
        assert(failure)
        unitwind:expect(failure.reason).toBe("requires_travel_activation")
        unitwind:expect(failure.searchComplete).toBe(false)
        unitwind:expect(instance:GetState().reason).toBe("requires_travel_activation")
        unitwind:expect(stats.starts).toBe(0)
    end)

    unitwind:test("Search limit never starts input and is retained as incomplete", function()
        local instance, player, _, stats = TerrainNavigator()
        stats.failure = "search_limit"
        local ok, _, _, failure = instance:Start({ cell = player.cell, position = { x = 256, y = 0, z = 0 } }, "terrain")
        unitwind:expect(ok).toBe(false)
        assert(failure)
        unitwind:expect(failure.reason).toBe("search_limit")
        unitwind:expect(failure.searchComplete).toBe(false)
        unitwind:expect(instance:GetState().search_complete).toBe(false)
        unitwind:expect(stats.searches).toBe(1)
        unitwind:expect(stats.starts).toBe(0)
    end)

    unitwind:test("Terrain uses existing no-progress stopping and horizontal completion cleanup", function()
        local instance, player, _, stats = TerrainNavigator()
        local destination = { cell = player.cell, position = { x = 200, y = 0, z = 0 } }
        unitwind:expect(instance:Start(destination, "terrain")).toBe(true)
        instance:OnSimulate({ delta = 4.99, claim = false, menuMode = false, timestamp = 0 })
        unitwind:expect(instance.isActive).toBe(true)
        instance:OnSimulate({ delta = 0.01, claim = false, menuMode = false, timestamp = 0 })
        unitwind:expect(instance:GetState().reason).toBe("no_progress")
        unitwind:expect(instance:GetState().route_source).toBe("terrain")
        unitwind:expect(stats.releases).toBe(1)
        unitwind:expect(instance:Start(destination, "terrain")).toBe(true)
        instance:OnSimulate({ delta = 0, claim = false, menuMode = false, timestamp = 0 })
        player.position.x = 128
        instance:OnSimulate({ delta = 0, claim = false, menuMode = false, timestamp = 0 })
        player.position.x = 200
        instance:OnSimulate({ delta = 0, claim = false, menuMode = false, timestamp = 0 })
        unitwind:expect(instance:GetState().status).toBe("completed")
        unitwind:expect(instance:GetState().route_source).toBe("terrain")
        unitwind:expect(stats.releases).toBe(2)
        unitwind:expect(stats.unregisters).toBe(4)
    end)

    unitwind:test("Terrain obstacle planning holds no input and can be cancelled before baking", function()
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { isInterior = false } })
        unitwind:mock(tes3, "mobilePlayer", { boundSize2D = { x = 2, y = 2 }, height = 10 })
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local service = require("morrowind-mcp.navigation.obstacles.service").new({ sourceFactory = function() return {} end })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }),
            terrainGridManager = require("morrowind-mcp.navigation.terrain.manager").new(), obstacleService = service })
        local pushes = 0
        unitwind:mock(tes3, "pushKey", function() pushes = pushes + 1 end)
        local ok, _, result = instance:Start({ position = { x = 100, y = 0, z = 0 } }, "terrain")
        assert(result)
        unitwind:expect(ok).toBe(true)
        unitwind:expect(result.status).toBe("planning")
        unitwind:expect(result.movementStarted).toBe(false)
        unitwind:expect(instance:GetState().status).toBe("planning")
        unitwind:expect(pushes).toBe(0)
        instance:Cancel("test")
        unitwind:expect(instance:GetState().status).toBe("cancelled")
        unitwind:expect(pushes).toBe(0)
    end)

    unitwind:test("A cell-source restart carries remaining planning limits rather than renewing the attempt", function()
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { isInterior = false } })
        unitwind:mock(tes3, "mobilePlayer", { boundSize2D = { x = 2, y = 2 }, height = 10 })
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local service = require("morrowind-mcp.navigation.obstacles.service").new({ sourceFactory = function() return {} end })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }),
            terrainGridManager = require("morrowind-mcp.navigation.terrain.manager").new(), obstacleService = service })
        local destination = { position = { x = 100, y = 0, z = 0 } }
        instance:Start(destination, "terrain")
        local previous = instance.obstaclePlan
        previous.started, previous.completedAt, previous.maxSeconds = 0, 10, 60
        previous.expansions, previous.searches, previous.maxSearches = 100, 2, 4
        previous.completedBakeOperations, previous.maxBakeOperations = 40, 100
        instance:StartTerrainPlan(destination)
        unitwind:expect(instance.obstaclePlan.maxSeconds).toBe(50)
        unitwind:expect(instance.obstaclePlan.maxSearches).toBe(2)
        unitwind:expect(instance.obstaclePlan.maxExpansions).toBe(199900)
        unitwind:expect(instance.obstaclePlan.maxBakeOperations).toBe(60)
        instance:Cancel("test")
    end)

    unitwind:test("The owner receives incomplete obstacle failure metadata before the finish callback", function()
        local observed, instance
        instance = navigator.new({ pathfinding = Graph({ walk = 1 }), onFinished = function()
            observed = instance:GetState()
        end })
        ---@diagnostic disable-next-line: missing-fields
        instance.obstaclePlan = { state = "failed", searchComplete = false,
            GetState = function() return { state = "failed", reason = "search_limit", search_complete = false } end }
        instance:Finish("failed", "Planning limit", "search_limit")
        unitwind:expect(observed.search_complete).toBe(false)
        unitwind:expect(observed.reason).toBe("search_limit")
        unitwind:expect(observed.movement_started).toBe(false)
    end)

    unitwind:test("Region navigation ends on supported terrain and cannot complete outside the requested radius", function()
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { isInterior = false } }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "mobilePlayer", { boundSize2D = { x = 2, y = 2 }, height = 10 })
        unitwind:mock(tes3, "menuMode", function() return false end)
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({ cellId = "exterior:test:0,0",
            gridX = 0, gridY = 0, originX = 0, originY = 0, interval = 10, width = 3, height = 1 })
        for column = 0, 2 do grid:SetSample(column, 0, 0, 1) end
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        manager:RegisterGrid(grid)
        local service = require("morrowind-mcp.navigation.obstacles.service").new({ sourceFactory = function() return {} end })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }), terrainGridManager = manager, obstacleService = service })
        unitwind:mock(instance.controller, "LookAtHorizontal", function() end)
        local tick = { delta = 0, claim = false, menuMode = false, timestamp = 0 }
        local ok = instance:Start({ position = { x = 20, y = 0, z = 100 } }, "terrain", nil, 10)
        unitwind:expect(ok).toBe(true)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if instance.obstaclePlan.state == "ready" then break end
        end
        unitwind:expect(instance.obstaclePlan.state).toBe("ready")
        unitwind:expect(instance.waypoints[#instance.waypoints].position.x).toBe(10)
        unitwind:expect(instance.waypoints[#instance.waypoints].position.z).toBe(0)
        player.position.x = 9
        instance:OnSimulate(tick)
        instance:OnSimulate(tick)
        unitwind:expect(instance.isActive).toBe(true)
        player.position.x = 10
        instance:OnSimulate(tick)
        unitwind:expect(instance:GetState().status).toBe("completed")
        unitwind:expect(instance:GetState().arrival_radius).toBe(10)
    end)
    unitwind:test("A source restart replans only after the released player comes to rest", function()
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { isInterior = false } }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "mobilePlayer", { boundSize2D = { x = 2, y = 2 }, height = 10 })
        unitwind:mock(tes3, "menuMode", function() return false end)
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({ cellId = "exterior:test:0,0",
            gridX = 0, gridY = 0, originX = 0, originY = 0, interval = 10, width = 3, height = 1 })
        for column = 0, 2 do grid:SetSample(column, 0, 0, 1) end
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        manager:RegisterGrid(grid)
        local service = require("morrowind-mcp.navigation.obstacles.service").new({ sourceFactory = function() return {} end })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }), terrainGridManager = manager, obstacleService = service })
        unitwind:mock(instance.controller, "LookAtHorizontal", function() end)
        local tick = { delta = 0, claim = false, menuMode = false, timestamp = 0 }
        unitwind:expect(instance:Start({ position = { x = 20, y = 0, z = 100 } }, "terrain", nil, 10)).toBe(true)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if instance.obstaclePlan.state == "ready" then break end
        end
        local previous = instance.obstaclePlan
        assert(previous)
        unitwind:expect(previous.state).toBe("ready")
        service:Clear()
        instance:OnSimulate(tick)
        player.position.x = 4
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstaclePlan).toBe(previous)
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstaclePlan ~= previous).toBe(true)
        unitwind:expect(instance.obstaclePlan.start.position.x).toBe(4)
        unitwind:expect(instance.obstacleRestarts).toBe(1)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if instance.obstaclePlan.state ~= "planning" then break end
        end
        unitwind:expect(instance.obstaclePlan.state).toBe("ready")
        unitwind:expect(instance:GetState().status).toBe("moving")
        instance:Cancel("test")
    end)
    unitwind:test("Being inside a large arrival region does not skip an unfinished final waypoint", function()
        local instance, player = TerrainNavigator()
        instance.arrivalRadius = 192
        instance.requestedPosition = { x = 0, y = 0, z = 100 }
        player.position.x = 100
        instance:StartRoute({ { position = { x = 0, y = 0, z = 0 } } }, 1)
        instance:OnSimulate({ delta = 0, claim = false, menuMode = false, timestamp = 0 })
        unitwind:expect(instance.isActive).toBe(true)
        player.position.x = 40
        instance:OnSimulate({ delta = 0, claim = false, menuMode = false, timestamp = 0 })
        unitwind:expect(instance:GetState().status).toBe("completed")
    end)
    local function ObstacleNavigator()
        local player = { position = { x = 0, y = 0, z = 0 }, cell = { isInterior = false } }
        local stats = { pushes = 0 }
        unitwind:mock(tes3, "player", player)
        unitwind:mock(tes3, "mobilePlayer", { boundSize2D = { x = 2, y = 2 }, height = 10 })
        unitwind:mock(tes3, "menuMode", function() return false end)
        unitwind:mock(tes3, "getInputBinding", function() return { device = 0, code = 17 } end)
        unitwind:mock(tes3, "pushKey", function() stats.pushes = stats.pushes + 1 end)
        unitwind:mock(tes3, "releaseKey", function() end)
        unitwind:mock(tes3, "rayTest", function() return nil end)
        unitwind:mock(event, "register", function() end)
        unitwind:mock(event, "unregister", function() end)
        local grid = require("morrowind-mcp.navigation.terrain.grid").new({ cellId = "exterior:test:0,0",
            gridX = 0, gridY = 0, originX = 0, originY = 0, interval = 10, width = 3, height = 1 })
        for column = 0, 2 do grid:SetSample(column, 0, 0, 1) end
        local manager = require("morrowind-mcp.navigation.terrain.manager").new()
        manager:RegisterGrid(grid)
        local service = require("morrowind-mcp.navigation.obstacles.service").new({ sourceFactory = function() return {} end })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }), terrainGridManager = manager, obstacleService = service })
        unitwind:mock(instance.controller, "LookAtHorizontal", function() end)
        return instance, player, service, stats
    end
    local tick = { delta = 0, claim = false, menuMode = false, timestamp = 0 }
    unitwind:test("Movement restarts only for scoped changes that overlap the remaining route", function()
        local instance, player, service = ObstacleNavigator()
        unitwind:expect(instance:Start({ position = { x = 20, y = 0, z = 100 } }, "terrain", nil, 10)).toBe(true)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if instance.obstaclePlan.state == "ready" then break end
        end
        local previous = instance.obstaclePlan
        assert(previous)
        unitwind:expect(previous.state).toBe("ready")
        service:Invalidate({ min = { x = 500, y = 500 }, max = { x = 600, y = 600 } })
        instance:OnSimulate(tick)
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstaclePlan).toBe(previous)
        unitwind:expect(instance.obstacleRestarts).toBe(nil)
        unitwind:expect(instance:GetState().status).toBe("moving")
        player.position.x = 2
        service:Invalidate({ min = { x = 6, y = -1 }, max = { x = 7, y = 1 } })
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstacleRestarts).toBe(1)
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstaclePlan ~= previous).toBe(true)
        unitwind:expect(instance.obstaclePlan.start.position.x).toBe(2)
        instance:Cancel("test")
    end)
    unitwind:test("A finished plan waits for queued source changes and replans when one overlaps it", function()
        local instance, _, service, stats = ObstacleNavigator()
        unitwind:expect(instance:Start({ position = { x = 20, y = 0, z = 0 } }, "terrain", nil, 10)).toBe(true)
        instance.obstaclePlan:Cancel()
        local path = { positions = { { x = 0, y = 0, z = 0 }, { x = 10, y = 0, z = 0 } }, endpoint = { x = 10, y = 0, z = 0 } }
        local fake = { state = "planning", generation = service.generation, start = { position = { x = 0, y = 0, z = 0 } },
            destination = { position = { x = 20, y = 0, z = 0 } }, started = 0, completedAt = 1, maxSeconds = 60,
            clock = function() return 1 end, maxExpansions = 100, expansions = 0, maxSearches = 8, searches = 1,
            maxBakeOperations = 1000, completedBakeOperations = 0, Cancel = function() end,
            Step = function(plan) plan.state, plan.path = "ready", path end,
            GetState = function(plan) return { state = plan.state } end }
        instance.obstaclePlan = fake
        ---@diagnostic disable-next-line: missing-fields
        service.updates[1] = { apply = function() end }
        instance:OnSimulate(tick)
        unitwind:expect(fake.state).toBe("ready")
        unitwind:expect(instance:GetState().status).toBe("planning")
        unitwind:expect(#instance.waypoints).toBe(0)
        service.updates = {}
        service:Invalidate({ min = { x = 4, y = -1 }, max = { x = 6, y = 1 } })
        instance:OnSimulate(tick)
        unitwind:expect(instance.obstacleRestarts).toBe(1)
        unitwind:expect(instance.obstaclePlan ~= fake).toBe(true)
        unitwind:expect(instance.obstaclePlan.maxSearches).toBe(7)
        unitwind:expect(stats.pushes).toBe(0)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if not instance.planPending then break end
        end
        unitwind:expect(instance:GetState().status).toBe("moving")
        unitwind:expect(stats.pushes > 0).toBe(true)
        instance:Cancel("test")
    end)
    unitwind:test("A cross-track p95 beyond the histogram is reported as saturated", function()
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        instance.crossTrack = { count = 10, max = 500, bins = { [255] = 10 } }
        local summary = instance:GetState().cross_track
        unitwind:expect(summary.p95).toBe(500)
        unitwind:expect(summary.p95_saturated).toBe(true)
        instance.crossTrack = { count = 20, max = 500, bins = { [3] = 19, [255] = 1 } }
        summary = instance:GetState().cross_track
        unitwind:expect(summary.p95).toBe(4)
        unitwind:expect(summary.p95_saturated).toBe(nil)
    end)
    unitwind:test("A plan-only terrain attempt publishes its route and ends as planned without input", function()
        local instance, _, service, stats = ObstacleNavigator()
        unitwind:expect(instance:Start({ position = { x = 20, y = 0, z = 100 } }, "terrain", nil, 10, { planOnly = true })).toBe(true)
        unitwind:expect(instance:GetState().plan_only).toBe(true)
        for _ = 1, 100 do
            service:Step(); instance:OnSimulate(tick)
            if not instance.isActive then break end
        end
        local state = instance:GetState()
        unitwind:expect(state.status).toBe("planned")
        unitwind:expect(state.movement_started).toBe(false)
        unitwind:expect(state.route.kind).toBe("complete")
        unitwind:expect(state.route.stop_position.x).toBe(10)
        unitwind:expect(stats.pushes).toBe(0)
    end)
    unitwind:test("A partial route ends as partial, never completed, without the arrival-radius gate", function()
        local instance, player, service = ObstacleNavigator()
        unitwind:expect(instance:Start({ position = { x = 500, y = 0, z = 0 } }, "terrain", nil, 10, { allowPartial = true })).toBe(true)
        instance.obstaclePlan:Cancel()
        local partial = { positions = { { x = 0, y = 0, z = 0 }, { x = 20, y = 0, z = 0 } }, reason = "support_scope_exhausted",
            remainingLineDistance = 480, scope = { "land_line" }, frontier = { reason = "support_scope_exhausted" } }
        ---@diagnostic disable-next-line: missing-fields
        instance.obstaclePlan = { state = "planning", reason = "support_scope_exhausted", searchComplete = false, partial = partial,
            generation = service.generation, start = { position = { x = 0, y = 0, z = 0 } },
            destination = { position = { x = 500, y = 0, z = 0 } }, Cancel = function() end,
            Step = function(plan) plan.state = "failed" end, GetState = function(plan) return { state = plan.state } end }
        instance:OnSimulate(tick)
        local moving = instance:GetState()
        unitwind:expect(moving.status).toBe("moving")
        unitwind:expect(moving.movement_started).toBe(true)
        unitwind:expect(moving.route.kind).toBe("partial")
        unitwind:expect(moving.route.remaining_line_distance).toBe(480)
        instance:OnSimulate(tick)
        player.position.x = 20
        instance:OnSimulate(tick)
        local final = instance:GetState()
        unitwind:expect(final.status).toBe("partial")
        unitwind:expect(final.reason).toBe("support_scope_exhausted")
        unitwind:expect(final.route.kind).toBe("partial")
        unitwind:expect(instance.isActive).toBe(false)
    end)
    unitwind:test("Plan and partial options are rejected outside terrain obstacle planning", function()
        unitwind:mock(tes3, "player", { position = { x = 0, y = 0, z = 0 }, cell = { id = "Test", isInterior = true } })
        local instance = navigator.new({ pathfinding = Graph({ walk = 1 }) })
        for _, options in ipairs({ { planOnly = true }, { allowPartial = true } }) do
            local ok, _, _, failure = instance:Start({ cell = tes3.player.cell, position = { x = 200, y = 0, z = 0 } },
                "pathgrid", nil, nil, options)
            assert(failure)
            unitwind:expect(ok).toBe(false)
            unitwind:expect(failure.reason).toBe("plan_unsupported")
            unitwind:expect(instance.isActive).toBe(false)
        end
    end)
    local testsPassed = unitwind.testsPassed
    local testsFailed = unitwind.testsFailed
    unitwind:finish()
    return { testsPassed = testsPassed, testsFailed = testsFailed }
end

return this
