local directions = require("morrowind-mcp.navigation.terrain.grid").directions

---@class MCP.SupportNode
---@field key string Position key including height, so stacked surfaces stay distinct.
---@field grid MCP.TerrainGrid?
---@field index integer Creation order.
---@field position MCP.PathfindingPosition
---@field support MCP.SupportSample

---@class MCP.SupportEdge
---@field node MCP.SupportNode
---@field cost number Connection length times the tight multiplier.
---@field distance number Connection length.
---@field kind "support"
---@field connection MCP.PathfindingPosition[] Verified positions after the source node.
---@field tight boolean?

---@class MCP.SupportConnection
---@field from MCP.PathfindingPosition
---@field to MCP.PathfindingPosition
---@field tight boolean?

---@class MCP.SupportGraphParams
---@field source MCP.SupportSource
---@field interval number? Fine step near static geometry; default 32.
---@field adaptive boolean? Use `landInterval` where no static geometry is near.
---@field landInterval number? Default 128.
---@field allowedPosition (fun(position: { x: number, y: number }): boolean)? Search scope filter.
---@field maxNodes integer? Default 32768.

---@class MCP.SupportGraph
---@field source MCP.SupportSource
---@field interval number
---@field adaptive boolean
---@field landInterval number
---@field allowedPosition (fun(position: { x: number, y: number }): boolean)?
---@field nodes table<string, MCP.SupportNode>
---@field edges table<string, MCP.SupportEdge[]> Neighbor lists, cached only when computed without a settled filter.
---@field maxNodes integer
---@field count integer
---@field rejected table<string, integer> Rejected connections by reason.
---@field rejectionExamples table<string, table> First rejected connection per reason.
---@field connections MCP.SupportConnection[] At most 512 validated connections, for diagnostics and drawing.
---@field blockedEdges integer Connections rejected for clearance.
local this = {}

--- Local multi-height graph. Node identities include height; LAND storage and its learned masks are untouched.
---@param params MCP.SupportGraphParams
---@return MCP.SupportGraph
function this.new(params)
    return setmetatable({ source = params.source, interval = params.interval or 32, nodes = {}, edges = {},
        adaptive = params.adaptive == true, landInterval = params.landInterval or 128,
        allowedPosition = params.allowedPosition,
        maxNodes = params.maxNodes or 32768, count = 0, rejected = {}, rejectionExamples = {}, connections = {}, blockedEdges = 0 }, { __index = this })
end

--- Far from static geometry the ordinary LAND spacing suffices; only local support detail needs refinement.
---@param node MCP.SupportNode
---@return number interval
function this:StepSize(node)
    if not self.adaptive or node.support.kind ~= "land" then return self.interval end
    local radius, position = self.landInterval + self.source.profile.halfWidth, node.position
    local entries, unknown = self.source:Triangles({
        min = { x = position.x - radius, y = position.y - radius, z = position.z - self.source.parameters.maxDrop },
        max = { x = position.x + radius, y = position.y + radius,
            z = position.z + self.source.profile.height + self.source.parameters.maxClimb } })
    return #entries == 0 and not unknown and self.landInterval or self.interval
end

--- Intern one support height as a node; past `maxNodes` this raises a `search_limit` error table.
---@param support MCP.SupportSample
---@return MCP.SupportNode
function this:Node(support)
    local position = support.position
    local key = string.format("%.4f/%.4f/%.4f", position.x, position.y, position.z)
    if not self.nodes[key] then
        if self.count >= self.maxNodes then error({ reason = "search_limit", message = "Support node limit reached." }) end
        self.count = self.count + 1
        self.nodes[key] = { key = key, grid = support.grid, index = self.count, position = position, support = support }
    end
    return self.nodes[key]
end

--- Horizontal length plus absolute height change, so climbing costs more than level travel.
---@param first MCP.PathfindingPosition
---@param positions MCP.PathfindingPosition[]
---@return number
local function Cost(first, positions)
    local total, previous = 0, first
    for _, position in ipairs(positions) do
        total = total + math.sqrt((position.x - previous.x) ^ 2 + (position.y - previous.y) ^ 2)
            + math.abs(position.z - previous.z)
        previous = position
    end
    return total
end

--- Tight connections stay passable; only their routing cost rises.
---@param tight boolean?
---@return number
function this:Multiplier(tight)
    return tight and (self.source.parameters.tightCostMultiplier or 1) or 1
end

