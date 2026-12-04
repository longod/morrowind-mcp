local cellutil = require("morrowind-mcp.tes3.cell")
local builderModule = require("morrowind-mcp.navigation.terrain.builder")
local raycast = require("morrowind-mcp.navigation.terrain.raycast")
local quality = require("morrowind-mcp.navigation.terrain.quality")
local defaultParameters = require("morrowind-mcp.navigation.terrain.parameters")
local budgets = require("morrowind-mcp.navigation.search_budget")
local search = require("morrowind-mcp.navigation.terrain.search")
local gridModule = require("morrowind-mcp.navigation.terrain.grid")
local diagnostics = require("morrowind-mcp.navigation.terrain.diagnostics")

local this = {}

---@alias MCP.TerrainGridAvailability "pending"|"ready"|"unavailable"
---@alias MCP.TerrainQualityState "idle"|"building"|"ready"|"failed"

---@class MCP.TerrainGridJob
---@field handle mwseSafeObjectHandle Safe handle for the active exterior cell.
---@field builder MCP.TerrainGridBuilder Resumable builder owned until completion or cancellation.
---@field gridX integer
---@field gridY integer

---@class MCP.TerrainQualityResolutionResult
---@field resolution integer Sampling interval in world units.
---@field samples integer Number of generated grid samples.
---@field elapsed_milliseconds number Builder work duration excluding queue wait.
---@field max_step_milliseconds number Longest measured per-frame builder step.
---@field memory_delta_kilobytes number Lua memory delta observed by the builder.
---@field sampler MCP.TerrainSamplerMetrics? Sampler construction diagnostics retained by the builder.
---@field height MCP.TerrainHeightMetrics? Height metrics populated after all resolutions finish.

---@class MCP.TerrainQualityCase
---@field key string Stable result key unique across resolution, bucket-size, and height-source combinations.
---@field resolution integer Sampling interval in world units.
---@field bucketSize integer Spatial bucket width passed to the sampler.
---@field triangleStorageMode "aos"|"soa" Completed triangle representation compared by benchmark cases.
---@field samplerMode "heightfield"|"mesh"? Terrain source implementation compared by benchmark cases.

---@alias MCP.TerrainQualityResultMap table<string, MCP.TerrainQualityResolutionResult>

---@class MCP.TerrainQualityComparison
---@field state "building"|"ready"|"failed"
---@field cellId MCP.CellIdentityKey?
---@field cellHandle mwseSafeObjectHandle?
---@field cases MCP.TerrainQualityCase[] Ordered comparison cases, with the finest reference first.
---@field caseIndex integer Index of the comparison case currently being built.
---@field builder MCP.TerrainGridBuilder?
---@field grids table<string, MCP.TerrainGrid> Temporary completed grids keyed by interval text.
---@field results MCP.TerrainQualityResultMap
---@field error string?

---@class MCP.TerrainGridManagerStatus
---@field enabled boolean Whether lifecycle callbacks are registered.
---@field ready_count integer
---@field pending_count integer
---@field queued_count integer
---@field ready_cell_ids MCP.CellIdentityKey[]
---@field pending_cell_ids MCP.CellIdentityKey[]
---@field interval number
---@field budget_mode MCP.TerrainGridBudgetMode
---@field retain_inactive_grids boolean
---@field active_count integer
---@field active_ready_count integer
---@field resident_ready_count integer
---@field resident_sample_count integer
---@field estimated_retained_bytes integer Dense-array payload estimate, not process memory.
---@field active_cell_ids MCP.CellIdentityKey[]
---@field last_search table? Most recent terrain query diagnostics, distinct from resident payload estimates.

---@class MCP.TerrainQualityStatus
---@field state MCP.TerrainQualityState
---@field cell_id MCP.CellIdentityKey?
---@field resolution_index integer?
---@field resolution_count integer?
---@field case_keys string[]?
---@field results MCP.TerrainQualityResultMap
---@field error string?

---@class MCP.TerrainFindPathOptions
---@field maxReroutes integer? Maximum static-obstacle edges learned before giving up.
---@field validateObstacles boolean? False returns a terrain-only candidate without obstacle rays or learning.
---@field budget MCP.SearchBudget? Shared request-local budget, never reset by fallback or reroutes.
---@field walkOnly boolean? False includes directed exterior travel for classification only.
---@field arrivalRadius number? Horizontal goal region; absent preserves internal point-goal compatibility.
---@field goalAllowed (fun(position: MCP.PathfindingPosition): boolean)?
---@field sampleAllowed (fun(grid: MCP.TerrainGrid, index: integer, position: MCP.PathfindingPosition): boolean)?
---@field edgeAllowed (fun(grid: MCP.TerrainGrid, index: integer, other: MCP.TerrainGrid, target: integer, direction: MCP.TerrainGridDirection?): boolean)?
---@field edgeCost (fun(grid: MCP.TerrainGrid, index: integer, other: MCP.TerrainGrid, target: integer, direction: MCP.TerrainGridDirection?): number)? Cost multiplier of at least one for walk edges.
---@field onAttachments (fun(firstGrid: MCP.TerrainGrid, firstIndex: integer?, lastGrid: MCP.TerrainGrid, lastIndex: integer?))?

---@alias MCP.TerrainPathFailureReason "terrain_pending"|"terrain_unavailable"|"terrain_unsupported"|"no_path"|"search_limit"

