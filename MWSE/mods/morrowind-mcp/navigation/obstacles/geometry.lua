local this = {}
local cellutil = require("morrowind-mcp.tes3.cell")

--- `tight` passes the exact body but not the body widened by the clearance margin; it is a cost, never a block.
---@alias MCP.ObstacleClearance "clear"|"tight"|"blocked"|"unknown"

---@alias MCP.ObstacleSourceMode "collision_root"|"scene_fallback"|"disabled"

--- Three copied world-space vertices; never engine vectors.
---@alias MCP.ObstacleTriangle MCP.PathfindingPosition[]

--- XY-only change region; interior cells and scoped updates do not need a vertical extent.
---@class MCP.ObstaclePlanarBounds
---@field min { x: number, y: number }
---@field max { x: number, y: number }

---@class MCP.ObstacleBounds: MCP.ObstaclePlanarBounds
---@field min MCP.PathfindingPosition
---@field max MCP.PathfindingPosition

---@class MCP.ObstacleProfile
---@field halfWidth number Half of the larger horizontal actor collision extent.
---@field height number Actor collision height above the feet.
---@field groundMargin number? Height above the feet excluded from sweeps; default 4.

---@class MCP.ObstacleRecord
---@field bounds MCP.ObstacleBounds Conservative world bounds; a candidate filter, never a collision verdict.
---@field referenceId string
---@field cellId MCP.CellIdentityKey?
---@field sourceMode MCP.ObstacleSourceMode
---@field handle mwseSafeObjectHandle
---@field unavailable boolean True when collision triangles cannot be copied; overlapping queries become unknown.
---@field reason string?
---@field triangles MCP.ObstacleTriangle[]? Copied on first demand by `LoadTriangles`.

---@class MCP.ObstacleRecords
---@field [integer] MCP.ObstacleRecord
---@field coverage table<MCP.CellIdentityKey, boolean> Cells whose records are completely collected.

---@class MCP.ObstacleContact
---@field source_mode MCP.ObstacleSourceMode
---@field triangle MCP.ObstacleTriangle First triangle that intersected the exact body.
---@field start_overlap boolean
---@field end_overlap boolean

--- Reference types collected as obstacles. Containers include collidable flora that otherwise snag routes.
---@type tes3.objectType[]
this.collectedTypes = { tes3.objectType.static, tes3.objectType.activator, tes3.objectType.container }

--- The reference's engine no-collision flag takes precedence over either mesh representation.
--- Without an explicit collision root, ordinary model geometry supplies the collision surface.
---@param reference tes3reference
---@return niNode? root
---@return MCP.ObstacleSourceMode mode
function this.GetCollisionRoot(reference)
    if reference.hasNoCollision then return nil, "disabled" end
    if reference.sceneCollisionRoot then return reference.sceneCollisionRoot, "collision_root" end
    return reference.sceneNode, "scene_fallback"
end

