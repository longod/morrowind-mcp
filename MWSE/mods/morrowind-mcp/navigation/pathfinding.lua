local cellutil = require("morrowind-mcp.tes3.cell")
local budgets = require("morrowind-mcp.navigation.search_budget")

---@class MCP.PathfindingLocator
---@field cell tes3cell?
---@field marker tes3reference?
---@field position tes3vector3|MCP.PathfindingPosition?

---@class MCP.PathfindingPosition
---@field x number
---@field y number
---@field z number

---@class MCP.PathfindingNode
---@field id integer
---@field cellId MCP.CellIdentityKey
---@field position MCP.PathfindingPosition

---@class MCP.PathfindingEdge
---@field id integer
---@field fromId integer
---@field toId integer
---@field kind MCP.PathfindingEdgeKind
---@field horizontalDistance number
---@field verticalDistance number
---@field surface MCP.PathfindingEdgeSurface
---@field blocked boolean
---@field sourceCellId MCP.CellIdentityKey?
---@field destinationCellId MCP.CellIdentityKey?
---@field referenceId string?
---@field referenceKind "door"?
---@field doorPosition MCP.PathfindingPosition?
---@field markerPosition MCP.PathfindingPosition?
---@field directed boolean?

---@class MCP.PathfindingTravelDestination
---@field sourceCellId MCP.CellIdentityKey
---@field destinationCellId MCP.CellIdentityKey
---@field destinationCellName string
---@field referenceId string
---@field kind "door"
---@field doorPosition MCP.PathfindingPosition
---@field markerPosition MCP.PathfindingPosition
---@field sourceIsInterior boolean
---@field destinationIsInterior boolean

---@class MCP.PathfindingTravelNodeDestination
---@field cellId string
---@field markerPosition MCP.PathfindingPosition
---@field targetRelation "known_route"|"no_known_route"|"unknown"?

---@class MCP.PathfindingTravelNode
---@field referenceId string
---@field kind "door"
---@field sourceCellId MCP.CellIdentityKey
---@field position MCP.PathfindingPosition
---@field destinations MCP.PathfindingTravelNodeDestination[]
---@field walkDistance number
---@field routeNodeCount integer

---@class MCP.PathfindingCell
---@field id MCP.CellIdentityKey
---@field isInterior boolean
---@field gridX integer?
---@field gridY integer?
---@field waterLevel number?
---@field borderNodeIds MCP.PathfindingBorderNodeIds
---@field unresolvedConnectionCount integer
---@field ambiguousConnectionCount integer

---@class MCP.PathfindingBorderNodeIds
---@field west MCP.PathfindingNodeIds
---@field east MCP.PathfindingNodeIds
---@field south MCP.PathfindingNodeIds
---@field north MCP.PathfindingNodeIds

---@class MCP.PathfindingParams
---@field searchLimits MCP.SearchLimits?
---@field clock (fun(): number)?
---@field exteriorCellSize number?
---@field stitchBorderMargin number?
---@field stitchMaxHorizontalDistance number?
---@field stitchMaxVerticalDistance number?
---@field pathgridPollInterval number?
---@field pathgridPollDeadline number?
---@field onChanged fun(layer: "graph", cellId: MCP.CellIdentityKey?)?

---@class MCP.PathfindingNearestWeights
---@field horizontal number?
---@field vertical number?

---@class MCP.PathfindingOptions
---@field budget MCP.SearchBudget?
---@field nearestWeights MCP.PathfindingNearestWeights?
---@field horizontalWeight number?
---@field verticalWeight number?
---@field waterWeight number?
---@field waterWalking boolean?
---@field waterWalkingWeight number?
---@field useHeuristic boolean?
---@field walkOnly boolean?

---@class MCP.PathfindingOpenEntry
---@field nodeId integer
---@field score number

---@class MCP.PathfindingPreviousEntry
---@field nodeId integer
---@field edgeId integer

---@class MCP.PathfindingResult
---@field nodeIds integer[]
---@field edgeIds integer[]
---@field cost number

---@alias MCP.PathfindingNodeIds integer[]
---@alias MCP.PathfindingNodes table<integer, MCP.PathfindingNode>
---@alias MCP.PathfindingEdges table<integer, MCP.PathfindingEdge>
---@alias MCP.PathfindingAdjacency table<integer, table<integer, integer>>
---@alias MCP.PathfindingGridCellIds table<integer, table<integer, MCP.CellIdentityKey>>
---@alias MCP.PathfindingCosts table<integer, number>
---@alias MCP.PathfindingPrevious table<integer, MCP.PathfindingPreviousEntry>
---@alias MCP.PathfindingClosed table<integer, boolean>
---@alias MCP.PathfindingTravelDestinationsByCellId table<MCP.CellIdentityKey, MCP.PathfindingTravelDestination[]>

---@class MCP.PathfindingPoll
---@field cellHandle mwseSafeObjectHandle
---@field timer mwseTimer?
---@field startTiming number

---@class MCP.Pathfinding
---@field searchLimits MCP.SearchLimits?
---@field clock (fun(): number)?
---@field logger mwseLogger
---@field cells table<MCP.CellIdentityKey, MCP.PathfindingCell>
---@field gridCellIdByPosition MCP.PathfindingGridCellIds
---@field nodes MCP.PathfindingNodes
---@field nodeIdsByCellId table<MCP.CellIdentityKey, MCP.PathfindingNodeIds>
---@field edges MCP.PathfindingEdges
---@field edgeIdByNeighborId MCP.PathfindingAdjacency
---@field travelDestinationsByCellId MCP.PathfindingTravelDestinationsByCellId
---@field sourceCellIdsByDestinationCellId table<MCP.CellIdentityKey, table<MCP.CellIdentityKey, boolean>>
---@field travelEdgeCount integer
---@field nextNodeId integer
---@field nextEdgeId integer
---@field exteriorCellSize number
---@field stitchBorderMargin number
---@field stitchMaxHorizontalDistance number
---@field stitchMaxVerticalDistance number
---@field pathgridPollInterval number
---@field pathgridPollDeadline number
---@field pendingPathgridPolls table<MCP.CellIdentityKey, MCP.PathfindingPoll>
---@field cellActivatedCallback fun(e: cellActivatedEventData)?
---@field cellDeactivatedCallback fun(e: cellDeactivatedEventData)?
---@field loadedCallback fun(e: loadedEventData)?
---@field onChanged fun(layer: "graph", cellId: MCP.CellIdentityKey?)?
local this = {}

local exteriorCellSize = cellutil.exteriorCellSize

---@enum MCP.PathfindingEdgeKind
local edgeKind = {
    walk = 1,
    travel = 2,
}

---@enum MCP.PathfindingEdgeSurface
local edgeSurface = {
    unknown = 1,
    water = 2,
}

