local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local HudController = require("client.hud.api").HudController
local ClientInit = require("client.app.api").Bootstrap

local function rand_for_coord(val)
  local safe = Config.SAFE_HALF_EXTENT
  return (val + safe) / (safe * 2.0)
end

local function kill_by_pvp(host, rt, killerId, victimId, parkOthers)
  CombatTestHelpers.skip_tutorial(rt, killerId)
  CombatTestHelpers.skip_tutorial(rt, victimId)
  if parkOthers then
    for _, uid in ipairs(parkOthers) do
      host:set_player_position(uid, -180.0, 2.0, -180.0)
    end
  end
  return CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId)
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
  it("生命归零转入阵亡状态：隐藏刀阵、清除增益控制、保存阵亡快照、启动 8s 倒计时并驱动客户端实时展示", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 601 })
    local rt = Runtime.new(host.ports)

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

    local cHost = MemoryWorldFxAdapter.new({
      local_user_id = "victim",
      get_server_time = function() return host.ports.clock.now() end,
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
    })
    local createdBlades = cHost:get_blade_units()
    local createdHeld = cHost:get_held_units()
    local fresnelCalls = cHost:get_fresnel_calls()

    local frameCb = nil
    local renderer = ClientInit.start({
      clientHost = cHost,
      disableCoreGui = function() end,
      bindFrameUpdate = function(fn) frameCb = fn end,
      bindRemoteEvents = function() end,
      bindUseItem = function() end,
    })
    local hud = renderer.hud

    local origSendUi = host.ports.net.send_ui
    host.ports.net.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "victim" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.ports.net.broadcast_fx
    host.ports.net.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("victim", "V")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "victim")

    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)
    CombatTestHelpers.gm_upgrade(rt, "victim", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "victim", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "victim", "move", 1)
    CombatTestHelpers.gm_give_item(rt, "victim", Config.HELD_ITEM.TELEPORT)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:set_player_position("victim", 160.0, 2.0, -160.0)
    host:tick_frames(rt, 155, 1 / 30)
    CombatTestHelpers.gm_give_item(rt, "killer", Config.HELD_ITEM.SNOWBALL)
    host:set_player_position("killer", 150.0, 2.0, -160.0)
    rt:on_intent("killer", { kind = "UseHeldItem" })
    assert.is_true(host:get_character("victim").attrs.B_SlowEnd > host.ports.clock.now())

    frameCb()
    local anyBladeVisibleBefore = false
    for _, u in ipairs(createdBlades) do
      if u.visible then anyBladeVisibleBefore = true end
    end
    assert.is_true(anyBladeVisibleBefore)
    assert.is_true(createdHeld[1].visible)

    kill_by_pvp(host, rt, "killer", "victim")
    local deathTime = host.ports.clock.now()
    local charV = host:get_character("victim")
    local victimDead = rt:get_player_snapshot("victim")

    assert.are.equal(Config.PLAYER_STATE.DEAD, victimDead.state)
    assert.are.equal("Dead", charV.attrs.B_State)
    assert.are.equal(0, charV.attrs.B_Mask)
    assert.are.equal(0.0, charV.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, charV.attrs.B_ProtectedEnd)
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

    assert.is_not_nil(victimDead.deathSnapshot)
    assert.is_near(deathTime, victimDead.deathSnapshot.deathTime, 1e-9)
    assert.are.equal("Teleport", victimDead.deathSnapshot.heldItem)
    assert.are.equal(1, victimDead.deathSnapshot.runStats.lv)
    assert.are.equal(1, victimDead.deathSnapshot.runStats.cnt)
    assert.are.equal(1, victimDead.deathSnapshot.runStats.move)
    assert.are_not.equal(victimDead.runStats, victimDead.deathSnapshot.runStats)

    frameCb()
    assert.is_false(createdHeld[1].visible)
    local lastVictimFresnel = nil
    for _, call in ipairs(fresnelCalls) do
      if call.userId == "victim" then
        lastVictimFresnel = call.mode
      end
    end
    assert.are.equal("none", lastVictimFresnel)

    local rs = hud.signals.respawnState:now()
    assert.is_not_nil(rs)
    assert.is_true(rs.visible)
    assert.are.equal("Dead", rs.state)
    assert.is_near(8.0, rs.respawnRemain, 1e-6)
    assert.is_near(8.0, rs.respawnTotal, 1e-6)
    assert.are.equal(8, rs.displaySeconds)

    host:tick_frames(rt, 90, 1 / 30)
    frameCb()
    rs = hud.signals.respawnState:now()
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("victim").state)
    assert.is_true(rs.visible)
    assert.is_near(5.0, rs.respawnRemain, 0.05)
    assert.are.equal(5, rs.displaySeconds)
  end)
