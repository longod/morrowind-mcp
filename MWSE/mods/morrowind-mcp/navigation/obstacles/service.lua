local geometry = require("morrowind-mcp.navigation.obstacles.geometry")
local gridModule = require("morrowind-mcp.navigation.terrain.grid")
local cellutil = require("morrowind-mcp.tes3.cell")

---@alias MCP.ObstacleJobState "queued"|"baking"|"ready"|"unavailable"|"cancelled"|"invalidated"

--- Shared bake work. `users` and `work` are cleared once the job reaches a terminal state.
---@class MCP.ObstacleJob
---@field key string
---@field state MCP.ObstacleJobState
---@field priority number? Higher priorities run first.
---@field users table<table, boolean>? Consumers holding demand on unfinished work.
---@field work thread?
---@field segment boolean? True for segment jobs, including the shared geometry-source job.
---@field error string?
---@field source_error string?

--- Endpoint or connector sweep. The shared `geometry-source` job has no endpoints and no result.
---@class MCP.ObstacleSegment: MCP.ObstacleJob
---@field from MCP.PathfindingPosition
---@field to MCP.PathfindingPosition
---@field result MCP.ObstacleClearance?
---@field reference_id string?
---@field contact MCP.ObstacleContact?

--- Baked node and outgoing-edge states for a square of grid samples. Offsets index `indices`, not the grid.
---@class MCP.ObstacleTile: MCP.ObstacleJob
---@field cell_id MCP.CellIdentityKey
---@field grid MCP.TerrainGrid
---@field indices integer[] Owned grid samples in node-offset order.
---@field nodes integer[] State codes by node offset.
---@field edges integer[] State codes by `(nodeOffset - 1) * 8 + directionSlot`.
---@field min MCP.PathfindingPosition
---@field max MCP.PathfindingPosition
---@field blocked_edges integer[] Edge offsets.
---@field blocked_nodes integer[] Node offsets.
---@field tight_edges integer[] Edge offsets.
---@field tight_nodes integer[] Node offsets.
---@field blocked_references table<integer, string> Blocking reference by edge offset.
---@field unknown_count integer
---@field unknown_edges integer?
---@field unknown_examples { from: MCP.PathfindingPosition, to: MCP.PathfindingPosition, reference_id: string? }[]

--- Scoped source change. `apply` swaps records and invalidates their bounds; it never enqueues.
---@class MCP.ObstacleUpdate
---@field kind "cell"|"reference"
---@field cell_id MCP.CellIdentityKey?
---@field apply fun()
---@field begin fun()? Restart the cell collection from scratch.
---@field work thread? Resumable cell collection.
---@field started boolean?
---@field restart boolean? A reference changed after collection started.

---@class MCP.ObstacleInvalidation
---@field revision integer
---@field bounds MCP.ObstaclePlanarBounds

---@class MCP.ObstacleServiceParams
---@field sourceFactory (fun(): MCP.ObstacleRecords)? Full collection, resumed as a coroutine.
---@field clock (fun(): number)? Seconds.
---@field cellCollector (fun(cell: tes3cell, records: MCP.ObstacleRecords): MCP.ObstacleRecords)?
---@field referenceCollector (fun(reference: tes3reference, cellId: MCP.CellIdentityKey?): MCP.ObstacleRecord?)?
---@field tileSize integer? Samples per tile side; default 8.
---@field maxOperations integer? Coroutine resumes per frame; default 512.
---@field maxMilliseconds number? Work time per frame; default 2.
---@field profile MCP.ObstacleProfile?
---@field clearanceMargin number? Default 0.
---@field onChanged fun(layer: "obstacles", cellId: MCP.CellIdentityKey?)? Notification only; never renders here.
---@field onInvalidated fun(bounds: MCP.ObstaclePlanarBounds)?

---@class MCP.ObstacleSnapshotEdge
---@field from MCP.PathfindingPosition
---@field to MCP.PathfindingPosition
---@field reference_id string?
---@field tight boolean?

---@class MCP.ObstacleSnapshotTile
---@field key string
---@field cell_id MCP.CellIdentityKey
---@field state MCP.ObstacleJobState
---@field error string?
---@field min MCP.PathfindingPosition
---@field max MCP.PathfindingPosition
---@field unknown_count integer
---@field unknown_examples table[]
---@field blocked_edges MCP.ObstacleSnapshotEdge[]
---@field blocked_nodes MCP.PathfindingPosition[]
---@field tight_edges MCP.ObstacleSnapshotEdge[]
---@field tight_nodes MCP.PathfindingPosition[]
---@field truncated boolean

---@class MCP.ObstacleSnapshotSupports
---@field samples { position: MCP.PathfindingPosition, cell_id: MCP.CellIdentityKey }[]
---@field edges MCP.ObstacleSnapshotEdge[]
---@field path MCP.PathfindingPosition[] Latest support path, strided to at most 512 points.
---@field sample_count integer
---@field rejected table<string, integer>