--- Copy a vector because pathfinding snapshots must not retain MWSE userdata.
---@param position tes3vector3|MCP.PathfindingPosition
---@return MCP.PathfindingPosition
local function CopyPosition(position)
    return { x = position.x, y = position.y, z = position.z }
end

---@alias MCP.PathfindingNodeIdsByZ table<number, integer[]>
---@alias MCP.PathfindingNodeIdsByY table<number, MCP.PathfindingNodeIdsByZ>
---@alias MCP.PathfindingNodeIdsByX table<number, MCP.PathfindingNodeIdsByY>

---@param nodeIdsByPosition MCP.PathfindingNodeIdsByX
---@param position tes3vector3|MCP.PathfindingPosition
---@param nodeId integer
local function IndexNodePosition(nodeIdsByPosition, position, nodeId)
    nodeIdsByPosition[position.x] = nodeIdsByPosition[position.x] or {}
    local nodeIdsByY = nodeIdsByPosition[position.x]
    nodeIdsByY[position.y] = nodeIdsByY[position.y] or {}
    local nodeIdsByZ = nodeIdsByY[position.y]
    nodeIdsByZ[position.z] = nodeIdsByZ[position.z] or {}
    table.insert(nodeIdsByZ[position.z], nodeId)
end

---@param nodeIdsByPosition MCP.PathfindingNodeIdsByX
---@param position tes3vector3|MCP.PathfindingPosition
---@return integer?
---@return boolean ambiguous
local function ResolveNodePosition(nodeIdsByPosition, position)
    local nodeIdsByY = nodeIdsByPosition[position.x]
    local nodeIdsByZ = nodeIdsByY and nodeIdsByY[position.y] or nil
    local nodeIds = nodeIdsByZ and nodeIdsByZ[position.z] or nil
    if not nodeIds then
        return nil, false
    end
    if table.size(nodeIds) ~= 1 then
        return nil, true
    end
    return nodeIds[1], false
end

--- Return horizontal and vertical components of the distance between positions.
---@param first MCP.PathfindingPosition
---@param second MCP.PathfindingPosition
---@return number horizontalDistance
---@return number verticalDistance
local function Distances(first, second)
    local dx = first.x - second.x
    local dy = first.y - second.y
    return math.sqrt(dx * dx + dy * dy), math.abs(first.z - second.z)
end

--- Return a locator position from its direct position or marker position.
---@param locator MCP.PathfindingLocator
---@return (tes3vector3|MCP.PathfindingPosition)?
local function LocatorPosition(locator)
    if locator.position then
        return locator.position
    end
    if locator.marker then
        return locator.marker.position
    end
    return nil
end

--- Initialize an independent graph that only contains Lua snapshots.
---@param params MCP.PathfindingParams?
---@return MCP.Pathfinding
function this.new(params)
    ---@type MCP.Pathfinding
    local instance = {
        cells = {},
        gridCellIdByPosition = {},
        nodes = {},
        nodeIdsByCellId = {},
        edges = {},
        edgeIdByNeighborId = {},
        travelDestinationsByCellId = {},
        sourceCellIdsByDestinationCellId = {},
        travelEdgeCount = 0,
        nextNodeId = 1,
        nextEdgeId = 1,
        exteriorCellSize = exteriorCellSize,
        stitchBorderMargin = 256,
        stitchMaxHorizontalDistance = 512,
        stitchMaxVerticalDistance = 256,
        pathgridPollInterval = 0.1,
        pathgridPollDeadline = 5,
        pendingPathgridPolls = {},
        onChanged = params and params.onChanged or nil,
        cellActivatedCallback = nil,
        cellDeactivatedCallback = nil,
        loadedCallback = nil,
        logger = require("morrowind-mcp.logger").Get({ moduleName = "pathfinding" }),
        searchLimits = params and params.searchLimits,
        clock = params and params.clock,
    }
    if params then
        -- Only configuration fields may override graph defaults.
        instance.exteriorCellSize = params.exteriorCellSize or instance.exteriorCellSize
        instance.stitchBorderMargin = params.stitchBorderMargin or instance.stitchBorderMargin
        instance.stitchMaxHorizontalDistance = params.stitchMaxHorizontalDistance or instance.stitchMaxHorizontalDistance
        instance.stitchMaxVerticalDistance = params.stitchMaxVerticalDistance or instance.stitchMaxVerticalDistance
        instance.pathgridPollInterval = params.pathgridPollInterval or instance.pathgridPollInterval
        instance.pathgridPollDeadline = params.pathgridPollDeadline or instance.pathgridPollDeadline
    end
    setmetatable(instance, { __index = this })
    return instance
end

--- Remove an edge from the graph and its directed adjacency entry.
---@param edgeId integer
function this:RemoveEdge(edgeId)
    local edge = self.edges[edgeId]
    if not edge then
        return
    end
    self.edges[edgeId] = nil
    if self.edgeIdByNeighborId[edge.fromId] and self.edgeIdByNeighborId[edge.fromId][edge.toId] == edgeId then
        self.edgeIdByNeighborId[edge.fromId][edge.toId] = nil
    end
    if not edge.directed and self.edgeIdByNeighborId[edge.toId] and self.edgeIdByNeighborId[edge.toId][edge.fromId] == edgeId then
        self.edgeIdByNeighborId[edge.toId][edge.fromId] = nil
    end
    if edge.kind == edgeKind.travel then
        self.travelEdgeCount = self.travelEdgeCount - 1
    end
end

--- Connect two nodes with a directed edge. Travel destinations must remain
--- one-way because a paired return door is not guaranteed to exist.
---@param fromId integer
---@param toId integer
---@param kind MCP.PathfindingEdgeKind
---@param horizontalDistance number
---@param verticalDistance number
---@param metadata MCP.PathfindingTravelDestination?
---@return MCP.PathfindingEdge?
function this:ConnectDirected(fromId, toId, kind, horizontalDistance, verticalDistance, metadata)
    if not self.nodes[fromId] or not self.nodes[toId] or fromId == toId then
        return nil
    end
    local existingEdgeId = self.edgeIdByNeighborId[fromId] and self.edgeIdByNeighborId[fromId][toId]
    if existingEdgeId then
        self:RemoveEdge(existingEdgeId)
    end
    local edgeId = self.nextEdgeId
    self.nextEdgeId = self.nextEdgeId + 1
    local edge = {
        id = edgeId,
        fromId = fromId,
        toId = toId,
        kind = kind,
        horizontalDistance = horizontalDistance,
        verticalDistance = verticalDistance,
        surface = edgeSurface.unknown,
        blocked = false,
        directed = true,
    }
    if metadata then
        edge.sourceCellId = metadata.sourceCellId
        edge.destinationCellId = metadata.destinationCellId
        edge.referenceId = metadata.referenceId
        edge.referenceKind = metadata.kind
        edge.doorPosition = metadata.doorPosition
        edge.markerPosition = metadata.markerPosition
    end
    self.edges[edgeId] = edge
    self.edgeIdByNeighborId[fromId] = self.edgeIdByNeighborId[fromId] or {}
    self.edgeIdByNeighborId[fromId][toId] = edgeId
    if kind == edgeKind.travel then
        self.travelEdgeCount = self.travelEdgeCount + 1
    end
    return edge
