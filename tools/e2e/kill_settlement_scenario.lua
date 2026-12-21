local Runtime = require("server.app.runtime")
local Arena = require("server.combat_arena.api").Arena
local Kernel = require("common.kernel.api")

local Config = Kernel.Config
local Stats = Kernel.Stats

local SCENARIO_DELAY_TICKS = 5

local function alive_bots(runtime)
  local bots = {}
  for _, player in pairs(runtime.players) do
    if player.isBot and player.state == Config.PLAYER_STATE.ALIVE and (player.health or 0) > 0 then
      bots[#bots + 1] = player
    end
  end
  table.sort(bots, function(a, b)
    return a.userId < b.userId
  end)
  return bots
end

local function snapshot_of(runtime, player)
  local x, y, z = runtime._world.get_player_position(player.userId)
  return {
    userId = player.userId,
    player = player,
    x = x or 0.0,
    y = y or Config.SPAWN_DEFAULT_Y,
    z = z or 0.0,
  }
end

local function make_grown_red_victim(player)
  player.runStats = Stats.copy_stats({ lv = 2, cnt = 2, spd = 1, len = 1, move = 1, hp = 1 })
  player.killStreak = Config.RED_NAME_KILL_STREAK_THRESHOLD
  player.isRedName = true
  player.stats = Stats.compute(player.permStats, player.runStats, false, true, false)
  return player
end

local function build_deaths(runtime, victims, killer)
  local deaths = {}
  for i, victim in ipairs(victims) do
    deaths[i] = {
      victimSnap = snapshot_of(runtime, victim),
      killerSnap = snapshot_of(runtime, killer),
      isMutualKill = false,
    }
  end
  return deaths
end

local function install_scenarios(runtime)
  local original = Arena.step_pvp
  local pending = {
    { victims = 1, atTick = runtime.tick + SCENARIO_DELAY_TICKS },
    { victims = 3, atTick = runtime.tick + SCENARIO_DELAY_TICKS + 30 },
  }
  local report = {}
  Arena.__blade100_scenario_report = report

  Arena.step_pvp = function(self, snapshots, playerGrid, tick, now, fxEvents)
    local clashChanged, damaged, deaths = original(self, snapshots, playerGrid, tick, now, fxEvents)
    local scenario = pending[1]
    if scenario and tick >= scenario.atTick then
      table.remove(pending, 1)
      local bots = alive_bots(runtime)
      if #bots >= scenario.victims + 1 then
        local victims = {}
        for i = 1, scenario.victims do
          victims[i] = make_grown_red_victim(bots[i])
        end
        local killer = bots[#bots]
        local extra = build_deaths(runtime, victims, killer)
        deaths = deaths or {}
        for _, death in ipairs(extra) do
          deaths[#deaths + 1] = death
        end
        clashChanged = clashChanged or {}
        report[#report + 1] = string.format(
          "SCENARIO_FIRED victims=%d killer=%s tick=%d",
          scenario.victims,
          killer.userId,
          tick
        )
      else
        report[#report + 1] = "SCENARIO_SKIPPED bots=" .. tostring(#bots)
      end
      if #pending == 0 then
        Arena.step_pvp = original
        report[#report + 1] = "SCENARIO_RESTORED"
      end
    end
    return clashChanged, damaged, deaths
  end

  return report
end

local runtime = Runtime.__probe_rt
if not runtime then
  return "SCENARIO_ERROR=runtime_not_captured"
end
if Arena.__blade100_scenario_installed then
  return "SCENARIO_ERROR=already_installed"
end
Arena.__blade100_scenario_installed = true

install_scenarios(runtime)
return "SCENARIO_ARMED=1 first_tick=" .. tostring(runtime.tick + SCENARIO_DELAY_TICKS)
