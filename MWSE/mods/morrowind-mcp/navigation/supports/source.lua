local faces = require("morrowind-mcp.navigation.supports.geometry")
local collision = require("morrowind-mcp.navigation.obstacles.geometry")

--- Walking policy shared by every cached verdict; a source is rebuilt when any value differs.
---@class MCP.SupportParameters
---@field maxSlopeDegrees number
---@field maxClimb number
---@field maxDrop number
---@field clearanceMargin number
---@field tightCostMultiplier number

---@class MCP.SupportFaceEntry
---@field triangle MCP.ObstacleTriangle
---@field bounds MCP.ObstacleBounds
---@field face MCP.SupportFace? Nil for faces too steep to stand on; they still collide.
---@field reference_id string
---@field id string

---@class MCP.SupportFaceTile
---@field buckets table<string, MCP.SupportFaceEntry[]> 64-unit buckets keyed by `column/row`.
---@field unknown MCP.ObstacleBounds[] Bounds of sources whose triangles are unavailable.

---@class MCP.SupportStandingVerdict
---@field clear boolean
---@field floor number?
---@field reason string?
---@field tight boolean?

---@class MCP.SupportSweepVerdict
---@field clear boolean
---@field reason string?
---@field contact table?
---@field tight boolean?

---@class MCP.SupportSourceParams
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field profile MCP.ObstacleProfile? Defaults to the service profile.
---@field parameters MCP.SupportParameters
---@field work (fun())? Per-operation checkpoint; defaults to a coroutine yield.
---@field beginGeometry (fun())? Marks the start of cold mesh indexing.
---@field endGeometry (fun())?
---@field maxSamples integer? Memoized XY probes; default 4096.

--- Caches are valid for one service generation and parameter set. Verdicts that read an incomplete
--- source are never cached, so they are recomputed once LAND or obstacle coverage completes.
---@class MCP.SupportSource
---@field terrain MCP.TerrainGridManager
---@field service MCP.ObstacleService
---@field profile MCP.ObstacleProfile
---@field parameters MCP.SupportParameters
---@field generation integer? Service generation that owns this cache.
---@field work fun()
---@field beginGeometry fun()
---@field endGeometry fun()
---@field tiles table<string, MCP.ObstacleRecord[]> Candidate records by 1024-unit tile.
---@field faceTiles table<string, MCP.SupportFaceTile> Triangle indexes by 1024-unit tile.
---@field points table<string, MCP.SupportSample[]> Memoized candidates by XY key.
---@field pointOrder string[] Ring of memoized keys for eviction.
---@field pointSlot integer
---@field pointCount integer?
---@field evictedSamples integer
---@field maxSamples integer
---@field standing table<string, MCP.SupportStandingVerdict>
---@field standingCount integer
---@field sweeps table<string, MCP.SupportSweepVerdict> Keyed by the unordered endpoint pair.
---@field sweepOrder string[]
---@field sweepSlot integer
---@field sweepCount integer
---@field reusedSweeps integer
---@field landFaces table<MCP.TerrainGrid, table<integer, MCP.SupportFace[]>> Weak keys.
---@field triangleInfo table<MCP.ObstacleTriangle, { bounds: MCP.ObstacleBounds, face: MCP.SupportFace? }> Weak keys.
---@field preparedLandCount integer
---@field incompleteRevision integer? Bumped whenever a query reads an incomplete source.
---@field operations integer
---@field sampleQueries integer?
---@field pending boolean A required LAND grid is still being built.
---@field unavailable boolean A required LAND grid is unavailable.
---@field unknown boolean An overlapping obstacle source could not be read.
---@field rejected table<string, integer> Rejection counts by reason.
---@field rejectionExamples table[] Bounded rejection diagnostics.
---@field selected { position: MCP.PathfindingPosition, kind: string?, cell_id: MCP.CellIdentityKey?, reference_id: string?, normal: MCP.PathfindingPosition, body_floor: number }[] At most 256 standing samples.
local this = {}