end

--- Connect two nodes with one undirected walking edge, replacing an existing match.
---@param fromId integer
---@param toId integer
---@return MCP.PathfindingEdge?
function this:ConnectUndirected(fromId, toId)
    local from = self.nodes[fromId]
    local to = self.nodes[toId]
    if not from or not to or fromId == toId then
        return nil
    end

    local horizontalDistance, verticalDistance = Distances(from.position, to.position)
    local existingEdgeId = self.edgeIdByNeighborId[fromId] and self.edgeIdByNeighborId[fromId][toId]
    if existingEdgeId then
        self:RemoveEdge(existingEdgeId)
    end
    local edgeId = self.nextEdgeId
    self.nextEdgeId = self.nextEdgeId + 1
    local edge = {
        id = edgeId,
        fromId = fromId,
        toId = toId,
        kind = edgeKind.walk,
        horizontalDistance = horizontalDistance,
        verticalDistance = verticalDistance,
        surface = edgeSurface.unknown,
        blocked = false,
        directed = false,
    }
    self.edges[edgeId] = edge
    self.edgeIdByNeighborId[fromId] = self.edgeIdByNeighborId[fromId] or {}
    self.edgeIdByNeighborId[toId] = self.edgeIdByNeighborId[toId] or {}
    self.edgeIdByNeighborId[fromId][toId] = edgeId
    self.edgeIdByNeighborId[toId][fromId] = edgeId
    return edge
end

--- Find a nearest node from a copied position in a known snapshotted cell.
---@param cellId MCP.CellIdentityKey
---@param position MCP.PathfindingPosition
---@return MCP.PathfindingNode?
function this:FindNearestNodeByPosition(cellId, position, budget)
    local nearestNode = nil
    local nearestScore = nil
    for _, nodeId in ipairs(self.nodeIdsByCellId[cellId] or {}) do
        if budget and not budget:Work() then return nil end
        local node = self.nodes[nodeId]
        local dx = node.position.x - position.x
        local dy = node.position.y - position.y
        local dz = node.position.z - position.z
        local score = dx * dx + dy * dy + dz * dz
        if not nearestScore or score < nearestScore then
            nearestNode = node
            nearestScore = score
        end
    end
    return nearestNode
end

--- Replace active-cell teleport door snapshots without retaining MWSE userdata.
---@param cell tes3cell
function this:CollectTravelDestinations(cell)
    local cellId = cellutil.GetIdentityKey(cell)
    if not cellId then
        return
    end
    self:RemoveTravelDestinationSource(cellId)
    local destinations = {}
    local doorCount = 0
    local grid = cell.isInterior and "interior" or string.format("%d,%d", cell.gridX, cell.gridY)
    for reference in cell:iterateReferences(tes3.objectType.door, false) do
        doorCount = doorCount + 1
        if reference:isValid() then
            local destination = reference.destination
            if destination and destination.cell and destination.cell.id and destination.marker and destination.marker.position then
                local destinationCellId = cellutil.GetIdentityKey(destination.cell)
                if destinationCellId then
                    table.insert(destinations, {
                        sourceCellId = cellId,
                        destinationCellId = destinationCellId,
                        destinationCellName = destination.cell.id,
                        sourceIsInterior = cell.isInterior == true,
                        destinationIsInterior = destination.cell.isInterior == true,
                        referenceId = reference.id,
                        kind = "door",
                        doorPosition = CopyPosition(reference.position),
                        markerPosition = CopyPosition(destination.marker.position),
                    })
                    local sources = self.sourceCellIdsByDestinationCellId[destinationCellId] or {}
                    sources[cellId] = true
                    self.sourceCellIdsByDestinationCellId[destinationCellId] = sources
                    self.logger:trace("Collected travel destination: sourceCell=%s destinationCell=%s door=(%.1f,%.1f,%.1f) marker=(%.1f,%.1f,%.1f)", cellId, destinationCellId, reference.position.x, reference.position.y, reference.position.z, destination.marker.position.x, destination.marker.position.y, destination.marker.position.z)
                else
                    self.logger:trace("Skipped travel destination without graph key: sourceCell=%s destinationCell=%s", cellId, destination.cell.id)
                end
            end
        end
    end
    self.travelDestinationsByCellId[cellId] = destinations
    self.logger:debug("Collected travel destinations: cell=%s key=%s grid=%s doors=%d destinations=%d", cell.id, cellId, grid, doorCount, table.size(destinations))
end

--- Remove reverse-index entries for one source cell.
---@param sourceCellId MCP.CellIdentityKey
function this:RemoveTravelDestinationSource(sourceCellId)
    for _, destination in ipairs(self.travelDestinationsByCellId[sourceCellId] or {}) do
        local sources = self.sourceCellIdsByDestinationCellId[destination.destinationCellId]
        if sources then
            sources[sourceCellId] = nil
            if table.size(sources) == 0 then
                self.sourceCellIdsByDestinationCellId[destination.destinationCellId] = nil
            end
        end
    end
    self.travelDestinationsByCellId[sourceCellId] = nil
end

--- Rebuild only travel edges emitted by one cell after its active references change.
---@param sourceCellId MCP.CellIdentityKey
function this:ResolveTravelDestinations(sourceCellId)
    local removedEdgeIds = table.new(self.travelEdgeCount, 0)
    for edgeId, edge in pairs(self.edges) do
        if edge.kind == edgeKind.travel and edge.sourceCellId == sourceCellId then
            table.insert(removedEdgeIds, edgeId)
        end
    end
    for _, edgeId in ipairs(removedEdgeIds) do
        self:RemoveEdge(edgeId)
    end
    if table.size(removedEdgeIds) > 0 then
        self.logger:debug("Removed travel edges before rebuilding: sourceCell=%s edges=%d", sourceCellId, table.size(removedEdgeIds))
    end
    for _, destination in ipairs(self.travelDestinationsByCellId[sourceCellId] or {}) do
        local sourceNode = self:FindNearestNodeByPosition(destination.sourceCellId, destination.doorPosition)
        local destinationNode = self:FindNearestNodeByPosition(destination.destinationCellId, destination.markerPosition)
        if sourceNode and destinationNode then
            -- Door endpoints belong to unrelated coordinate spaces. Their direct distance is meaningless;
            -- only the walk-in and walk-out distances contribute to the route cost.
            local sourceHorizontal, sourceVertical = Distances(sourceNode.position, destination.doorPosition)
            local destinationHorizontal, destinationVertical = Distances(destination.markerPosition, destinationNode.position)
            local edge = self:ConnectDirected(sourceNode.id, destinationNode.id, edgeKind.travel, sourceHorizontal + destinationHorizontal, sourceVertical + destinationVertical, destination)
            if edge then
                self.logger:trace("Connected travel edge: edgeId=%d sourceCell=%s sourceNode=%d destinationCell=%s destinationNode=%d horizontal=%.1f vertical=%.1f", edge.id, destination.sourceCellId, sourceNode.id, destination.destinationCellId, destinationNode.id, edge.horizontalDistance, edge.verticalDistance)
            end
        else
            self.logger:trace("Travel destination pending pathgrid: sourceCell=%s sourceNode=%s destinationCell=%s destinationNode=%s", destination.sourceCellId, tostring(sourceNode and sourceNode.id), destination.destinationCellId, tostring(destinationNode and destinationNode.id))
        end
    end