--- Test triangle versus an axis-aligned actor box swept along a three-dimensional segment (SAT).
--- Face normals and all edge cross-products cover the triangle and the box-plus-segment zonotope.
---@param first MCP.PathfindingPosition Ground position at the segment start.
---@param last MCP.PathfindingPosition Ground position at the segment end.
---@param profile MCP.ObstacleProfile
---@param triangle MCP.ObstacleTriangle
---@return boolean
function this.IntersectsSweep(first, last, profile, triangle)
    local margin = profile.groundMargin or 4
    local halfHeight = (profile.height - margin) / 2
    local center = { x = first.x, y = first.y, z = first.z + margin + halfHeight }
    local travel = { x = last.x - first.x, y = last.y - first.y, z = last.z - first.z }
    ---@param firstVector MCP.PathfindingPosition
    ---@param secondVector MCP.PathfindingPosition
    ---@return MCP.PathfindingPosition
    local function Cross(firstVector, secondVector)
        return { x = firstVector.y * secondVector.z - firstVector.z * secondVector.y,
            y = firstVector.z * secondVector.x - firstVector.x * secondVector.z,
            z = firstVector.x * secondVector.y - firstVector.y * secondVector.x }
    end
    ---@param firstVector MCP.PathfindingPosition
    ---@param secondVector MCP.PathfindingPosition
    ---@return number
    local function Dot(firstVector, secondVector)
        return firstVector.x * secondVector.x + firstVector.y * secondVector.y + firstVector.z * secondVector.z
    end
    --- True when projections onto `axis` prove the triangle and the swept box disjoint.
    ---@param axis MCP.PathfindingPosition
    ---@return boolean
    local function Separated(axis)
        local origin = Dot(center, axis)
        local offset = Dot(travel, axis)
        local radius = profile.halfWidth * (math.abs(axis.x) + math.abs(axis.y)) + halfHeight * math.abs(axis.z)
        local lower, upper = origin + math.min(0, offset) - radius, origin + math.max(0, offset) + radius
        local firstProjection, secondProjection, thirdProjection = Dot(triangle[1], axis), Dot(triangle[2], axis), Dot(triangle[3], axis)
        return math.max(firstProjection, secondProjection, thirdProjection) < lower - 0.00001
            or math.min(firstProjection, secondProjection, thirdProjection) > upper + 0.00001
    end
    local generators = { { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 }, travel }
    local edges = {}
    for index = 1, 3 do
        local start, finish = triangle[index], triangle[index % 3 + 1]
        edges[index] = { x = finish.x - start.x, y = finish.y - start.y, z = finish.z - start.z }
    end
    if Separated(Cross(edges[1], edges[2])) then return false end
    for firstIndex = 1, 4 do
        for secondIndex = firstIndex + 1, 4 do
            if Separated(Cross(generators[firstIndex], generators[secondIndex])) then return false end
        end
        for _, edge in ipairs(edges) do
            if Separated(Cross(edge, generators[firstIndex])) then return false end
        end
    end
    return true
end

--- Conservative broad-phase bounds include the complete swept footprint and standing height.
---@param first MCP.PathfindingPosition
---@param last MCP.PathfindingPosition
---@param profile MCP.ObstacleProfile
---@return MCP.ObstacleBounds
function this.SweepBounds(first, last, profile)
    return { min = { x = math.min(first.x, last.x) - profile.halfWidth,
        y = math.min(first.y, last.y) - profile.halfWidth, z = math.min(first.z, last.z) + (profile.groundMargin or 4) },
        max = { x = math.max(first.x, last.x) + profile.halfWidth,
            y = math.max(first.y, last.y) + profile.halfWidth, z = math.max(first.z, last.z) + profile.height } }
end

--- Inclusive world AABB overlap is only a candidate test, never a collision verdict.
---@param first MCP.ObstacleBounds
---@param second MCP.ObstacleBounds
---@return boolean
function this.Overlaps(first, second)
    return first.min.x <= second.max.x and first.max.x >= second.min.x
        and first.min.y <= second.max.y and first.max.y >= second.min.y
        and first.min.z <= second.max.z and first.max.z >= second.min.z
end

--- Transform all eight object-box corners; rotating just min/max would understate the world bounds.
---@param bounds { min: MCP.PathfindingPosition, max: MCP.PathfindingPosition }
---@param transform { rotation: { x: MCP.PathfindingPosition, y: MCP.PathfindingPosition, z: MCP.PathfindingPosition }, translation: MCP.PathfindingPosition, scale: number }
---@return MCP.ObstacleBounds
function this.TransformBounds(bounds, transform)
    local result = { min = { x = math.huge, y = math.huge, z = math.huge },
        max = { x = -math.huge, y = -math.huge, z = -math.huge } }
    local rotation, translation, scale = transform.rotation, transform.translation, transform.scale
    for corner = 0, 7 do
        local cornerX = bit.band(corner, 1) == 0 and bounds.min.x or bounds.max.x
        local cornerY = bit.band(corner, 2) == 0 and bounds.min.y or bounds.max.y
        local cornerZ = bit.band(corner, 4) == 0 and bounds.min.z or bounds.max.z
        local position = {
            x = (rotation.x.x * cornerX + rotation.x.y * cornerY + rotation.x.z * cornerZ) * scale + translation.x,
            y = (rotation.y.x * cornerX + rotation.y.y * cornerY + rotation.y.z * cornerZ) * scale + translation.y,
            z = (rotation.z.x * cornerX + rotation.z.y * cornerY + rotation.z.z * cornerZ) * scale + translation.z,
        }
        for _, axis in ipairs({ "x", "y", "z" }) do
            result.min[axis] = math.min(result.min[axis], position[axis])
            result.max[axis] = math.max(result.max[axis], position[axis])
        end
    end
    return result
end