---@class MCP.ObstacleSnapshot
---@field generation integer
---@field pending integer
---@field completed integer
---@field source_error string?
---@field operations integer
---@field blocked_edges integer
---@field unknown_edges integer
---@field tight_edges integer
---@field clearance_margin number
---@field tiles MCP.ObstacleSnapshotTile[] At most 64 tiles.
---@field truncated boolean
---@field supports MCP.ObstacleSnapshotSupports?

---@class MCP.ObstacleService
---@field tiles table<string, MCP.ObstacleTile>
---@field nodeTiles table<MCP.CellIdentityKey, table<integer, MCP.ObstacleTile>> Owning tile by grid sample.
---@field nodeOffsets table<MCP.CellIdentityKey, table<integer, integer>> Node offset in the owning tile by grid sample.
---@field segments table<string, MCP.ObstacleSegment>
---@field queue (MCP.ObstacleTile|MCP.ObstacleSegment)[] Ordered by descending priority.
---@field readers table<table, boolean> Resumable searches that freeze completion while they read.
---@field generation integer Bumped by every full `Clear`.
---@field records MCP.ObstacleRecords? Nil until the first full collection completes.
---@field source thread? Full collection in progress.
---@field sourceError string?
---@field sourceFactory fun(): MCP.ObstacleRecords
---@field clock fun(): number
---@field cellCollector fun(cell: tes3cell, records: MCP.ObstacleRecords): MCP.ObstacleRecords
---@field referenceCollector fun(reference: tes3reference, cellId: MCP.CellIdentityKey?): MCP.ObstacleRecord?
---@field tileSize integer
---@field maxOperations integer
---@field maxMilliseconds number
---@field profile MCP.ObstacleProfile? Nil until a navigator sets the actor footprint.
---@field clearanceMargin number
---@field onChanged fun(layer: "obstacles", cellId: MCP.CellIdentityKey?)?
---@field onInvalidated fun(bounds: MCP.ObstaclePlanarBounds)?
---@field revision integer Bumped by every scoped invalidation.
---@field invalidations MCP.ObstacleInvalidation[] Bounded log, oldest first.
---@field updates MCP.ObstacleUpdate[] Scoped updates applied before any tile work.
---@field pendingCells table<MCP.CellIdentityKey, MCP.ObstacleUpdate> Cell updates not yet applied.
---@field updateOperations integer
---@field operations integer Total resumes; consumers derive their own work from differences.
---@field completed integer
---@field blocked integer Blocked edges across live tiles.
---@field unknown integer Unknown edges across live tiles.
---@field tight integer Tight edges across live tiles.
---@field supportSource MCP.SupportSource? Support cache shared by support searches of this generation.
---@field supportGraph MCP.SupportGraph? Latest support graph, retained only for snapshots.
---@field supportPath MCP.SupportPath? Latest support path, retained only for snapshots.
---@field callbacks table<string, function>?
---@field simulateCallback fun()?
local this = {}
local stateCodes = { clear = 1, blocked = 2, unknown = 3, tight = 4 }
local stateNames = { "clear", "blocked", "unknown", "tight" }
local directionSlots = {}
for index, direction in ipairs(gridModule.directions) do directionSlots[direction.mask] = index end
local maxInvalidations = 64

--- Demand-driven spatial bake service. No destination, navigation ID, controller or MCP request is owned here.
---@param params MCP.ObstacleServiceParams? Injectable source, clock, profile, frame limits and notification-only callbacks.
---@return MCP.ObstacleService
function this.new(params)
    params = params or {}
    return setmetatable({ tiles = {}, nodeTiles = {}, nodeOffsets = {}, segments = {}, queue = {}, readers = {}, generation = 0, records = nil,
        sourceFactory = params.sourceFactory or geometry.Collect, clock = params.clock or os.clock,
        cellCollector = params.cellCollector or geometry.CollectCell,
        referenceCollector = params.referenceCollector or geometry.CollectReference,
        tileSize = params.tileSize or 8, maxOperations = params.maxOperations or 512,
        maxMilliseconds = params.maxMilliseconds or 2, profile = params.profile, clearanceMargin = params.clearanceMargin or 0,
        onChanged = params.onChanged, onInvalidated = params.onInvalidated, revision = 0, invalidations = {}, updates = {},
        pendingCells = {},
        updateOperations = 0, operations = 0, completed = 0, blocked = 0, unknown = 0, tight = 0 }, { __index = this })
end

---@param first MCP.ObstaclePlanarBounds?
---@param second MCP.ObstaclePlanarBounds?
---@return MCP.ObstaclePlanarBounds?
local function Union(first, second)
    if not first then return second end
    if not second then return first end
    return { min = { x = math.min(first.min.x, second.min.x), y = math.min(first.min.y, second.min.y) },
        max = { x = math.max(first.max.x, second.max.x), y = math.max(first.max.y, second.max.y) } }