end

--- Resolve links from and into a cell once its pathgrid is available.
---@param cellId MCP.CellIdentityKey
function this:ResolveTravelDestinationsForCell(cellId)
    self:ResolveTravelDestinations(cellId)
    local incomingSourceCount = 0
    for sourceCellId in pairs(self.sourceCellIdsByDestinationCellId[cellId] or {}) do
        incomingSourceCount = incomingSourceCount + 1
        self:ResolveTravelDestinations(sourceCellId)
    end
    self.logger:debug("Resolved travel destinations: cell=%s incomingSources=%d travelEdges=%d", cellId, incomingSourceCount, self.travelEdgeCount)
end

--- Return node IDs that are close enough to each exterior border to stitch.
---@param cell MCP.PathfindingCell
---@return MCP.PathfindingBorderNodeIds
function this:CollectBorderNodeIds(cell)
    if cell.isInterior then
        return {
            west = table.new(0, 0),
            east = table.new(0, 0),
            south = table.new(0, 0),
            north = table.new(0, 0),
        }
    end
    local nodeCount = table.size(self.nodeIdsByCellId[cell.id])
    local borderNodeIds = {
        west = table.new(nodeCount, 0),
        east = table.new(nodeCount, 0),
        south = table.new(nodeCount, 0),
        north = table.new(nodeCount, 0),
    }
    for _, nodeId in ipairs(self.nodeIdsByCellId[cell.id]) do
        local position = self.nodes[nodeId].position
        if math.abs(position.x - cell.gridX * self.exteriorCellSize) <= self.stitchBorderMargin then
            table.insert(borderNodeIds.west, nodeId)
        end
        if math.abs(position.x - (cell.gridX + 1) * self.exteriorCellSize) <= self.stitchBorderMargin then
            table.insert(borderNodeIds.east, nodeId)
        end
        if math.abs(position.y - cell.gridY * self.exteriorCellSize) <= self.stitchBorderMargin then
            table.insert(borderNodeIds.south, nodeId)
        end
        if math.abs(position.y - (cell.gridY + 1) * self.exteriorCellSize) <= self.stitchBorderMargin then
            table.insert(borderNodeIds.north, nodeId)
        end
    end
    return borderNodeIds
end

--- Connect border nodes only when their remaining horizontal and vertical gaps are traversable.
---@param nodeIds MCP.PathfindingNodeIds
---@param neighborNodeIds MCP.PathfindingNodeIds
function this:StitchBorderNodeIds(nodeIds, neighborNodeIds)
    for _, nodeId in ipairs(nodeIds) do
        local node = self.nodes[nodeId]
        for _, neighborNodeId in ipairs(neighborNodeIds) do
            local neighborNode = self.nodes[neighborNodeId]
            local horizontalDistance, verticalDistance = Distances(node.position, neighborNode.position)
            if horizontalDistance <= self.stitchMaxHorizontalDistance and verticalDistance <= self.stitchMaxVerticalDistance then
                self:ConnectUndirected(nodeId, neighborNodeId)
            end
        end
    end
end

--- Add eligible cross-border walk edges using the exterior coordinate index.
---@param cellId MCP.CellIdentityKey
function this:StitchExteriorCell(cellId)
    local cell = self.cells[cellId]
    if not cell or cell.isInterior then
        return
    end
    local westId = self.gridCellIdByPosition[cell.gridX - 1] and self.gridCellIdByPosition[cell.gridX - 1][cell.gridY]
    local eastId = self.gridCellIdByPosition[cell.gridX + 1] and self.gridCellIdByPosition[cell.gridX + 1][cell.gridY]
    local southId = self.gridCellIdByPosition[cell.gridX] and self.gridCellIdByPosition[cell.gridX][cell.gridY - 1]
    local northId = self.gridCellIdByPosition[cell.gridX] and self.gridCellIdByPosition[cell.gridX][cell.gridY + 1]
    if westId then
        self:StitchBorderNodeIds(cell.borderNodeIds.west, self.cells[westId].borderNodeIds.east)
    end
    if eastId then
        self:StitchBorderNodeIds(cell.borderNodeIds.east, self.cells[eastId].borderNodeIds.west)
    end
    if southId then
        self:StitchBorderNodeIds(cell.borderNodeIds.south, self.cells[southId].borderNodeIds.north)
    end
    if northId then
        self:StitchBorderNodeIds(cell.borderNodeIds.north, self.cells[northId].borderNodeIds.south)
    end
end