--- One collidable reference becomes a record with conservative bounds; triangles are copied later on demand.
--- Use the engine no-collision flag and explicit-root/model fallback, not an independently parsed NIF marker.
---@param reference tes3reference
---@param cellId MCP.CellIdentityKey?
---@return MCP.ObstacleRecord? record Nil for non-collidable references and markers.
function this.CollectReference(reference, cellId)
    if reference.hasNoCollision or reference.object.isLocationMarker then return nil end
    local node = reference.sceneNode
    if not node or not reference.object.boundingBox then return nil end
    local root, sourceMode = this.GetCollisionRoot(reference)
    local bounds = this.TransformBounds(reference.object.boundingBox, node.worldTransform)
    if root and root.worldBoundRadius > 0 then
        local center, radius = root.worldBoundOrigin, root.worldBoundRadius
        for _, axis in ipairs({ "x", "y", "z" }) do
            bounds.min[axis] = math.min(bounds.min[axis], center[axis] - radius)
            bounds.max[axis] = math.max(bounds.max[axis], center[axis] + radius)
        end
    end
    return { bounds = bounds, referenceId = reference.id, cellId = cellId, sourceMode = sourceMode,
        handle = tes3.makeSafeObjectHandle(reference), unavailable = root == nil,
        reason = root == nil and "collision_root_unavailable" or nil }
end