--- Spatial support queries share copied obstacle geometry, but never mutate completed LAND snapshots.
---@param params MCP.SupportSourceParams
---@return MCP.SupportSource
function this.new(params)
    return setmetatable({ terrain = params.terrain, service = params.service, profile = params.profile or params.service.profile,
        parameters = params.parameters, work = params.work or function() coroutine.yield() end,
        beginGeometry = params.beginGeometry or function() end, endGeometry = params.endGeometry or function() end,
        tiles = {}, faceTiles = {}, points = {}, standing = {}, standingCount = 0, operations = 0, pending = false, unavailable = false,
        pointOrder = {}, pointSlot = 1, evictedSamples = 0,
        -- Weak keys release prepared faces once scoped invalidation drops their triangles or grids.
        landFaces = setmetatable({}, { __mode = "k" }), triangleInfo = setmetatable({}, { __mode = "k" }), preparedLandCount = 0,
        sweeps = {}, sweepOrder = {}, sweepSlot = 1, sweepCount = 0, reusedSweeps = 0,
        unknown = false, rejected = {}, rejectionExamples = {}, selected = {}, maxSamples = params.maxSamples or 4096 }, { __index = this })
end

--- Spatially index copied triangles, including walls, once per demanded tile; no whole-mesh scan per foot probe.
---@param column integer 1024-unit tile column.
---@param row integer 1024-unit tile row.
---@return MCP.SupportFaceTile
function this:FaceTile(column, row)
    local key = column .. "/" .. row
    if self.faceTiles[key] then return self.faceTiles[key] end
    self.beginGeometry()
    local tile = { buckets = {}, unknown = {} }
    for _, record in ipairs(self:Records({ x = column * 1024, y = row * 1024 })) do
        collision.LoadTriangles(record)
        if record.unavailable then
            tile.unknown[#tile.unknown + 1] = record.bounds
        else
            for triangleIndex, triangle in ipairs(record.triangles) do
                local info = self.triangleInfo[triangle]
                if not info then
                    local bounds = { min = { x = math.huge, y = math.huge, z = math.huge },
                        max = { x = -math.huge, y = -math.huge, z = -math.huge } }
                    for _, vertex in ipairs(triangle) do
                        for _, axis in ipairs({ "x", "y", "z" }) do
                            bounds.min[axis] = math.min(bounds.min[axis], vertex[axis])
                            bounds.max[axis] = math.max(bounds.max[axis], vertex[axis])
                        end
                    end
                    info = { bounds = bounds, face = faces.PrepareTriangle(triangle, self.parameters.maxSlopeDegrees) }
                    self.triangleInfo[triangle] = info
                end
                local bounds = info.bounds
                local entry = { triangle = triangle, bounds = bounds, face = info.face, reference_id = record.referenceId,
                    id = tostring(record) .. "/" .. triangleIndex }
                for bucketColumn = math.max(column * 16, math.floor(bounds.min.x / 64)), math.min(column * 16 + 15, math.floor(bounds.max.x / 64)) do
                    for bucketRow = math.max(row * 16, math.floor(bounds.min.y / 64)), math.min(row * 16 + 15, math.floor(bounds.max.y / 64)) do
                        local bucketKey = bucketColumn .. "/" .. bucketRow
                        tile.buckets[bucketKey] = tile.buckets[bucketKey] or {}
                        local bucket = tile.buckets[bucketKey]
                        bucket[#bucket + 1] = entry
                        self:Work()
                    end
                end
                self:Work()
            end
        end
    end
    self.faceTiles[key] = tile
    self.endGeometry()
    return tile
end

--- Collidable triangles overlapping `bounds`, each listed once even when it spans several buckets.
---@param bounds MCP.ObstacleBounds
---@return MCP.SupportFaceEntry[] entries
---@return boolean unknown True when an unavailable source overlaps `bounds`.
function this:Triangles(bounds)
    local entries, seen, unknown = {}, {}, false
    for column = math.floor(bounds.min.x / 64), math.floor(bounds.max.x / 64) do
        for row = math.floor(bounds.min.y / 64), math.floor(bounds.max.y / 64) do
            local tile = self:FaceTile(math.floor(column / 16), math.floor(row / 16))
            for _, entry in ipairs(tile.buckets[column .. "/" .. row] or {}) do
                if not seen[entry.triangle] and collision.Overlaps(bounds, entry.bounds) then
                    entries[#entries + 1] = entry
                    seen[entry.triangle] = true
                end
                self:Work()
            end
            for _, missing in ipairs(tile.unknown) do
                if collision.Overlaps(bounds, missing) then unknown = true end
            end
        end
    end
    return entries, unknown
end

--- A scoped source change drops only overlapping 1024-unit indexes; small probe caches are rebuilt on demand.
---@param bounds MCP.ObstaclePlanarBounds
---@param padding number Body half-width plus clearance margin.
function this:Invalidate(bounds, padding)
    ---@param cache table<string, any> Keyed by 1024-unit `column/row`.
    local function Drop(cache)
        for key in pairs(cache) do
            local column, row = key:match("^(-?%d+)/(-?%d+)$")
            column, row = tonumber(column), tonumber(row)
            if column * 1024 - padding <= bounds.max.x and (column + 1) * 1024 + padding >= bounds.min.x
                and row * 1024 - padding <= bounds.max.y and (row + 1) * 1024 + padding >= bounds.min.y then
                cache[key] = nil
            end
        end
    end
    Drop(self.tiles)
    Drop(self.faceTiles)
    self.points, self.pointOrder, self.pointSlot, self.pointCount = {}, {}, 1, 0
    self.standing, self.standingCount = {}, 0
    self.sweeps, self.sweepOrder, self.sweepSlot, self.sweepCount = {}, {}, 1, 0
end

--- Count one operation and run the owner's checkpoint, which may yield or raise on an exhausted budget.
function this:Work()
    self.operations = self.operations + 1
    self.work()
end

--- Index existing source bounds once per spatial tile; transformations retain their own resumable cursor.
---@param position { x: number, y: number } Any point inside the 1024-unit tile.
---@return MCP.ObstacleRecord[]
function this:Records(position)
    local column, row = math.floor(position.x / 1024), math.floor(position.y / 1024)
    local key = column .. "/" .. row
    if self.tiles[key] then return self.tiles[key] end
    local records = {}
    local margin = self.profile.halfWidth
    for _, record in ipairs(self.service.records) do
        if record.bounds.min.x <= (column + 1) * 1024 + margin and record.bounds.max.x >= column * 1024 - margin
            and record.bounds.min.y <= (row + 1) * 1024 + margin and record.bounds.max.y >= row * 1024 - margin then
            records[#records + 1] = record
        end
        self:Work()
    end
    self.tiles[key] = records
    return records
end

--- Reconstruct the verified checkerboard LAND face from its numeric snapshot, not an engine cell handle.
---@param grid MCP.TerrainGrid
---@param position { x: number, y: number }
---@param raw boolean? True ignores the walkable slope limit, for footprint height probes.
---@param column integer Quad column; the quad spans to `column + 1`.
---@param row integer Quad row; the quad spans to `row + 1`.
---@return MCP.SupportSample? support
---@return "unsampled"? reason
function this:LandQuad(grid, position, raw, column, row)
    if column < 0 or row < 0 or column >= grid.width - 1 or row >= grid.height - 1 then return nil end
    local key = (row * grid.width + column + 1) * 2 + (raw and 1 or 0)
    self.landFaces[grid] = self.landFaces[grid] or {}
    local prepared = self.landFaces[grid][key]
    if not prepared then
        local indices = { grid:Index(column, row), grid:Index(column + 1, row),
            grid:Index(column, row + 1), grid:Index(column + 1, row + 1) }
        for _, index in ipairs(indices) do
            if not index or grid:SampleClassification(index) == "unsampled" then
                self.incompleteRevision = (self.incompleteRevision or 0) + 1
                return nil, "unsampled"
            end
        end
        local vertices = {}
        for index, sample in ipairs(indices) do vertices[index] = grid:WorldPosition(sample) end
        local split = (column + row) % 2 == 0 and { { 1, 2, 4 }, { 1, 4, 3 } } or { { 1, 2, 3 }, { 2, 4, 3 } }
        prepared = {}
        for _, corners in ipairs(split) do
            local face = faces.PrepareTriangle({ vertices[corners[1]], vertices[corners[2]], vertices[corners[3]] }, raw and 90 or self.parameters.maxSlopeDegrees)
            if face then prepared[#prepared + 1] = face end
        end
        self.landFaces[grid][key] = prepared
        self.preparedLandCount = self.preparedLandCount + 1
    end
    for _, face in ipairs(prepared) do
        local support = faces.SamplePrepared(face, position)
        if support and (grid.waterLevel == nil or support.position.z >= grid.waterLevel) then
            support.kind, support.cell_id, support.grid = "land", grid.cellId, grid
            support.id = grid.cellId .. "/land"
            return support
        end
    end
    return nil
end

--- LAND support at XY. Points on quad borders also try the neighboring quads that share them.
---@param position { x: number, y: number }
---@param raw boolean? True ignores the walkable slope limit, for footprint height probes.
---@return MCP.SupportSample? support
---@return ("pending"|"unavailable"|"unknown"|"unsampled")? reason Why an incomplete source gave no support.
function this:Land(position, raw)
    local grid, pending = self.terrain:GetGridAt(math.floor(position.x / 8192), math.floor(position.y / 8192))
    if not grid then
        self.incompleteRevision = (self.incompleteRevision or 0) + 1
        self.pending = self.pending or pending
        self.unavailable = self.unavailable or not pending
        return nil, pending and "pending" or "unavailable"
    end
    if self.service.records.coverage and not self.service.records.coverage[grid.cellId] then
        self.incompleteRevision = (self.incompleteRevision or 0) + 1
        self.unknown = true
        return nil, "unknown"
    end
    local columnValue, rowValue = (position.x - grid.originX) / grid.interval, (position.y - grid.originY) / grid.interval
    local column, row = math.floor(columnValue), math.floor(rowValue)
    local columns, rows = { column }, { row }
    if math.abs(columnValue - column) < 0.00001 then columns[#columns + 1] = column - 1 end
    if math.abs(rowValue - row) < 0.00001 then rows[#rows + 1] = row - 1 end
    local incomplete
    for _, sampleColumn in ipairs(columns) do
        for _, sampleRow in ipairs(rows) do
            local support, reason = self:LandQuad(grid, position, raw, sampleColumn, sampleRow)
            if support then return support end
            incomplete = incomplete or reason
        end
    end
    return nil, incomplete
end

--- Keep every usable height at XY. Selecting the highest one would turn cave roofs into false goals.
---@param position { x: number, y: number }
---@param probeOnly boolean? Skip memoization for one-off footprint probes.
---@return MCP.SupportSample[] candidates Ascending by height.
function this:Candidates(position, probeOnly)
    local key = string.format("%.4f/%.4f", position.x, position.y)
    if self.points[key] then return self.points[key] end
    self.sampleQueries = (self.sampleQueries or 0) + 1
    local candidates = {}
    local land, landStatus = self:Land(position)
    if land then candidates[#candidates + 1] = land end
    local grid = self.terrain:GetGridAt(math.floor(position.x / 8192), math.floor(position.y / 8192))
    local cacheable = landStatus == nil
    if grid and (not self.service.records.coverage or self.service.records.coverage[grid.cellId]) then
        local entries, unknown = self:Triangles({ min = { x = position.x, y = position.y, z = -math.huge },
            max = { x = position.x, y = position.y, z = math.huge } })
        self.unknown = self.unknown or unknown
        cacheable = cacheable and not unknown
        for _, entry in ipairs(entries) do
            local support = faces.SamplePrepared(entry.face, position)
            if support and (grid.waterLevel == nil or support.position.z >= grid.waterLevel) then
                support.kind, support.cell_id, support.grid = "static", grid.cellId, grid
                support.reference_id, support.triangle = entry.reference_id, entry.triangle
                support.id = entry.id
                local duplicate = false
                for _, existing in ipairs(candidates) do
                    if math.abs(existing.position.z - support.position.z) < 0.001 then duplicate = true; break end
                end
                if not duplicate then candidates[#candidates + 1] = support end
            end
            self:Work()
        end
    end
    table.sort(candidates, function(first, last) return first.position.z < last.position.z end)
    -- Probe results are deterministic for this immutable generation; evicting memo entries never invalidates graph nodes.
    if probeOnly or not cacheable then return candidates end
    if (self.pointCount or 0) < self.maxSamples then
        self.pointCount = (self.pointCount or 0) + 1
        self.pointOrder[self.pointCount] = key
    else
        self.points[self.pointOrder[self.pointSlot]] = nil
        self.pointOrder[self.pointSlot] = key
        self.pointSlot = self.pointSlot % self.maxSamples + 1
        self.evictedSamples = self.evictedSamples + 1
    end
    self.points[key] = candidates
    return candidates
end

--- Clearance uses nine footprint support probes and the live actor height, not a race-independent constant.
--- The highest verified foot contact protects the head during the engine's small step-up motion.
---@param support MCP.SupportSample Receives the cached verdict fields.
---@return boolean clear
---@return number? floor Body floor height when clear.
function this:Standing(support)
    if support.standing ~= nil then return support.standing, support.floor end
    local position, halfWidth = support.position, self.profile.halfWidth
    local initialRevision = self.incompleteRevision or 0
    local standingKey = string.format("%.17g/%.17g/%.17g/%.17g/%.17g", position.x, position.y, position.z, support.slopeX, support.slopeY)
    local cached = self.standing[standingKey]
    if cached then
        support.standing, support.floor, support.reason, support.tight = cached.clear, cached.floor, cached.reason, cached.tight
        return cached.clear, cached.floor
    end
    --- Cache only verdicts computed without reading an incomplete source.
    ---@param clear boolean
    ---@param floor number?
    ---@param reason string?
    ---@param tight boolean?
    ---@return boolean clear
    ---@return number? floor
    local function Save(clear, floor, reason, tight)
        if (self.incompleteRevision or 0) ~= initialRevision then
            support.standing, support.floor, support.reason = nil, nil, reason
            return clear, floor
        end
        if self.standingCount >= 8192 then self.standing, self.standingCount = {}, 0 end
        self.standing[standingKey] = { clear = clear, floor = floor, reason = reason, tight = tight }
        self.standingCount = self.standingCount + 1
        support.standing, support.floor, support.reason, support.tight = clear, floor, reason, tight
        return clear, floor
    end
    for _, candidate in ipairs(self:Candidates(position, true)) do
        if candidate.position.z > position.z + 0.001 and candidate.position.z <= position.z + self.parameters.maxClimb + 0.001 then
            return Save(false, nil, "support_covered")
        end
    end
    local highest = position.z
    for _, offsetX in ipairs({ -halfWidth, 0, halfWidth }) do
        for _, offsetY in ipairs({ -halfWidth, 0, halfWidth }) do
            local expected = position.z + support.slopeX * offsetX + support.slopeY * offsetY
            local nearest, difference
            local tolerance = math.max(self.parameters.maxClimb,
                math.tan(math.rad(self.parameters.maxSlopeDegrees)) * math.sqrt(offsetX * offsetX + offsetY * offsetY)) + 0.001
            local probe = { x = position.x + offsetX, y = position.y + offsetY }
            local candidates = self:Candidates(probe, true)
            local rawLand = self:Land(probe, true)
            if rawLand then candidates = { table.unpack(candidates) }; candidates[#candidates + 1] = rawLand end
            for _, candidate in ipairs(candidates) do
                local delta = math.abs(candidate.position.z - expected)
                if candidate.position.z <= expected + self.parameters.maxClimb + 0.001
                    and candidate.position.z >= expected - tolerance
                    and (not nearest or candidate.position.z > nearest.position.z) then
                    nearest, difference = candidate, delta
                end
            end
            if not nearest or difference > tolerance then
                support.standing, support.reason = false, "support_footprint"
                self.rejected.support_footprint = (self.rejected.support_footprint or 0) + 1
                if #self.rejectionExamples < 8 then self.rejectionExamples[#self.rejectionExamples + 1] = {
                    reason = "support_footprint", position = position, kind = support.kind, reference_id = support.reference_id,
                    probe = { x = position.x + offsetX, y = position.y + offsetY }, expected_height = expected,
                    nearest_height = nearest and nearest.position.z, difference = difference, tolerance = tolerance } end
                return Save(false, nil, "support_footprint")
            end
            highest = math.max(highest, nearest.position.z)
            self:Work()
        end
    end
    local slopeRise = math.tan(math.rad(self.parameters.maxSlopeDegrees)) * halfWidth * math.sqrt(2)
    local contacts = self:Triangles({ min = { x = position.x - halfWidth, y = position.y - halfWidth, z = position.z - slopeRise },
        max = { x = position.x + halfWidth, y = position.y + halfWidth, z = position.z + slopeRise + self.parameters.maxClimb } })
    for _, entry in ipairs(contacts) do
        local height = faces.FootContact(entry.triangle, support, halfWidth, self.parameters.maxClimb)
        if height then highest = math.max(highest, height) end
        self:Work()
    end
    local body = { x = position.x, y = position.y, z = highest }
    local clear, reason, contact, tight = self:Clear(body, body)
    if clear and #self.selected < 256 then
        self.selected[#self.selected + 1] = { position = position, kind = support.kind,
            cell_id = support.cell_id, reference_id = support.reference_id, normal = support.normal, body_floor = highest }
    elseif not clear then
        reason = reason or "support_clearance"
        self.rejected[reason] = (self.rejected[reason] or 0) + 1
        if #self.rejectionExamples < 16 then self.rejectionExamples[#self.rejectionExamples + 1] = {
            reason = reason, position = position, kind = support.kind, reference_id = support.reference_id,
            body_floor = highest, body_height = self.profile.height, contact = contact } end
    end
    return Save(clear, highest, reason, clear and tight == true)
end

--- Check the complete box above verified foot contacts; walls, low ceilings and other objects stay collidable.
---@param first MCP.PathfindingPosition Body floor at the sweep start.
---@param last MCP.PathfindingPosition Body floor at the sweep end.
---@return boolean clear
---@return string? reason
---@return table? contact First blocking triangle and its reference.
---@return boolean? tight Clear for the exact body but not for the margin-widened body.
function this:Clear(first, last)
    self:Work()
    local firstKey = string.format("%.17g/%.17g/%.17g", first.x, first.y, first.z)
    local lastKey = string.format("%.17g/%.17g/%.17g", last.x, last.y, last.z)
    local key = firstKey < lastKey and firstKey .. ">" .. lastKey or lastKey .. ">" .. firstKey
    local cached = self.sweeps[key]
    if cached then self.reusedSweeps = self.reusedSweeps + 1; return cached.clear, cached.reason, cached.contact, cached.tight end
    ---@param clear boolean
    ---@param reason string?
    ---@param contact table?
    ---@param tight boolean?
    ---@return boolean clear
    ---@return string? reason
    ---@return table? contact
    ---@return boolean? tight
    local function Save(clear, reason, contact, tight)
        if self.sweepCount < 8192 then
            self.sweepCount = self.sweepCount + 1
            self.sweepOrder[self.sweepCount] = key
        else
            self.sweeps[self.sweepOrder[self.sweepSlot]] = nil
            self.sweepOrder[self.sweepSlot] = key
            self.sweepSlot = self.sweepSlot % 8192 + 1
        end
        self.sweeps[key] = { clear = clear, reason = reason, contact = contact, tight = tight }
        return clear, reason, contact, tight
    end
    local bounds = collision.SweepBounds(first, last, self.profile)
    local margin = self.parameters.clearanceMargin or 0
    local widened = margin > 0 and { halfWidth = self.profile.halfWidth + margin, height = self.profile.height,
        groundMargin = self.profile.groundMargin } or self.profile
    local entries, unknown = self:Triangles(margin > 0 and collision.SweepBounds(first, last, widened) or bounds)
    local tight = false
    if unknown and margin > 0 then
        -- An unverifiable source beside the exact body only leaves the margin unverified.
        unknown = select(2, self:Triangles(bounds))
        tight = not unknown
    end
    if unknown then
        self.incompleteRevision = (self.incompleteRevision or 0) + 1
        self.unknown = true
        return false, "support_unknown"
    end
    -- One pass: the widened body contains the exact body, so only a widened hit needs the exact test.
    for _, entry in ipairs(entries) do
        if collision.IntersectsSweep(first, last, widened, entry.triangle) then
            if margin <= 0 or collision.IntersectsSweep(first, last, self.profile, entry.triangle) then
                return Save(false, "support_clearance", { reference_id = entry.reference_id, triangle = entry.triangle,
                    from = first, to = last, bounds = bounds })
            end
            tight = true
        end
        self:Work()
    end
    return Save(true, nil, nil, tight)
end

--- Follow real support heights in short bounded segments instead of interpolating through an entire obstacle.
---@param first MCP.SupportSample
---@param last MCP.SupportSample
---@return boolean allowed
---@return string? reason
---@return MCP.PathfindingPosition[]? positions Supported positions after `first`, ending at `last`.
---@return boolean? tight Any leg or standing sample was within the clearance margin.
function this:Connect(first, last)
    local distance = math.sqrt((last.position.x - first.position.x) ^ 2 + (last.position.y - first.position.y) ^ 2)
    local count = math.max(1, math.ceil(distance / 8))
    local previous, positions, tight = first, {}, false
    for index = 1, count do
        local fraction = index / count
        local query = { x = first.position.x + (last.position.x - first.position.x) * fraction,
            y = first.position.y + (last.position.y - first.position.y) * fraction }
        local expected = previous.position.z + previous.slopeX * (query.x - previous.position.x)
            + previous.slopeY * (query.y - previous.position.y)
        local selected, difference, rejectedReason
        local candidates = { table.unpack(self:Candidates(query)) }
        table.sort(candidates, function(firstCandidate, lastCandidate)
            return math.abs(firstCandidate.position.z - expected) < math.abs(lastCandidate.position.z - expected)
        end)
        for _, candidate in ipairs(candidates) do
            if index < count or math.abs(candidate.position.z - last.position.z) < 0.01 then
                local delta = math.abs(candidate.position.z - expected)
                local continuous = delta < 0.01
                local connected, connectionReason = faces.CanConnect(previous.position, candidate.position, self.parameters, continuous)
                if not connected then rejectedReason = rejectedReason or connectionReason end
                if connected and (not difference or delta < difference) and self:Standing(candidate) then
                    selected, difference = candidate, delta
                elseif connected and candidate.standing == false then rejectedReason = rejectedReason or candidate.reason
                end
            else rejectedReason = rejectedReason or "support_target_layer"
            end
        end
        if not selected then return false, rejectedReason or "support_no_surface" end
        local clear, floor = self:Standing(selected)
        if not clear then return false, selected.reason end
        local previousClear, previousFloor = self:Standing(previous)
        if not previousClear then return false, previous.reason end
        local oldBody = { x = previous.position.x, y = previous.position.y, z = previousFloor }
        local newBody = { x = selected.position.x, y = selected.position.y, z = floor }
        local expectedFloor = previousFloor + previous.slopeX * (query.x - previous.position.x)
            + previous.slopeY * (query.y - previous.position.y)
        local continuous = math.abs(floor - expectedFloor) < 0.01
        local connected, connectionReason = faces.CanConnect(oldBody, newBody, self.parameters, continuous)
        if not connected then return false, connectionReason end
        local safe, reason, _, tightLeg
        if continuous then
            safe, reason, _, tightLeg = self:Clear(oldBody, newBody)
        elseif floor >= previousFloor then
            local lifted = { x = oldBody.x, y = oldBody.y, z = floor }
            safe, reason, _, tightLeg = self:Clear(oldBody, lifted)
            if safe then
                local secondTight
                safe, reason, _, secondTight = self:Clear(lifted, newBody)
                tightLeg = tightLeg or secondTight
            end
        else
            local above = { x = newBody.x, y = newBody.y, z = previousFloor }
            safe, reason, _, tightLeg = self:Clear(oldBody, above)
            if safe then
                local secondTight
                safe, reason, _, secondTight = self:Clear(above, newBody)
                tightLeg = tightLeg or secondTight
            end
        end
        if not safe then return false, reason end
        tight = tight or tightLeg or selected.tight
        positions[#positions + 1] = selected.position
        previous = selected
        self:Work()
    end
    return true, nil, positions, tight == true
end

return this
