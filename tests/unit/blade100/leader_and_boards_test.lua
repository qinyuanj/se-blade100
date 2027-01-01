local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local respawnTxSeq = 0
local function respawn_via_coin(rt, userId)
  respawnTxSeq = respawnTxSeq + 1
  local res = CombatTestHelpers.purchase_respawn(rt,
    userId,
    Config.GOODS_ID.COIN_RESPAWN,
    1,
    "tx_leader_coin_" .. tostring(respawnTxSeq)
  )
  assert.is_true(res.ok)
  return res
end

local function kill_by_pvp(host, rt, killerId, victimId, parkOthers, opts)
  opts = opts or {}
  CombatTestHelpers.skip_tutorial(rt, killerId)
  CombatTestHelpers.skip_tutorial(rt, victimId)
  local killerSnap = rt:get_player_snapshot(killerId)
  local victimSnap = rt:get_player_snapshot(victimId)
  assert.is_not_nil(killerSnap)
  assert.is_not_nil(victimSnap)

  if parkOthers then
    CombatTestHelpers.park_players_grid(host, parkOthers)
  end

  if not opts.skipWeaken then
    if victimSnap.isProtected or victimSnap.isInvulnerable then
      CombatTestHelpers.wait_immunity_end(host, rt, { victimId })
    end
    if not victimSnap.isBot and not victimSnap.isDummy then
      CombatTestHelpers.gm_break_all_blades(rt, victimId)
    end
    local targetHp = math.min(victimSnap.health, killerSnap.stats.bladeMaxDur)
    CombatTestHelpers.damage_player_to(host, rt, victimId, targetHp)
  end

  return CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId, {
    x = 0.0,
    z = 30.0,
  })
end

describe("blade100 leader selection & no-nerf contract (R-029b)", function()
  it("房间击杀 >= 1 的第 1 名成为榜首，同分按先达成时间升序，离房或被反超时即时转移且属性不削弱", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 801 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    rt:on_player_join("p3", "Carol")

    assert.is_nil(rt:get_room_snapshot().leaderUserId)
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)
    assert.is_false(host:get_character("p3").attrs.B_IsLeader)

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    local char1 = host:get_character("p1")
    local p1 = rt:get_player_snapshot("p1")
    assert.is_true(char1.attrs.B_IsLeader)
    assert.are.equal("leader", char1.fresnel.mode)
    assert.are.equal(6.0, p1.stats.walkSpeed)
    assert.are.equal(Config.BASE_MAX_HEALTH, p1.stats.maxHealth)
    assert.are.equal(10, p1.stats.bladeMaxDur)
    assert.are.equal(2, p1.stats.bladeCount)

    respawn_via_coin(rt, "p3")
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal(1, rt:get_player_snapshot("p1").killCount)
    assert.are.equal(1, rt:get_player_snapshot("p2").killCount)
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)

    respawn_via_coin(rt, "p3")
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p2", rt:get_room_snapshot().leaderUserId)
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("none", host:get_character("p1").fresnel.mode)
    assert.is_true(host:get_character("p2").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p2").fresnel.mode)

    rt:on_player_leave("p2")
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p1").fresnel.mode)

    rt:on_player_leave("p1")
    assert.is_nil(rt:get_room_snapshot().leaderUserId)
  end)
end)