--- Connect to one exact LAND exit. Surfaces stacked above that LAND point are not substitutes for it.
--- Returns follow the `goalAt` contract of `search.Run`.
---@param node MCP.SupportNode
---@param position MCP.PathfindingPosition
---@return MCP.PathfindingPosition? position
---@return number? cost Additional cost from `node`.
---@return nil direction Support goals have no grid direction.
---@return MCP.PathfindingPosition[]? connection
---@return boolean? tight
function this:Reach(node, position)
    local deltaX, deltaY = position.x - node.position.x, position.y - node.position.y
    if deltaX * deltaX + deltaY * deltaY > 2 * self.landInterval * self.landInterval then return nil end
    for _, support in ipairs(self.source:Candidates(position)) do
        if math.abs(support.position.z - position.z) <= self.source.parameters.maxClimb then
            if support.position.x == node.position.x and support.position.y == node.position.y
                and support.position.z == node.position.z then return node.position, 0, nil, {} end
            local allowed, reason, connection, tight = false, nil, nil, false
            if self.source:Standing(support) then allowed, reason, connection, tight = self.source:Connect(node.support, support)
            else reason = support.reason end
            if allowed then
                if #self.connections < 512 then
                    self.connections[#self.connections + 1] = { from = node.position, to = support.position, tight = tight }
                end
                return support.position, Cost(node.position, connection) * self:Multiplier(tight), nil, connection, tight
            end
            reason = reason or "support_standing"
            if reason == "support_clearance" then self.blockedEdges = self.blockedEdges + 1 end
            self.rejected[reason] = (self.rejected[reason] or 0) + 1
        end
    end
    return nil
end

--- Attach the actual grounded start only to nearby vertical support, never to the highest available roof.
---@param position MCP.PathfindingPosition
---@return MCP.SupportNode?
function this:Start(position)
    local selected, difference
    for _, support in ipairs(self.source:Candidates(position)) do
        local delta = math.abs(support.position.z - position.z)
        if delta <= self.source.parameters.maxClimb and (not difference or delta < difference)
            and self.source:Standing(support) then selected, difference = support, delta end
    end
    if not selected then return nil end
    return self:Node(selected)
end

--- Every returned edge has an independently checked, supported and collision-clear connection.
---@param node MCP.SupportNode
---@param budget MCP.SearchBudget
---@param settled table<string, table>? Settled search records; edges into them are skipped and nothing is cached.
---@return MCP.SupportEdge[]
function this:Neighbors(node, budget, settled)
    if self.edges[node.key] then
        local result = {}
        for _, edge in ipairs(self.edges[node.key]) do if not settled or not settled[edge.node.key] then result[#result + 1] = edge end end
        return result
    end
    local result = {}
    local interval = self:StepSize(node)
    for _, direction in ipairs(directions) do
        if not budget:Work() then return result end
        local position = { x = node.position.x + direction.dx * interval,
            y = node.position.y + direction.dy * interval }
        local candidates = (not self.allowedPosition or self.allowedPosition(position)) and self.source:Candidates(position) or {}
        for _, support in ipairs(candidates) do
            local delta = support.position.z - node.position.z
            local horizontal = interval * direction.distance
            local maxRise = math.max(self.source.parameters.maxClimb,
                math.tan(math.rad(self.source.parameters.maxSlopeDegrees)) * horizontal)
            local maxDrop = math.max(self.source.parameters.maxDrop,
                math.tan(math.rad(self.source.parameters.maxSlopeDegrees)) * horizontal)
            if delta <= maxRise and -delta <= maxDrop then
                local target = self:Node(support)
                local allowed, reason, connection, tight = false, "support_settled", nil, false
                if not settled or not settled[target.key] then
                    if self.source:Standing(support) then allowed, reason, connection, tight = self.source:Connect(node.support, support)
                    else reason = support.reason end
                end
                if allowed then
                    local distance = Cost(node.position, connection)
                    result[#result + 1] = { node = target, cost = distance * self:Multiplier(tight),
                        distance = distance, kind = "support", connection = connection, tight = tight }
                    if #self.connections < 512 then
                        self.connections[#self.connections + 1] = { from = node.position, to = target.position, tight = tight }
                    end
                elseif reason ~= "support_settled" then
                    if reason == "support_clearance" then self.blockedEdges = self.blockedEdges + 1 end
                    self.rejected[reason] = (self.rejected[reason] or 0) + 1
                    if not self.rejectionExamples[reason] then
                        self.rejectionExamples[reason] = { from = node.position, from_kind = node.support.kind,
                            from_reference = node.support.reference_id, to = support.position, to_kind = support.kind,
                            to_reference = support.reference_id, reason = reason }
                    end
                end
            end
            self.source:Work()
        end
    end
    if not settled then self.edges[node.key] = result end
    return result
end

--- The requested Z is not a standing point; sample a supported radial endpoint and validate its connector.
--- Returns follow the `goalAt` contract of `search.Run`.
---@param node MCP.SupportNode
---@param destination MCP.PathfindingPosition
---@param radius number Horizontal arrival radius.
---@param verticesOnly boolean? Accept only `node` itself.
---@return MCP.PathfindingPosition? position
---@return number? cost Additional cost from `node`.
---@return nil direction Support goals have no grid direction.
---@return MCP.PathfindingPosition[]? connection
---@return boolean? tight
function this:Goal(node, destination, radius, verticesOnly)
    local deltaX, deltaY = destination.x - node.position.x, destination.y - node.position.y
    local distance = math.sqrt(deltaX * deltaX + deltaY * deltaY)
    if distance <= radius then return node.position, 0, nil, {} end
    if verticesOnly then return nil end
    if distance - radius > self:StepSize(node) * math.sqrt(2) then return nil end
    local fraction = (distance - math.max(0, radius - 0.001)) / distance
    local position = { x = node.position.x + deltaX * fraction, y = node.position.y + deltaY * fraction }
    for _, support in ipairs(self.source:Candidates(position)) do
        local allowed, _, connection, tight = self.source:Connect(node.support, support)
        if allowed then return support.position, Cost(node.position, connection) * self:Multiplier(tight), nil, connection, tight end
    end
    return nil
end

return this