end

--- Interior cells have no world-grid footprint; their records' bounds alone describe the change.
---@param cell tes3cell
---@return MCP.ObstaclePlanarBounds?
local function CellBounds(cell)
    if cell.isInterior or cell.gridX == nil or cell.gridY == nil then return nil end
    local size = cellutil.exteriorCellSize
    return { min = { x = cell.gridX * size, y = cell.gridY * size }, max = { x = (cell.gridX + 1) * size, y = (cell.gridY + 1) * size } }
end

--- Remove matching records and return them so their bounds can be invalidated.
---@param matches fun(record: MCP.ObstacleRecord): boolean
---@return MCP.ObstacleRecord[] removed
function this:RemoveRecords(matches)
    local removed, kept = {}, 0
    for index = 1, #self.records do
        local record = self.records[index]
        self.records[index] = nil
        if matches(record) then removed[#removed + 1] = record
        else kept = kept + 1; self.records[kept] = record end
    end
    return removed
end

--- Remove a tile or segment from every index exactly once, together with its counter contributions.
---@param self MCP.ObstacleService
---@param job MCP.ObstacleTile|MCP.ObstacleSegment
---@param state "invalidated"|"cancelled" Terminal state observed by consumers that still hold the job.
local function Forget(self, job, state)
    if job.segment then
        if self.segments[job.key] == job then self.segments[job.key] = nil end
    elseif self.tiles[job.key] == job then
        self.tiles[job.key] = nil
        for _, sample in ipairs(job.indices) do
            if self.nodeTiles[job.cell_id][sample] == job then
                self.nodeTiles[job.cell_id][sample], self.nodeOffsets[job.cell_id][sample] = nil, nil
            end
        end
        self.blocked = self.blocked - #job.blocked_edges
        self.tight = self.tight - #job.tight_edges
        self.unknown = self.unknown - (job.unknown_edges or 0)
    end
    job.state, job.work, job.users = state, nil, nil
end

--- Drop only cached results whose inputs could include geometry inside `bounds` (XY). Unrelated tiles, segments
--- and support indexes survive; consumers that required a dropped job observe its `invalidated` state.
---@param bounds MCP.ObstaclePlanarBounds
function this:Invalidate(bounds)
    local halfWidth = self.profile and self.profile.halfWidth or 0
    ---@param min { x: number, y: number }
    ---@param max { x: number, y: number }
    ---@param padding number
    ---@return boolean
    local function Overlaps(min, max, padding)
        return min.x - padding <= bounds.max.x and max.x + padding >= bounds.min.x
            and min.y - padding <= bounds.max.y and max.y + padding >= bounds.min.y
    end
    local dropped = {}
    for _, tile in pairs(self.tiles) do
        if Overlaps(tile.min, tile.max, tile.grid.interval + halfWidth + self.clearanceMargin) then dropped[tile] = true end
    end
    for key, segment in pairs(self.segments) do
        if key ~= "geometry-source" then
            local min = { x = math.min(segment.from.x, segment.to.x), y = math.min(segment.from.y, segment.to.y) }
            local max = { x = math.max(segment.from.x, segment.to.x), y = math.max(segment.from.y, segment.to.y) }
            if Overlaps(min, max, halfWidth + self.clearanceMargin) then dropped[segment] = true end
        end
    end
    local kept = 0
    for index = 1, #self.queue do
        local job = self.queue[index]
        self.queue[index] = nil
        if not dropped[job] then kept = kept + 1; self.queue[kept] = job end
    end
    for job in pairs(dropped) do Forget(self, job, "invalidated") end
    if self.supportSource then self.supportSource:Invalidate(bounds, halfWidth + self.clearanceMargin) end
    self.revision = self.revision + 1
    self.invalidations[#self.invalidations + 1] = { revision = self.revision, bounds = bounds }
    if #self.invalidations > maxInvalidations then table.remove(self.invalidations, 1) end
    if self.onInvalidated then self.onInvalidated(bounds) end
    if self.onChanged then self.onChanged("obstacles") end
end

--- True when a scoped change after `revision` satisfies `overlaps`; history lost from the bounded log counts as overlapping.
---@param revision integer Revision the caller last reconciled.
---@param overlaps fun(bounds: MCP.ObstaclePlanarBounds): boolean
---@return boolean
function this:ChangedSince(revision, overlaps)
    if revision == self.revision then return false end
    local oldest = self.invalidations[1]
    if not oldest or oldest.revision > revision + 1 then return true end
    for _, entry in ipairs(self.invalidations) do
        if entry.revision > revision and overlaps(entry.bounds) then return true end
    end
    return false
end

--- Scoped updates are applied by `Step`, after the engine has finished the change that raised the event.
--- Before the first collection completes, restarting that collection is enough and nothing is invalidated.
---@param self MCP.ObstacleService
---@param update MCP.ObstacleUpdate
local function EnqueueUpdate(self, update)
    if not self.records then self.source = nil; return end
    self.updates[#self.updates + 1] = update
    if update.kind == "cell" then self.pendingCells[update.cell_id] = update end
end

--- A cell update supersedes every pending update for that cell, including per-reference events of the same load.
---@param self MCP.ObstacleService
---@param cellId MCP.CellIdentityKey
local function Supersede(self, cellId)
    local kept = 0
    for index = 1, #self.updates do
        local update = self.updates[index]
        self.updates[index] = nil
        if update.cell_id ~= cellId then kept = kept + 1; self.updates[kept] = update end
    end
    self.pendingCells[cellId] = nil
end

--- Recollect an activated cell in the background; its old records are replaced only once collection completes.
---@param cell tes3cell
function this:ActivateCell(cell)
    local cellId, bounds = cellutil.GetIdentityKey(cell), CellBounds(cell)
    if not cellId then return end
    Supersede(self, cellId)
    local collected
    local update = { kind = "cell", cell_id = cellId }
    -- A reference change after collection has started restarts the collection instead of being lost.
    function update.begin()
        collected = { coverage = {} }
        update.started, update.restart = false, false
        update.work = coroutine.create(function() return self.cellCollector(cell, collected) end)
    end
    function update.apply()
        for _, record in ipairs(self:RemoveRecords(function(record) return record.cellId == cellId end)) do
            bounds = Union(bounds, record.bounds)
        end
        for _, record in ipairs(collected) do
            self.records[#self.records + 1] = record
            bounds = Union(bounds, record.bounds)
        end
        if self.records.coverage then self.records.coverage[cellId] = true end
        if bounds then self:Invalidate(bounds) end
    end
    update.begin()
    EnqueueUpdate(self, update)
end

--- Drop a deactivated cell's records and coverage; deactivated cells are never retained.
---@param cell tes3cell
function this:DeactivateCell(cell)
    local cellId, bounds = cellutil.GetIdentityKey(cell), CellBounds(cell)
    if not cellId then return end
    Supersede(self, cellId)
    EnqueueUpdate(self, { kind = "cell", cell_id = cellId, apply = function()
        for _, record in ipairs(self:RemoveRecords(function(record) return record.cellId == cellId end)) do
            bounds = Union(bounds, record.bounds)
        end
        if self.records.coverage then self.records.coverage[cellId] = nil end
        if bounds then self:Invalidate(bounds) end
    end })
end

--- Replace one reference's record; records whose handles are no longer valid are dropped with it.
--- Reference events raised by a cell load or unload are left to that cell's update.
---@param reference tes3reference
---@param removed boolean? True when the reference left the scene and must not be collected again.
function this:RefreshReference(reference, removed)
    local cellId = reference.cell and cellutil.GetIdentityKey(reference.cell)
    local pending = cellId and self.pendingCells[cellId]
    if pending then
        if pending.started then pending.restart = true end
        return
    end
    local handle = tes3.makeSafeObjectHandle(reference)
    EnqueueUpdate(self, { kind = "reference", cell_id = cellId, apply = function()
        if self.records.coverage and not self.records.coverage[cellId] then return end
        local bounds
        local current = handle:valid() and handle:getObject() or nil
        for _, record in ipairs(self:RemoveRecords(function(record)
            return record.handle ~= nil and (not record.handle:valid()
                or (current ~= nil and record.handle:getObject() == current))
        end)) do bounds = Union(bounds, record.bounds) end
        if current and not removed then
            local record = self.referenceCollector(current, cellId)
            if record then
                self.records[#self.records + 1] = record
                bounds = Union(bounds, record.bounds)
            end
        end
        if bounds then self:Invalidate(bounds) end
    end })
end

--- Scoped source updates finish before tile work, so no tile bakes against a half-collected cell.
---@param started number Frame start time from `clock`.
---@return boolean busy True while updates remain or after a full reset; tile work then waits for a later frame.
function this:StepUpdates(started)
    local operations, index = 0, 1
    local updates = self.updates
    while updates[index] do
        local update = updates[index]
        local finished = true
        if update.work then
            update.started = true
            local ok = coroutine.resume(update.work)
            self.updateOperations = self.updateOperations + 1
            if not ok then
                -- A collection that fails cannot be represented as a scoped change.
                self:Clear()
                return true
            end
            finished = coroutine.status(update.work) == "dead"
            if finished and update.restart then update.begin(); finished = false end
        end
        if finished then
            index = index + 1
            if self.pendingCells[update.cell_id] == update then self.pendingCells[update.cell_id] = nil end
            update.apply()
            -- Apply never enqueues, but a full reset replaces the queue.
            if self.updates ~= updates then return true end
        end
        operations = operations + 1
        if operations >= self.maxOperations or (self.clock() - started) * 1000 >= self.maxMilliseconds then break end
    end
    if index > 1 then
        local count, shift = #updates, index - 1
        for slot = 1, count - shift do updates[slot] = updates[slot + shift] end
        for slot = count - shift + 1, count do updates[slot] = nil end
    end
    return #self.updates > 0
end

--- A different actor footprint invalidates all results rather than silently reusing unsafe masks.
---@param profile MCP.ObstacleProfile
function this:SetProfile(profile)
    local old = self.profile
    if old and old.halfWidth == profile.halfWidth and old.height == profile.height
        and old.groundMargin == profile.groundMargin then return end
    self:Clear()
    self.profile = profile
end

--- The last row and column join the previous tile, so every tile owns at least two samples per axis.
---@param self MCP.ObstacleService
---@param grid MCP.TerrainGrid
---@param index integer
---@return integer tileColumn
---@return integer tileRow
---@return string key
local function TileCoordinates(self, grid, index)
    local column, row = grid:GridCoordinates(index)
    local tileColumn = math.floor(math.min(column, math.max(0, grid.width - 2)) / self.tileSize)
    local tileRow = math.floor(math.min(row, math.max(0, grid.height - 2)) / self.tileSize)
    return tileColumn, tileRow, grid.cellId .. "/" .. tileColumn .. "/" .. tileRow
end

--- Spatial work priorities are consumer-neutral; a future prebaker can use the same request queue.
---@param self MCP.ObstacleService
---@param job MCP.ObstacleTile|MCP.ObstacleSegment
---@param priority number? Default 0; equal priorities keep request order.
local function Enqueue(self, job, priority)
    job.priority = priority or 0
    local index = #self.queue + 1
    while index > 1 and self.queue[index - 1].priority < job.priority do
        self.queue[index] = self.queue[index - 1]
        index = index - 1
    end
    self.queue[index] = job
end

--- Share source acquisition with non-navigation spatial consumers without performing an arbitrary segment test.
---@param consumer table? Demand owner; defaults to the service itself.
---@return MCP.ObstacleJob job Ready once the full collection has completed.
function this:RequestGeometry(consumer)
    local key = "geometry-source"
    local job = self.segments[key]
    if job then
        if job.users then job.users[consumer or self] = true end
        return job
    end
    -- The shared source job lives with segments but has no endpoints.
    ---@diagnostic disable-next-line: missing-fields
    job = { key = key, segment = true, state = "queued", users = { [consumer or self] = true },
        work = coroutine.create(function() end) }
    self.segments[key] = job
    Enqueue(self, job, 2)
    return job
end

--- Requesting a tile is reusable by navigation or future prebaking; repeated requests share one job.
---@param grid MCP.TerrainGrid
---@param index integer Any sample inside the requested tile.
---@param consumer table? Demand owner; defaults to the service itself.
---@param priority number?
---@return MCP.ObstacleTile
function this:RequestTile(grid, index, consumer, priority)
    local column, row, key = TileCoordinates(self, grid, index)
    if self.tiles[key] then
        local tile = self.tiles[key]
        if tile.users then tile.users[consumer or self] = true end
        return tile
    end
    local firstColumn, firstRow = column * self.tileSize, row * self.tileSize
    local lastColumn = math.min(grid.width - 1, firstColumn + self.tileSize - 1)
    local lastRow = math.min(grid.height - 1, firstRow + self.tileSize - 1)
    if lastColumn == grid.width - 2 then lastColumn = lastColumn + 1 end
    if lastRow == grid.height - 2 then lastRow = lastRow + 1 end
    local sampleCount = (lastColumn - firstColumn + 1) * (lastRow - firstRow + 1)
    local tile = { key = key, users = { [consumer or self] = true }, cell_id = grid.cellId, state = "queued",
        nodes = table.new(sampleCount, 0), edges = table.new(sampleCount * 8, 0),
        blocked_references = {},
        unknown_count = 0, unknown_examples = {},
        min = grid:WorldPosition(grid:Index(firstColumn, firstRow)),
        max = grid:WorldPosition(grid:Index(lastColumn, lastRow)), blocked_edges = {}, blocked_nodes = {},
        tight_edges = {}, tight_nodes = {} }
    self.tiles[key] = tile
    local nodeTiles, nodeOffsets = self.nodeTiles[grid.cellId] or {}, self.nodeOffsets[grid.cellId] or {}
    self.nodeTiles[grid.cellId], self.nodeOffsets[grid.cellId] = nodeTiles, nodeOffsets
    tile.indices = table.new(sampleCount, 0)
    for sampleRow = firstRow, lastRow do
        for sampleColumn = firstColumn, lastColumn do
            local sample = grid:Index(sampleColumn, sampleRow) --[[@as integer]]
            nodeTiles[sample] = tile
            tile.indices[#tile.indices + 1] = sample
            nodeOffsets[sample] = #tile.indices
        end
    end
    tile.work = coroutine.create(function()
        if self.records.coverage and not self.records.coverage[grid.cellId] then
            tile.error = "Obstacle geometry is unavailable for this inactive cell."
            return "unavailable"
        end
        -- Index once per tile, including outgoing edges and actor width; never rescan the world for each edge.
        local candidates = {}
        local margin = self.clearanceMargin
        local padding = grid.interval + self.profile.halfWidth + margin
        for _, record in ipairs(self.records) do
            if record.bounds.min.x <= tile.max.x + padding and record.bounds.max.x >= tile.min.x - padding
                and record.bounds.min.y <= tile.max.y + padding and record.bounds.max.y >= tile.min.y - padding then
                candidates[#candidates + 1] = record
            end
            coroutine.yield()
        end
        for sampleRow = firstRow, lastRow do
            for sampleColumn = firstColumn, lastColumn do
                local sample = grid:Index(sampleColumn, sampleRow)
                if grid:IsWalkable(sample) then
                    local position = grid:WorldPosition(sample)
                    local state = geometry.CheckClearance(candidates, position, position, self.profile, margin)
                    local sampleOffset = self.nodeOffsets[grid.cellId][sample]
                    tile.nodes[sampleOffset] = stateCodes[state]
                    if state == "unknown" then tile.unknown_count = tile.unknown_count + 1 end
                    if state == "blocked" then tile.blocked_nodes[#tile.blocked_nodes + 1] = sampleOffset end
                    if state == "tight" then tile.tight_nodes[#tile.tight_nodes + 1] = sampleOffset end
                    for directionSlot, direction in ipairs(gridModule.directions) do
                        local neighbor = grid:GetNeighborIndex(sample, direction)
                        if neighbor and grid:CanTraverse(sample, direction) then
                            local target = grid:WorldPosition(neighbor)
                            local edgeState, referenceId = geometry.CheckClearance(candidates, position, target, self.profile, margin)
                            local edgeOffset = (sampleOffset - 1) * 8 + directionSlot
                            tile.edges[edgeOffset] = stateCodes[edgeState]
                            if edgeState == "tight" then
                                tile.tight_edges[#tile.tight_edges + 1] = edgeOffset
                                self.tight = self.tight + 1
                            elseif edgeState == "blocked" then
                                tile.blocked_edges[#tile.blocked_edges + 1] = edgeOffset
                                tile.blocked_references[edgeOffset] = referenceId
                                self.blocked = self.blocked + 1
                            elseif edgeState == "unknown" then
                                self.unknown = self.unknown + 1
                                tile.unknown_edges = (tile.unknown_edges or 0) + 1
                                tile.unknown_count = tile.unknown_count + 1
                                if #tile.unknown_examples < 8 then
                                    tile.unknown_examples[#tile.unknown_examples + 1] = { from = position, to = target, reference_id = referenceId }
                                end
                            end
                        end
                        coroutine.yield()
                    end
                end
                coroutine.yield()
            end
        end
    end)
    tile.grid = grid
    Enqueue(self, tile, priority)
    if self.onChanged then self.onChanged("obstacles", grid.cellId) end
    return tile
end

--- Endpoint attachments use the same source and predicate as baked edges, without requiring a grid.
---@param first MCP.PathfindingPosition
---@param last MCP.PathfindingPosition Equal to `first` for a standing placement check.
---@param consumer table? Demand owner; defaults to the service itself.
---@param priority number?
---@return MCP.ObstacleSegment
function this:RequestSegment(first, last, consumer, priority)
    local key = string.format("%.6f/%.6f/%.6f>%.6f/%.6f/%.6f", first.x, first.y, first.z, last.x, last.y, last.z)
    if self.segments[key] then
        local segment = self.segments[key]
        if segment.users then segment.users[consumer or self] = true end
        return segment
    end
    local segment = { state = "queued", key = key, segment = true, users = { [consumer or self] = true }, from = first, to = last }
    self.segments[key] = segment
    segment.work = coroutine.create(function()
        segment.result, segment.reference_id, segment.contact = geometry.CheckClearance(self.records, first, last,
            self.profile, self.clearanceMargin)
    end)
    Enqueue(self, segment, priority)
    return segment
end

--- Cancel only an abandoned consumer's unfinished work; shared jobs and completed numeric results survive.
---@param consumer table
---@param keep MCP.ObstacleJob? Job whose demand the consumer keeps.
function this:ReleaseDemand(consumer, keep)
    for index = #self.queue, 1, -1 do
        local job = self.queue[index]
        if job ~= keep then job.users[consumer] = nil end
        if job ~= keep and next(job.users) == nil then
            table.remove(self.queue, index)
            Forget(self, job, "cancelled")
        end
    end
end

--- Resumable readers freeze completion, not source invalidation, so one search observes an immutable layer.
---@param consumer table
function this:AcquireRead(consumer) self.readers[consumer] = true end
---@param consumer table
function this:ReleaseRead(consumer) self.readers[consumer] = nil end

--- Nil means not baked; unknown means an intersecting source could not establish clearance.
---@param grid MCP.TerrainGrid
---@param index integer
---@return MCP.ObstacleClearance?
function this:GetNode(grid, index)
    local samples = self.nodeTiles[grid.cellId]
    local tile = samples and samples[index]
    return tile and tile.state == "ready" and stateNames[tile.nodes[self.nodeOffsets[grid.cellId][index]]] or nil
end

--- Outgoing edge state with the same meaning as `GetNode`; nil until the source sample's tile is ready.
---@param grid MCP.TerrainGrid
---@param index integer Source sample.
---@param direction MCP.TerrainGridDirection
---@return MCP.ObstacleClearance?
function this:GetEdge(grid, index, direction)
    local samples = self.nodeTiles[grid.cellId]
    local tile = samples and samples[index]
    local offset = tile and self.nodeOffsets[grid.cellId][index]
    return tile and tile.state == "ready" and stateNames[tile.edges[(offset - 1) * 8 + directionSlots[direction.mask]]] or nil
end

--- One frame owns one bounded batch across enumeration, transforms, indexing and intersection cursors.
function this:Step()
    if next(self.readers) ~= nil then return end
    local started = self.clock()
    if self.records and self.updates[1] and self:StepUpdates(started) then return end
    if #self.queue == 0 or not self.profile then return end
    if not self.records and not self.source then
        self.sourceError = nil
        self.source = coroutine.create(self.sourceFactory)
    end
    for _ = 1, self.maxOperations do
        local job = self.queue[1]
        if not job then break end
        local work = self.records and job.work or self.source
        assert(work)
        job.state = "baking"
        local ok, result = coroutine.resume(work)
        self.operations = self.operations + 1
        if not ok then
            if not self.records then
                self.sourceError, self.source = tostring(result), nil
                for _, pending in ipairs(self.queue) do
                    pending.state, pending.source_error, pending.work, pending.users = "unavailable", self.sourceError, nil, nil
                    if pending.segment then self.segments[pending.key] = nil else self.tiles[pending.key] = nil end
                end
                self.queue, self.nodeTiles, self.nodeOffsets = {}, {}, {}
                if self.onChanged then self.onChanged("obstacles") end
                return
            end
            job.state, job.error = "unavailable", tostring(result)
            table.remove(self.queue, 1)
            if self.onChanged then self.onChanged("obstacles", job.cell_id) end
        elseif coroutine.status(work) == "dead" then
            if not self.records then
                self.records, self.source = result, nil
            else
                job.state, job.work, job.users = result == "unavailable" and "unavailable" or "ready", nil, nil
                self.completed = self.completed + 1
                table.remove(self.queue, 1)
                if self.onChanged then self.onChanged("obstacles", job.cell_id) end
            end
        end
        if (self.clock() - started) * 1000 >= self.maxMilliseconds then break end
    end
end

--- Source changes invalidate both masks and safe handles. Notifications never perform rendering here.
function this:Clear()
    self.supportSource = nil
    self.supportGraph, self.supportPath = nil, nil
    self.tiles, self.nodeTiles, self.segments, self.queue, self.records, self.source = {}, {}, {}, {}, nil, nil
    self.nodeOffsets = {}
    self.readers = {}
    self.updates, self.invalidations, self.pendingCells = {}, {}, {}
    self.sourceError = nil
    self.generation = self.generation + 1
    self.operations, self.completed, self.blocked, self.unknown, self.tight = 0, 0, 0, 0, 0
    if self.onChanged then self.onChanged("obstacles") end
end

--- Read-only bounded numeric snapshot; polling or drawing must never request work.
---@return MCP.ObstacleSnapshot
function this:GetSnapshot()
    ---@generic T
    ---@param value T
    ---@return T copy Deep copy, so the snapshot never aliases live job tables.
    local function Copy(value)
        if type(value) ~= "table" then return value end
        local copied = {}
        for key, entry in pairs(value) do copied[key] = Copy(entry) end
        return copied
    end
    local snapshot = { generation = self.generation, pending = #self.queue, completed = self.completed,
        source_error = self.sourceError,
        operations = self.operations, blocked_edges = self.blocked, unknown_edges = self.unknown,
        tight_edges = self.tight, clearance_margin = self.clearanceMargin,
        tiles = {}, truncated = false }
    local edgeCount, nodeCount, tightCount = 0, 0, 0
    for _, key in ipairs(table.keys(self.tiles, true)) do
        if #snapshot.tiles >= 64 then snapshot.truncated = true; break end
        local tile = self.tiles[key]
        local item = { key = key, cell_id = tile.cell_id, state = tile.state,
            error = tile.error,
            unknown_examples = Copy(tile.unknown_examples),
            min = Copy(tile.min), max = Copy(tile.max), unknown_count = tile.unknown_count, blocked_edges = {}, blocked_nodes = {},
            tight_edges = {}, tight_nodes = {} }
        for index = 1, math.min(256, #tile.blocked_edges, 4096 - edgeCount) do
            local edgeOffset = tile.blocked_edges[index]
            local sampleOffset = math.floor((edgeOffset - 1) / 8) + 1
            local direction = gridModule.directions[(edgeOffset - 1) % 8 + 1]
            local sample = tile.indices[sampleOffset]
            item.blocked_edges[index] = { from = tile.grid:WorldPosition(sample),
                to = tile.grid:WorldPosition(tile.grid:GetNeighborIndex(sample, direction)),
                reference_id = tile.blocked_references[edgeOffset] }
            edgeCount = edgeCount + 1
        end
        for index = 1, math.min(81, #tile.blocked_nodes, 1024 - nodeCount) do
            item.blocked_nodes[index] = tile.grid:WorldPosition(tile.indices[tile.blocked_nodes[index]])
            nodeCount = nodeCount + 1
        end
        for index = 1, math.min(256, #(tile.tight_edges or {}), 4096 - tightCount) do
            local edgeOffset = tile.tight_edges[index]
            local sample = tile.indices[math.floor((edgeOffset - 1) / 8) + 1]
            local direction = gridModule.directions[(edgeOffset - 1) % 8 + 1]
            item.tight_edges[index] = { from = tile.grid:WorldPosition(sample),
                to = tile.grid:WorldPosition(tile.grid:GetNeighborIndex(sample, direction)) }
            tightCount = tightCount + 1
        end
        for index = 1, math.min(81, #(tile.tight_nodes or {})) do
            item.tight_nodes[index] = tile.grid:WorldPosition(tile.indices[tile.tight_nodes[index]])
        end
        item.truncated = #item.blocked_edges < #tile.blocked_edges or #item.blocked_nodes < #tile.blocked_nodes
            or #item.tight_edges < #(tile.tight_edges or {})
        if item.truncated then snapshot.truncated = true end
        snapshot.tiles[#snapshot.tiles + 1] = item
    end
    if self.supportSource then
        snapshot.supports = { samples = Copy(self.supportSource.selected), edges = {}, path = {},
            sample_count = self.supportSource.pointCount or 0, rejected = Copy(self.supportSource.rejected) }
        for index = 1, math.min(512, #(self.supportGraph and self.supportGraph.connections or {})) do
            snapshot.supports.edges[index] = Copy(self.supportGraph.connections[index])
        end
        if self.supportPath then
            local positions = self.supportPath.positions
            local stride = math.max(1, math.ceil(#positions / 512))
            for index = 1, #positions, stride do snapshot.supports.path[#snapshot.supports.path + 1] = Copy(positions[index]) end
        end
    end
    return snapshot
end

--- The server owns registration and release; frame callbacks are independent of any navigation attempt.
--- Only `loaded` replaces the whole source; cell and reference events update records and invalidate their bounds.
function this:RegisterEventHandlers()
    self.callbacks = {}
    ---@param reference tes3reference?
    ---@return boolean
    local function Collected(reference)
        return reference and reference.object and table.find(geometry.collectedTypes, reference.object.objectType) ~= nil
    end
    local handlers = {
        loaded = function() self:Clear() end,
        cellActivated = function(arguments) self:ActivateCell(arguments.cell) end,
        cellDeactivated = function(arguments) self:DeactivateCell(arguments.cell) end,
        referenceActivated = function(arguments)
            if Collected(arguments.reference) then self:RefreshReference(arguments.reference) end
        end,
        referenceDeactivated = function(arguments)
            if Collected(arguments.reference) then self:RefreshReference(arguments.reference, true) end
        end,
        activate = function(arguments)
            if Collected(arguments.target) then self:RefreshReference(arguments.target) end
        end,
    }
    for name, callback in pairs(handlers) do
        if tes3.event[name] then
            self.callbacks[name] = callback
            event.register(tes3.event[name], callback)
        end
    end
    self.simulateCallback = function() self:Step() end
    event.register(tes3.event.simulate, self.simulateCallback)
end

--- Unregister every handler registered by `RegisterEventHandlers` and drop all cached results.
function this:Release()
    for name, callback in pairs(self.callbacks or {}) do event.unregister(tes3.event[name], callback) end
    if self.simulateCallback then event.unregister(tes3.event.simulate, self.simulateCallback) end
    self.callbacks, self.simulateCallback = nil, nil
    self:Clear()
end

return this