end)

describe("blade100 auto respawn loop, perm preservation, safe spawn & session escalation (R-041, R-050, R-051)", function()
  it("8s 倒计时归零免费复活：清零 runStats/heldItem、保留 permStats、防贴脸空降、满血满刀 + 5s 保护，且次次阵亡按 8->10s 递增", function()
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
    local rt = Runtime.new(host.ports)

    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local tips = {}
    local hud = HudController.new({
      localUserId = "hero",
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(tips),
    })
    local origSendUi = host.ports.net.send_ui
    host.ports.net.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "hero" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.ports.net.broadcast_fx
    host.ports.net.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")

    local heroInit = rt:get_player_snapshot("hero")
    local charH = host:get_character("hero")

    assert.are.equal(1, heroInit.stats.bladeLevel)
    assert.are.equal(20, heroInit.stats.bladeMaxDur)
    assert.are.equal(600, heroInit.stats.maxHealth)
    assert.are.equal(600, heroInit.health)

    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "len", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "move", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.POTION)
    local heroUp = rt:get_player_snapshot("hero")
    assert.are.equal(3, heroUp.stats.bladeLevel)
    assert.are.equal(3, heroUp.stats.bladeCount)

    kill_by_pvp(host, rt, "killer", "hero")
    local heroDead = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, heroDead.state)
    assert.are.equal(0, heroDead.respawnCount)
    assert.is_true(hud.signals.respawnState:now().visible)

    host:set_player_position("killer", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 239, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    assert.is_true(hud.signals.respawnState:now().visible)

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
    local respawnNow = host.ports.clock.now()
    local heroRevived = rt:get_player_snapshot("hero")

    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroRevived.state)
    assert.are.equal(1, heroRevived.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, heroRevived.runStats)
    assert.are.equal("", heroRevived.heldItem)
    assert.same({ lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 1 }, heroRevived.permStats)
    assert.are.equal(1, heroRevived.stats.bladeLevel)
    assert.are.equal(20, heroRevived.stats.bladeMaxDur)
    assert.are.equal(2, heroRevived.stats.bladeCount)
    assert.are.equal(600, heroRevived.stats.maxHealth)
    assert.are.equal(600, heroRevived.health)
    assert.same({ 20, 20 }, heroRevived.blades)
    assert.are.equal(0.0, heroRevived.reforgeEnd)

    local hx, _, hz = host.ports.world.get_player_position("hero")
    local kx, _, kz = host.ports.world.get_player_position("killer")
    assert.is_true(Geometry.xz_distance(hx, hz, kx, kz) >= Config.SPAWN_SAFE_MIN_DIST - 1e-6)
    assert.are.equal("Alive", charH.attrs.B_State)
    assert.are.equal(3, charH.attrs.B_Mask)
    assert.are.equal("", charH.attrs.B_HeldItem)
    assert.is_near(respawnNow + 5.0, charH.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charH.attrs.B_InvulnerableEnd)
    assert.is_true(charH.visible)
    assert.are.equal("protected", charH.fresnel.mode)
    assert.is_true(charH.controller.states.Jumping)
    assert.is_near(6.0, charH.controller.walkSpeed, 1e-9)

    local respawnedRs = hud.signals.respawnState:now()
    local respawnedHud = hud.signals.hudStats:now()
    assert.is_false(respawnedRs.visible)
    assert.are.equal("Alive", respawnedHud.state)
    assert.are.equal(600, respawnedHud.health)
    assert.are.equal(1, respawnedHud.respawnCount)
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
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    assert.is_near(10.0, hud.signals.respawnState:now().respawnRemain, 1e-6)

    host:tick_frames(rt, 299, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    host:tick_frames(rt, 1, 1 / 30)
    local heroRevived2 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroRevived2.state)
    assert.are.equal(2, heroRevived2.respawnCount)
  end)
