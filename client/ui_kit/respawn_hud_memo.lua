local Stats = require("common.kernel.api").Stats

local M = {}

local STAT_KEYS = Stats.PERM_KEYS
local STAT_KEY_COUNT = #STAT_KEYS
local RESPAWN_HUD_FIELDS = {
  "deathId", "bladeLevel", "bladeMaxDur", "bladeCount", "bladeSpeedDeg",
  "bladeLength", "walkSpeed", "moveSteps", "maxHealth", "hpSteps", "killStreak",
}
local HUD_FIELD_COUNT = #RESPAWN_HUD_FIELDS
local SEP = "\31"
local TOKEN_NIL = "\0nil"
local TOKEN_FALSE = "\0false"
local TOKEN_TRUE = "\0true"

local TOTAL_SLOTS = 6 + STAT_KEY_COUNT * 2 + HUD_FIELD_COUNT
local partBuf = {}
for i = 1, TOTAL_SLOTS do
  partBuf[i] = ""
end

local function encode_optional(v)
  if v == nil then
    return TOKEN_NIL
  elseif v == false then
    return TOKEN_FALSE
  elseif v == true then
    return TOKEN_TRUE
  end
  return tostring(v)
end

local function write_stat_slots(stats, baseIdx)
  if type(stats) ~= "table" then
    partBuf[baseIdx] = "0"
    for i = 1, STAT_KEY_COUNT do
      partBuf[baseIdx + i] = "0"
    end
    return baseIdx + STAT_KEY_COUNT + 1
  end
  partBuf[baseIdx] = "1"
  for i = 1, STAT_KEY_COUNT do
    partBuf[baseIdx + i] = tostring(stats[STAT_KEYS[i]] or 0)
  end
  return baseIdx + STAT_KEY_COUNT + 1
end

function M.build(hs)
  if type(hs) ~= "table" then
    return ""
  end
  partBuf[1] = tostring(hs.killCount or 0)
  partBuf[2] = encode_optional(hs.heldItem)
  local idx = write_stat_slots(hs.runStats, 3)
  idx = write_stat_slots(hs.permStats, idx)
  partBuf[idx] = encode_optional(hs.permRespawnCharmCount)
  for i = 1, HUD_FIELD_COUNT do
    idx = idx + 1
    partBuf[idx] = encode_optional(hs[RESPAWN_HUD_FIELDS[i]])
  end
  idx = idx + 1
  partBuf[idx] = Stats.has_temp_speed_mod(hs) and "1" or "0"
  return table.concat(partBuf, SEP, 1, idx)
end

return M