---@class MCP.TerrainGridManagerParams
---@field parameters MCP.TerrainParameters? Internal terrain tuning override.
---@field retainInactiveGrids boolean? Default false.
---@field getTravelDestinations (fun(): MCP.PathfindingTravelDestinationsByCellId)? Primitive door observations.
---@field builderFactory (fun(params: MCP.TerrainGridBuilderParams): MCP.TerrainGridBuilder)? Injectable builder constructor.
---@field segmentValidator (fun(start: MCP.PathfindingPosition, destination: MCP.PathfindingPosition, params: MCP.TerrainSegmentValidationParams?): MCP.TerrainSegmentValidationResult)? Injectable obstacle validator.
---@field qualityEvaluator (fun(referenceSampler: MCP.TerrainHeightSampler, grid: MCP.TerrainGrid, validationInterval: number): MCP.TerrainHeightMetrics)? Injectable quality evaluator.
---@field onChanged fun(layer: "terrain", cellId: MCP.CellIdentityKey)?

---@class MCP.TerrainGridManager
---@field logger mwseLogger
---@field lastSearch table?
---@field failureTrace table? Bounded latest failed-query state, consumed by GetStatus or lifecycle invalidation.
---@field parameters MCP.TerrainParameters
---@field builderFactory fun(params: MCP.TerrainGridBuilderParams): MCP.TerrainGridBuilder
---@field segmentValidator fun(start: MCP.PathfindingPosition, destination: MCP.PathfindingPosition, params: MCP.TerrainSegmentValidationParams?): MCP.TerrainSegmentValidationResult
---@field qualityEvaluator fun(referenceSampler: MCP.TerrainHeightSampler, grid: MCP.TerrainGrid, validationInterval: number): MCP.TerrainHeightMetrics
---@field jobs table<MCP.CellIdentityKey, MCP.TerrainGridJob>
---@field grids table<MCP.CellIdentityKey, MCP.TerrainGrid>
---@field activeCellIds table<MCP.CellIdentityKey, boolean>
---@field gridCellIds table<integer, table<integer, MCP.CellIdentityKey>>
---@field retainInactiveGrids boolean
---@field getTravelDestinations fun(): MCP.PathfindingTravelDestinationsByCellId
---@field SetRetainInactiveGrids fun(self: MCP.TerrainGridManager, enabled: boolean)
---@field DeactivateCell fun(self: MCP.TerrainGridManager, cellId: MCP.CellIdentityKey)
---@field RegisterGrid fun(self: MCP.TerrainGridManager, grid: MCP.TerrainGrid)
---@field GetGridAt fun(self: MCP.TerrainGridManager, x: integer, y: integer): MCP.TerrainGrid?, boolean
---@field Locate fun(self: MCP.TerrainGridManager, locator: MCP.PathfindingLocator): MCP.TerrainGrid?, MCP.TerrainPathFailureReason?
---@field FindReachableTravelNodes fun(self: MCP.TerrainGridManager, start: MCP.PathfindingLocator, destination: MCP.PathfindingLocator?, options: MCP.TerrainFindPathOptions?): MCP.PathfindingTravelNode[], MCP.SearchMetadata
---@field queue MCP.CellIdentityKey[]
---@field cellActivatedCallback fun(e: cellActivatedEventData)?
---@field cellDeactivatedCallback fun(e: cellDeactivatedEventData)?
---@field loadedCallback fun(e: loadedEventData)?
---@field simulateCallback fun(e: simulateEventData)?
---@field qualityComparison MCP.TerrainQualityComparison?
---@field onChanged fun(layer: "terrain", cellId: MCP.CellIdentityKey)?
---@field QueueCell fun(self: MCP.TerrainGridManager, cell: tes3cell): boolean
---@field RemoveCell fun(self: MCP.TerrainGridManager, cellId: MCP.CellIdentityKey)
---@field Clear fun(self: MCP.TerrainGridManager)
---@field QueueActiveCells fun(self: MCP.TerrainGridManager)
---@field Step fun(self: MCP.TerrainGridManager)
---@field GetCellState fun(self: MCP.TerrainGridManager, cell: tes3cell?): string, MCP.TerrainGrid?
---@field FindPath fun(self: MCP.TerrainGridManager, start: MCP.PathfindingLocator, destination: MCP.PathfindingLocator, options: MCP.TerrainFindPathOptions?): MCP.TerrainGridAvailability, MCP.TerrainGridPath?, MCP.TerrainPathFailureReason?, table?
---@field RegisterEventHandlers fun(self: MCP.TerrainGridManager)
---@field Release fun(self: MCP.TerrainGridManager)
---@field GetStatus fun(self: MCP.TerrainGridManager): MCP.TerrainGridManagerStatus
---@field StartQualityComparison fun(self: MCP.TerrainGridManager, cell: tes3cell, cases: MCP.TerrainQualityCase[]|integer[]?): boolean, string?
---@field GetQualityStatus fun(self: MCP.TerrainGridManager): MCP.TerrainQualityStatus
---@field StepQualityComparison fun(self: MCP.TerrainGridManager)
---@field CancelQualityComparison fun(self: MCP.TerrainGridManager)