--- Snapshot a loaded cell pathgrid without retaining any MWSE object references.
---@param cell tes3cell
---@return boolean updated
function this:UpdateCell(cell)
    if not cell then
        self.logger:debug("Skipping pathgrid snapshot because the cell is unavailable: cell=nil")
        return false
    end
    local cellId = cellutil.GetIdentityKey(cell)
    if not cellId then
        self.logger:debug("Skipping pathgrid snapshot because the cell has no usable graph key.")
        return false
    end
    self:CollectTravelDestinations(cell)
    if not cell.pathGrid then
        self.logger:debug("Skipping pathgrid snapshot because the cell has no pathgrid: cell=%s", cell.id)
        return false
    end
    if not cell.pathGrid.isLoaded then
        self.logger:debug("Skipping pathgrid snapshot because the pathgrid is not loaded: cell=%s", cell.id)
        return false
    end
    if self.cells[cellId] then
        self:ResolveTravelDestinationsForCell(cellId)
        self.logger:debug("Skipping pathgrid reconstruction because the cell is already snapshotted: cell=%s key=%s", cell.id, cellId)
        if self.onChanged then
            self.onChanged("graph", cellId)
        end
        return true
    end
    local pathgridNodeCount = cell.pathGrid.nodeCount
    self.cells[cellId] = {
        id = cellId,
        isInterior = cell.isInterior,
        gridX = cell.gridX,
        gridY = cell.gridY,
        waterLevel = cell.waterLevel,
        borderNodeIds = {
            west = table.new(0, 0),
            east = table.new(0, 0),
            south = table.new(0, 0),
            north = table.new(0, 0),
        },
        unresolvedConnectionCount = 0,
        ambiguousConnectionCount = 0,
    }
    self.nodeIdsByCellId[cellId] = table.new(pathgridNodeCount, 0)

    local nodeIdsByPosition = table.new(0, pathgridNodeCount)
    ---@cast nodeIdsByPosition MCP.PathfindingNodeIdsByX
    local connectedNodesByIndex = table.new(pathgridNodeCount, 0)
    for index, pathgridNode in ipairs(cell.pathGrid.nodes) do
        local nodeId = self.nextNodeId
        self.nextNodeId = self.nextNodeId + 1
        self.nodes[nodeId] = { id = nodeId, cellId = cellId, position = CopyPosition(pathgridNode.position) }
        -- This MWSE property returns a fresh table, so retain the single copy needed by both passes.
        local connectedNodes = pathgridNode.connectedNodes
        connectedNodesByIndex[index] = connectedNodes
        self.edgeIdByNeighborId[nodeId] = table.new(0, table.size(connectedNodes))
        self.nodeIdsByCellId[cellId][index] = nodeId
        IndexNodePosition(nodeIdsByPosition, pathgridNode.position, nodeId)
    end
    for index, pathgridNode in ipairs(cell.pathGrid.nodes) do
        local fromId = self.nodeIdsByCellId[cellId][index]
        for _, connectedNode in ipairs(connectedNodesByIndex[index]) do
            local position = connectedNode and connectedNode.position
            local toId, ambiguous = nil, false
            if position then
                toId, ambiguous = ResolveNodePosition(nodeIdsByPosition, position)
            end
            if toId then
                self:ConnectUndirected(fromId, toId)
            elseif ambiguous then
                self.cells[cellId].ambiguousConnectionCount = self.cells[cellId].ambiguousConnectionCount + 1
            else
                self.cells[cellId].unresolvedConnectionCount = self.cells[cellId].unresolvedConnectionCount + 1
            end
        end
    end
    local cellSnapshot = self.cells[cellId]
    cellSnapshot.borderNodeIds = self:CollectBorderNodeIds(cellSnapshot)
    if not cellSnapshot.isInterior then
        self.gridCellIdByPosition[cellSnapshot.gridX] = self.gridCellIdByPosition[cellSnapshot.gridX] or {}
        self.gridCellIdByPosition[cellSnapshot.gridX][cellSnapshot.gridY] = cellSnapshot.id
    end
    self:StitchExteriorCell(cellId)
    self:ResolveTravelDestinationsForCell(cellId)
    local grid = cellSnapshot.isInterior and "interior" or string.format("%d,%d", cellSnapshot.gridX, cellSnapshot.gridY)
    if cellSnapshot.ambiguousConnectionCount > 0 then
        self.logger:warn("Dropped ambiguous copied pathgrid connections: cell=%s count=%d", cell.id,
            cellSnapshot.ambiguousConnectionCount)
    end
    self.logger:debug("Snapshotted pathgrid: cell=%s key=%s grid=%s nodes=%d edges=%d unresolvedConnections=%d ambiguousConnections=%d", cell.id, cellId, grid, table.size(self.nodeIdsByCellId[cellId]), table.size(self.edges), cellSnapshot.unresolvedConnectionCount, cellSnapshot.ambiguousConnectionCount)
    if self.onChanged then
        self.onChanged("graph", cellId)
    end
    return true
end

--- Stop one pending poll and release its timer and cell references.
---@param cellId MCP.CellIdentityKey
---@param reason string
---@return boolean stopped
function this:StopPathgridPoll(cellId, reason)
    local poll = self.pendingPathgridPolls[cellId]
    if not poll then
        return false
    end
    self.pendingPathgridPolls[cellId] = nil
    if poll.timer then
        local ok, errorMessage = pcall(function()
            poll.timer:cancel()
        end)
        if not ok then
            self.logger:error("Failed to cancel pathgrid polling timer: cell=%s error=%s", cellId, tostring(errorMessage))
        end
    end
    self.logger:debug("Stopped pathgrid polling: cell=%s reason=%s", cellId, reason)
    return true
end

--- Start real-time polling that continues until the pathgrid loads or its lifecycle ends.
---@param cell tes3cell
---@return boolean started
function this:StartPathgridPoll(cell)
    -- Retain the identity key because the cell userdata can become invalid before a timer callback runs.
    local cellId = cellutil.GetIdentityKey(cell)
    if not cellId then
        return false
    end
    if self.pendingPathgridPolls[cellId] then
        return false
    end
    -- Store a safe handle instead of a raw cell because the timer executes after the activation event ends.
    ---@type MCP.PathfindingPoll
    local poll = { cellHandle = tes3.makeSafeObjectHandle(cell), timer = nil, startTiming = 0 }
    self.pendingPathgridPolls[cellId] = poll
    local ok, timerInstanceOrError = pcall(function()
        return timer.start({
            type = timer.real,
            duration = self.pathgridPollInterval,
            iterations = -1,
            persist = false,
            callback = function()
                if self.pendingPathgridPolls[cellId] ~= poll then
                    return
                end
                if not poll.cellHandle:valid() then
                    self:StopPathgridPoll(cellId, "cell invalidated")
                    return
                end
                local pollingCell = poll.cellHandle:getObject() ---@cast pollingCell tes3cell
                if poll.timer and poll.timer.timing - poll.startTiming >= self.pathgridPollDeadline then
                    self.logger:warn("Stopping pathgrid polling because its real-time deadline elapsed: cell=%s deadline=%.3f", cellId, self.pathgridPollDeadline)
                    self:StopPathgridPoll(cellId, "deadline elapsed")
                    return
                end
                if self:UpdateCell(pollingCell) then
                    self:StopPathgridPoll(cellId, "pathgrid loaded")
                elseif not pollingCell.pathGrid then
                    self:StopPathgridPoll(cellId, "pathgrid unavailable")
                end
            end,
        })
    end)
    if not ok then
        self.pendingPathgridPolls[cellId] = nil
        self.logger:error("Failed to start pathgrid polling timer: cell=%s error=%s", cellId, tostring(timerInstanceOrError))
        return false
    end
    poll.timer = timerInstanceOrError
    poll.startTiming = poll.timer.timing
    self.logger:debug("Started real-time pathgrid polling: cell=%s interval=%.3f deadline=%.3f", cellId, self.pathgridPollInterval, self.pathgridPollDeadline)
    return true
end