--- Collect one cell resumably into `records`; its coverage is published only after its records are complete.
--- Must run inside a coroutine; raises when the cell is invalidated between yields.
---@param cell tes3cell
---@param records MCP.ObstacleRecords
---@return MCP.ObstacleRecords records
function this.CollectCell(cell, records)
    local cellHandle = tes3.makeSafeObjectHandle(cell)
    local cellId = cellutil.GetIdentityKey(cell)
    for _, objectType in ipairs(this.collectedTypes) do
        for reference in cell:iterateReferences(objectType, false) do
            if not cellHandle:valid() then error("Obstacle source cell was invalidated.") end
            local record = this.CollectReference(reference, cellId)
            if record then records[#records + 1] = record end
            coroutine.yield()
        end
    end
    if cellId then records.coverage[cellId] = true end
    return records
end

--- Enumerate only active collected types; ownership is a safe reference handle, not a navigator.
---@return MCP.ObstacleRecords
function this.Collect()
    local records = { coverage = {} }
    for _, cell in ipairs(tes3.getActiveCells()) do this.CollectCell(cell, records) end
    return records
end

--- Copy instanced collision triangles incrementally; scene data never escape into published snapshots.
--- Must run inside a coroutine. Sets `triangles`, or `unavailable` when any enabled geometry cannot be copied.
---@param record MCP.ObstacleRecord
function this.LoadTriangles(record)
    if record.triangles or record.unavailable then return end
    if not record.handle:valid() then error("Obstacle reference was invalidated.") end
    local reference = record.handle:getObject()
    local root = this.GetCollisionRoot(reference)
    if not root then record.unavailable = true; return end
    local triangles = {}
    for node in root:traverse() do
        if not record.handle:valid() then error("Obstacle reference was invalidated.") end
        local enabled, ancestor = true, node
        while ancestor do
            if ancestor:isOfType(ni.type.NiCollisionSwitch)
                and not (ancestor --[[@as niCollisionSwitch]]).collisionActive then enabled = false; break end
            if ancestor == root then break end
            ancestor = ancestor.parent
        end
        local data = node:isOfType(ni.type.NiTriShape) and (node --[[@as niTriShape]]).data or nil
        if enabled and data then
            local vertices = table.new(data.vertexCount, 0)
            for index, vertex in ipairs(data.vertices) do
                local world = node.worldTransform * vertex
                vertices[index] = { x = world.x, y = world.y, z = world.z }
                coroutine.yield()
            end
            for index = 1, data.activeTriangleCount do
                local indices = data.triangles[index].vertices
                if not indices or not vertices[indices[1] + 1] or not vertices[indices[2] + 1]
                    or not vertices[indices[3] + 1] then
                    record.unavailable = true
                    return
                end
                triangles[#triangles + 1] = { vertices[indices[1] + 1], vertices[indices[2] + 1], vertices[indices[3] + 1] }
                coroutine.yield()
            end
        elseif enabled and node:isOfType(ni.type.NiGeometry) then
            record.unavailable = true
            return
        end
        coroutine.yield()
    end
    record.triangles = triangles
end

--- Called from a resumable job. An unresolved intersecting source cannot establish clearance.
---@param records MCP.ObstacleRecord[]
---@param first MCP.PathfindingPosition
---@param last MCP.PathfindingPosition
---@param profile MCP.ObstacleProfile
---@return "clear"|"blocked"|"unknown" state
---@return string? referenceId Blocking or unresolved reference.
---@return MCP.ObstacleContact? contact Present only for `blocked`.
function this.CheckSegment(records, first, last, profile)
    local bounds, unresolved = this.SweepBounds(first, last, profile), nil
    for _, record in ipairs(records) do
        if this.Overlaps(bounds, record.bounds) then
            this.LoadTriangles(record)
            if record.unavailable then
                unresolved = record.referenceId or "unidentified_source"
            else
                for _, triangle in ipairs(record.triangles) do
                    if this.IntersectsSweep(first, last, profile, triangle) then
                        return "blocked", record.referenceId, { source_mode = record.sourceMode, triangle = triangle,
                            start_overlap = this.IntersectsSweep(first, first, profile, triangle),
                            end_overlap = this.IntersectsSweep(last, last, profile, triangle) }
                    end
                    coroutine.yield()
                end
            end
        end
        coroutine.yield()
    end
    return unresolved and "unknown" or "clear", unresolved
end

--- Widened body first, in one pass: a triangle the widened body misses costs one test, and only a widened hit
--- runs the exact test. `tight` is passable by the exact body but within `margin` of geometry; it is a cost, never a block.
---@param records MCP.ObstacleRecord[]
---@param first MCP.PathfindingPosition
---@param last MCP.PathfindingPosition
---@param profile MCP.ObstacleProfile
---@param margin number? Non-positive or nil degrades to `CheckSegment`.
---@return MCP.ObstacleClearance state
---@return string? referenceId Blocking, unresolved or first tight reference.
---@return MCP.ObstacleContact? contact Present only for `blocked`.
function this.CheckClearance(records, first, last, profile, margin)
    if not margin or margin <= 0 then return this.CheckSegment(records, first, last, profile) end
    local widened = { halfWidth = profile.halfWidth + margin, height = profile.height, groundMargin = profile.groundMargin }
    local bounds, exactBounds = this.SweepBounds(first, last, widened), this.SweepBounds(first, last, profile)
    local unresolved, tight, tightReference = nil, false, nil
    for _, record in ipairs(records) do
        if this.Overlaps(bounds, record.bounds) then
            this.LoadTriangles(record)
            if record.unavailable then
                -- An unverifiable source beside the exact body only leaves the margin unverified.
                if this.Overlaps(exactBounds, record.bounds) then unresolved = record.referenceId or "unidentified_source"
                else tight, tightReference = true, tightReference or record.referenceId end
            else
                for _, triangle in ipairs(record.triangles) do
                    if this.IntersectsSweep(first, last, widened, triangle) then
                        if this.IntersectsSweep(first, last, profile, triangle) then
                            return "blocked", record.referenceId, { source_mode = record.sourceMode, triangle = triangle,
                                start_overlap = this.IntersectsSweep(first, first, profile, triangle),
                                end_overlap = this.IntersectsSweep(last, last, profile, triangle) }
                        end
                        tight, tightReference = true, tightReference or record.referenceId
                    end
                    coroutine.yield()
                end
            end
        end
        coroutine.yield()
    end
    if unresolved then return "unknown", unresolved end
    if tight then return "tight", tightReference end
    return "clear"
end

--- Describe bounded collision-root access without retaining engine objects in the diagnostic response.
---@param root niNode?
---@return table inspection
local function InspectRoot(root)
    if not root then return { available = false } end
    local result = { available = true, type = root.RTTI and root.RTTI.name,
        nodes = 0, shapes = 0, vertices = 0, triangles = 0 }
    if root.worldTransform then
        local position = root.worldTransform.translation
        result.translation = { x = position.x, y = position.y, z = position.z }
    end
    for node in root:traverse() do
        result.nodes = result.nodes + 1
        local data = node:isOfType(ni.type.NiTriShape) and (node --[[@as niTriShape]]).data or nil
        if data then
            result.shapes = result.shapes + 1
            result.vertices = result.vertices + data.vertexCount
            result.triangles = result.triangles + data.activeTriangleCount
            local triangle = data.triangles[1]
            local indices = triangle and triangle.vertices
            result.indices_available = indices ~= nil and indices[1] ~= nil
        end
        if result.nodes >= 64 then result.truncated = true; break end
    end
    return result
end

local collisionObservation

--- Observe real player collisions briefly; never change collision flags or keep reference userdata.
---@return { events: table[], seen: table<string, boolean>, active: boolean } observation
local function StartCollisionObservation()
    if collisionObservation then return collisionObservation end
    local observation = { events = {}, seen = {}, active = true }
    collisionObservation = observation
    local callback, loadedCallback, expiry
    local function Stop()
        if not observation.active then return end
        observation.active = false
        event.unregister(tes3.event.collision, callback)
        event.unregister(tes3.event.loaded, loadedCallback)
        if expiry then expiry:cancel() end
    end
    callback = function(arguments)
        if arguments.reference ~= tes3.player or not arguments.target then return end
        local target = arguments.target
        local position = target.position
        local key = target.id .. "/" .. position.x .. "/" .. position.y .. "/" .. position.z
        if observation.seen[key] then return end
        observation.seen[key] = true
        local entry = { reference_id = target.id, object_type = target.object.objectType,
            position = { x = position.x, y = position.y, z = position.z } }
        observation.events[#observation.events + 1] = entry
        local ok, message = pcall(function()
            entry.collision = InspectRoot(target.sceneCollisionRoot)
            entry.scene = InspectRoot(target.sceneNode)
            entry.has_no_collision = target.hasNoCollision
            local player = tes3.player.position
            entry.player_position = { x = player.x, y = player.y, z = player.z }
        end)
        if not ok then entry.error = tostring(message) end
        if #observation.events >= 16 then Stop() end
    end
    loadedCallback = function() Stop(); collisionObservation = nil end
    event.register(tes3.event.collision, callback)
    event.register(tes3.event.loaded, loadedCallback)
    expiry = timer.start({ type = timer.real, duration = 180, callback = Stop })
    return observation
end

--- Bound both enumeration and reporting while checking the actual reference and shared-object APIs.
---@return table
function this.Probe()
    local result = { cells = {}, limit_per_cell = 16 }
    if tes3.player then
        local observation = StartCollisionObservation()
        result.player_collisions = observation.events
        result.observing_collisions = observation.active
    end
    for _, cell in ipairs(tes3.getActiveCells()) do
        local entry = { grid_x = cell.gridX, grid_y = cell.gridY, references = {} }
        result.cells[#result.cells + 1] = entry
        for reference in cell:iterateReferences(tes3.objectType.static, false) do
            local observation = { reference_id = reference.id }
            entry.references[#entry.references + 1] = observation
            local ok, message = pcall(function()
                observation.has_no_collision = reference.hasNoCollision
                observation.reference_collision = InspectRoot(reference.sceneCollisionRoot)
                observation.object_collision = InspectRoot(reference.object.sceneCollisionRoot)
                local box, node = reference.object.boundingBox, reference.sceneNode
                if box and node then observation.bounds = this.TransformBounds(box, node.worldTransform) end
                local position = reference.position
                observation.position = { x = position.x, y = position.y, z = position.z }
            end)
            if not ok then observation.error = tostring(message) end
            if #entry.references >= result.limit_per_cell then entry.truncated = true; break end
        end
    end
    local ok, message = pcall(function()
        local group = tes3.worldController.mobManager.mobCollisionGroup
        result.collision_groups = {}
        for _, name in ipairs({ "collidees", "colliders" }) do
            local observations = {}
            result.collision_groups[name] = observations
            for _, record in ipairs(group[name]) do
                if record and record.object then
                    local node = record.object
                    local reference = node:getGameReference(true)
                    local entry = { type = node.RTTI and node.RTTI.name,
                        reference_id = reference and reference.id,
                        object_type = reference and reference.object.objectType,
                        collision_root = InspectRoot(record.collisionRoot) }
                    if reference then
                        entry.has_collision_root = reference.sceneCollisionRoot ~= nil
                        local position = reference.position
                        entry.position = { x = position.x, y = position.y, z = position.z }
                    end
                    observations[#observations + 1] = entry
                    if #observations >= 64 then break end
                end
            end
        end
    end)
    if not ok then result.collision_group_error = tostring(message) end
    return result
end

return this