end)

describe("blade100 dead disconnect cleanup & session reset (R-050, R-053)", function()
  it("Dead 状态掉线或离房彻底清理倒计时、快照与宿主 Character，不影响其他玩家；重新进房重置复活次数为 0", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 603 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("leaver", "L")
    rt:on_player_join("stayer", "S")

    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)
    CombatTestHelpers.gm_upgrade(rt, "leaver", "lv", 1)
    CombatTestHelpers.gm_give_item(rt, "leaver", Config.HELD_ITEM.TELEPORT)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(1, rt:get_player_snapshot("leaver").respawnCount)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    local leaverDead = rt:get_player_snapshot("leaver")
    assert.are.equal(Config.PLAYER_STATE.DEAD, leaverDead.state)
    assert.is_near(10.0, leaverDead.respawnRemain, 1e-6)
    kill_by_pvp(host, rt, "killer", "stayer")
    local stayerDead = rt:get_player_snapshot("stayer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, stayerDead.state)
    assert.is_near(8.0, stayerDead.respawnRemain, 1e-6)

    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("leaver")

    assert.is_nil(rt:get_player_snapshot("leaver"))
    assert.is_nil(host:get_character("leaver"))
    assert.are.equal(2, rt:get_room_snapshot().counts.players)

    local fxBefore = #host:get_fx_batches()
    host:tick_frames(rt, 180, 1 / 30)
    local stayerAlive = rt:get_player_snapshot("stayer")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, stayerAlive.state)
    assert.are.equal(1, stayerAlive.respawnCount)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("killer").state)

    for i = fxBefore + 1, #host:get_fx_batches() do
      for _, ev in ipairs(host:get_fx_batches()[i]) do
        if ev.type == "player_respawn" then
          assert.are_not.equal("leaver", ev.userId)
        end
      end
    end

    host:tick_frames(rt, 150, 1 / 30)
    rt:on_player_join("leaver", "L")
    local leaverRejoined = rt:get_player_snapshot("leaver")
    assert.are.equal(0, leaverRejoined.respawnCount)
    assert.are.equal(0.0, leaverRejoined.respawnRemain)
    assert.is_nil(leaverRejoined.deathSnapshot)

    kill_by_pvp(host, rt, "killer", "leaver", { "stayer" })
    local leaverReDead = rt:get_player_snapshot("leaver")
    assert.are.equal(Config.PLAYER_STATE.DEAD, leaverReDead.state)
    assert.is_near(8.0, leaverReDead.respawnRemain, 1e-6)
  end)
end)