--- Clear timers canceled automatically by loading and take one final loaded-state snapshot.
function this:OnLoaded()
    local pendingPathgridPolls = self.pendingPathgridPolls
    self.pendingPathgridPolls = {}
    for cellId, poll in pairs(pendingPathgridPolls) do
        poll.timer = nil
        if not poll.cellHandle:valid() then
            self.logger:debug("Discarded pending pathgrid poll because its cell became invalid across game loading: cell=%s", cellId)
        else
            local cell = poll.cellHandle:getObject() ---@cast cell tes3cell
            if self:UpdateCell(cell) then
                self.logger:debug("Pathgrid became loaded when game loading completed: cell=%s", cellId)
            else
                self.logger:debug("Discarded pending pathgrid poll when game loading completed: cell=%s", cellId)
            end
        end
    end
    -- Loading a save in the current cell may not emit cellActivated for unchanged references.
    -- Refresh the player cell so its already-active teleport doors are still collected.
    if tes3.player and tes3.player.cell then
        self:UpdateCell(tes3.player.cell)
    end
end

--- Find the nearest stored node in the locator's cell using a cheap brute-force scan.
---@param locator MCP.PathfindingLocator
---@param weights MCP.PathfindingNearestWeights?
---@return MCP.PathfindingNode?
function this:FindNearestNode(locator, weights, budget)
    local cellId = cellutil.GetIdentityKey(locator.cell)
    if not cellId then
        return nil
    end
    local position = LocatorPosition(locator)
    if not position then
        return nil
    end
    weights = weights or {}
    local horizontalWeight = weights.horizontal or 1
    local verticalWeight = weights.vertical or 1
    local nearestNode = nil
    local nearestScore = nil
    for _, nodeId in ipairs(self.nodeIdsByCellId[cellId] or {}) do
        if budget and not budget:Work() then return nil end
        local node = self.nodes[nodeId]
        local dx = node.position.x - position.x
        local dy = node.position.y - position.y
        local dz = node.position.z - position.z
        local score = (dx * dx + dy * dy) * horizontalWeight + dz * dz * verticalWeight
        if not nearestScore or score < nearestScore then
            nearestNode = node
            nearestScore = score
        end
    end
    return nearestNode
end

--- Change learned terrain information without modifying the immutable pathgrid snapshot.
---@param edgeId integer
---@param surface MCP.PathfindingEdgeSurface
---@return boolean updated
function this:SetEdgeSurface(edgeId, surface)
    local edge = self.edges[edgeId]
    if not edge then
        return false
    end
    edge.surface = surface
    self.logger:debug("Updated pathfinding edge surface: edgeId=%d surface=%d", edgeId, surface)
    if self.onChanged then
        self.onChanged("graph")
    end
    return true
end

--- Block or restore an edge after runtime movement discovers an obstruction.
---@param edgeId integer
---@param blocked boolean
---@return boolean updated
function this:SetEdgeBlocked(edgeId, blocked)
    local edge = self.edges[edgeId]
    if not edge then
        return false
    end
    edge.blocked = blocked
    self.logger:debug("Updated pathfinding edge blockage: edgeId=%d blocked=%s", edgeId, tostring(blocked))
    if self.onChanged then
        self.onChanged("graph")
    end
    return true
end

--- Calculate traversal cost using distance weights and current movement abilities.
---@param edge MCP.PathfindingEdge
---@param options MCP.PathfindingOptions?
---@return number
function this:EdgeCost(edge, options)
    options = options or {}
    local surfaceWeight = 1
    if edge.surface == edgeSurface.water then
        surfaceWeight = options.waterWalking and (options.waterWalkingWeight or 1) or (options.waterWeight or 2)
    end
    return (edge.horizontalDistance * (options.horizontalWeight or 1) + edge.verticalDistance * (options.verticalWeight or 1)) * surfaceWeight
end

--- Sum geometric edge lengths for a walk-only route independently of search weights.
---@param path MCP.PathfindingResult
---@param budget MCP.SearchBudget?
---@return number?
function this:PathDistance(path, budget)
    local distance = 0
    for _, edgeId in ipairs(path.edgeIds) do
        if budget and not budget:Work() then return nil end
        local edge = self.edges[edgeId]
        if edge then
            distance = distance + math.sqrt(edge.horizontalDistance * edge.horizontalDistance + edge.verticalDistance * edge.verticalDistance)
        end
    end
    return distance
end

--- Return a distance-only heuristic when all edges preserve world-space distance.
---@param node MCP.PathfindingNode
---@param destination MCP.PathfindingNode
---@param options MCP.PathfindingOptions?
---@return number
function this:Heuristic(node, destination, options)
    options = options or {}
    if options.useHeuristic == false then
        return 0
    end
    if not options.walkOnly and self.travelEdgeCount > 0 then
        -- Teleports are free transitions, so only walk-in and walk-out distance is charged.
        -- Geometric A* can overestimate across them; use Dijkstra until a cell-graph lower bound exists.
        return 0
    end
    local horizontalDistance, verticalDistance = Distances(node.position, destination.position)
    return horizontalDistance * (options.horizontalWeight or 1) + verticalDistance * (options.verticalWeight or 1)
end

--- Insert an entry into a binary min-heap ordered by pathfinding score.
---@param open MCP.PathfindingOpenEntry[]
---@param entry MCP.PathfindingOpenEntry
function this:PushOpenEntry(open, entry)
    table.insert(open, entry)
    local index = table.size(open)
    while index > 1 do
        local parentIndex = math.floor(index / 2)
        if open[parentIndex].score <= entry.score then
            break
        end
        open[index] = open[parentIndex]
        index = parentIndex
    end
    open[index] = entry
end

--- Remove the lowest-score entry from a binary min-heap.
---@param open MCP.PathfindingOpenEntry[]
---@return MCP.PathfindingOpenEntry?
function this:PopOpenEntry(open)
    if table.size(open) == 0 then
        return nil
    end
    local result = open[1]
    local last = table.remove(open)
    if table.size(open) > 0 then
        local index = 1
        while true do
            local leftIndex = index * 2
            local rightIndex = leftIndex + 1
            local childIndex = leftIndex
            if rightIndex <= table.size(open) and open[rightIndex].score < open[leftIndex].score then
                childIndex = rightIndex
            end
            if childIndex > table.size(open) or last.score <= open[childIndex].score then
                break
            end
            open[index] = open[childIndex]
            index = childIndex
        end
        open[index] = last
    end
    return result
end

