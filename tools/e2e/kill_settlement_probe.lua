-- 击杀结算性能尖峰实机探针（issue #197）
-- 由 editor-cli exec --platform server/client 注入试玩态编辑器，采集引擎侧可比较指标。
-- 两阶段用法：首次 exec 布防并返回 ARMED，稍后再 exec 一次输出采样报告。
-- 只读采样，不改动运行时代码与玩法数值。

local STATE_KEY = "__blade100_kill_probe_state"

local function percentile(values, ratio)
  if #values == 0 then
    return 0.0
  end
  local sorted = {}
  for i = 1, #values do
    sorted[i] = values[i]
  end
  table.sort(sorted)
  local index = math.ceil(ratio * #sorted)
  if index < 1 then
    index = 1
  end
  return sorted[index]
end

local function service(name)
  local ok, svc = pcall(function()
    return game and game:GetService(name)
  end)
  if ok and svc then
    return svc
  end
  return nil
end

local function readField(node, getterName, propName)
  local ok, value = pcall(function()
    return node[getterName](node)
  end)
  if ok and value ~= nil then
    return value
  end
  local ok2, prop = pcall(function()
    return node[propName]
  end)
  if ok2 and prop ~= nil then
    return prop
  end
  return nil
end

local function unitType(node)
  return tostring(readField(node, "GetUnitType", "UnitType") or "")
end

local function unitName(node)
  return tostring(readField(node, "GetName", "Name") or "")
end

local function unitId(node)
  local value = readField(node, "GetUnitId", "UnitId")
  if value == nil then
    return nil
  end
  return tostring(value)
end

local World = service("World")
local RunService = service("RunService")
if not World or not RunService or not RunService.Heartbeat then
  return "PROBE_ERROR=missing_world_or_heartbeat"
end

local raw = rawget(_G, STATE_KEY)
if raw and raw.armed then
  local state = raw
  rawset(_G, STATE_KEY, nil)
  local over33 = 0
  for i = 1, #state.frameMs do
    if state.frameMs[i] > 33.0 then
      over33 = over33 + 1
    end
  end
  local avg = 0.0
  for i = 1, #state.frameMs do
    avg = avg + state.frameMs[i]
  end
  if #state.frameMs > 0 then
    avg = avg / #state.frameMs
  end
  return table.concat({
    "PROBE_FRAME_COUNT=" .. #state.frameMs,
    "PROBE_FRAME_AVG_MS=" .. string.format("%.3f", avg),
    "PROBE_FRAME_P95_MS=" .. string.format("%.3f", percentile(state.frameMs, 0.95)),
    "PROBE_FRAME_MAX_MS=" .. string.format("%.3f", percentile(state.frameMs, 1.0)),
    "PROBE_FRAME_OVER_33MS=" .. over33,
    "PROBE_NEW_EFFECT=" .. state.createdEffect,
    "PROBE_NEW_SOUND=" .. state.createdSound,
    "PROBE_NEW_RENDER=" .. state.createdRender,
    "PROBE_LIVE_EFFECT=" .. state.liveEffect,
    "PROBE_LIVE_SOUND=" .. state.liveSound,
    "PROBE_LIVE_RENDER=" .. state.liveRender,
    "PROBE_LOOT_UNITS=" .. state.lootUnits,
    "PROBE_GC_KB=" .. string.format("%.1f", state.gcKb),
  }, "\n")
end

local state = {
  armed = true,
  frameMs = {},
  createdEffect = 0,
  createdSound = 0,
  createdRender = 0,
  liveEffect = 0,
  liveSound = 0,
  liveRender = 0,
  lootUnits = 0,
  gcKb = 0.0,
  seen = {},
}
rawset(_G, STATE_KEY, state)

local function scan()
  local liveEffect = 0
  local liveSound = 0
  local liveRender = 0
  local liveLoot = 0
  local function walk(node)
    local okChildren, children = pcall(function()
      return node:GetChildren()
    end)
    if not okChildren or not children then
      return
    end
    for i = 1, #children do
      local child = children[i]
      local tp = unitType(child)
      local isEffect = tp == "EffectUnit" or tp == "LinkEffectUnit"
      local isSound = tp == "SoundUnit"
      local isRender = tp == "RenderUnit"
      if isEffect then
        liveEffect = liveEffect + 1
      elseif isSound then
        liveSound = liveSound + 1
      elseif isRender then
        liveRender = liveRender + 1
      end
      if isEffect or isSound or isRender then
        local uid = unitId(child)
        if uid ~= nil and not state.seen[uid] then
          state.seen[uid] = true
          if isEffect then
            state.createdEffect = state.createdEffect + 1
          elseif isSound then
            state.createdSound = state.createdSound + 1
          else
            state.createdRender = state.createdRender + 1
          end
        end
      end
      if unitName(child):sub(1, 9) == "LootDrop_" then
        liveLoot = liveLoot + 1
      end
      walk(child)
    end
  end
  walk(World)
  state.liveEffect = liveEffect
  state.liveSound = liveSound
  state.liveRender = liveRender
  state.lootUnits = liveLoot
end

RunService.Heartbeat:Connect(function(dt)
  state.frameMs[#state.frameMs + 1] = (tonumber(dt) or 0.0) * 1000.0
  scan()
  local okGc, gc = pcall(function()
    return collectgarbage("count")
  end)
  if okGc and gc then
    state.gcKb = math.max(state.gcKb, gc)
  end
end)

return "PROBE_ARMED=1"
