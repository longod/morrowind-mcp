local this = {}

--- Prepared upward face: barycentric coefficients relative to `origin` and the plane's height gradient.
---@class MCP.SupportFace
---@field origin MCP.PathfindingPosition
---@field secondX number
---@field secondY number
---@field thirdX number
---@field thirdY number
---@field normal MCP.PathfindingPosition Unit upward normal.
---@field slopeX number Height change per world X unit.
---@field slopeY number Height change per world Y unit.

--- A height at one XY on a walkable face. The support source adds identity, and `Standing` caches its verdict.
---@class MCP.SupportSample
---@field position MCP.PathfindingPosition
---@field normal MCP.PathfindingPosition
---@field slopeX number
---@field slopeY number
---@field kind "land"|"static"?
---@field cell_id MCP.CellIdentityKey?
---@field grid MCP.TerrainGrid?
---@field reference_id string?
---@field triangle MCP.ObstacleTriangle?
---@field id string?
---@field standing boolean? Nil until checked, or when the check read incomplete sources.
---@field floor number? Highest verified foot contact, used as the body floor.
---@field reason string? Rejection reason when `standing` is false.
---@field tight boolean? Standing body is clear but within the clearance margin of geometry.

--- Resolve a signed upward face and its height at XY; underside faces cannot become floors.
---@param triangle MCP.ObstacleTriangle
---@param maxSlopeDegrees number
---@return MCP.SupportFace? support Numeric face data, independent of engine objects and navigation.
function this.PrepareTriangle(triangle, maxSlopeDegrees)
    local first, second, third = triangle[1], triangle[2], triangle[3]
    local firstX, firstY, firstZ = second.x - first.x, second.y - first.y, second.z - first.z
    local secondX, secondY, secondZ = third.x - first.x, third.y - first.y, third.z - first.z
    local normalX = firstY * secondZ - firstZ * secondY
    local normalY = firstZ * secondX - firstX * secondZ
    local normalZ = firstX * secondY - firstY * secondX
    local magnitude = math.sqrt(normalX * normalX + normalY * normalY + normalZ * normalZ)
    if magnitude <= 0.000001 or normalZ / magnitude < math.cos(math.rad(maxSlopeDegrees)) then return nil end
    return { origin = first, secondX = secondY / normalZ, secondY = -secondX / normalZ,
        thirdX = -firstY / normalZ, thirdY = firstX / normalZ,
        normal = { x = normalX / magnitude, y = normalY / magnitude, z = normalZ / magnitude },
        slopeX = -normalX / normalZ, slopeY = -normalY / normalZ }
end

--- Evaluate a prepared face without rebuilding vectors, normals or trigonometric thresholds per probe.
---@param face MCP.SupportFace?
---@param position { x: number, y: number }
---@return MCP.SupportSample? support Nil outside the face or for a rejected face.
function this.SamplePrepared(face, position)
    if not face then return nil end
    local deltaX, deltaY = position.x - face.origin.x, position.y - face.origin.y
    local weightSecond = deltaX * face.secondX + deltaY * face.secondY
    local weightThird = deltaX * face.thirdX + deltaY * face.thirdY
    if weightSecond < -0.00001 or weightThird < -0.00001 or weightSecond + weightThird > 1.00001 then return nil end
    return { position = { x = position.x, y = position.y,
        z = face.origin.z + face.slopeX * deltaX + face.slopeY * deltaY },
        normal = face.normal, slopeX = face.slopeX, slopeY = face.slopeY }
end

---@param triangle MCP.ObstacleTriangle
---@param position { x: number, y: number }
---@param maxSlopeDegrees number
---@return MCP.SupportSample?
function this.SampleTriangle(triangle, position, maxSlopeDegrees)
    return this.SamplePrepared(this.PrepareTriangle(triangle, maxSlopeDegrees), position)
end

