local Stats = require("common.kernel.api").Stats

local M = {}

local RESPAWN_STAT_FIELDS = { "lv", "cnt", "spd", "len", "move", "hp" }
local RESPAWN_HUD_FIELDS = {
  "deathId", "bladeLevel", "bladeMaxDur", "bladeCount", "bladeSpeedDeg",
  "bladeLength", "walkSpeed", "moveSteps", "maxHealth", "hpSteps",
}

local function stat_token(stats, present)
  if not present then
    return "0"
  end
  local values = {}
  for i, field in ipairs(RESPAWN_STAT_FIELDS) do
    values[i] = tostring(stats[field] or 0)
  end
  return "1:" .. table.concat(values, ",")
end

function M.build(hs)
  if type(hs) ~= "table" then
    return ""
  end
  local hasRun = type(hs.runStats) == "table"
  local hasPerm = type(hs.permStats) == "table"
  local parts = {
    tostring(hs.killCount or 0),
    (hs.heldItem == nil) and "<nil>" or tostring(hs.heldItem),
    stat_token(hs.runStats or {}, hasRun),
    stat_token(hs.permStats or {}, hasPerm),
    (hs.permRespawnCharmCount == nil) and "<nil>" or tostring(hs.permRespawnCharmCount),
  }
  for _, field in ipairs(RESPAWN_HUD_FIELDS) do
    parts[#parts + 1] = tostring(hs[field] or "")
  end
  parts[#parts + 1] = Stats.has_temp_speed_mod(hs) and "1" or "0"
  return table.concat(parts, "|")
end

return M