--- Create the owner for terrain jobs, completed active-cell grids, and optional quality measurements.
--- Factories are injectable so lifecycle and scheduling can be tested without retaining MWSE userdata.
---@param params MCP.TerrainGridManagerParams?
---@return MCP.TerrainGridManager
function this.new(params)
    params = params or {}
    local instance = {
        logger = require("morrowind-mcp.logger").Get({ moduleName = "terrain_grid_manager" }),
        parameters = params.parameters or defaultParameters,
        builderFactory = params.builderFactory or builderModule.new,
        segmentValidator = params.segmentValidator or raycast.ValidateSegment,
        qualityEvaluator = params.qualityEvaluator or quality.EvaluateHeight,
        onChanged = params.onChanged,
        jobs = {},
        grids = {},
        gridCellIds = {},
        activeCellIds = {},
        retainInactiveGrids = params.retainInactiveGrids == true,
        getTravelDestinations = params.getTravelDestinations or function() return {} end,
        queue = {},
        qualityComparison = nil,
    }
    setmetatable(instance, { __index = this })
    return instance
end

--- Queue one active exterior cell exactly once and prioritize the player's current cell.
--- A safe handle guards builder work that resumes after the activation event returns.
---@param cell tes3cell
---@return boolean
function this:QueueCell(cell)
    if not cell or cell.isInterior then
        return false
    end
    local cellId = cellutil.GetIdentityKey(cell)
    if not cellId then return false end
    local wasActive = self.activeCellIds[cellId]
    self.activeCellIds[cellId] = true
    if self.grids[cellId] and not wasActive and self.onChanged then self.onChanged("terrain", cellId) end
    if self.jobs[cellId] or self.grids[cellId] then
        return false
    end
    local handle = tes3.makeSafeObjectHandle(cell)
    local builder = self.builderFactory({
        cell = cell,
        interval = self.parameters.interval,
        maxSlopeDegrees = self.parameters.maxSlopeDegrees,
        maxClimb = self.parameters.maxClimb,
        triangleStorageMode = "soa",
    })
    self.jobs[cellId] = { handle = handle, builder = builder, gridX = cell.gridX, gridY = cell.gridY }
    self.gridCellIds[cell.gridX] = self.gridCellIds[cell.gridX] or {}
    self.gridCellIds[cell.gridX][cell.gridY] = cellId
    if tes3.player and tes3.player.cell == cell then
        table.insert(self.queue, 1, cellId)
    else
        table.insert(self.queue, cellId)
    end
    return true
end

--- Cancel and release every terrain object owned for one cell identity.
--- Queue entries are removed as well so a deactivated cell cannot resume on a later frame.
---@param cellId MCP.CellIdentityKey
function this:RemoveCell(cellId)
    self.failureTrace, self.lastSearch = nil, nil
    local job = self.jobs[cellId]
    if job then
        job.builder:Cancel()
        local column = self.gridCellIds[job.gridX]
        if column and column[job.gridY] == cellId then
            column[job.gridY] = nil
            if table.size(column) == 0 then self.gridCellIds[job.gridX] = nil end
        end
        self.jobs[cellId] = nil
    end
    local grid = self.grids[cellId]
    if grid then
        local column = self.gridCellIds[grid.gridX]
        if column and column[grid.gridY] == cellId then
            column[grid.gridY] = nil
            if table.size(column) == 0 then self.gridCellIds[grid.gridX] = nil end
        end
        grid:Release()
        self.grids[cellId] = nil
        if self.onChanged then
            self.onChanged("terrain", cellId)
        end
    end
    for index = table.size(self.queue), 1, -1 do
        if self.queue[index] == cellId then
            table.remove(self.queue, index)
        end
    end
end

--- Completed numeric snapshots may outlive activation; builders and safe handles never do.
function this:DeactivateCell(cellId)
    self.failureTrace, self.lastSearch = nil, nil
    self.activeCellIds[cellId] = nil
    if not self.retainInactiveGrids or self.jobs[cellId] then
        self:RemoveCell(cellId)
    elseif self.onChanged then
        self.onChanged("terrain", cellId)
    end
end

