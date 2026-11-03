local iterator = require("morrowind-mcp.tes3.iterator")

local this = {}
local comparisonKeys = { "distanceSquared", "id", "cellId", "gridX", "gridY", "x", "y", "z", "ordinal" }

--- Select the union before serialization, preserving distinct references even when their IDs match.
---@param cells tes3cell[]
---@param categories table<string, boolean>
---@param origin MCP.PathfindingPosition|tes3vector3
---@param id string?
---@return table[] entries
---@return integer scanned
function this.Select(cells, categories, origin, id)
    local entries = {}
    local seen = {}
    local scanned = 0
    for _, cell in ipairs(cells) do
        for _, category in ipairs({ "activators", "actors", "statics" }) do
            local list = cell[category]
            if list then
                for reference in iterator.ForEachReferenceList(list) do
                    scanned = scanned + 1
                    if not seen[reference] and reference:isValid() and (not id or reference.id == id) then
                        local baseObject = reference.baseObject or reference.object
                        local placeholder = category == "activators" and baseObject and baseObject.objectType == tes3.objectType.leveledCreature
                        if not placeholder and (categories[category] or
                            (categories.interactable and reference.supportsActivate == true)) then
                            seen[reference] = true
                            local position = reference.position
                            local dx, dy, dz = position.x - origin.x, position.y - origin.y, position.z - origin.z
                            entries[#entries + 1] = {
                                reference = reference, distanceSquared = dx * dx + dy * dy + dz * dz,
                                id = reference.id, cellId = cell.id or "", gridX = cell.gridX or 0, gridY = cell.gridY or 0,
                                x = position.x, y = position.y, z = position.z, ordinal = #entries + 1,
                            }
                        end
                    end
                end
            end
        end
    end
    -- Cache comparison keys so sorting does not repeatedly cross the MWSE property boundary.
    table.sort(entries, function(first, second)
        for _, key in ipairs(comparisonKeys) do
            if first[key] ~= second[key] then
                return first[key] < second[key]
            end
        end
        return false
    end)
    return entries, scanned
end

return this