--- Find a route between two resolved graph nodes with A*, returning nil when no route is known.
---@param startNode MCP.PathfindingNode
---@param destinationNode MCP.PathfindingNode
---@param options MCP.PathfindingOptions?
---@return MCP.PathfindingResult?
---@return ("search_limit"|"no_path")?
function this:FindPathBetweenNodes(startNode, destinationNode, options)
    options = options or {}
    local budget = options.budget or budgets.new(self.searchLimits, self.clock)
    local open = {}
    ---@cast open MCP.PathfindingOpenEntry[]
    open[1] = { nodeId = startNode.id, score = self:Heuristic(startNode, destinationNode, options) }
    local costs = {}
    ---@cast costs MCP.PathfindingCosts
    costs[startNode.id] = 0
    local previous = {}
    ---@cast previous MCP.PathfindingPrevious
    local closed = {}
    ---@cast closed MCP.PathfindingClosed
    -- Heap operations avoid quadratic open-set scans across connected cells.
    while table.size(open) > 0 do
        if not budget:Work() then return nil, "search_limit" end
        local current = self:PopOpenEntry(open)
        if not current then
            break
        end
        if not closed[current.nodeId] then
            if not budget:Expand() then return nil, "search_limit" end
            closed[current.nodeId] = true
            if current.nodeId == destinationNode.id then
                local nodeIds = {}
                ---@cast nodeIds integer[]
                local edgeIds = {}
                ---@cast edgeIds integer[]
                local nodeId = destinationNode.id ---@type integer?
                while nodeId do
                    if not budget:Work() then return nil, "search_limit" end
                    table.insert(nodeIds, 1, nodeId)
                    local prior = previous[nodeId]
                    if prior then
                        table.insert(edgeIds, 1, prior.edgeId)
                        nodeId = prior.nodeId
                    else
                        nodeId = nil
                    end
                end
                local result = { nodeIds = nodeIds, edgeIds = edgeIds, cost = costs[destinationNode.id] }
                self.logger:debug("Path found: startNodeId=%d destinationNodeId=%d nodes=%d cost=%.2f", startNode.id, destinationNode.id, table.size(result.nodeIds), result.cost)
                return result
            end
            for neighborId, edgeId in pairs(self.edgeIdByNeighborId[current.nodeId] or {}) do
                if not budget:Work() then return nil, "search_limit" end
                local edge = self.edges[edgeId]
                if edge and not edge.blocked and (not options or not options.walkOnly or edge.kind == edgeKind.walk) then
                    if not closed[neighborId] then
                        local nextCost = costs[current.nodeId] + self:EdgeCost(edge, options)
                        if not costs[neighborId] or nextCost < costs[neighborId] then
                            costs[neighborId] = nextCost
                            previous[neighborId] = { nodeId = current.nodeId, edgeId = edgeId }
                            self:PushOpenEntry(open, { nodeId = neighborId, score = nextCost + self:Heuristic(self.nodes[neighborId], destinationNode, options) })
                        end
                    end
                end
            end
        end
    end
    self.logger:debug("No path found: startNodeId=%d destinationNodeId=%d", startNode.id, destinationNode.id)
    return nil, "no_path"
end

--- Find a route over the stored graph with A*, returning nil when no route is known.
---@param start MCP.PathfindingLocator
---@param destination MCP.PathfindingLocator
---@param options MCP.PathfindingOptions?
---@return MCP.PathfindingResult?
---@return ("search_limit"|"no_path")?
function this:FindPath(start, destination, options)
    options = options or {}
    options.budget = options.budget or budgets.new(self.searchLimits, self.clock)
    local startNode = self:FindNearestNode(start, options.nearestWeights, options.budget)
    local destinationNode = self:FindNearestNode(destination, options.nearestWeights, options.budget)
    if options.budget.limited then return nil, "search_limit" end
    if not startNode or not destinationNode then
        self.logger:debug("Pathfinding skipped because a start or destination node is unavailable.")
        return nil
    end
    return self:FindPathBetweenNodes(startNode, destinationNode, options)
end

