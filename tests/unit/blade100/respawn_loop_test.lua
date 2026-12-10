local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local HudController = require("client.hud.api").HudController
local ClientInit = require("client.app.api").Bootstrap

local function rand_for_coord(val)
  local safe = Config.SAFE_HALF_EXTENT
  return (val + safe) / (safe * 2.0)
end

local function kill_by_pvp(host, rt, killerId, victimId, parkOthers)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)

  if parkOthers then
    for _, uid in ipairs(parkOthers) do
      host:set_player_position(uid, -180.0, 2.0, -180.0)
    end
  end

  local fightIdx = (victim.respawnCount or 0) % 10
  local fightX = -90.0 + fightIdx * 20.0
  local fightZ = ((victim.respawnCount or 0) % 2 == 0) and -40.0 or 40.0

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.now()
    local invulnerableEnd = math.max(killer.invulnerableEnd or 0.0, victim.invulnerableEnd or 0.0)
    if invulnerableEnd > now then
      host:set_player_position(killerId, -160.0, 2.0, 160.0)
      host:set_player_position(victimId, 160.0, 2.0, -160.0)
      host:tick_frames(rt, 1, 1 / 30)
    else
      local aliveSlot = nil
      for s = 0, killer.stats.bladeCount - 1 do
        if (killer.blades[s + 1] or 0) > 0 then
          aliveSlot = s
          break
        end
      end
      if aliveSlot == nil then
        host:set_player_position(killerId, -160.0, 2.0, 160.0)
        host:set_player_position(victimId, 160.0, 2.0, -160.0)
        host:tick_frames(rt, 1, 1 / 30)
      else
        local ang = Geometry.slot_angle(Geometry.base_angle(killer.anchor, now + 1 / 60), aliveSlot, killer.stats.bladeCount)
        host:set_player_position(killerId, fightX, 2.0, fightZ)
        host:set_player_position(victimId, fightX + 2.0 * math.cos(ang), 2.0, fightZ + 2.0 * math.sin(ang))
        host:tick_frames(rt, 1, 1 / 30)
        if victim.state == Config.PLAYER_STATE.ALIVE then
          host:set_player_position(victimId, 160.0, 2.0, -160.0)
          host:tick_frames(rt, 8, 1 / 30)
        end
      end
    end
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
end

describe("blade100 respawn wait formula (R-050)", function()
  it("复活等待时间满足 8 + respawnCount * 2 - permRespawnCharmCount * 5 且钳制在 [1, 60] 秒", function()
    assert.is_near(8.0, Stats.respawn_wait_seconds(0, 0), 1e-9)
    assert.is_near(10.0, Stats.respawn_wait_seconds(1, 0), 1e-9)
    assert.is_near(18.0, Stats.respawn_wait_seconds(5, 0), 1e-9)
    assert.is_near(38.0, Stats.respawn_wait_seconds(15, 0), 1e-9)
    assert.is_near(60.0, Stats.respawn_wait_seconds(26, 0), 1e-9)
    assert.is_near(60.0, Stats.respawn_wait_seconds(40, 0), 1e-9)

    assert.is_near(1.0, Stats.respawn_wait_seconds(0, 4), 1e-9)
    assert.is_near(8.0, Stats.respawn_wait_seconds(10, 4), 1e-9)
    assert.is_near(1.0, Stats.respawn_wait_seconds(26, Config.MAX_RESPAWN_CHARMS), 1e-9)
    assert.is_near(2.0, Stats.respawn_wait_seconds(27, 20), 1e-9)
  end)
end)

