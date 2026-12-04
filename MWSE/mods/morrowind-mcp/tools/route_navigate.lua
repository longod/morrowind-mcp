local base = require("morrowind-mcp.core.itool")
local availability = require("morrowind-mcp.util.tes3_availability")
local jsonrpc = require("morrowind-mcp.server.jsonrpc")
local cellutil = require("morrowind-mcp.tes3.cell")

---@class MCP.Tools.RouteNavigate: MCP.ITool
---@field logger mwseLogger
local this = {}
setmetatable(this, { __index = base })

--- Serialize travel-node candidates for a failed route start.
---@param nodes MCP.PathfindingTravelNode[]?
---@return table
local function SerializeTravelNodes(nodes)
    local output = jsonrpc.array()
    for _, node in ipairs(nodes or {}) do
        local destinations = jsonrpc.array()
        for _, destination in ipairs(node.destinations) do
            table.insert(destinations, jsonrpc.object({ cell_id = destination.cellId }))
        end
        table.insert(output, jsonrpc.object({
            reference_id = node.referenceId,
            kind = node.kind,
            position = jsonrpc.object(node.position),
            destinations = destinations,
            walk_distance = node.walkDistance,
        }))
    end
    return output
end

--- Return a stable non-moving response for every failed navigation start.
---@param message string
---@param failure MCP.NavigatorStartFailure?
---@return MCP.CallToolResult
local function NavigationStartFailure(message, failure)
    return jsonrpc.CallToolResult(jsonrpc.TextContent(message), jsonrpc.object({
        navigation_id = failure and failure.navigationId or nil,
        reason = failure and failure.reason or nil,
        route_source = failure and failure.routeSource or nil,
        movement_started = false,
        search_complete = failure and failure.searchComplete,
        travel_nodes = SerializeTravelNodes(failure and failure.travelNodes or nil),
    }), true)
end