--- List loaded-cell travel nodes reachable without crossing a travel edge.
---@param start MCP.PathfindingLocator
---@param destination MCP.PathfindingLocator?
---@param options MCP.PathfindingOptions?
---@return MCP.PathfindingTravelNode[]
---@return MCP.SearchMetadata
function this:FindReachableTravelNodes(start, destination, options)
    options = options or {}
    local budget = options.budget or budgets.new(self.searchLimits, self.clock)
    local groups, byKey, targets = {}, {}, {}
    for sourceCellId, destinations in pairs(self.travelDestinationsByCellId) do
        if not budget:Work() then break end
        for _, snapshot in ipairs(destinations) do
            if not budget:Work() then break end
            local position = snapshot.doorPosition
            local key = string.format("%s|%s|%.6f|%.6f|%.6f", sourceCellId, snapshot.referenceId,
                position.x, position.y, position.z)
            local group = byKey[key]
            if not group then
                local door = self:FindNearestNodeByPosition(sourceCellId, position, budget)
                group = { door = door, snapshot = snapshot, snapshots = {} }
                byKey[key] = group
                groups[#groups + 1] = group
                if door then targets[door.id] = true end
            end
            group.snapshots[#group.snapshots + 1] = snapshot
        end
    end
    local nodes = {}
    if #groups == 0 or budget.limited then
        return nodes, { complete = not budget.limited, reason = budget.limited and "search_limit" or nil }
    end
    local startNode = self:FindNearestNode(start, options.nearestWeights, budget)
    if not startNode then return nodes, { complete = not budget.limited, reason = budget.limited and "search_limit" or nil } end
    local markers, reverseTargets, groupsByDoor = {}, {}, {}
    local function Publish(group, record)
        local snapshot = group.snapshot
        local node = { referenceId = snapshot.referenceId, kind = snapshot.kind, sourceCellId = snapshot.sourceCellId,
            position = CopyPosition(snapshot.doorPosition), walkDistance = record.distance, routeNodeCount = record.count,
            destinations = {} }
        nodes[#nodes + 1] = node
        for _, observed in ipairs(group.snapshots) do
            if not budget:Work() then break end
            local marker = destination and self:FindNearestNodeByPosition(observed.destinationCellId, observed.markerPosition, budget)
            local output = { cellId = observed.destinationCellName, markerPosition = CopyPosition(observed.markerPosition),
                targetRelation = destination and "unknown" or nil }
            node.destinations[#node.destinations + 1] = output
            if marker then
                reverseTargets[marker.id] = true
                markers[#markers + 1] = { node = marker, output = output }
            end
        end
    end
    for _, group in ipairs(groups) do
        if not budget:Work() then break end
        if group.door then
            groupsByDoor[group.door.id] = groupsByDoor[group.door.id] or {}
            table.insert(groupsByDoor[group.door.id], group)
        end
    end
    local complete = true
    if #groups == 1 then
        local door = groups[1].door
        local path = door and self:FindPathBetweenNodes(startNode, door, { walkOnly = true, budget = budget,
            horizontalWeight = options.horizontalWeight, verticalWeight = options.verticalWeight,
            waterWeight = options.waterWeight, waterWalking = options.waterWalking, waterWalkingWeight = options.waterWalkingWeight })
        local distance = path and self:PathDistance(path, budget)
        if path and distance then Publish(groups[1], { distance = distance, count = #path.nodeIds }) end
        complete = not budget.limited
    elseif table.size(targets) > 0 then
        local ignored
        ignored, complete = self:WalkTree(startNode, targets, options, budget, false, function(nodeId, record)
            for _, group in ipairs(groupsByDoor[nodeId] or {}) do
                if not budget:Work() then break end
                Publish(group, record)
            end
        end)
    end
    local destinationNode = destination and self:FindNearestNode(destination, options.nearestWeights, budget)
    if destinationNode and #markers > 0 and not budget.limited then
        local reachable, reverseComplete
        if #markers == 1 then
            local path = self:FindPathBetweenNodes(markers[1].node, destinationNode, { walkOnly = true, budget = budget })
            reachable = path and { [markers[1].node.id] = true } or {}
            reverseComplete = not budget.limited
        else
            reachable, reverseComplete = self:WalkTree(destinationNode, reverseTargets, options, budget, true)
        end
        complete = complete and reverseComplete
        for _, marker in ipairs(markers) do
            marker.output.targetRelation = reachable[marker.node.id] and "known_route"
                or (reverseComplete and "no_known_route" or "unknown")
        end
    end
    table.sort(nodes, function(first, second) return first.walkDistance < second.walkDistance end)
    complete = complete and not budget.limited
    return nodes, { complete = complete, reason = not complete and "search_limit" or nil }
end

--- Share one walk-only tree across candidate attachments; never reconstruct candidate paths.
--- Reverse adjacency is built from actual outgoing edges, preserving directed/blocked semantics.
function this:WalkTree(startNode, targets, options, budget, reverse, onTarget)
    local adjacency = self.edgeIdByNeighborId
    if reverse then
        adjacency = {}
        for fromId, neighbors in pairs(self.edgeIdByNeighborId) do
            if not budget:Work() then return {}, false end
            for toId, edgeId in pairs(neighbors) do
                if not budget:Work() then return {}, false end
                local edge = self.edges[edgeId]
                if edge and not edge.blocked and edge.kind == edgeKind.walk then
                    adjacency[toId] = adjacency[toId] or {}
                    adjacency[toId][fromId] = edgeId
                end
            end
        end
    end
    local open, best, settled = {}, { [startNode.id] = { cost = 0, distance = 0, count = 1 } }, {}
    local remaining = table.size(targets)
    self:PushOpenEntry(open, { nodeId = startNode.id, score = 0 })
    while #open > 0 do
        if not budget:Work() then return settled, false end
        local current = self:PopOpenEntry(open).nodeId
        if not settled[current] then
            if not budget:Expand() then return settled, false end
            local record = best[current]
            settled[current] = record
            if targets[current] then
                if onTarget then onTarget(current, record) end
                remaining = remaining - 1
                if remaining == 0 then return settled, true end
            end
            for neighborId, edgeId in pairs(adjacency[current] or {}) do
                if not budget:Work() then return settled, false end
                local edge = self.edges[edgeId]
                if edge and not edge.blocked and edge.kind == edgeKind.walk and not settled[neighborId] then
                    local cost = record.cost + self:EdgeCost(edge, options)
                    if not best[neighborId] or cost < best[neighborId].cost then
                        best[neighborId] = { cost = cost, distance = record.distance + math.sqrt(
                            edge.horizontalDistance ^ 2 + edge.verticalDistance ^ 2), count = record.count + 1 }
                        self:PushOpenEntry(open, { nodeId = neighborId, score = cost })
                    end
                end
            end
        end
    end
    return settled, true
end

--- Register cell activation updates and retain the callback for server shutdown.
function this:RegisterEventHandlers()
    self.cellActivatedCallback = function(e)
        local updated = self:UpdateCell(e.cell)
        local cellId = cellutil.GetIdentityKey(e.cell)
        if not cellId then
            return
        end
        local pendingPoll = self.pendingPathgridPolls[cellId]
        if updated or self.cells[cellId] then
            if pendingPoll then
                self:StopPathgridPoll(cellId, "cell reactivated after pathgrid snapshot")
            end
            return
        end
        if not e.cell.pathGrid or e.cell.pathGrid.isLoaded then
            return
        end
        if pendingPoll then
            if not pendingPoll.cellHandle:valid() then
                -- Previous cell was destructed; the fresh instance may share the cellId but must be re-polled.
                self.logger:warn("Replacing pathgrid polling after the previous cell was invalidated: cell=%s", cellId)
                self:StopPathgridPoll(cellId, "previous cell invalidated")
            elseif pendingPoll.cellHandle:getObject() == e.cell then
                -- userdata equality is pointer identity; a reloaded cell would have a different pointer and take the else branch.
                self.logger:debug("Ignoring duplicate cell activation while pathgrid polling is pending: cell=%s", cellId)
                return
            else
                self.logger:warn("Replacing pathgrid polling after cell activation supplied a different cell instance: cell=%s", cellId)
                self:StopPathgridPoll(cellId, "cell reactivated with different instance")
            end
        end
        self:StartPathgridPoll(e.cell)
    end
    self.cellDeactivatedCallback = function(e)
        local cellId = cellutil.GetIdentityKey(e.cell)
        if cellId then
            self:StopPathgridPoll(cellId, "cell deactivated")
            if self.onChanged then
                self.onChanged("graph", cellId)
            end
        end
    end
    self.loadedCallback = function()
        self:OnLoaded()
    end
    event.register(tes3.event.cellActivated, self.cellActivatedCallback)
    event.register(tes3.event.cellDeactivated, self.cellDeactivatedCallback)
    event.register(tes3.event.loaded, self.loadedCallback)
    self.logger:debug("Registered pathfinding cell activation handler.")
end

--- Unregister the activation callback before the server instance is discarded.
function this:UnregisterEventHandlers()
    if self.cellActivatedCallback then
        event.unregister(tes3.event.cellActivated, self.cellActivatedCallback)
        self.cellActivatedCallback = nil
    end
    if self.cellDeactivatedCallback then
        event.unregister(tes3.event.cellDeactivated, self.cellDeactivatedCallback)
        self.cellDeactivatedCallback = nil
    end
    if self.loadedCallback then
        event.unregister(tes3.event.loaded, self.loadedCallback)
        self.loadedCallback = nil
    end
    local pendingCellIds = table.new(table.size(self.pendingPathgridPolls), 0)
    for cellId in pairs(self.pendingPathgridPolls) do
        table.insert(pendingCellIds, cellId)
    end
    for _, cellId in ipairs(pendingCellIds) do
        self:StopPathgridPoll(cellId, "event handlers unregistered")
    end
    self.logger:debug("Unregistered pathfinding cell activation handler.")
end

this.edgeKind = edgeKind
this.edgeSurface = edgeSurface
return this
