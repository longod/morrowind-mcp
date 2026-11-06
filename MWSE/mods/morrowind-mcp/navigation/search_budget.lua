local this = {}

---@class MCP.SearchMetadata
---@field complete boolean False means unresolved results must not be reported as unreachable.
---@field reason ("search_limit"|"terrain_pending"|"terrain_unavailable")?

---@class MCP.SearchLimits
---@field maxExpansions integer?
---@field maxMilliseconds number?
---@field timeCheckInterval integer?

---@class MCP.SearchBudget
---@field expansions integer
---@field operations integer
---@field limited boolean
---@field maxExpansions integer
---@field maxMilliseconds number
---@field timeCheckInterval integer
---@field started number
---@field clock fun(): number Seconds, monotonic during a query.
---@field terrainTravel table? Request-local terrain door attachments, never persisted.
---@field terrainCells table<string, boolean>? Cells settled by terrain searches in this request.
---@field terrainSeams integer? Valid seam edges considered in this request.
---@field startedLuaKilobytes number
---@field peakLuaKilobytes number Sampled whole-Lua-heap high water, not process memory.
---@field Work fun(self: MCP.SearchBudget): boolean
---@field Expand fun(self: MCP.SearchBudget): boolean
---@field Check fun(self: MCP.SearchBudget): boolean

this.defaults = { maxExpansions = 100000, maxMilliseconds = 50, timeCheckInterval = 128 }

--- Create a request-local budget. Callers must pass the same object to all request searches.
---@param limits MCP.SearchLimits?
---@param clock (fun(): number)?
---@return MCP.SearchBudget
function this.new(limits, clock)
    limits = limits or {}
    clock = clock or require("socket").gettime
    return setmetatable({
        expansions = 0,
        operations = 0,
        limited = false,
        maxExpansions = limits.maxExpansions or this.defaults.maxExpansions,
        maxMilliseconds = limits.maxMilliseconds or this.defaults.maxMilliseconds,
        timeCheckInterval = math.max(1, limits.timeCheckInterval or this.defaults.timeCheckInterval),
        started = clock(),
        clock = clock,
        startedLuaKilobytes = collectgarbage("count"),
        peakLuaKilobytes = collectgarbage("count"),
    }, { __index = this })
end

--- Check the deadline without resetting previously consumed work.
---@return boolean
function this:Check()
    self.peakLuaKilobytes = math.max(self.peakLuaKilobytes, collectgarbage("count"))
    if not self.limited and (self.clock() - self.started) * 1000 >= self.maxMilliseconds then
        self.limited = true
    end
    return not self.limited
end

--- Account for scans, neighbors, attachments and reconstruction, not just settled nodes.
---@return boolean
function this:Work()
    if self.limited then return false end
    self.operations = self.operations + 1
    if self.operations % self.timeCheckInterval == 0 then return self:Check() end
    return true
end

--- Admit one node expansion, with an independent bound on search-state growth.
---@return boolean
function this:Expand()
    if self.expansions >= self.maxExpansions then
        self.limited = true
        return false
    end
    if not self:Work() then return false end
    self.expansions = self.expansions + 1
    return true
end

return this