---@param params table?
---@return MCP.Tools.RouteNavigate
function this.new(params)
    local instance = base.new(params)
    setmetatable(instance, { __index = this }) ---@cast instance MCP.Tools.RouteNavigate
    instance.logger = require("morrowind-mcp.logger").Get({ moduleName = "route_navigate" })
    instance.definition = jsonrpc.Tool({
        name = "route-navigate",
        description =
        "Navigate the player character through the game world toward an intentional destination, " ..
        "such as an observed NPC, reference, location, or world-space coordinate. " ..
        "Navigation returns route node and waypoint counts; verify arrival with player, reference, or world state. " ..
        "When navigation does not start, movement_started is false and travel_nodes may contain compact reachable transitions " ..
        "with reference_id, kind, position, destination cell_id, and walk_distance; use mw-route-fetch for details. " ..
        "Use cancel_navigation to stop an active route. " ..
        "route_source defaults to pathgrid. Experimental terrain navigation supports completed neighboring exterior grids, including optionally retained inactive grids, " ..
        "plans asynchronously while required static-obstacle tiles are baked, and never falls back to pathgrid. " ..
        "A planning response has movement_started=false; poll mw-route-fetch mode=navigation using navigation_id. " ..
        "Movement begins only after the route and start attachment pass collision-mesh validation. " ..
        "Terrain arrival_radius is a horizontal goal region, default 48 game units; requested Z is not a standing height. " ..
        "The route ends at a supported collision-clear position in that region, never at the raw origin. " ..
        "Both sources prefer walk-only routes; requires_travel_activation returns candidates without activating doors. Terrain travel supports exterior-to-exterior doors only. " ..
        "search_limit means incomplete search, not proven unreachability, and never starts movement. " ..
        "action=plan (terrain only) plans the same verified route without moving and ends with status planned; " ..
        "read the route from mw-route-fetch mode=navigation. When the complete route fails, plan publishes a verified partial route if one makes progress. " ..
        "allow_partial=true (terrain navigate only) moves along that partial route and ends with status partial, never completed, without activating anything. " ..
        "It retains the existing arrival and no-progress stopping conditions; rocks, walls, or actors may stop movement.",
        inputSchema = jsonrpc.InputSchema({
            action = jsonrpc.UntitledSingleSelectEnumSchema({ "navigate", "plan", "cancel_navigation" }, "Action",
                "Navigate the player, plan a terrain route without moving, or cancel the active attempt.", "navigate"),
            position_x = jsonrpc.NumberSchema("Destination X", "Destination X coordinate in world space, in Morrowind game units."),
            position_y = jsonrpc.NumberSchema("Destination Y", "Destination Y coordinate in world space, in Morrowind game units."),
            position_z = jsonrpc.NumberSchema("Destination Z", "Destination Z coordinate in world space, in Morrowind game units."),
            cell_id = jsonrpc.StringSchema("Destination Cell", "Optional cell containing the destination.", nil, 64),
            arrival_radius = jsonrpc.NumberSchema("Arrival Radius", "Terrain-only horizontal goal radius in game units; default 48. Independent of body collision dimensions and cache profile.", 0.001, 8192),
            route_source = jsonrpc.UntitledSingleSelectEnumSchema({ "pathgrid", "terrain" }, "Route Source",
                "Walking route source. terrain is experimental, exterior-only and waits for static-obstacle validation. Ignored for cancellation.", "pathgrid"),
            allow_partial = jsonrpc.BooleanSchema("Allow Partial Route",
                "Terrain navigate only. Move along a verified partial route when the complete route fails; the attempt ends with status partial.", false),
        }, jsonrpc.array({ "action" })),
        outputSchema = jsonrpc.OutputSchema({
            status = jsonrpc.StringSchema("Status", "planning while required static-obstacle tiles are being verified; poll mw-route-fetch mode=navigation for planned, partial or other terminal states."),
            arrival_radius = jsonrpc.NumberSchema("Arrival Radius", "Effective horizontal terrain goal radius in game units."),
            navigation_id = jsonrpc.StringSchema("Navigation ID", "Identifies the latest server-wide navigation attempt; not a session ownership token."),
            route_node_count = jsonrpc.NumberSchema("Route Node Count", "Number of pathgrid nodes or terrain samples in the started route.", 1),
            waypoint_count = jsonrpc.NumberSchema("Waypoint Count", "Number of waypoints in the started route.", 1),
            route_source = jsonrpc.StringSchema("Route Source", "Selected walking route source for this navigation attempt."),
            reason = jsonrpc.StringSchema("Reason", "Why navigation did not start."),
            movement_started = jsonrpc.BooleanSchema("Movement Started", "False when no route was started."),
            search_complete = jsonrpc.BooleanSchema("Search Complete", "False when search limits leave this attempt unresolved."),
            travel_nodes = jsonrpc.JsonArraySchema(),
        }),
        annotations = jsonrpc.ToolAnnotations(nil, false, false),
    })
    return instance
end

function this:GetCapabilityConditions()
    return "A game must be active and the player must be loaded. Both sources return reachable travel-node candidates instead of moving when walking cannot reach the target. Terrain requires completed exterior grids and never falls back to pathgrid or activates doors."
end

function this:CanExecute(arguments, context)
    if arguments["action"] == "cancel_navigation" then
        if not context or not context.CancelPlayerNavigation or not context.HasActivePlayerNavigation then
            return false, availability.Unavailable(availability.reason.navigation_unavailable, {
                unavailableBecause = "Route-navigation cancellation services are unavailable in the execution context.",
                availableWhen = "The execution context provides route-navigation cancellation and active-route services.",
            })
        end
        if not context.HasActivePlayerNavigation() then
            return false, availability.Unavailable(availability.reason.no_active_navigation, {
                unavailableBecause = "No route-navigation route is active.",
                availableWhen = "A route-navigation route is active.",
            })
        end
        return true
    end
    local ok, reason = availability.IsInGame()
    if not ok then
        return false, availability.WithRelatedTools(reason, {
            { name = "mw-reference-fetch", relationship = "reports destination references in active cells." },
        })
    end
    ok, reason = availability.NotInMenuMode()
    if not ok then
        return false, availability.WithRelatedTools(reason, {
            { name = "mw-reference-fetch", relationship = "reports destination references in active cells." },
        })
    end
    if (arguments["action"] == "navigate" or arguments["action"] == "plan") and (not context or not context.NavigatePlayer) then
        return false, availability.Unavailable(availability.reason.navigation_unavailable, {
            unavailableBecause = "Route-navigation services are unavailable in the execution context.",
            availableWhen = "The execution context provides the route-navigation service.",
        })
    end
    return true
