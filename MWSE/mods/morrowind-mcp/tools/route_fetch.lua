local base = require("morrowind-mcp.core.itool")
local availability = require("morrowind-mcp.util.tes3_availability")
local jsonrpc = require("morrowind-mcp.server.jsonrpc")
local cellutil = require("morrowind-mcp.tes3.cell")

---@class MCP.Tools.RouteFetch: MCP.ITool
---@field logger mwseLogger
local this = {}
setmetatable(this, { __index = base })

--- Serialize travel-node discovery without retaining graph or MWSE userdata.
---@param nodes MCP.PathfindingTravelNode[]
---@return table
local function SerializeTravelNodes(nodes)
    local output = jsonrpc.array()
    for _, node in ipairs(nodes) do
        local destinations = jsonrpc.array()
        for _, destination in ipairs(node.destinations) do
            table.insert(destinations, jsonrpc.object({
                cell_id = destination.cellId,
                marker_position = jsonrpc.object(destination.markerPosition),
                target_relation = destination.targetRelation,
            }))
        end
        table.insert(output, jsonrpc.object({
            reference_id = node.referenceId,
            kind = node.kind,
            source_cell_id = node.sourceCellId,
            position = jsonrpc.object(node.position),
            destinations = destinations,
            walk_distance = node.walkDistance,
            route_node_count = node.routeNodeCount,
        }))
    end
    return output
end

---@param params table?
---@return MCP.Tools.RouteFetch
function this.new(params)
    local instance = base.new(params)
    setmetatable(instance, { __index = this }) ---@cast instance MCP.Tools.RouteFetch
    instance.logger = require("morrowind-mcp.logger").Get({ moduleName = "route_fetch" })
    instance.definition = jsonrpc.Tool({
        name = "route-fetch",
        description =
        "Fetch travel transitions that are reachable on foot from the player's current position, and whether an optional destination is walkable. " ..
        "Travel nodes include reference_id, kind, source_cell_id, position, destinations with cell_id and marker_position, target_relation, walk_distance, and route_node_count. " ..
        "Travel transitions currently come from doors leading to another cell. " ..
        "mode=navigation reads the latest server-wide navigation state, including terminal results, even in menu mode. " ..
        "For terrain attempts it includes route: kind complete or partial, at most 512 waypoints, stop_position, remaining_distance_xy, " ..
        "and for partial routes remaining_line_distance, verification_scope and frontier. planned and partial never mean the destination was reached. " ..
        "Terrain arrival_radius is a horizontal goal region, default 48 game units. completed also requires the actual player inside it; interaction range, height, and visibility remain caller checks. " ..
        "route_source defaults to pathgrid and selects destination and travel-node queries. Experimental terrain queries support completed neighboring exterior grids, " ..
        "return terrain-only candidates without object-obstacle checks, and never fall back to pathgrid. " ..
        "Terrain uses active grids and optionally retained inactive grids, with exterior-to-exterior doors only. " ..
        "Incomplete searches return search_complete=false and reason=search_limit, omit unknown destination_walkable, and leave unresolved target_relation unknown. " ..
        "mode=navigation reports the actual attempt regardless of route_source. This tool does not move the player.",
        inputSchema = jsonrpc.InputSchema({
            mode = jsonrpc.UntitledSingleSelectEnumSchema({ "routes", "navigation" }, "Mode", "Read reachable routes or the latest navigation state. Destination arguments apply only to routes.", "routes"),
            position_x = jsonrpc.NumberSchema("Destination X", "Optional destination X coordinate in world space, in Morrowind game units."),
            position_y = jsonrpc.NumberSchema("Destination Y", "Optional destination Y coordinate in world space, in Morrowind game units."),
            position_z = jsonrpc.NumberSchema("Destination Z", "Optional destination Z coordinate in world space, in Morrowind game units."),
            cell_id = jsonrpc.StringSchema("Destination Cell", "Optional cell containing the destination.", nil, 64),
            arrival_radius = jsonrpc.NumberSchema("Arrival Radius", "Terrain destination-only horizontal goal radius in game units; default 48. Does not request obstacle baking or guarantee clearance.", 0.001, 8192),
            route_source = jsonrpc.UntitledSingleSelectEnumSchema({ "pathgrid", "terrain" }, "Route Source",
                "Source for walking and travel-node discovery. terrain uses completed exterior grids without object-obstacle checks. Ignored in navigation mode.", "pathgrid"),
        }),
        outputSchema = jsonrpc.OutputSchema({
            navigation = jsonrpc.JsonObjectSchema(),
            destination_walkable = jsonrpc.BooleanSchema("Destination Walkable", "Whether a walking candidate is currently known from the selected source; terrain does not guarantee object-obstacle clearance."),
            arrival_radius = jsonrpc.NumberSchema("Arrival Radius", "Effective terrain destination region radius."),
            selected_goal_position = jsonrpc.JsonObjectSchema(),
            route_source = jsonrpc.StringSchema("Route Source", "Selected source for destination and travel-node discovery."),
            search_complete = jsonrpc.BooleanSchema("Search Complete", "False when search limits leave results unresolved; omitted for complete searches."),
            reason = jsonrpc.StringSchema("Reason", "search_limit, terrain_pending or terrain_unavailable when discovery is incomplete."),
            travel_nodes = jsonrpc.JsonArraySchema(),
        }),
        annotations = jsonrpc.ToolAnnotations(nil, true, false),
    })
    return instance