describe("blade100 #7/#8 reservation, 60s cap & Host respawn loop wiring", function()
  local HostTestEnv = require("tests.support.host_test_env")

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
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    for i = 1, 26 do
      kill_by_pvp(host, rt, "killer", "hero")
      local expectedWait = math.min(60.0, 8.0 + (i - 1) * 2.0)
      assert.is_near(expectedWait, rt:get_player_snapshot("hero").respawnRemain, 1e-6)
      if i < 26 then
        local res = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_cap_" .. tostring(i))
        assert.is_true(res.ok)
      end
    end

    assert.is_near(58.0, rt:get_player_snapshot("hero").respawnRemain, 1e-6)
    assert.is_true(CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_cap_26").ok)
    assert.are.equal(26, rt:get_player_snapshot("hero").respawnCount)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.SNOWBALL)
    CombatTestHelpers.gm_break_all_blades(rt, "hero")

    kill_by_pvp(host, rt, "killer", "hero")
    local heroCapDead = rt:get_player_snapshot("hero")
    assert.is_near(60.0, heroCapDead.respawnRemain, 1e-6)
    assert.is_near(60.0, heroCapDead.respawnTotal, 1e-6)

    host:tick_frames(rt, 1799, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    host:tick_frames(rt, 1, 1 / 30)
    local heroAuto = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroAuto.state)
    assert.are.equal(27, heroAuto.respawnCount)

    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, heroAuto.runStats)
    assert.are.equal("", heroAuto.heldItem)
    assert.is_not_nil(heroAuto.deathSnapshot)
    assert.is_near(host.ports.clock.now(), heroAuto.deathSnapshot.autoRespawnAt, 1e-6)
    assert.are.equal(Config.RESPAWN_MODE.AUTO, heroAuto.deathSnapshot.respawnMode)
    assert.are.equal(1, heroAuto.deathSnapshot.runStats.lv)
    assert.are.equal(1, heroAuto.deathSnapshot.runStats.hp)
    assert.are.equal("Snowball", heroAuto.deathSnapshot.heldItem)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.FLASHBANG)
    kill_by_pvp(host, rt, "killer", "hero")

    local keepRes = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_final")
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    local heroKeep = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroKeep.state)
    assert.are.equal(2, heroKeep.stats.bladeLevel)
    assert.are.equal(3, heroKeep.stats.bladeCount)
    assert.are.equal(600, heroKeep.stats.maxHealth)
    assert.are.equal(600, heroKeep.health)
    assert.same({ 30, 30, 30 }, heroKeep.blades)
    assert.are.equal("Flashbang", heroKeep.heldItem)
    assert.is_near(host.ports.clock.now() + 5.0, heroKeep.protectedEnd, 1e-6)
    assert.are.equal(0.0, heroKeep.invulnerableEnd)
  end)

  it("Host 全链路驱动阵亡、复活倒计时下发、8s 后免费复活与 Character 显隐/属性恢复", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()
    local _, charK = driver.add_player("uK", "uK")
    local _, charV = driver.add_player("uV", "uV")
    CombatTestHelpers.skip_tutorial(started.runtime, "uK")
    CombatTestHelpers.skip_tutorial(started.runtime, "uV")
    CombatTestHelpers.gm_upgrade(started.runtime, "uK", "lv", 19)
    CombatTestHelpers.gm_break_all_blades(started.runtime, "uV")

    for _ = 1, 155 do
      charK.pos = { x = -120, y = 2, z = 0 }
      charV.pos = { x = 120, y = 2, z = 0 }
      driver.tick(1 / 30)
    end
    for _ = 1, 5 do
      if started.runtime:get_player_snapshot("uV").state == Config.PLAYER_STATE.DEAD then
        break
      end
      local anchorK = CombatTestHelpers.get_anchor_from_attrs(charK.attrs)
      local ang = Geometry.base_angle(anchorK, driver.now() + 1 / 60)
      charK.pos = { x = 0, y = 2, z = 30 }
      charV.pos = { x = 2.0 * math.cos(ang), y = 2, z = 30 + 2.0 * math.sin(ang) }
      driver.tick(1 / 30)
      if started.runtime:get_player_snapshot("uV").state == Config.PLAYER_STATE.ALIVE then
        charV.pos = { x = 120, y = 2, z = 0 }
        for _ = 1, 8 do
          driver.tick(1 / 30)
        end
      end
    end

    assert.are.equal("Dead", charV.attrs.B_State)
    assert.are.equal(0, charV.attrs.B_Mask)
    assert.is_false(charV.Visible)
    assert.is_false(charV.Controller.stateEnabled.Dead)
    assert.is_true(charV.Controller.Health >= 1)
    assert.is_false(charV.collisionGroups.Character)
    assert.is_false(charV.collisionGroups.Creature)
    assert.is_true(charV.collisionGroups.StaticBody)
    assert.are.equal(0, charV.fresnelIntensity)

    charK.pos = { x = -120, y = 2, z = 0 }
    for _ = 1, 240 do
      driver.tick(1 / 30)
    end

    assert.are.equal(Config.PLAYER_STATE.ALIVE, started.runtime:get_player_snapshot("uV").state)
    assert.are.equal("Alive", charV.attrs.B_State)
    assert.are.equal(3, charV.attrs.B_Mask)
    assert.is_true(charV.Visible)
    assert.is_false(charV.Controller.stateEnabled.Dead)
    assert.is_true(charV.collisionGroups.Character)
    assert.is_true(charV.collisionGroups.Creature)
    assert.are.equal(Config.BASE_MAX_HEALTH, charV.Controller.Health)
    assert.is_true(charV.fresnelIntensity > 0)
    assert.is_near(driver.now() + 5.0, charV.attrs.B_ProtectedEnd, 1e-6)
    assert.are.equal(0.0, charV.attrs.B_InvulnerableEnd)

    local stateMsgs = driver.get_remote_event(Config.EVENTS.STATE).sentClient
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
