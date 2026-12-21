local Probe = {}

function Probe.arm(clock)
  Probe.active = {
    clock = (type(clock) == "function") and clock or nil,
    tickMs = {},
    killTickMs = {},
    maxDeaths = 0,
    deaths = 0,
    materialized = 0,
    evicted = 0,
    raycasts = 0,
    renderCreated = 0,
    renderDestroyed = 0,
    fx = 0,
    hud = 0,
  }
  return Probe.active
end

function Probe.stop()
  local sampled = Probe.active
  Probe.active = nil
  return sampled
end

function Probe.finish_tick(sampled, started, deaths, fx, hud)
  if not sampled.clock then
    return
  end
  local elapsed = (sampled.clock() - started) * 1000
  sampled.tickMs[#sampled.tickMs + 1] = elapsed
  if deaths > 0 then
    sampled.killTickMs[#sampled.killTickMs + 1] = elapsed
  end
  sampled.maxDeaths = math.max(sampled.maxDeaths, deaths)
  sampled.deaths = sampled.deaths + deaths
  sampled.fx = sampled.fx + fx
  sampled.hud = sampled.hud + hud
end

return Probe
