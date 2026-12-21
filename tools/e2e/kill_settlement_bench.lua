local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local HostTestEnv = require("tests.support.host_test_env")
local Combat = require("tests.support.combat_test_helpers")
local App = require("server.app.api")

local function run_scenario(name, victimCount, shutdown)
  local env, driver = HostTestEnv.create()
  local renderHost = App.Host.create(env)
  local raycasts = 0
  local host = FakeHost.new({ start_time = 10, seed = 197, raycast_static = function(...)
    raycasts = raycasts + 1
    return renderHost.world.raycast_static(...)
  end })
  local world = host.ports.world
  local upsert, remove = world.upsert_world_drop, world.remove_world_drop
  world.upsert_world_drop = function(drop)
    upsert(drop)
    renderHost.world.upsert_world_drop(drop)
  end
  world.remove_world_drop = function(id)
    remove(id)
    renderHost.world.remove_world_drop(id)
  end
  local rt = App.Runtime.new(host.ports)
  rt:on_player_join("killer", "Killer")
  Combat.gm_upgrade(rt, "killer", "lv", 19)
  local victims, active = {}, { killer = true }
  for index = 1, victimCount do
    local id = "victim_" .. index
    victims[index], active[id] = id, true
    rt:on_player_join(id, id)
    if shutdown then Combat.grant_kill_streak(host, rt, id, 5, { expireMultiKill = true }) end
    Combat.gm_upgrade(rt, id, "lv", 8)
    Combat.gm_upgrade(rt, id, "cnt", 8)
  end
  Combat.wait_immunity_end(host, rt, victims)
  Combat.wait_immunity_end(host, rt, { "killer" })
  for _, id in ipairs(victims) do
    Combat.gm_break_all_blades(rt, id)
    if rt:get_player_snapshot(id).health > rt:get_player_snapshot("killer").stats.bladeMaxDur then
      Combat.damage_player_to(host, rt, id, 10, { allowClash = true })
    end
  end
  Combat.wait_immunity_end(host, rt, { "killer" })
  Combat.park_other_players(host, rt, active)
  for _, id in ipairs(victims) do Combat.gm_break_all_blades(rt, id) end
  while rt.arena:get_drop_count() < Config.MAX_WORLD_DROPS do
    local drop = rt.arena:spawn_drop({ source = "ice", rewardId = "blade_level", x = -130, z = -130 }, host.ports.clock.now())
    world.upsert_world_drop(drop)
  end

  local killer = rt:get_player_snapshot("killer")
  local slot = assert(Combat.find_alive_blade_slot(killer))
  local anchor = Combat.get_anchor(host, "killer")
  local angle = Geometry.slot_angle(Geometry.base_angle(anchor, host.ports.clock.now() + Config.FIXED_DT * 0.5), slot, killer.bladeCount)
  host:set_player_position("killer", 2 - 2 * math.cos(angle), 2, 30 - 2 * math.sin(angle))
  for _, id in ipairs(victims) do host:set_player_position(id, 2, 2, 30) end

  local units = driver.get_created_units()
  local function count_render()
    local created, destroyed = 0, 0
    for _, unit in ipairs(units) do
      if unit.unitType == "RenderUnit" then
        created = created + 1
        if unit.destroyed then destroyed = destroyed + 1 end
      end
    end
    return created, destroyed
  end
  local beforeCreated, beforeDestroyed = count_render()
  local beforeRays, beforeHud, beforeFx = raycasts, #host:get_ui_messages(), #host:get_fx_batches()
  collectgarbage("collect")
  local beforeGc = collectgarbage("count")
  local started = os.clock()
  host:tick_frames(rt, 1, Config.FIXED_DT)
  local strikeMs = (os.clock() - started) * 1000
  local afterCreated, afterDestroyed = count_render()
  local strikeGc = collectgarbage("count") - beforeGc
  local strikeDrops, killerHuds, strikeFx = 0, 0, 0
  for index = beforeFx + 1, #host:get_fx_batches() do
    for _, event in ipairs(host:get_fx_batches()[index]) do
      strikeFx = strikeFx + 1
      if event.type == "loot_drop_spawn" and event.source == "kill" then strikeDrops = strikeDrops + 1 end
    end
  end
  for index = beforeHud + 1, #host:get_ui_messages() do
    local message = host:get_ui_messages()[index]
    if message.target == "killer" and message.payload.kind == "hud_stats" then killerHuds = killerHuds + 1 end
  end
  for _, id in ipairs(victims) do
    assert(rt:get_player_snapshot(id).state == Config.PLAYER_STATE.DEAD, name .. " 未达成同 tick 阵亡")
  end
  local strikeRays = raycasts - beforeRays
  for _, id in ipairs(victims) do host:set_player_position(id, 150, 2, -150) end
  host:set_player_position("killer", 150, 2, 150)
  local expected = victimCount * (Config.KILL_DROP_MAX_COUNT + (shutdown and Config.SHUTDOWN_EXTRA_DROP_COUNT or 0))
  host:tick_frames(rt, expected, Config.FIXED_DT)
  local totalDrops = 0
  for index = beforeFx + 1, #host:get_fx_batches() do
    for _, event in ipairs(host:get_fx_batches()[index]) do
      if event.type == "loot_drop_spawn" and event.source == "kill" then totalDrops = totalDrops + 1 end
    end
  end
  assert(totalDrops == expected, name .. " 掉落数量错误: " .. totalDrops)
  assert(rt.arena:get_drop_count() <= Config.MAX_WORLD_DROPS)
  print(string.format("%s strike_ms=%.3f deaths=%d strike_drops=%d total_drops=%d raycasts=%d render_new=%d render_destroy=%d killer_hud=%d fx=%d lua_delta_kb=%.1f",
    name, strikeMs, victimCount, strikeDrops, totalDrops, strikeRays, afterCreated - beforeCreated,
    afterDestroyed - beforeDestroyed, killerHuds, strikeFx, strikeGc))
end

run_scenario("high_growth", 1, false)
run_scenario("shutdown", 1, true)
run_scenario("multi_death", 3, false)