--- Continuous ramps use slope; discontinuities use asymmetric step/drop limits and never imply jumping.
---@param first MCP.PathfindingPosition Supported world position.
---@param last MCP.PathfindingPosition Supported world position.
---@param parameters MCP.SupportParameters|MCP.TerrainParameters
---@param continuous boolean Verified continuity, not inferred merely from endpoint heights.
---@return boolean
---@return string? reason
function this.CanConnect(first, last, parameters, continuous)
    local rise = last.z - first.z
    local horizontal = math.sqrt((last.x - first.x) ^ 2 + (last.y - first.y) ^ 2)
    if continuous then
        if horizontal < 0.000001 then return math.abs(rise) < 0.001, math.abs(rise) >= 0.001 and "vertical_gap" or nil end
        if math.atan2(math.abs(rise), horizontal) > math.rad(parameters.maxSlopeDegrees) then return false, "support_slope" end
    elseif rise > parameters.maxClimb + 0.001 then
        return false, "support_step"
    elseif -rise > parameters.maxDrop + 0.001 then
        return false, "support_drop"
    end
    return true
end

--- Clip contact geometry below the selected support plane, not below an arbitrary object-wide height.
--- Only the portion above the local supporting plane can obstruct the standing body.
---@param triangle MCP.ObstacleTriangle
---@param support MCP.SupportSample
---@param margin number Height above the support plane below which geometry is discarded.
---@return MCP.ObstacleTriangle[] triangles Fan of the clipped polygon; empty when nothing remains.
function this.AbovePlane(triangle, support, margin)
    local polygon = { triangle[1], triangle[2], triangle[3] }
    local result = {}
    --- Signed height above the support plane, less the margin.
    ---@param position MCP.PathfindingPosition
    ---@return number
    local function Distance(position)
        return position.z - support.position.z - support.slopeX * (position.x - support.position.x)
            - support.slopeY * (position.y - support.position.y) - margin
    end
    local previous, previousDistance = polygon[#polygon], Distance(polygon[#polygon])
    for _, current in ipairs(polygon) do
        local currentDistance = Distance(current)
        if (previousDistance > 0) ~= (currentDistance > 0) then
            local fraction = previousDistance / (previousDistance - currentDistance)
            result[#result + 1] = { x = previous.x + fraction * (current.x - previous.x),
                y = previous.y + fraction * (current.y - previous.y), z = previous.z + fraction * (current.z - previous.z) }
        end
        if currentDistance > 0 then result[#result + 1] = current end
        previous, previousDistance = current, currentDistance
    end
    local triangles = {}
    for index = 2, #result - 1 do triangles[#triangles + 1] = { result[1], result[index], result[index + 1] } end
    return triangles
end

--- Clip contact geometry to the footprint and the reachable step band, including steep riser facets.
---@param triangle MCP.ObstacleTriangle
---@param support MCP.SupportSample
---@param halfWidth number
---@param maxClimb number
---@return number? highest Highest clipped vertex height; nil when nothing lies inside the band.
function this.FootContact(triangle, support, halfWidth, maxClimb)
    local polygon = { triangle[1], triangle[2], triangle[3] }
    local position = support.position
    local planes = {
        function(vertex) return vertex.x - position.x + halfWidth end,
        function(vertex) return position.x + halfWidth - vertex.x end,
        function(vertex) return vertex.y - position.y + halfWidth end,
        function(vertex) return position.y + halfWidth - vertex.y end,
        function(vertex) return position.z + support.slopeX * (vertex.x - position.x)
            + support.slopeY * (vertex.y - position.y) + maxClimb - vertex.z end,
    }
    for _, distance in ipairs(planes) do
        if #polygon == 0 then return nil end
        local clipped = {}
        local previous, previousDistance = polygon[#polygon], distance(polygon[#polygon])
        for _, current in ipairs(polygon) do
            local currentDistance = distance(current)
            if (previousDistance >= 0) ~= (currentDistance >= 0) then
                local fraction = previousDistance / (previousDistance - currentDistance)
                clipped[#clipped + 1] = { x = previous.x + fraction * (current.x - previous.x),
                    y = previous.y + fraction * (current.y - previous.y), z = previous.z + fraction * (current.z - previous.z) }
            end
            if currentDistance >= 0 then clipped[#clipped + 1] = current end
            previous, previousDistance = current, currentDistance
        end
        polygon = clipped
    end
    local highest
    for _, vertex in ipairs(polygon) do highest = math.max(highest or -math.huge, vertex.z) end
    return highest
end

return this
