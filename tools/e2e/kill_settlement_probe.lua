local STATE_KEY = "__blade100_kill_probe_state"

local function summarize(prefix, values, output)
  table.sort(values)
  local total, over33, over5 = 0, 0, 0
  for _, value in ipairs(values) do
    total = total + value
    if value > 33 then over33 = over33 + 1 end
    if value > 5 then over5 = over5 + 1 end
  end
  local count = #values
  output[#output + 1] = prefix .. "_COUNT=" .. count
  output[#output + 1] = prefix .. "_AVG_MS=" .. string.format("%.3f", count > 0 and total / count or 0)
  output[#output + 1] = prefix .. "_P95_MS=" .. string.format("%.3f", values[math.ceil(count * 0.95)] or 0)
  output[#output + 1] = prefix .. "_MAX_MS=" .. string.format("%.3f", values[count] or 0)
  output[#output + 1] = prefix .. "_OVER_33MS=" .. over33
  output[#output + 1] = prefix .. "_OVER_5MS=" .. over5
end

local state = rawget(_G, STATE_KEY)
if state then
  rawset(_G, STATE_KEY, nil)
  if state.disconnect then state.disconnect() end
  local output = { "PROBE_REPORT=1", "PROBE_GC_DELTA_KB=" .. string.format("%.1f", collectgarbage("count") - state.gcStart) }
  if state.serverProbe then
    local result = state.serverProbe.stop()
    summarize("PROBE_TICK", result.tickMs, output)
    summarize("PROBE_KILL_TICK", result.killTickMs, output)
    for _, key in ipairs({ "deaths", "maxDeaths", "materialized", "evicted", "raycasts", "renderCreated", "renderDestroyed", "fx", "hud" }) do
      output[#output + 1] = "PROBE_" .. key .. "=" .. result[key]
    end
  else
    summarize("PROBE_FRAME", state.frameMs, output)
  end
  return table.concat(output, "\n")
end

local RunService = game:GetService("RunService")
local isServer = RunService:IsServer()
state = { gcStart = collectgarbage("count") }
if isServer then
  local ok, probe = pcall(require, "server.app.settlement_probe")
  if not ok then return "PROBE_ERROR=server_probe_module_unavailable" end
  if not os or type(os.clock) ~= "function" then return "PROBE_ERROR=clock_unavailable" end
  probe.arm(os.clock)
  state.serverProbe = probe
else
  state.frameMs = {}
  local connection = RunService.FrameUpdate:Connect(function(dt)
    if type(dt) == "number" then
      state.frameMs[#state.frameMs + 1] = dt * 1000
    end
  end)
  state.disconnect = function() connection:Disconnect() end
end
rawset(_G, STATE_KEY, state)
return "PROBE_ARMED=1"