--- Apply retention changes once, releasing only inactive snapshots without forcing garbage collection.
function this:SetRetainInactiveGrids(enabled)
    enabled = enabled == true
    if enabled == self.retainInactiveGrids then return end
    self.retainInactiveGrids = enabled
    if not enabled then
        local inactive = {}
        for cellId in pairs(self.grids) do
            if not self.activeCellIds[cellId] then inactive[#inactive + 1] = cellId end
        end
        for _, cellId in ipairs(inactive) do self:RemoveCell(cellId) end
    end
end

--- Register and resolve resident grids without retaining or reacquiring engine cell objects.
function this:RegisterGrid(grid)
    self.failureTrace, self.lastSearch = nil, nil
    self.grids[grid.cellId] = grid
    self.gridCellIds[grid.gridX] = self.gridCellIds[grid.gridX] or {}
    self.gridCellIds[grid.gridX][grid.gridY] = grid.cellId
end

function this:GetGridAt(gridX, gridY)
    local column = self.gridCellIds[gridX]
    local cellId = column and column[gridY]
    if cellId then return self.grids[cellId], self.jobs[cellId] ~= nil end
    return nil, false
end

--- World coordinates select exterior data; an explicit interior is never silently reinterpreted.
function this:Locate(locator)
    if not locator or not locator.position or (locator.cell and locator.cell.isInterior) then
        return nil, "terrain_unsupported"
    end
    local gridX = math.floor(locator.position.x / cellutil.exteriorCellSize)
    local gridY = math.floor(locator.position.y / cellutil.exteriorCellSize)
    local grid, pending = self:GetGridAt(gridX, gridY)
    if grid then return grid end
    -- Direct identity lookup also supports existing injected grids and pending fixtures.
    if locator.cell and locator.cell.gridX == gridX and locator.cell.gridY == gridY then
        local cellId = cellutil.GetIdentityKey(locator.cell)
        if cellId then
            if self.grids[cellId] then return self.grids[cellId] end
            pending = pending or self.jobs[cellId] ~= nil
        end
    end
    return nil, pending and "terrain_pending" or "terrain_unavailable"
end

--- Release all active jobs and completed grids while preserving registered event callbacks.
function this:Clear()
    self.failureTrace = nil
    local cellIds = {}
    for cellId in pairs(self.jobs) do
        table.insert(cellIds, cellId)
    end
    for cellId in pairs(self.grids) do
        if not table.find(cellIds, cellId) then
            table.insert(cellIds, cellId)
        end
    end
    for _, cellId in ipairs(cellIds) do
        self:RemoveCell(cellId)
    end
    self.queue = {}
    self.gridCellIds = {}
    self.activeCellIds = {}
    self.lastSearch = nil
    self:CancelQualityComparison()
end

--- Discover the engine's current exterior active set and queue any missing grids.
function this:QueueActiveCells()
    for _, cell in ipairs(tes3.getActiveCells()) do
        self:QueueCell(cell)
    end
end

--- Spend one frame budget on the highest-priority cell build.
--- Quality comparison receives otherwise idle generation frames so gameplay grids always finish first.
function this:Step()
    local cellId = self.queue[1]
    local job = cellId and self.jobs[cellId] or nil
    if not job then
        if cellId then
            table.remove(self.queue, 1)
        end
        self:StepQualityComparison()
        return
    end
    if not job.handle:valid() then
        self:RemoveCell(cellId)
        return
    end
    local state = job.builder:Step({
        mode = self.parameters.budgetMode,
        maxSamples = self.parameters.maxSamplesPerFrame,
        maxMilliseconds = self.parameters.maxMillisecondsPerFrame,
        timeCheckInterval = self.parameters.timeCheckInterval,
    })
    if state == "ready" then
        self:RegisterGrid(job.builder.grid)
        self.jobs[cellId] = nil
        table.remove(self.queue, 1)
        local samplerMetrics = job.builder.samplerMetrics
        self.logger:debug(
            "Terrain grid ready: cell=%s mode=%s samples=%d elapsedMilliseconds=%.3f maxStepMilliseconds=%.3f memoryDeltaKilobytes=%.3f",
            cellId, samplerMetrics and samplerMetrics.mode or "unknown", job.builder.processedSamples,
            job.builder.elapsedMilliseconds or 0,
            job.builder.maxStepMilliseconds or 0, job.builder.memoryDeltaKilobytes or 0)
        -- A rejection means grid alignment or the checkerboard quad rule failed, so the cell needs investigation
        -- through terrain:ProbeLandGridAlignment even though sampling silently fell back to triangle mesh data.
        if samplerMetrics and samplerMetrics.heightfield_fallback_reason then
            self.logger:warn("Terrain heightfield sampling rejected: cell=%s reason=%s",
                cellId, samplerMetrics.heightfield_fallback_reason)
        end
        if self.onChanged then
            self.onChanged("terrain", cellId)
        end
    elseif state == "failed" or state == "cancelled" then
        self.logger:warn("Terrain grid build stopped: cell=%s state=%s error=%s", cellId, state,
            tostring(job.builder.error))
        self:RemoveCell(cellId)
    end
end

--- Start a sequential terrain comparison for one active exterior cell.
--- Numeric compatibility inputs use production defaults; omitted cases compare triangle data layouts.
---@param cell tes3cell
---@param cases MCP.TerrainQualityCase[]|integer[]?
---@return boolean started
---@return string? errorMessage
function this:StartQualityComparison(cell, cases)
    if not cell or cell.isInterior then
        return false, "An active exterior cell is required."
    end
    self:CancelQualityComparison()
    local comparisonCases = cases
    if not comparisonCases then
        comparisonCases = {
            { key = "64-64-aos", resolution = 64, bucketSize = 64, triangleStorageMode = "aos", samplerMode = "mesh" },
            { key = "64-64-soa", resolution = 64, bucketSize = 64, triangleStorageMode = "soa", samplerMode = "mesh" },
            { key = "128-128-aos", resolution = 128, bucketSize = 128, triangleStorageMode = "aos", samplerMode = "mesh" },
            { key = "128-128-soa", resolution = 128, bucketSize = 128, triangleStorageMode = "soa", samplerMode = "mesh" },
            { key = "256-128-aos", resolution = 256, bucketSize = 128, triangleStorageMode = "aos", samplerMode = "mesh" },
            { key = "256-128-soa", resolution = 256, bucketSize = 128, triangleStorageMode = "soa", samplerMode = "mesh" },
            { key = "64-heightfield", resolution = 64, bucketSize = 64, triangleStorageMode = "soa", samplerMode = "heightfield" },
            { key = "128-heightfield", resolution = 128, bucketSize = 128, triangleStorageMode = "soa", samplerMode = "heightfield" },
            { key = "256-heightfield", resolution = 256, bucketSize = 128, triangleStorageMode = "soa", samplerMode = "heightfield" },
        }
    elseif type(comparisonCases[1]) == "number" then
        local numericCases = {}
        for _, resolution in ipairs(comparisonCases) do
            table.insert(numericCases, {
                key = tostring(resolution),
                resolution = resolution,
                bucketSize = math.min(resolution, 128),
                triangleStorageMode = "soa",
            })
        end
        comparisonCases = numericCases
    end
    self.qualityComparison = {
        state = "building",
        cellId = cellutil.GetIdentityKey(cell),
        cellHandle = tes3.makeSafeObjectHandle(cell),
        cases = comparisonCases,
        caseIndex = 1,
        builder = nil,
        grids = {},
        results = {},
        error = nil,
    }
    return true, nil
end

--- Advance one benchmark builder step after normal active-cell generation work.
function this:StepQualityComparison()
    local comparison = self.qualityComparison
    if not comparison or comparison.state ~= "building" then
        return
    end
    if not comparison.cellHandle:valid() then
        comparison.state = "failed"
        comparison.error = "Benchmark cell became invalid."
        return
    end
    local comparisonCase = comparison.cases[comparison.caseIndex]
    if not comparisonCase then
        -- The finest completed grid acts as a stable temporary reference while coarser interpolation is measured.
        local referenceCase = comparison.cases[1]
        local referenceGrid = comparison.grids[referenceCase.key]
        local reference = {
            Sample = function(_, x, y)
                local height = referenceGrid:InterpolateHeight(x, y)
                return height, height and 1 or nil
            end,
        }
        for _, measuredCase in ipairs(comparison.cases) do
            local key = measuredCase.key
            comparison.results[key].height = self.qualityEvaluator(reference, comparison.grids[key],
                referenceCase.resolution)
        end
        -- The reference closure reads the finest grid while every coarser grid is evaluated.
        for _, measuredCase in ipairs(comparison.cases) do
            comparison.grids[measuredCase.key]:Release()
        end
        comparison.grids = {}
        comparison.builder = nil
        comparison.cellHandle = nil
        comparison.state = "ready"
        return
    end
    if not comparison.builder then
        -- Only one comparison grid exists in a builder at a time to bound temporary memory usage.
        local cell = comparison.cellHandle:getObject()
        comparison.builder = self.builderFactory({
            cell = cell,
            interval = comparisonCase.resolution,
            bucketSize = comparisonCase.bucketSize,
            triangleStorageMode = comparisonCase.triangleStorageMode,
            samplerMode = comparisonCase.samplerMode,
            maxSlopeDegrees = self.parameters.maxSlopeDegrees,
            maxClimb = self.parameters.maxClimb,
        })
    end
    local builder = comparison.builder ---@type MCP.TerrainGridBuilder
    local state = builder:Step({
        mode = self.parameters.budgetMode,
        maxSamples = self.parameters.maxSamplesPerFrame,
        maxMilliseconds = self.parameters.maxMillisecondsPerFrame,
        timeCheckInterval = self.parameters.timeCheckInterval,
    })
    if state == "ready" then
        local key = comparisonCase.key
        comparison.grids[key] = builder.grid
        comparison.results[key] = {
            resolution = comparisonCase.resolution,
            samples = builder.processedSamples,
            elapsed_milliseconds = builder.elapsedMilliseconds or 0,
            max_step_milliseconds = builder.maxStepMilliseconds or 0,
            memory_delta_kilobytes = builder.memoryDeltaKilobytes or 0,
            sampler = builder.samplerMetrics,
        }
        comparison.builder = nil
        comparison.caseIndex = comparison.caseIndex + 1
    elseif state == "failed" or state == "cancelled" then
        comparison.state = "failed"
        comparison.error = builder.error or "Benchmark terrain build stopped."
    end
end

--- Release any in-progress or completed temporary benchmark grids.
function this:CancelQualityComparison()
    local comparison = self.qualityComparison
    if not comparison then
        return
    end
    if comparison.builder then
        local builder = comparison.builder ---@type MCP.TerrainGridBuilder
        builder:Cancel()
    end
    for _, grid in pairs(comparison.grids or {}) do
        grid:Release()
    end
    self.qualityComparison = nil
end

--- Return primitive comparison progress and completed metrics for debug-tool polling.
---@return MCP.TerrainQualityStatus
function this:GetQualityStatus()
    local comparison = self.qualityComparison
    if not comparison then
        return { state = "idle", results = {} }
    end
    local caseKeys = {}
    for _, comparisonCase in ipairs(comparison.cases) do
        table.insert(caseKeys, comparisonCase.key)
    end
    return {
        state = comparison.state,
        cell_id = comparison.cellId,
        resolution_index = comparison.caseIndex,
        resolution_count = table.size(comparison.cases),
        case_keys = caseKeys,
        results = comparison.results,
        error = comparison.error,
    }
end

--- Return whether a cell grid is still building, ready for queries, or not owned by this manager.
---@param cell tes3cell?
---@return MCP.TerrainGridAvailability
---@return MCP.TerrainGrid?
function this:GetCellState(cell)
    local cellId = cellutil.GetIdentityKey(cell)
    if not cellId then
        return "unavailable", nil
    end
    if self.grids[cellId] then
        return "ready", self.grids[cellId]
    end
    if self.jobs[cellId] then
        return "pending", nil
    end
    return "unavailable", nil
end

--- Return primitive lifecycle data suitable for diagnostics and integration tests.
---@return MCP.TerrainGridManagerStatus
function this:GetStatus()
    if self.failureTrace then
        local trace = self.failureTrace
        self.failureTrace = nil
        if self.lastSearch then
            self.lastSearch.diagnostics = diagnostics.Build(trace, function(x, y) return self:GetGridAt(x, y) end)
            local details = self.lastSearch.diagnostics
            self.logger:info("Terrain failure diagnostics: reason=%s state=%s reached=%d goalComponent=%d overlap=%d diagnosticMilliseconds=%.3f",
                tostring(self.lastSearch.reason), details.state, details.reachable_count or 0,
                details.goal_component and details.goal_component.count or 0,
                details.goal_component and details.goal_component.start_settled_overlap or 0, details.duration_milliseconds)
        end
    end
    local readyCellIds = table.keys(self.grids, true)
    local pendingCellIds = table.keys(self.jobs, true)
    local activeReady, samples = 0, 0
    for cellId, grid in pairs(self.grids) do
        if self.activeCellIds[cellId] then activeReady = activeReady + 1 end
        samples = samples + (grid.width or 0) * (grid.height or 0)
    end
    return {
        retain_inactive_grids = self.retainInactiveGrids,
        active_count = table.size(self.activeCellIds),
        active_ready_count = activeReady,
        resident_ready_count = table.size(readyCellIds),
        resident_sample_count = samples,
        estimated_retained_bytes = samples * 24,
        last_search = self.lastSearch,
        active_cell_ids = table.keys(self.activeCellIds, true),
        enabled = self.simulateCallback ~= nil,
        ready_count = table.size(readyCellIds),
        pending_count = table.size(pendingCellIds),
        queued_count = table.size(self.queue),
        ready_cell_ids = readyCellIds,
        pending_cell_ids = pendingCellIds,
        interval = self.parameters.interval,
        budget_mode = self.parameters.budgetMode,
    }
end

--- Find and optionally validate a route across completed resident exterior grids.
--- Static hits block the discovered edge and restart A*; actors and moving objects remain transient.
--- Explicitly disabling validation returns a terrain candidate without obstacle learning.
---@param start MCP.PathfindingLocator
---@param destination MCP.PathfindingLocator
---@param options MCP.TerrainFindPathOptions?
---@return MCP.TerrainGridAvailability state
---@return MCP.TerrainGridPath? path
---@return MCP.TerrainPathFailureReason? reason
---@return table? metadata Candidate-region precheck details; absent for ordinary point queries.
function this:FindPath(start, destination, options)
    options = options or {}
    self.failureTrace, self.lastSearch = nil, nil
    local budget = options.budget or budgets.new(self.parameters.searchLimits, self.parameters.clock)
    local grid, reason = self:Locate(start)
    if not grid then return reason == "terrain_pending" and "pending" or "unavailable", nil, reason end
    local destinationGrid
    destinationGrid, reason = self:Locate(destination)
    if not destinationGrid and (not options.arrivalRadius or reason == "terrain_unsupported") then
        return reason == "terrain_pending" and "pending" or "unavailable", nil, reason
    end
    local regionPending, regionUnavailable = false, false
    local searchOptions = { budget = budget, destinationGrid = destinationGrid, walkOnly = options.walkOnly ~= false,
        arrivalRadius = options.arrivalRadius, directions = gridModule.directions,
        edgeAllowed = options.edgeAllowed, edgeCost = options.edgeCost, sampleAllowed = options.sampleAllowed, goalAllowed = options.goalAllowed,
        onAttachments = options.onAttachments, getGrid = function(x, y) return self:GetGridAt(x, y) end }
    if options.arrivalRadius then
        local radius, size = options.arrivalRadius, cellutil.exteriorCellSize
        local candidates = {}
        for column = math.floor((destination.position.x - radius) / size), math.floor((destination.position.x + radius) / size) do
            for row = math.floor((destination.position.y - radius) / size), math.floor((destination.position.y + radius) / size) do
                if not budget:Work() then return "unavailable", nil, "search_limit" end
                local nearestX = math.max(column * size, math.min((column + 1) * size, destination.position.x))
                local nearestY = math.max(row * size, math.min((row + 1) * size, destination.position.y))
                if (nearestX - destination.position.x) ^ 2 + (nearestY - destination.position.y) ^ 2 <= radius * radius then
                    local known, pending = self:GetGridAt(column, row)
                    if not known then
                        if pending then regionPending = true else regionUnavailable = true end
                    else
                        candidates[#candidates + 1] = known
                    end
                end
            end
        end
        local found = false
        for _, candidate in ipairs(candidates) do
            local firstColumn = math.max(0, math.floor((destination.position.x - radius - candidate.originX) / candidate.interval) - 1)
            local lastColumn = math.min(candidate.width - 1, math.ceil((destination.position.x + radius - candidate.originX) / candidate.interval) + 1)
            local firstRow = math.max(0, math.floor((destination.position.y - radius - candidate.originY) / candidate.interval) - 1)
            local lastRow = math.min(candidate.height - 1, math.ceil((destination.position.y + radius - candidate.originY) / candidate.interval) + 1)
            for row = firstRow, lastRow do
                for column = firstColumn, lastColumn do
                    if not budget:Work() then return "unavailable", nil, "search_limit" end
                    if search.GoalAt(search.Node(candidate, candidate:Index(column, row)), destination.position,
                        radius, searchOptions, budget) then found = true; break end
                end
                if found then break end
            end
            if found then break end
        end
        if budget.limited then return "unavailable", nil, "search_limit" end
        if not found then
            reason = regionPending and "terrain_pending" or (regionUnavailable and "terrain_unavailable" or "no_path")
            self.lastSearch = { reason = reason, expansions = budget.expansions, operations = budget.operations,
                arrival_radius = radius, empty_goal_region = true,
                elapsed_milliseconds = (budget.clock() - budget.started) * 1000 }
            return regionPending and "pending" or "unavailable", nil, reason, { emptyGoalRegion = true }
        end
    end
    if options.walkOnly == false then
        local _, travel = self:PrepareTravel(budget)
        if budget.limited then return "unavailable", nil, "search_limit" end
        searchOptions.travel = travel
    end
    local maxReroutes = options.validateObstacles == false and 1 or (options.maxReroutes or 8)
    for _ = 1, maxReroutes do
        -- Deferred LAND-only diagnostics cannot explain a graph filtered by an external obstacle layer.
        searchOptions.trace = not options.edgeAllowed and not options.arrivalRadius and { maxSamples = diagnostics.maxTraceSamples } or nil
        local path
        path, reason = grid:FindPath(start.position, destination.position, searchOptions)
        self.lastSearch = { start_cell_id = grid.cellId, destination_cell_id = destinationGrid and destinationGrid.cellId,
            arrival_radius = options.arrivalRadius,
            reason = reason, expansions = budget.expansions, operations = budget.operations,
            elapsed_milliseconds = (budget.clock() - budget.started) * 1000,
            settled_cell_ids = table.keys(budget.terrainCells or {}, true), seam_edges = budget.terrainSeams or 0,
            sampled_lua_heap_peak_delta_kilobytes = budget.peakLuaKilobytes - budget.startedLuaKilobytes }
        local function Position(position) return { x = position.x, y = position.y, z = position.z } end
        self.lastSearch.start_position, self.lastSearch.goal_position = Position(start.position), Position(destination.position)
        if not path then
            reason = reason or "no_path"
            if reason == "no_path" and regionPending then reason = "terrain_pending"
            elseif reason == "no_path" and regionUnavailable then reason = "terrain_unavailable" end
            self.lastSearch.reason = reason
            local trace = searchOptions.trace
            if trace then trace.startPosition, trace.goalPosition = self.lastSearch.start_position, self.lastSearch.goal_position end
            self.failureTrace = trace
            return reason == "terrain_pending" and "pending" or "unavailable", nil, reason
        end
        if options.arrivalRadius then self.lastSearch.selected_goal_position = path.endpoint or path.positions[#path.positions] end
        if options.validateObstacles == false then return "ready", path end
        local blocked = false
        for index = 1, table.size(path.indices) - 1 do
            if not budget:Work() then return "unavailable", nil, "search_limit" end
            local cellId = path.cellIds and path.cellIds[index] or cellutil.GetIdentityKey(start.cell)
            local edgeGrid = self.grids[cellId]
            local kind = path.transitions and path.transitions[index + 1] or "walk"
            if kind == "walk" then
                if edgeGrid.storage and not self.activeCellIds[cellId] then
                    return "unavailable", nil, "terrain_unavailable"
                end
                local validation = self.segmentValidator(path.positions[index], path.positions[index + 1], {
                    ignore = tes3.player and { tes3.player } or nil,
                })
                if not validation.clear then
                    -- Learn only the first obstruction before searching again with the same request budget.
                    if edgeGrid:SetEdgeBlocked(path.indices[index], path.indices[index + 1], true) and self.onChanged then
                        self.onChanged("terrain", cellId)
                    end
                    blocked = true
                    break
                end
            end
        end
        if not blocked then
            return "ready", path
        end
    end
    return "unavailable", nil, "no_path"
end

local function Distance(first, second)
    return math.sqrt((first.x - second.x) ^ 2 + (first.y - second.y) ^ 2 + (first.z - second.z) ^ 2)
end

--- Attach primitive exterior door observations independently of pathgrid coverage.
--- Attachments live only in this request, sharing nearest scans between fallback and discovery.
function this:PrepareTravel(budget)
    if budget.terrainTravel then return budget.terrainTravel.snapshots, budget.terrainTravel.edges end
    local snapshots, edges, attachments, pendingSources = {}, {}, {}, false
    local function Attach(grid, position)
        if not grid then return nil end
        local key = grid.cellId .. "/" .. position.x .. "/" .. position.y .. "/" .. position.z
        if attachments[key] == nil then
            local index = grid:FindNearestWalkable(position, budget)
            attachments[key] = index and search.Node(grid, index) or false
        end
        return attachments[key] or nil
    end
    for _, observed in pairs(self.getTravelDestinations()) do
        if not budget:Work() then break end
        for _, snapshot in ipairs(observed) do
            if not budget:Work() then break end
            if snapshot.sourceIsInterior == false and snapshot.destinationIsInterior == false then
                if self.jobs[snapshot.sourceCellId] then pendingSources = true end
                local source = Attach(self.grids[snapshot.sourceCellId], snapshot.doorPosition)
                local target = Attach(self.grids[snapshot.destinationCellId], snapshot.markerPosition)
                if source then
                    snapshots[#snapshots + 1] = { snapshot = snapshot, source = source, target = target }
                    if target then
                        local cost = Distance(source.grid:WorldPosition(source.index), snapshot.doorPosition)
                            + Distance(target.grid:WorldPosition(target.index), snapshot.markerPosition)
                        edges[source.key] = edges[source.key] or {}
                        edges[source.key][#edges[source.key] + 1] = { node = target, cost = cost, distance = cost, kind = "travel" }
                    end
                end
            end
        end
    end
    budget.terrainTravel = { snapshots = snapshots, edges = edges, pendingSources = pendingSources }
    return snapshots, edges
end

--- Discover terrain doors with one walk-only forward tree and one actual reverse target tree.
function this:FindReachableTravelNodes(start, destination, options)
    options = options or {}
    local budget = options.budget or budgets.new(self.parameters.searchLimits, self.parameters.clock)
    local grid, readiness = self:Locate(start)
    if readiness == "terrain_unsupported" then return {}, { complete = true } end
    if not grid then return {}, { complete = false, reason = readiness } end
    local snapshots = self:PrepareTravel(budget)
    local nodes, targets, attachedBySource = {}, {}, {}
    for _, attached in ipairs(snapshots) do
        if not budget:Work() then break end
        targets[attached.source.key] = true
        attachedBySource[attached.source.key] = attachedBySource[attached.source.key] or {}
        table.insert(attachedBySource[attached.source.key], attached)
    end
    if #snapshots == 0 or budget.limited then
        local pending = budget.terrainTravel.pendingSources
        return nodes, { complete = not budget.limited and not pending,
            reason = budget.limited and "search_limit" or (pending and "terrain_pending" or nil) }
    end
    local startIndex = grid and grid:FindNearestWalkable(start.position, budget)
    if not startIndex then return nodes, { complete = not budget.limited, reason = budget.limited and "search_limit" or nil } end
    local byKey, markers, reverseTargets = {}, {}, {}
    local function Publish(attached, route)
        local snapshot = attached.snapshot
        local position = snapshot.doorPosition
        local key = string.format("%s|%s|%.6f|%.6f|%.6f", snapshot.sourceCellId, snapshot.referenceId,
            position.x, position.y, position.z)
        local node = byKey[key]
        if not node then
            node = { referenceId = snapshot.referenceId, kind = "door", sourceCellId = snapshot.sourceCellId,
                position = { x = position.x, y = position.y, z = position.z }, destinations = {},
                walkDistance = route.distance, routeNodeCount = route.count }
            byKey[key], nodes[#nodes + 1] = node, node
        end
        local marker = snapshot.markerPosition
        local output = { cellId = snapshot.destinationCellName,
            markerPosition = { x = marker.x, y = marker.y, z = marker.z }, targetRelation = destination and "unknown" or nil }
        node.destinations[#node.destinations + 1] = output
        if attached.target and destination then
            reverseTargets[attached.target.key] = true
            markers[#markers + 1] = { target = attached.target, output = output }
        end
    end
    local searchOptions = { budget = budget, walkOnly = true, directions = gridModule.directions,
        getGrid = function(x, y) return self:GetGridAt(x, y) end,
        onTarget = function(key, route)
            for _, attached in ipairs(attachedBySource[key] or {}) do
                if not budget:Work() then break end
                Publish(attached, route)
            end
        end }
    local ignored, complete = search.Run(search.Node(grid, startIndex), targets, searchOptions)
    local pending = searchOptions.pending == true or budget.terrainTravel.pendingSources
    local targetGrid = destination and self:Locate(destination)
    local targetIndex = targetGrid and targetGrid:FindNearestWalkable(destination.position, budget)
    if targetIndex and #markers > 0 and not budget.limited then
        searchOptions.reverse, searchOptions.pending = true, false
        searchOptions.onTarget = nil
        local reachable, reverseComplete = search.Run(search.Node(targetGrid, targetIndex), reverseTargets, searchOptions)
        complete = complete and reverseComplete
        for _, marker in ipairs(markers) do
            marker.output.targetRelation = reachable[marker.target.key] and "known_route"
                or (reverseComplete and not searchOptions.pending and "no_known_route" or "unknown")
            if not reachable[marker.target.key] and searchOptions.pending then pending = true end
        end
    end
    complete = complete and not budget.limited and not pending
    table.sort(nodes, function(first, second) return first.walkDistance < second.walkDistance end)
    return nodes, { complete = complete, reason = budget.limited and "search_limit" or (pending and "terrain_pending" or nil) }
end

--- Register active-cell and simulation callbacks, then bootstrap cells already active at server start.
function this:RegisterEventHandlers()
    self.cellActivatedCallback = function(e) self:QueueCell(e.cell) end
    self.cellDeactivatedCallback = function(e)
        local cellId = cellutil.GetIdentityKey(e.cell)
        if cellId then
            self:DeactivateCell(cellId)
        end
    end
    self.loadedCallback = function()
        self:Clear()
        self:QueueActiveCells()
    end
    self.simulateCallback = function() self:Step() end
    event.register(tes3.event.cellActivated, self.cellActivatedCallback)
    event.register(tes3.event.cellDeactivated, self.cellDeactivatedCallback)
    event.register(tes3.event.loaded, self.loadedCallback)
    event.register(tes3.event.simulate, self.simulateCallback)
    self:QueueActiveCells()
end

--- Unregister callbacks and release quality, job, and grid state owned by the server instance.
function this:Release()
    if self.cellActivatedCallback then
        event.unregister(tes3.event.cellActivated, self.cellActivatedCallback)
    end
    if self.cellDeactivatedCallback then
        event.unregister(tes3.event.cellDeactivated, self.cellDeactivatedCallback)
    end
    if self.loadedCallback then
        event.unregister(tes3.event.loaded, self.loadedCallback)
    end
    if self.simulateCallback then
        event.unregister(tes3.event.simulate, self.simulateCallback)
    end
    self.cellActivatedCallback = nil
    self.cellDeactivatedCallback = nil
    self.loadedCallback = nil
    self.simulateCallback = nil
    self:CancelQualityComparison()
    self:Clear()
end

return this