end

function this:GetCapabilityConditions()
    return "A game must be active and the player must be loaded. The tool only reads current route information."
end

function this:CanExecute(arguments, context)
    local ok, reason = availability.IsInGame()
    if not ok then
        return false, reason
    end
    if arguments["mode"] == "navigation" then
        if context and context.GetPlayerNavigationState then
            return true
        end
        return false, availability.Unavailable(availability.reason.navigation_unavailable, {
            unavailableBecause = "Navigation state services are unavailable.",
            availableWhen = "The server provides navigation state services.",
        })
    end
    ok, reason = availability.NotInMenuMode()
    if not ok then
        return false, reason
    end
    if not context or not context.IsDestinationWalkable or not context.FindReachableTravelNodes then
        return false, availability.Unavailable(availability.reason.navigation_unavailable, {
            unavailableBecause = "Route discovery is unavailable in this server.",
            availableWhen = "The server provides route-discovery services.",
        })
    end
    return true
end

--- Require complete destination coordinates whenever route discovery receives a destination.
---@param params MCP.CallToolRequestParams
---@return InputValidator.Result
function this:Validate(params)
    local result = base.Validate(self, params)
    if not result.valid then
        return result
    end
    local arguments = params.arguments or {}
    local hasDestination = arguments["cell_id"] ~= nil or arguments["position_x"] ~= nil or arguments["position_y"] ~= nil or arguments["position_z"] ~= nil
    if arguments["arrival_radius"] ~= nil and (not hasDestination or arguments["mode"] == "navigation"
        or (arguments["route_source"] or "pathgrid") ~= "terrain") then
        table.insert(result.errors, { path = "arrival_radius", message = "arrival_radius requires a terrain destination in routes mode." })
        result.valid = false
    end
    if hasDestination and arguments["mode"] == "navigation" then
        table.insert(result.errors, { path = "$", message = "Destination arguments are only valid in routes mode." })
        result.valid = false
        return result
    end
    if hasDestination then
        for _, name in ipairs({ "position_x", "position_y", "position_z" }) do
            if arguments[name] == nil then
                table.insert(result.errors, { path = name, message = "Required argument is missing for destination discovery." })
                result.valid = false
            end
        end
    end
    return result
end

--- Return walk-only reachability and frontier travel nodes without moving the player.
---@param arguments MCP.AnyMap
---@param context MCP.ToolExecutionContext?
---@return MCP.CallToolResult
function this:Execute(arguments, context)
    if arguments["mode"] == "navigation" then
        if not context or not context.GetPlayerNavigationState then
            return jsonrpc.CallToolResult(jsonrpc.TextContent("Navigation state services are unavailable."), nil, true)
        end
        return jsonrpc.CallToolResult(nil, jsonrpc.object({ navigation = context.GetPlayerNavigationState() }))
    end
    if not context or not context.IsDestinationWalkable or not context.FindReachableTravelNodes then
        return jsonrpc.CallToolResult(jsonrpc.TextContent("Route discovery is unavailable on this server."), nil, true)
    end
    local start = { cell = tes3.player.cell, position = tes3.player.position }
    local destination = nil
    if arguments["position_x"] ~= nil then
        destination = cellutil.ResolveRouteLocator(arguments["cell_id"],
            tes3vector3.new(arguments["position_x"], arguments["position_y"], arguments["position_z"]),
            tes3.player.cell, arguments["route_source"])
        if not destination then
            return jsonrpc.CallToolResult(jsonrpc.TextContent("The requested destination cell could not be resolved."), nil, true)
        end
    end
    local destinationWalkable = nil
    local walkMetadata
    if destination then
        destinationWalkable, walkMetadata = context.IsDestinationWalkable(start, destination, arguments["route_source"], arguments["arrival_radius"])
    end
    local nodes, metadata = context.FindReachableTravelNodes(start, destination, arguments["route_source"])
    local incomplete = (walkMetadata and walkMetadata.complete == false) or (metadata and metadata.complete == false)
    local searchComplete, reason
    if incomplete then
        searchComplete = false
        reason = walkMetadata and walkMetadata.reason or (metadata and metadata.reason)
    end
    return jsonrpc.CallToolResult(nil, jsonrpc.object({
        destination_walkable = destinationWalkable,
        arrival_radius = destination and arguments["route_source"] == "terrain" and (arguments["arrival_radius"] or 48) or nil,
        selected_goal_position = walkMetadata and walkMetadata.selectedGoalPosition or nil,
        route_source = arguments["route_source"] or "pathgrid",
        search_complete = searchComplete,
        reason = reason,
        travel_nodes = SerializeTravelNodes(nodes),
    }), false)
end

return this