describe("blade100 death state, snapshot, countdown & client respawn UI (R-030)", function()
  it("生命归零转入死亡状态：隐藏刀阵、清除增益控制、保存死亡快照、启动 8s 倒计时并驱动客户端实时展示", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 601 })
    local rt = Runtime.new(host)

    local respawnUiEvents = {}
    local hudUpdates = {}
    local tips = {}
    local createdBlades = {}
    local createdHeld = {}
    local fresnelCalls = {}

    local cHost = {
      get_server_time = function() return host.now() end,
      get_local_position = function()
        local char = host:get_character("victim")
        if char then
          return char.x, char.y, char.z
        end
        return 0.0, 2.0, 0.0
      end,
      get_player_render_inputs = function()
        local list = {}
        for _, uid in ipairs({ "killer", "victim" }) do
          local char = host:get_character(uid)
          if char then
            list[#list + 1] = {
              userId = uid,
              x = char.x,
              y = char.y,
              z = char.z,
              attrs = char.attrs,
            }
          end
        end
        return list
      end,
      create_blade_unit = function()
        local u = { visible = false }
        createdBlades[#createdBlades + 1] = u
        return u
      end,
      update_blade_unit = function(u) u.visible = true end,
      hide_blade_unit = function(u) u.visible = false end,
      create_held_unit = function()
        local u = { visible = false }
        createdHeld[#createdHeld + 1] = u
        return u
      end,
      update_held_unit = function(u) u.visible = true end,
      hide_held_unit = function(u) u.visible = false end,
      apply_fresnel = function(uid, mode)
        fresnelCalls[#fresnelCalls + 1] = { userId = uid, mode = mode }
      end,
    }

    local frameCb = nil
    local renderer = ClientInit.start({
      clientHost = cHost,
      uiHost = {
        localUserId = "victim",
        update_hud = function(s) hudUpdates[#hudUpdates + 1] = s end,
        update_respawn_ui = function(s) respawnUiEvents[#respawnUiEvents + 1] = s end,
        show_tips = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
        send_intent = function(p) return rt:on_intent("victim", p) end,
      },
      disableCoreGui = function() end,
      bindFrameUpdate = function(fn) frameCb = fn end,
      bindRemoteEvents = function() end,
      bindUseItem = function() end,
    })
    local hud = renderer.hud

    local origSendUi = host.send_ui
    host.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "victim" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.broadcast_fx
    host.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("victim", "V")
    local killer = rt:get_player("killer")
    local victim = rt:get_player("victim")

    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.WALK_SPEED, host.now())
    Stats.apply_held_item(victim, Config.HELD_ITEM.TELEPORT)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:set_player_position("victim", 160.0, 2.0, -160.0)
    host:tick_frames(rt, 155, 1 / 30)
    Stats.apply_held_item(killer, Config.HELD_ITEM.SNOWBALL)
    host:set_player_position("killer", 150.0, 2.0, -160.0)
    rt:on_intent("killer", { kind = "UseHeldItem" })
    assert.is_true(host:get_character("victim").attrs.B_SlowEnd > host.now())

    frameCb()
    local anyBladeVisibleBefore = false
    for _, u in ipairs(createdBlades) do
      if u.visible then anyBladeVisibleBefore = true end
    end
    assert.is_true(anyBladeVisibleBefore)
    assert.is_true(createdHeld[1].visible)

    kill_by_pvp(host, rt, "killer", "victim")
    local deathTime = host.now()
    local charV = host:get_character("victim")

    assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
    assert.are.equal("Dead", charV.attrs.B_State)
    assert.are.equal(0, charV.attrs.B_Mask)
    assert.are.equal(0.0, charV.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, charV.attrs.B_StunEnd)
    assert.are.equal(0.0, charV.attrs.B_SlowEnd)
    assert.are.equal(0.0, charV.attrs.B_ReforgeEnd)
    assert.are.equal(0, charV.controller.health)
    assert.are.equal(0.0, charV.controller.walkSpeed)
    assert.is_false(charV.controller.states.Jumping)
    assert.is_false(charV.visible)

    local deadCast = rt:on_intent("victim", { kind = "UseHeldItem" })
    assert.is_false(deadCast.used)
    assert.are.equal("dead", deadCast.reason)

    assert.is_not_nil(victim.deathSnapshot)
    assert.is_near(deathTime, victim.deathSnapshot.deathTime, 1e-9)
    assert.are.equal("Teleport", victim.deathSnapshot.heldItem)
    assert.are.equal(1, victim.deathSnapshot.runStats.lv)
    assert.are.equal(1, victim.deathSnapshot.runStats.cnt)
    assert.are.equal(1, victim.deathSnapshot.runStats.move)
    assert.are_not.equal(victim.runStats, victim.deathSnapshot.runStats)

    frameCb()
    assert.is_false(createdHeld[1].visible)
    local lastVictimFresnel = nil
    for _, call in ipairs(fresnelCalls) do
      if call.userId == "victim" then
        lastVictimFresnel = call.mode
      end
    end
    assert.are.equal("none", lastVictimFresnel)

    local rs = hud:get_respawn_state()
    assert.is_not_nil(rs)
    assert.is_true(rs.visible)
    assert.are.equal("Dead", rs.state)
    assert.is_near(8.0, rs.respawnRemain, 1e-6)
    assert.is_near(8.0, rs.respawnTotal, 1e-6)
    assert.are.equal(8, rs.displaySeconds)
    assert.is_true(#respawnUiEvents >= 1)

    host:tick_frames(rt, 90, 1 / 30)
    frameCb()
    rs = hud:get_respawn_state()
    assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
    assert.is_true(rs.visible)
    assert.is_near(5.0, rs.respawnRemain, 0.05)
    assert.are.equal(5, rs.displaySeconds)
  end)
end)

describe("blade100 auto respawn loop, perm preservation, safe spawn & session escalation (R-041, R-050, R-051)", function()
  it("8s 倒计时归零自动复活：清零 runStats/heldItem、保留 permStats、防贴脸空降、满血满刀 + 5s 无敌，且次次死亡按 8->10s 递增", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 602,
      perm_storage = {
        hero = {
          permStats = { lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 1 },
          permRespawnCharmCount = 0,
        },
      },
    })
    local rt = Runtime.new(host)

    local tips = {}
    local hud = HudController.new({
      localUserId = "hero",
      show_tips = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })
    local origSendUi = host.send_ui
    host.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "hero" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.broadcast_fx
    host.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")

    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    local charH = host:get_character("hero")

    assert.are.equal(2, hero.stats.bladeLevel)
    assert.are.equal(20, hero.stats.bladeMaxDur)
    assert.are.equal(200, hero.stats.maxHealth)
    assert.are.equal(200, hero.health)

    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.WALK_SPEED, host.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.POTION)
    assert.are.equal(4, hero.stats.bladeLevel)
    assert.are.equal(3, hero.stats.bladeCount)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    assert.are.equal(0, hero.respawnCount)
    assert.is_true(hud:get_respawn_state().visible)

    host:set_player_position("killer", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 239, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    assert.is_true(hud:get_respawn_state().visible)

    local randSeq = {
      rand_for_coord(2), rand_for_coord(0),
      rand_for_coord(-4), rand_for_coord(0),
      rand_for_coord(10), rand_for_coord(0),
      rand_for_coord(50), rand_for_coord(0),
      rand_for_coord(8), rand_for_coord(0),
      rand_for_coord(-12), rand_for_coord(0),
      rand_for_coord(3), rand_for_coord(0),
      rand_for_coord(7), rand_for_coord(0),
      rand_for_coord(-9), rand_for_coord(0),
      rand_for_coord(11), rand_for_coord(0),
    }
    host:set_rand_seq(randSeq)

    host:tick_frames(rt, 1, 1 / 30)
    local respawnNow = host.now()

    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.same({ lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 1 }, hero.permStats)
    assert.are.equal(2, hero.stats.bladeLevel)
    assert.are.equal(20, hero.stats.bladeMaxDur)
    assert.are.equal(2, hero.stats.bladeCount)
    assert.are.equal(200, hero.stats.maxHealth)
    assert.are.equal(200, hero.health)
    assert.same({ 20, 20 }, hero.blades)
    assert.are.equal(0.0, hero.reforgeEnd)

    local hx, _, hz = host.get_player_position("hero")
    local kx, _, kz = host.get_player_position("killer")
    assert.is_true(Geometry.xz_distance(hx, hz, kx, kz) >= Config.SPAWN_SAFE_MIN_DIST - 1e-6)
    assert.are.equal("Alive", charH.attrs.B_State)
    assert.are.equal(3, charH.attrs.B_Mask)
    assert.are.equal("", charH.attrs.B_HeldItem)
    assert.is_near(respawnNow + 5.0, charH.attrs.B_InvulnerableEnd, 1e-6)
    assert.is_true(charH.visible)
    assert.are.equal("shield", charH.fresnel.mode)
    assert.is_true(charH.controller.states.Jumping)
    assert.is_near(6.0, charH.controller.walkSpeed, 1e-9)

    assert.is_false(hud:get_respawn_state().visible)
    assert.are.equal("Alive", hud:get_hud_state().state)
    assert.are.equal(200, hud:get_hud_state().health)
    assert.are.equal(1, hud:get_hud_state().respawnCount)
    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawRespawnFx = false
    for _, ev in ipairs(lastBatch) do
      if ev.type == "player_respawn" and ev.userId == "hero" then
        sawRespawnFx = true
        assert.are.equal(Config.RESPAWN_MODE.AUTO, ev.mode)
        assert.are.equal(1, ev.respawnCount)
      end
    end
    assert.is_true(sawRespawnFx)
    local sawRespawnTip = false
    for _, t in ipairs(tips) do
      if string.find(t.msg, "免费复活", 1, true) then
        sawRespawnTip = true
      end
    end
    assert.is_true(sawRespawnTip)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    assert.is_near(10.0, hud:get_respawn_state().respawnRemain, 1e-6)

    host:tick_frames(rt, 299, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(2, hero.respawnCount)
  end)
end)

describe("blade100 dead disconnect cleanup & session reset (R-050, R-053)", function()
  it("Dead 状态掉线或离房彻底清理倒计时、快照与宿主角色，不影响其他玩家；重新进房重置复活次数为 0", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 603 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("leaver", "L")
    rt:on_player_join("stayer", "S")

    local killer = rt:get_player("killer")
    local leaver = rt:get_player("leaver")
    local stayer = rt:get_player("stayer")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    Stats.apply_upgrade(leaver, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_held_item(leaver, Config.HELD_ITEM.TELEPORT)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(1, leaver.respawnCount)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    assert.are.equal(Config.PLAYER_STATE.DEAD, leaver.state)
    assert.is_near(10.0, leaver.respawnRemain, 1e-6)
    kill_by_pvp(host, rt, "killer", "stayer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, stayer.state)
    assert.is_near(8.0, stayer.respawnRemain, 1e-6)

    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("leaver")

    assert.is_nil(rt:get_player("leaver"))
    assert.is_nil(host:get_character("leaver"))
    assert.are.equal(2, rt:get_player_count())
    assert.are.equal(0.0, leaver.respawnRemain)
    assert.is_nil(leaver.deathSnapshot)

    local fxBefore = #host:get_fx_batches()
    host:tick_frames(rt, 180, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, stayer.state)
    assert.are.equal(1, stayer.respawnCount)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, killer.state)

    for i = fxBefore + 1, #host:get_fx_batches() do
      for _, ev in ipairs(host:get_fx_batches()[i]) do
        if ev.type == "player_respawn" then
          assert.are_not.equal("leaver", ev.userId)
        end
      end
    end

    host:tick_frames(rt, 150, 1 / 30)
    rt:on_player_join("leaver", "L")
    local leaverRejoined = rt:get_player("leaver")
    assert.are.equal(0, leaverRejoined.respawnCount)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    assert.are.equal(Config.PLAYER_STATE.DEAD, leaverRejoined.state)
    assert.is_near(8.0, leaverRejoined.respawnRemain, 1e-6)
  end)
end)

describe("blade100 #7/#8 reservation, 60s cap & SeHost respawn loop wiring", function()
  local SeHost = require("server.app.api").SeHost

  it("连续 26 次复活达 60s 等待上限并完整步进复活；AutoRespawn 后保留 deathSnapshot 供 #7 补恢复，KeepRespawn 路径保留 runStats 与 heldItem", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 604,
      perm_storage = {
        hero = {
          permStats = { lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 0,
        },
      },
    })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    for i = 1, 26 do
      kill_by_pvp(host, rt, "killer", "hero")
      local expectedWait = math.min(60.0, 8.0 + (i - 1) * 2.0)
      assert.is_near(expectedWait, hero.respawnRemain, 1e-6)
      if i < 26 then
        local res = rt:respawn_player("hero", Config.RESPAWN_MODE.AUTO, host.now())
        assert.is_true(res.respawned)
      end
    end

    assert.is_near(58.0, hero.respawnRemain, 1e-6)
    rt:respawn_player("hero", Config.RESPAWN_MODE.AUTO, host.now())
    assert.are.equal(26, hero.respawnCount)

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.SNOWBALL)

    hero.blades = { 0, 0, 0, 0 }
    kill_by_pvp(host, rt, "killer", "hero")
    assert.is_near(60.0, hero.respawnRemain, 1e-6)
    assert.is_near(60.0, hero.respawnTotal, 1e-6)

    host:tick_frames(rt, 1799, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(27, hero.respawnCount)

    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.is_not_nil(hero.deathSnapshot)
    assert.is_near(host.now(), hero.deathSnapshot.autoRespawnAt, 1e-6)
    assert.are.equal(Config.RESPAWN_MODE.AUTO, hero.deathSnapshot.respawnMode)
    assert.are.equal(1, hero.deathSnapshot.runStats.lv)
    assert.are.equal(1, hero.deathSnapshot.runStats.hp)
    assert.are.equal("Snowball", hero.deathSnapshot.heldItem)

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.FLASHBANG)
    kill_by_pvp(host, rt, "killer", "hero")

    local keepRes = rt:respawn_player("hero", Config.RESPAWN_MODE.KEEP, host.now())
    assert.is_true(keepRes.respawned)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(3, hero.stats.bladeLevel)
    assert.are.equal(3, hero.stats.bladeCount)
    assert.are.equal(200, hero.stats.maxHealth)
    assert.are.equal(200, hero.health)
    assert.same({ 30, 30, 30 }, hero.blades)
    assert.are.equal("Flashbang", hero.heldItem)
    assert.is_near(host.now() + 5.0, hero.invulnerableEnd, 1e-6)
  end)

  it("SeHost 全链路驱动死亡、复活倒计时下发、8s 后自动复活与角色显隐/属性恢复", function()
    local function make_signal()
      local handlers = {}
      return {
        Connect = function(_, fn) handlers[#handlers + 1] = fn end,
        Fire = function(_, ...)
          for _, fn in ipairs(handlers) do fn(...) end
        end,
      }
    end

    local serverTime = 0.0
    local playerAdded = make_signal()
    local playerRemoving = make_signal()
    local heartbeat = make_signal()
    local playerById = {}
    local remoteEvents = {}

    local env = {
      Enums = {
        ControllerStateType = { EggyLiftStart = 1, Climbing = 2, EggyRush = 3, EggyRoll = 4, Jumping = 5 },
        RaycastFilterType = { Exclude = 0 },
        BodyType = { Static = 1 },
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function(name)
          if not remoteEvents[name] then
            local sentClient = {}
            remoteEvents[name] = {
              sentClient = sentClient,
              OnServerEvent = make_signal(),
              FireAllClients = function() end,
              FireClient = function(_, player, args)
                sentClient[#sentClient + 1] = { userId = player.UserId, args = args }
              end,
            }
          end
          return remoteEvents[name]
        end,
      },
    }
    local services = {
      World = {
        GetServerTime = function() return serverTime end,
        CreateUnit = function(_, unitType, values)
          return { unitType = unitType, props = values, SetAttribute = function() end, Destroy = function() end }
        end,
      },
      Players = {
        PlayerAdded = playerAdded,
        PlayerRemoving = playerRemoving,
        GetPlayers = function()
          local list = {}
          for _, p in pairs(playerById) do list[#list + 1] = p end
          return list
        end,
        GetPlayerByUserId = function(_, uid) return playerById[uid] end,
      },
      RunService = { Heartbeat = heartbeat },
      PhysicsService = { Raycast = function() return nil end },
    }
    env.game = {
      GetService = function(_, name) return services[name] end,
      BindToClose = function() end,
    }

    local function add_se_player(uid)
      local char = {
        pos = { x = 0, y = 2, z = 0 },
        yaw = 0,
        attrs = {},
        Visible = true,
        fresnelIntensity = 0,
        Controller = {
          Health = 0,
          MaxHealth = 0,
          WalkSpeed = 0,
          SetStateEnabled = function() end,
        },
        GetPosition = function(self) return self.pos end,
        GetYaw = function(self) return self.yaw end,
        SetPosition = function(self, v) self.pos = v end,
        SetAttribute = function(self, k, v) self.attrs[k] = v end,
        EnableFresnelEffect = function(self, _, _, intensity) self.fresnelIntensity = intensity end,
        Destroy = function() end,
      }
      local p = {
        UserId = uid,
        Character = char,
        CharacterAdded = make_signal(),
        LoseClient = make_signal(),
        GetName = function() return uid end,
      }
      playerById[uid] = p
      playerAdded:Fire(p)
      p.CharacterAdded:Fire(char)
      return p, char
    end

    local started = SeHost.start(env)
    local _, charK = add_se_player("uK")
    local _, charV = add_se_player("uV")
    local pK = started.runtime:get_player("uK")
    local pV = started.runtime:get_player("uV")
    for _ = 1, 9 do
      Stats.apply_upgrade(pK, Config.UPGRADE_TYPE.BLADE_LEVEL, serverTime)
    end

    for _ = 1, 155 do
      charK.pos = { x = -120, y = 2, z = 0 }
      charV.pos = { x = 120, y = 2, z = 0 }
      serverTime = serverTime + 1 / 30
      heartbeat:Fire(1 / 30)
    end
    local ang = Geometry.base_angle(pK.anchor, serverTime + 1 / 60)
    charK.pos = { x = 0, y = 2, z = 30 }
    charV.pos = { x = 2.0 * math.cos(ang), y = 2, z = 30 + 2.0 * math.sin(ang) }
    serverTime = serverTime + 1 / 30
    heartbeat:Fire(1 / 30)

    assert.are.equal("Dead", charV.attrs.B_State)
    assert.are.equal(0, charV.attrs.B_Mask)
    assert.is_false(charV.Visible)
    assert.are.equal(0, charV.fresnelIntensity)

    charK.pos = { x = -120, y = 2, z = 0 }
    for _ = 1, 240 do
      serverTime = serverTime + 1 / 30
      heartbeat:Fire(1 / 30)
    end

    assert.are.equal(Config.PLAYER_STATE.ALIVE, pV.state)
    assert.are.equal("Alive", charV.attrs.B_State)
    assert.are.equal(3, charV.attrs.B_Mask)
    assert.is_true(charV.Visible)
    assert.are.equal(100, charV.Controller.Health)
    assert.is_true(charV.fresnelIntensity > 0)
    assert.is_near(serverTime + 5.0, charV.attrs.B_InvulnerableEnd, 1e-6)

    local stateMsgs = remoteEvents[Config.EVENTS.STATE].sentClient
    local sawOpen, sawClose = false, false
    for _, msg in ipairs(stateMsgs) do
      if msg.userId == "uV" and msg.args.kind == "respawn_state" then
        if msg.args.visible then
          sawOpen = true
        else
          sawClose = true
        end
      end
    end
    assert.is_true(sawOpen and sawClose)
  end)
end)