describe("blade100 leader fresnel & edge direction arrow (R-029b)", function()
  local ClientInit = require("client.app.api").Bootstrap

  it("边缘方向箭在距离 >= 25.0m 显示且 < 25.0m 自动淡出，榜首本人及 Dead 状态不显示", function()
    local localPos = { x = 0.0, y = 2.0, z = 0.0 }
    local arrowFar = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 30.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      { localUserId = "p2", viewportWidth = 1280, viewportHeight = 720, margin = 40 }
    )
    assert.is_true(arrowFar.visible)
    assert.is_near(1.0, arrowFar.alpha, 1e-6)
    assert.is_near(30.0, arrowFar.distance, 1e-6)
    assert.is_near(1.0, arrowFar.dirX, 1e-6)
    assert.is_near(0.0, arrowFar.dirZ, 1e-6)
    assert.is_true(arrowFar.edgeX > 640)

    local arrowThreshold = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 25.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      { localUserId = "p2" }
    )
    assert.is_true(arrowThreshold.visible)

    local arrowFade = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 24.99, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      { localUserId = "p2" }
    )
    assert.is_false(arrowFade.visible)
    assert.is_near(0.0, arrowFade.alpha, 1e-6)

    local arrowSelf = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 40.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      { localUserId = "leader1" }
    )
    assert.is_false(arrowSelf.visible)

    local arrowDead = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 40.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.DEAD },
      { localUserId = "p2" }
    )
    assert.is_false(arrowDead.visible)

    local arrowBehind = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 40.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      {
        localUserId = "p2",
        viewportWidth = 1280,
        viewportHeight = 720,
        margin = 40,
        screenPoint = { x = 900, y = 360, z = -10.0 },
      }
    )
    assert.is_true(arrowBehind.visible)
    assert.is_true(arrowBehind.edgeX < 640)
  end)

  it("端到端客户端渲染：榜首亮红光，其余玩家远距(>60m AOI外亦可)显示边缘方向箭，走近<25m淡出", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 802 })
    local rt = Runtime.new(host.ports)

    local arrowsP1 = {}
    local arrowsP2 = {}
    local fresnelP2Calls = {}

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

    local function make_client_for(uid, arrowSink, fresnelSink)
      local cHost = MemoryWorldFxAdapter.new({
        local_user_id = uid,
        get_server_time = function() return host.ports.clock.now() end,
        get_local_position = function()
          local ch = host:get_character(uid)
          return ch and ch.x or 0, ch and ch.y or 2, ch and ch.z or 0
        end,
        get_player_render_inputs = function()
          local list = {}
          for _, otherId in ipairs({ "p1", "p2", "p3" }) do
            local ch = host:get_character(otherId)
            if ch then
              list[#list + 1] = {
                userId = otherId,
                x = ch.x,
                y = ch.y,
                z = ch.z,
                attrs = ch.attrs,
              }
            end
          end
          return list
        end,
      })
      if fresnelSink then
        local origApply = cHost.visuals.apply_fresnel
        cHost.visuals.apply_fresnel = function(targetUid, mode)
          origApply(targetUid, mode)
          fresnelSink[#fresnelSink + 1] = { userId = targetUid, mode = mode }
        end
      end
      local LeaderTracker = require("client.world_fx.api").LeaderTracker
      local tracker = LeaderTracker.new(cHost)
      local frameCb
      local renderer = ClientInit.start({
        clientHost = cHost,
        disableCoreGui = function() end,
        bindFrameUpdate = function(fn) frameCb = fn end,
        bindRemoteEvents = function() end,
        bindUseItem = function() end,
      })
      local function step_client()
        frameCb()
        local snapshots, lx, ly, lz = renderer:on_frame()
        arrowSink[#arrowSink + 1] = tracker:compute(renderer.hud.signals.leaderState:now(), snapshots, nil, lx, ly, lz)
      end
      return renderer, step_client
    end

    local renderer1, frame1 = make_client_for("p1", arrowsP1)
    local renderer2, frame2 = make_client_for("p2", arrowsP2, fresnelP2Calls)

    local origBroadcastUi = host.ports.net.broadcast_ui
    host.ports.net.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      renderer1.hud:on_state_message(payload)
      renderer2.hud:on_state_message(payload)
    end
    local origSendUi = host.ports.net.send_ui
    host.ports.net.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "p1" then renderer1.hud:on_state_message(payload) end
      if uid == "p2" then renderer2.hud:on_state_message(payload) end
    end

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    rt:on_player_join("p3", "Carol")

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    host:set_player_position("p1", 100.0, 2.0, 0.0)
    host:set_player_position("p2", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)

    frame1()
    frame2()
    assert.is_false(arrowsP1[#arrowsP1].visible)
    assert.is_true(arrowsP2[#arrowsP2].visible)
    assert.is_near(100.0, arrowsP2[#arrowsP2].distance, 1e-6)
    assert.is_near(1.0, arrowsP2[#arrowsP2].dirX, 1e-6)

    host:set_player_position("p1", 40.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    frame2()
    assert.is_true(arrowsP2[#arrowsP2].visible)
    local sawLeaderRed = false
    for _, c in ipairs(fresnelP2Calls) do
      if c.userId == "p1" and c.mode == "leader" then
        sawLeaderRed = true
      end
    end
    assert.is_true(sawLeaderRed)

    host:set_player_position("p2", 20.0, 2.0, 0.0)
    frame2()
    assert.is_false(arrowsP2[#arrowsP2].visible)
    assert.is_near(0.0, arrowsP2[#arrowsP2].alpha, 1e-6)
  end)
end)

describe("blade100 leader bounty reward & transfer (R-029b)", function()
  local HudController = require("client.hud.api").HudController

  it("击杀当前榜首立即回满生命、修补全部碎刀、随机发放 1~6 升级（含转速无缝与溢出补偿）并即时转移榜首", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 803 })
    local rt = Runtime.new(host.ports)

    local HudTestHelpers = require("tests.support.hud_test_helpers")
    local tips = {}
    local hud = HudController.new({
      localUserId = "p2",
      on_fx_batch = HudTestHelpers.make_fx_tip_batch(tips),
    })
    local origBroadcastFx = host.ports.net.broadcast_fx
    host.ports.net.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("p1", "Leader")
    rt:on_player_join("p2", "Hunter")
    rt:on_player_join("p3", "Fodder")

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    respawn_via_coin(rt, "p3")
    host:tick_frames(rt, 160, 1 / 30)

    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)

    CombatTestHelpers.damage_player_to(host, rt, "p2", 50)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    CombatTestHelpers.damage_player_to(host, rt, "p1", 10)

    local preAnchor = CombatTestHelpers.get_anchor(host, "p2")
    host:set_rand_seq({ 0.4 })
    kill_by_pvp(host, rt, "p2", "p1", { "p3" }, { skipWeaken = true })

    local p2After = rt:get_player_snapshot("p2")
    local postAnchor = CombatTestHelpers.get_anchor(host, "p2")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p2After.state)
    assert.are.equal(p2After.stats.maxHealth, p2After.health)
    assert.same({ 10, 10 }, p2After.blades)
    assert.are.equal(Config.BASE_BLADE_SPEED_DEG + Config.STEP_BLADE_SPEED_DEG, p2After.stats.bladeSpeedDeg)
    local expectedThetaAtSwitch = Geometry.base_angle(preAnchor, postAnchor.anchorTime)
    local actualThetaAtSwitch = Geometry.base_angle(postAnchor, postAnchor.anchorTime)
    assert.is_true(
      Geometry.angle_diff(actualThetaAtSwitch, expectedThetaAtSwitch) < 1e-6,
      "speed upgrade must preserve phase continuity"
    )
    assert.are.equal(2, p2After.killCount)
    assert.are.equal("p2", rt:get_room_snapshot().leaderUserId)
    assert.is_true(host:get_character("p2").attrs.B_IsLeader)
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)

    local sawBountyFx = false
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if ev.type == "leader_bounty" and ev.killerId == "p2" and ev.victimId == "p1" then
          sawBountyFx = true
          assert.are.equal(Config.UPGRADE_TYPE.BLADE_SPEED, ev.dropType)
        end
      end
    end
    assert.is_true(sawBountyFx)
    local sawBountyTip = false
    for _, tip in ipairs(tips) do
      if tip.msg:find("榜首悬赏") then
        sawBountyTip = true
      end
    end
    assert.is_true(sawBountyTip)

    respawn_via_coin(rt, "p1")
    host:tick_frames(rt, 160, 1 / 30)
    for _ = 1, 3 do
      if rt:get_player_snapshot("p1").state == Config.PLAYER_STATE.DEAD then
        respawn_via_coin(rt, "p1")
        host:tick_frames(rt, 160, 1 / 30)
      end
      kill_by_pvp(host, rt, "p3", "p1", { "p2" })
    end
    assert.are.equal("p3", rt:get_room_snapshot().leaderUserId)

    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", Config.MAX_PERM_STEPS)
    CombatTestHelpers.damage_player_to(host, rt, "p2", 50)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")
    CombatTestHelpers.gm_break_all_blades(rt, "p3")
    CombatTestHelpers.damage_player_to(host, rt, "p3", 200)
    host:set_rand_seq({ 0.0 })
    kill_by_pvp(host, rt, "p2", "p3", { "p1" }, { skipWeaken = true })

    local p2Maxed = rt:get_player_snapshot("p2")
    assert.are.equal(Config.MAX_LEVEL, p2Maxed.stats.bladeLevel)
    assert.are.equal(p2Maxed.stats.maxHealth, p2Maxed.health)
    assert.same({ 210, 210 }, p2Maxed.blades)
    local lastBounty
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if ev.type == "leader_bounty" and ev.killerId == "p2" and ev.victimId == "p3" then
          lastBounty = ev
        end
      end
    end
    assert.is_not_nil(lastBounty)
    assert.is_true(lastBounty.overflow)
  end)

  it("Leader Bounty and Shutdown execute independently when the victim holds both statuses", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 804 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Red Leader")
    rt:on_player_join("p2", "Hunter")
    rt:on_player_join("p3", "Fodder")
    rt:on_intent("p1", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    rt:on_intent("p2", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    rt:on_intent("p3", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })

    CombatTestHelpers.grant_kill_streak(host, rt, "p1", 5)
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    assert.is_true(rt:get_player_snapshot("p1").isRedName)

    CombatTestHelpers.damage_player_to(host, rt, "p2", 40)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    CombatTestHelpers.damage_player_to(host, rt, "p1", 10)
    host:set_rand_seq({ 0.4 })

    kill_by_pvp(host, rt, "p2", "p1", { "p3" }, { skipWeaken = true })

    local hunterAfter = rt:get_player_snapshot("p2")
    assert.are.equal(hunterAfter.stats.maxHealth, hunterAfter.health)
    assert.same({ 10, 10 }, hunterAfter.blades)
    assert.are.equal(Config.BASE_BLADE_SPEED_DEG + Config.STEP_BLADE_SPEED_DEG, hunterAfter.stats.bladeSpeedDeg)
    local sawBounty = false
    local sawShutdown = false
    for _, event in ipairs(host:get_fx_batches()[#host:get_fx_batches()]) do
      if event.type == "leader_bounty" and event.killerId == "p2" and event.victimId == "p1" then
        sawBounty = true
        assert.are.equal(Config.UPGRADE_TYPE.BLADE_SPEED, event.dropType)
      elseif event.type == "red_name_shutdown" and event.killerId == "p2" and event.victimId == "p1" then
        sawShutdown = true
        assert.are.equal(5, event.endedRedNameStreak)
      end
    end
    assert.is_true(sawBounty)
    assert.is_true(sawShutdown)
    local shutdownDrops = 0
    for _, drop in pairs(host:get_world_drops()) do
      if drop.source == "kill" then
        shutdownDrops = shutdownDrops + 1
      end
    end
    assert.are.equal(3, shutdownDrops)
  end)

  it("与榜首同帧同归于尽时：双方计杀并正常阵亡，不向已阵亡的攻击者发放回血复活悬赏", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 804 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Leader")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, math.floor(math.pi / (math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT) + 0.5), 1 / 30)

    rt:on_player_join("p2", "Challenger")
    rt:on_player_join("p3", "Fodder")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:set_player_position("p3", -160.0, 2.0, -160.0)
    host:tick_frames(rt, 180, 1 / 30)

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)

    CombatTestHelpers.damage_player_to(host, rt, "p1", 10, { allowClash = true })
    CombatTestHelpers.damage_player_to(host, rt, "p2", 10, { allowClash = true })
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p2")

    -- #168: 按起点角法向错开 0.56m（大于拼刀胶囊间距、小于 0.6m 本体半径）以避开拼刀实现同帧同归于尽
    local tNow = host.ports.clock.now()
    local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), tNow)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx

    host:set_player_position("p1", 0.28 * nx, 2.0, 30.0 + 0.28 * nz)
    host:set_player_position("p2", 2.0 * dx - 0.28 * nx, 2.0, 30.0 + 2.0 * dz - 0.28 * nz)
    host:tick_frames(rt, 1, 1 / 30)

    local p1After = rt:get_player_snapshot("p1")
    local p2After = rt:get_player_snapshot("p2")
    assert.are.equal(Config.PLAYER_STATE.DEAD, p1After.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2After.state)
    assert.are.equal(2, p1After.killCount)
    assert.are.equal(1, p2After.killCount)
    assert.are.equal(0, p2After.health)
  end)
end)

describe("blade100 room leaderboards, 3s Top10 broadcast & 2-board client view (R-054)", function()
  local HudController = require("client.hud.api").HudController

  it("房间人屠榜与复活榜按降序与先达成时间升序稳定排序、截断 Top10、每 3.0s 广播，且仅保留人屠榜与复活榜", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 805 })
    local rt = Runtime.new(host.ports)

    local boardUpdates = {}
    local hud = HudController.new({ localUserId = "u1" })
    hud.signals.leaderboards:subscribe(function(boards)
      boardUpdates[#boardUpdates + 1] = boards
    end)

    local origBroadcastUi = host.ports.net.broadcast_ui
    host.ports.net.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      hud:on_state_message(payload)
    end

    local ids = {}
    for i = 1, 12 do
      local uid = string.format("u%02d", i)
      ids[i] = uid
      rt:on_player_join(uid, "Player" .. tostring(i))
    end
    host:tick_frames(rt, 155, 1 / 30)

    local function count_room_board_msgs()
      local n = 0
      for _, msg in ipairs(host:get_ui_messages()) do
        if msg.payload and msg.payload.kind == "room_leaderboards" then
          n = n + 1
        end
      end
      return n
    end

    for _ = 1, 100 do
      if count_room_board_msgs() > 0 then
        break
      end
      host:tick_frames(rt, 1, 1 / 30)
    end
    local baseMsgCount = count_room_board_msgs()
    assert.is_true(baseMsgCount >= 1)

    local function give_kills(kid, count)
      for _ = 1, count do
        if rt:get_player_snapshot("u12").state == Config.PLAYER_STATE.DEAD then
          respawn_via_coin(rt, "u12")
          host:tick_frames(rt, 160, 1 / 30)
        end
        kill_by_pvp(host, rt, kid, "u12", ids)
      end
    end
    give_kills("u05", 2)
    give_kills("u03", 2)
    give_kills("u07", 3)
    give_kills("u01", 1)
    give_kills("u02", 1)
    give_kills("u04", 1)
    give_kills("u06", 1)
    give_kills("u08", 1)
    give_kills("u09", 1)
    give_kills("u10", 1)
    give_kills("u11", 1)

    local function give_respawns(uid, count)
      for _ = 1, count do
        kill_by_pvp(host, rt, "u07", uid, ids)
        respawn_via_coin(rt, uid)
        host:tick_frames(rt, 160, 1 / 30)
      end
    end
    give_respawns("u02", 2)
    give_respawns("u01", 2)

    local beforeCycle = count_room_board_msgs()
    for _ = 1, 90 do
      host:tick_frames(rt, 1, 1 / 30)
      if count_room_board_msgs() > beforeCycle then
        break
      end
    end
    local syncedBase = count_room_board_msgs()
    host:tick_frames(rt, 89, 1 / 30)
    assert.are.equal(syncedBase, count_room_board_msgs())
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(syncedBase + 1, count_room_board_msgs())

    local boards = hud.signals.leaderboards:now()
    assert.is_not_nil(boards)
    assert.is_true(#boardUpdates >= 1)
    local roomKill = boards.boards.kill.room
    local roomRespawn = boards.boards.respawn.room
    assert.are.equal(10, #roomKill)
    assert.are.equal(10, #roomRespawn)

    assert.are.equal("u07", roomKill[1].userId)
    assert.are.equal("u05", roomKill[2].userId)
    assert.are.equal("u03", roomKill[3].userId)
    assert.are.equal(2, roomKill[2].score)
    assert.are.equal(2, roomKill[3].score)
    assert.is_true(roomKill[2].achievedAt <= roomKill[3].achievedAt)

    assert.are.equal("u12", roomRespawn[1].userId)
    assert.are.equal("u02", roomRespawn[2].userId)
    assert.are.equal("u01", roomRespawn[3].userId)
    assert.are.equal(2, roomRespawn[2].score)
    assert.are.equal(2, roomRespawn[3].score)

    assert.is_nil(boards.boards.contribution)
    assert.is_nil(boards.boards.coin)
    assert.is_table(boards.boards.kill)
    assert.is_table(boards.boards.respawn)

    rt:on_player_leave("u02")
    rt:on_player_join("u02", "Player2")
    assert.are.equal(0, rt:get_player_snapshot("u02").respawnCount)
  end)
end)

describe("blade100 全服历史排行自定义数据非阻塞写回与兜底 (#227)", function()
  local HostTestEnv = require("tests.support.host_test_env")

  it("击杀/复活热路径不直写自定义数据，脱离热路径下一 tick 写回绝对值，离房不重复写", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 806,
      archive_values = {
        k1 = { kill = 3, respawn = 1 },
        v1 = { kill = 0, respawn = 2 },
      },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("k1", "Killer")
    rt:on_player_join("v1", "Victim")
    rt:on_player_join("idle", "Idle")

    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(0, #host:get_archive_writes())

    host:tick_frames(rt, 1, Config.FIXED_DT)
    local writes = host:get_archive_writes()
    assert.are.equal(1, #writes)
    assert.are.equal("k1", writes[1].userId)
    assert.are.equal(4, writes[1].kill)
    assert.are.equal(1, writes[1].respawn)

    respawn_via_coin(rt, "v1")
    assert.are.equal(1, #host:get_archive_writes())
    host:tick_frames(rt, 1, Config.FIXED_DT)
    writes = host:get_archive_writes()
    assert.are.equal(2, #writes)
    assert.are.equal("v1", writes[2].userId)
    assert.are.equal(3, writes[2].respawn)

    rt:on_player_leave("k1")
    rt:on_player_leave("v1")
    rt:on_close()
    assert.are.equal(2, #host:get_archive_writes())
  end)

  it("百人并发离房、限流失败容错与 BindToClose 全量兜底零丢数且不重复计数", function()
    local failCountdown = 3
    local committedTotals = { kill = {}, respawn = {} }
    local host = FakeHost.new({ start_time = 0.0, seed = 807 })
    local rt = Runtime.new(host.ports)
    host.ports.platform.bind_to_close(function()
      rt:on_close()
    end)

    local killArchiveId = host.ports.storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local respawnArchiveId = host.ports.storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.RESPAWN)
    host:set_save_archive_handler(function(player, id, value)
      if failCountdown > 0 then
        failCountdown = failCountdown - 1
        error("ArchiveService 429 rate limited")
      end
      local uid = player.userId
      if id == killArchiveId then
        committedTotals.kill[uid] = value
      elseif id == respawnArchiveId then
        committedTotals.respawn[uid] = value
      end
    end)

    local function park_slot(index)
      return CombatTestHelpers.park_grid_position(index - 1, 20.0)
    end

    local function run_wave(pairsList)
      for _, pair in ipairs(pairsList) do
        CombatTestHelpers.gm_break_all_blades(rt, pair.victim)
      end
      local guard = 0
      while guard < 10 do
        guard = guard + 1
        local active = {}
        local tMid = host.ports.clock.now() + Config.FIXED_DT * 0.5
        for idx, pair in ipairs(pairsList) do
          if rt:get_player_snapshot(pair.victim).state == Config.PLAYER_STATE.ALIVE then
            active[#active + 1] = pair
            local col = (idx - 1) % 10
            local row = math.floor((idx - 1) / 10)
            local fx = 120.0 + col * 20.0
            local fz = 120.0 + row * 20.0
            local ang = Geometry.base_angle(CombatTestHelpers.get_anchor(host, pair.killer), tMid)
            host:set_player_position(pair.killer, fx, 2.0, fz)
            host:set_player_position(pair.victim, fx + 2.0 * math.cos(ang), 2.0, fz + 2.0 * math.sin(ang))
          end
        end
        if #active == 0 then
          break
        end
        host:tick_frames(rt, 1, Config.FIXED_DT)
        local anyAlive = false
        for _, pair in ipairs(active) do
          if rt:get_player_snapshot(pair.victim).state == Config.PLAYER_STATE.ALIVE then
            anyAlive = true
            local vx, vy, vz = park_slot(pair.victimIdx)
            host:set_player_position(pair.victim, vx, vy, vz)
          end
        end
        if anyAlive then
          host:tick_frames(rt, 8, Config.FIXED_DT)
        end
      end
      for _, pair in ipairs(pairsList) do
        assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot(pair.victim).state)
        local kx, ky, kz = park_slot(pair.killerIdx)
        host:set_player_position(pair.killer, kx, ky, kz)
        respawn_via_coin(rt, pair.victim)
        CombatTestHelpers.gm_reset_stats(rt, pair.victim)
        local vx, vy, vz = park_slot(pair.victimIdx)
        host:set_player_position(pair.victim, vx, vy, vz)
      end
    end

    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      rt:on_player_join(uid, "P" .. tostring(i))
      CombatTestHelpers.gm_reset_stats(rt, uid)
      local px, py, pz = park_slot(i)
      host:set_player_position(uid, px, py, pz)
    end

    local wave1, wave2 = {}, {}
    for i = 1, 100, 2 do
      local oddId = string.format("p%03d", i)
      local evenId = string.format("p%03d", i + 1)
      CombatTestHelpers.gm_upgrade(rt, oddId, "lv", 19)
      wave1[#wave1 + 1] = { killer = oddId, killerIdx = i, victim = evenId, victimIdx = i + 1 }
      wave2[#wave2 + 1] = { killer = evenId, killerIdx = i + 1, victim = oddId, victimIdx = i }
    end

    run_wave(wave1)
    for _, pair in ipairs(wave2) do
      CombatTestHelpers.gm_upgrade(rt, pair.killer, "lv", 19)
    end
    run_wave(wave2)

    host:tick_frames(rt, 155, Config.FIXED_DT)
    for i = 1, 25 do
      local uid = string.format("p%03d", i)
      rt:on_player_leave(uid)
    end
    host:tick_frames(rt, 155, Config.FIXED_DT)
    for i = 26, 50 do
      local uid = string.format("p%03d", i)
      rt:on_player_leave(uid)
    end
    assert.are.equal(0, failCountdown)

    host:trigger_close()

    local totalKills, totalRespawns = 0, 0
    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      assert.are.equal(1, committedTotals.kill[uid])
      assert.are.equal(1, committedTotals.respawn[uid])
      totalKills = totalKills + committedTotals.kill[uid]
      totalRespawns = totalRespawns + committedTotals.respawn[uid]
    end
    assert.are.equal(100, totalKills)
    assert.are.equal(100, totalRespawns)
  end)

  it("Host 接入真实宿主自定义数据按名称解析并在离房和 BindToClose 写入绝对值", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        se_k = { kill = 5, respawn = 2 },
      },
    })

    local started = driver.start_host()
    local killerRef, charK = driver.add_player("se_k", "se_k")
    local victimRef, charV = driver.add_player("se_v", "se_v")
    driver.set_archive_write_handler(function(player)
      assert.is_true(player == killerRef or player == victimRef)
    end)

    CombatTestHelpers.gm_reset_stats(started.runtime, "se_k")
    CombatTestHelpers.gm_upgrade(started.runtime, "se_k", "lv", 19)
    CombatTestHelpers.gm_reset_stats(started.runtime, "se_v")
    CombatTestHelpers.gm_break_all_blades(started.runtime, "se_v")

    for _ = 1, 5 do
      if started.runtime:get_player_snapshot("se_v").state == Config.PLAYER_STATE.DEAD then
        break
      end
      local nextTime = driver.now() + Config.FIXED_DT
      local ang = Geometry.base_angle(CombatTestHelpers.get_anchor_from_attrs(charK.attrs), nextTime - Config.FIXED_DT * 0.5)
      charK.pos = { x = 0.0, y = 2.0, z = 45.0 }
      charV.pos = { x = 2.0 * math.cos(ang), y = 2.0, z = 45.0 + 2.0 * math.sin(ang) }
      driver.tick(Config.FIXED_DT)
      if started.runtime:get_player_snapshot("se_v").state == Config.PLAYER_STATE.ALIVE then
        charV.pos = { x = 120.0, y = 2.0, z = 0.0 }
        for _ = 1, 8 do
          driver.tick(Config.FIXED_DT)
        end
      end
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, started.runtime:get_player_snapshot("se_v").state)
    respawn_via_coin(started.runtime, "se_v")

    driver.remove_player(killerRef)
    assert.are.equal(6, driver.archiveTable.se_k.kill)
    assert.are.equal(2, driver.archiveTable.se_k.respawn)
    assert.are.equal(2, #driver.archiveSetCalls)

    driver.run_close_callbacks()

    assert.are.equal(6, driver.archiveTable.se_k.kill)
    assert.are.equal(2, driver.archiveTable.se_k.respawn)
    assert.are.equal(0, driver.archiveTable.se_v.kill)
    assert.are.equal(1, driver.archiveTable.se_v.respawn)
    assert.are.equal(4, #driver.archiveSetCalls)
  end)

  it("初始化拉取初始全服 Top10，且 60s 周期即使无脏增量仍刷新全服 Top10", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local HudController = require("client.hud.api").HudController

    local host = FakeHost.new({
      start_time = 0.0,
      seed = 808,
      embed_ranks = {
        ["101"] = {
          { rank_key = "champ_1", score = 99, ranking = 1 },
          { rank_key = "champ_2", score = 50, ranking = 2 },
        },
        ["102"] = {
          { rank_key = "phoenix_1", score = 120, ranking = 1 },
        },
      },
      display_names = {
        champ_1 = "冠军一号",
        champ_2 = "冠军二号",
        phoenix_1 = "复活一号",
      },
    })
    local rt = Runtime.new(host.ports)
    local hud = HudController.new({ localUserId = "u1" })
    local origBroadcastUi = host.ports.net.broadcast_ui
    host.ports.net.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      hud:on_state_message(payload)
    end

    assert.is_true(#host:get_embed_rank_calls() >= 2)
    rt:on_player_join("u1", "P1")
    host:tick_frames(rt, 90, 1 / 30)
    local boardsInit = hud.signals.leaderboards:now()
    assert.is_not_nil(boardsInit)
    assert.are.equal(2, #boardsInit.boards.kill.global)
    assert.are.equal("champ_1", boardsInit.boards.kill.global[1].userId)
    assert.are.equal("champ_1", boardsInit.boards.kill.global[1].rank_key)
    assert.are.equal(99, boardsInit.boards.kill.global[1].score)
    assert.are.equal("冠军一号", boardsInit.boards.kill.global[1].name)
    assert.are.equal(1, #boardsInit.boards.respawn.global)
    assert.are.equal("phoenix_1", boardsInit.boards.respawn.global[1].userId)
    assert.are.equal("复活一号", boardsInit.boards.respawn.global[1].name)

    host:set_embed_ranks({
      ["101"] = {
        { rank_key = "new_king", score = 150, ranking = 1 },
      },
      ["102"] = {
        { rank_key = "new_phoenix", score = 200, ranking = 1 },
      },
    })
    local writesBefore = #host:get_archive_writes()
    local callsBefore = #host:get_embed_rank_calls()

    host:tick_frames(rt, 1710, 1 / 30)
    assert.are.equal(writesBefore, #host:get_archive_writes())
    assert.is_true(#host:get_embed_rank_calls() >= callsBefore + 2)

    host:tick_frames(rt, 90, 1 / 30)
    local boardsAfter = hud.signals.leaderboards:now()
    assert.are.equal("new_king", boardsAfter.boards.kill.global[1].userId)
    assert.are.equal(150, boardsAfter.boards.kill.global[1].score)
    assert.are.equal("new_phoenix", boardsAfter.boards.respawn.global[1].userId)

    local store = LeaderboardStore.new(host.ports.storage, host.ports.clock)
    host:set_embed_ranks({
      ["101"] = {
        { rank_key = "direct_top", score = 300, ranking = 1 },
      },
      ["102"] = {},
    })
    local refreshBase = host.ports.clock.now()
    local dueBefore = store:step_global_refresh(refreshBase + 59.999, host.ports.storage)
    assert.is_false(dueBefore)
    local due = store:step_global_refresh(refreshBase + 60.0, host.ports.storage)
    assert.is_true(due)
    local payload = store:build_broadcast_payload({}, refreshBase + 60.0)
    assert.are.equal("direct_top", payload.boards.kill.global[1].rank_key)
    assert.are.equal("direct_top", payload.boards.kill.global[1].userId)
    assert.are.equal(300, payload.boards.kill.global[1].score)
  end)

  it("LeaderboardStore 仅依赖 storage 与 clock 窄子端口即可拉榜、刷盘与抽取榜首悬赏 (#140)", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local writes = {}
    local killTopRows = { { rank_key = "king_1", score = 88, ranking = 1 } }
    local storagePort = setmetatable({
      load_player_archives = function()
        return true, {
          kill = { configured = true, ok = true, value = 0 },
          respawn = { configured = true, ok = true, value = 0 },
        }
      end,
      save_player_archives = function(player, values)
        writes[#writes + 1] = { player = player, values = values }
        return true
      end,
      resolve_archive_id = function(name)
        if name == Config.GLOBAL_ARCHIVE_NAMES.KILL then
          return 9901
        end
        return 9902
      end,
      fetch_embed_rank_async = function(archiveId, _, onComplete)
        if archiveId == 9901 then
          onComplete(killTopRows)
        else
          onComplete({})
        end
        return true
      end,
      resolve_display_name_async = function(rankKey, onComplete)
        onComplete("榜一_" .. tostring(rankKey))
        return true
      end,
    }, {
      __index = function(_, key)
        error("LeaderboardStore 不得访问非 storage 子端口字段: " .. tostring(key))
      end,
    })
    local clockPort = setmetatable({
      rand = function()
        return 0.5
      end,
    }, {
      __index = function(_, key)
        error("LeaderboardStore 不得访问非 clock 子端口字段: " .. tostring(key))
      end,
    })

    local store = LeaderboardStore.new(storagePort, clockPort)
    local globalPayload = store:build_broadcast_payload({}, 0)
    assert.are.equal("king_1", globalPayload.boards.kill.global[1].rank_key)
    assert.are.equal("king_1", globalPayload.boards.kill.global[1].userId)
    assert.are.equal(88, globalPayload.boards.kill.global[1].score)
    assert.are.equal("榜一_king_1", globalPayload.boards.kill.global[1].name)

    local pA = {
      userId = "uA",
      name = "A",
      killCount = 0,
      respawnCount = 0,
      _hostSession = { userId = "uA", active = true },
    }
    local pB = {
      userId = "uB",
      name = "B",
      killCount = 0,
      respawnCount = 0,
      _hostSession = { userId = "uB", active = true },
    }
    store:on_player_join(pA, 1.0)
    store:on_player_join(pB, 1.0)
    pA.killCount = 1
    store:on_kill(pA, pB, 2.0)

    local flushRes = store:flush_dirty_batch({ uA = pA, uB = pB }, "close", 3.0, true)
    assert.are.equal(1, flushRes.flushed)
    assert.are.equal(1, #writes)
    assert.are.equal("uA", writes[1].player.userId)
    assert.are.equal(1, writes[1].values.kill)
    assert.are.equal(0, writes[1].values.respawn)

    local rolled = store:roll_bounty_upgrade()
    assert.is_number(rolled)
    assert.is_true(rolled >= Config.LEADER_BOUNTY_UPGRADE_MIN and rolled <= Config.LEADER_BOUNTY_UPGRADE_MAX)
  end)

  it("连续得分保留首个最大等待期限，非结算帧到期立即调度异步写回", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local scheduled = {}
    local now = 0
    local storagePort = {
      resolve_archive_id = function(name)
        if name == Config.GLOBAL_ARCHIVE_NAMES.KILL then
          return 9901
        end
        return 9902
      end,
      fetch_embed_rank_async = function(_, _, onComplete)
        onComplete({})
        return true
      end,
      load_player_archives = function()
        return true, {
          kill = { configured = true, ok = true, value = 0 },
          respawn = { configured = true, ok = true, value = 0 },
        }
      end,
      save_player_archives_async = function(player, killValue, respawnValue)
        scheduled[#scheduled + 1] = {
          at = now,
          player = player,
          kill = killValue,
          respawn = respawnValue,
        }
        return true
      end,
    }
    local store = LeaderboardStore.new(storagePort, { now = function() return now end })
    local player = {
      userId = "p1",
      name = "P1",
      _hostSession = { userId = "p1", active = true },
    }
    local victim = { userId = "v1", name = "V1" }
    store:on_player_join(player, 0)
    local maxWait = Config.GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS
    local deadline = Config.GLOBAL_ARCHIVE_FLUSH_DELAY_SECONDS + maxWait
    local frame = 0
    while true do
      frame = frame + 1
      now = frame * Config.FIXED_DT
      if now >= deadline - 1e-6 then
        break
      end
      store:on_kill(player, victim, now)
      store:step_flush({ p1 = player }, now, storagePort)
      assert.are.equal(0, #scheduled, "最大等待到期前不得在结算帧写回")
    end
    now = deadline
    store:step_flush({ p1 = player }, now, storagePort)
    assert.are.equal(1, #scheduled)
    assert.is_true(scheduled[1].at >= deadline - 1e-6)
    assert.is_true(scheduled[1].at <= deadline + Config.FIXED_DT + 1e-6)
    assert.is_true(scheduled[1].kill >= 30 and scheduled[1].kill <= 32)
  end)

  it("仿真宿主异步写回可延迟完成，调度不可用时不回退同步写并保留脏状态", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local deferredHost = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        p1 = { kill = 10, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local deferredStore = LeaderboardStore.new(deferredHost.ports.storage, {
      now = function()
        return 0
      end,
    })
    local player = deferredHost:create_archive_session_player("p1", "P1")
    local victim = { userId = "v1", name = "V1" }
    deferredStore:on_player_join(player, 0.0)
    deferredStore:on_kill(player, victim, 0.0)
    deferredStore:step_flush({ p1 = player }, 0.0, deferredHost.ports.storage)
    assert.are.equal(0, #deferredHost:get_pending_archive_save_requests())
    local _, scheduled = deferredStore:step_flush({ p1 = player }, 1.0, deferredHost.ports.storage)
    assert.are.equal(1, scheduled.flushed)
    assert.are.equal(1, #deferredHost:get_pending_archive_save_requests())
    assert.are.equal(1, #deferredHost:get_archive_save_async_calls())
    assert.are.equal(0, #deferredHost:get_archive_writes())
    deferredHost:flush_pending_archive_saves()
    assert.are.equal(1, #deferredHost:get_archive_writes())
    assert.are.equal(11, deferredHost:get_archive_writes()[1].kill)
    assert.are.equal(5, deferredHost:get_archive_writes()[1].respawn)

    local unavailableHost = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        p1 = { kill = 10, respawn = 5 },
      },
      save_archive_async_unavailable = true,
    })
    local unavailableStore = LeaderboardStore.new(unavailableHost.ports.storage, {
      now = function()
        return 0
      end,
    })
    local unavailablePlayer = unavailableHost:create_archive_session_player("p1", "P1")
    unavailableStore:on_player_join(unavailablePlayer, 0.0)
    unavailableStore:on_kill(unavailablePlayer, victim, 0.0)
    unavailableStore:step_flush({ p1 = unavailablePlayer }, 0.0, unavailableHost.ports.storage)
    local _, failed = unavailableStore:step_flush({ p1 = unavailablePlayer }, 1.0, unavailableHost.ports.storage)
    assert.are.equal(1, failed.failed)
    assert.are.equal(0, #unavailableHost:get_archive_writes())
    assert.are.equal(1, unavailablePlayer.dirtyKillDelta)
    assert.are.equal(0, #unavailableHost:get_archive_save_async_calls())
  end)

  it("虚拟玩家作为击杀者不累计全服成绩，真实玩家有效击杀仍正常累计", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local scheduled = {}
    local storagePort = {
      resolve_archive_id = function(name)
        if name == Config.GLOBAL_ARCHIVE_NAMES.KILL then
          return 9901
        end
        return 9902
      end,
      fetch_embed_rank_async = function(_, _, onComplete)
        onComplete({})
        return true
      end,
      load_player_archives = function()
        return true, {
          kill = { configured = true, ok = true, value = 0 },
          respawn = { configured = true, ok = true, value = 0 },
        }
      end,
      save_player_archives_async = function(player, killValue, respawnValue)
        scheduled[#scheduled + 1] = { player = player, kill = killValue, respawn = respawnValue }
        return true
      end,
      save_player_archives = function(player, values)
        scheduled[#scheduled + 1] = { player = player, kill = values.kill, respawn = values.respawn }
        return true
      end,
    }
    local store = LeaderboardStore.new(storagePort, { now = function() return 0 end })
    local botPlayer = { userId = "bot_meta", isBot = true, name = "Bot" }
    local dummyPlayer = { userId = "__gm_dummy_meta", isDummy = true, name = "Dummy" }
    local realPlayer = {
      userId = "real_meta",
      name = "Real",
      _hostSession = { userId = "real_meta", active = true },
    }
    local victim = { userId = "victim_meta", name = "Victim" }
    store:on_player_join(botPlayer, 0)
    store:on_player_join(dummyPlayer, 0)
    store:on_player_join(realPlayer, 0)
    store:on_player_join(victim, 0)
    store:on_kill(botPlayer, victim, 0.1)
    store:on_kill(dummyPlayer, victim, 0.1)
    assert.are.equal(0, botPlayer.dirtyKillDelta)
    assert.are.equal(0, dummyPlayer.dirtyKillDelta)
    local ignored = store:flush_dirty_batch({ real_meta = realPlayer }, "close", 1.0, true)
    assert.are.equal(0, ignored.flushed)
    assert.are.equal(0, ignored.failed)
    store:on_kill(realPlayer, victim, 1.1)
    local flushed = store:flush_dirty_batch({ real_meta = realPlayer }, "close", 1.2, true)
    assert.are.equal(1, flushed.flushed)
    assert.are.equal(1, #scheduled)
    assert.are.equal(realPlayer, scheduled[1].player)
    assert.are.equal(1, scheduled[1].kill)
    assert.are.equal(0, scheduled[1].respawn)
  end)
end)