end

--- Validate coordinates only when the requested action needs a navigation destination.
---@param params MCP.CallToolRequestParams
---@return InputValidator.Result
function this:Validate(params)
    local result = base.Validate(self, params)
    if not result.valid then
        return result
    end
    local arguments = params.arguments or {}
    local action, terrain = arguments["action"] or "navigate", (arguments["route_source"] or "pathgrid") == "terrain"
    if arguments["arrival_radius"] ~= nil and (action == "cancel_navigation" or not terrain) then
        table.insert(result.errors, { path = "arrival_radius", message = "arrival_radius requires terrain navigation, not cancellation or pathgrid." })
        result.valid = false
    end
    if action == "plan" and not terrain then
        table.insert(result.errors, { path = "route_source", message = "plan requires route_source=terrain." })
        result.valid = false
    end
    -- Schema defaults are normalized before validation, so only an explicit opt-in can conflict.
    if arguments["allow_partial"] == true and (action ~= "navigate" or not terrain) then
        table.insert(result.errors, { path = "allow_partial", message = "allow_partial requires action=navigate with route_source=terrain." })
        result.valid = false
    end
    if action == "navigate" or action == "plan" then
        for _, name in ipairs({ "position_x", "position_y", "position_z" }) do
            if arguments[name] == nil then
                table.insert(result.errors, { path = name, message = "Required argument is missing for navigation." })
                result.valid = false
            end
        end
    end
    return result
end

--- Execute one route navigation action or return travel-node guidance before movement starts.
---@param arguments MCP.AnyMap
---@param context MCP.ToolExecutionContext?
---@return MCP.CallToolResult
function this:Execute(arguments, context)
    local action = arguments["action"]
    if action == "cancel_navigation" then
        if not context or not context.CancelPlayerNavigation then
            return jsonrpc.CallToolResult(jsonrpc.TextContent("Route navigation is unavailable on this server."), nil, true)
        end
        if context.CancelPlayerNavigation() then
            return jsonrpc.CallToolResult(jsonrpc.TextContent("Route navigation cancelled."), jsonrpc.object(), false)
        end
        return jsonrpc.CallToolResult(jsonrpc.TextContent("There is no active route navigation."), jsonrpc.object(), true)
    end
    if action == "navigate" or action == "plan" then
        if not context or not context.NavigatePlayer then
            return NavigationStartFailure("Route navigation is unavailable on this server.")
        end
        local position = tes3vector3.new(arguments["position_x"], arguments["position_y"], arguments["position_z"])
        local destination = cellutil.ResolveRouteLocator(arguments["cell_id"], position,
            tes3.player and tes3.player.cell or nil, arguments["route_source"])
        if not destination then
            return NavigationStartFailure("The requested destination cell could not be resolved.")
        end
        local ok, message, navigation, failure = context.NavigatePlayer(destination, arguments["route_source"], arguments["arrival_radius"],
            { planOnly = action == "plan", allowPartial = arguments["allow_partial"] == true })
        if not ok then
            return NavigationStartFailure(message or "Failed to start route navigation.", failure)
        end
        local text = action == "plan" and "Route planning started; movement will not start."
            or (navigation and navigation.status == "planning" and "Route planning started; movement has not started." or "Route navigation started.")
        return jsonrpc.CallToolResult(jsonrpc.TextContent(text), jsonrpc.object({
            navigation_id = navigation and navigation.navigationId or nil,
            status = navigation and navigation.status or nil,
            arrival_radius = navigation and navigation.arrivalRadius or nil,
            movement_started = navigation and navigation.movementStarted,
            route_node_count = navigation and navigation.routeNodeCount or nil,
            waypoint_count = navigation and navigation.waypointCount or nil,
            route_source = navigation and navigation.routeSource or nil,
        }), false)
    end
    return jsonrpc.CallToolResult(jsonrpc.TextContent("Unknown action"), nil, true)
end

return this
