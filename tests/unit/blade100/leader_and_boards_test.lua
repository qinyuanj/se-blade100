local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local respawnTxSeq = 0
local function respawn_via_coin(rt, userId)
  respawnTxSeq = respawnTxSeq + 1
  local res = rt:on_purchase_completed(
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
  local killerSnap = rt:get_player_snapshot(killerId)
  local victimSnap = rt:get_player_snapshot(victimId)
  assert.is_not_nil(killerSnap)
  assert.is_not_nil(victimSnap)

  if parkOthers then
    for idx, uid in ipairs(parkOthers) do
      local col = (idx - 1) % 10
      local row = math.floor((idx - 1) / 10)
      host:set_player_position(uid, -180.0 + col * 16.0, 2.0, -180.0 + row * 16.0)
    end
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

describe("blade100 global OrderedDataStore throttling, 100-player flush & BindToClose (R-054)", function()
  local HostTestEnv = require("tests.support.host_test_env")

  it("严格节流：击杀/阵亡不直写库，仅离房/60s批量刷盘触发写入", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 806 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("k1", "Killer")
    rt:on_player_join("v1", "Victim")
    rt:on_player_join("idle", "Idle")

    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(0, #host:get_board_writes())

    respawn_via_coin(rt, "v1")
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(0, #host:get_board_writes())

    rt:on_player_leave("v1")
    local writesAfterLeave = #host:get_board_writes()
    assert.are.equal(1, writesAfterLeave)
    assert.are.equal(1, #host:get_board_writes()[1])
    assert.are.equal("v1", host:get_board_writes()[1][1].userId)
    assert.are.equal("respawn", host:get_board_writes()[1][1].board)
    assert.are.equal(1, host:get_board_writes()[1][1].delta)

    local remainTicks = 1800 - (rt:get_room_snapshot().tick % 1800)
    if remainTicks > 1 then
      host:tick_frames(rt, remainTicks - 1, 1 / 30)
      assert.are.equal(writesAfterLeave, #host:get_board_writes())
    end
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(writesAfterLeave + 1, #host:get_board_writes())
    local batch60 = host:get_board_writes()[#host:get_board_writes()]
    assert.are.equal(1, #batch60)
    assert.are.equal("k1", batch60[1].userId)
    assert.are.equal("kill", batch60[1].board)
    assert.are.equal(2, batch60[1].delta)

    host:tick_frames(rt, 1800, 1 / 30)
    assert.are.equal(writesAfterLeave + 1, #host:get_board_writes())
  end)

  it("百人并发离房、限流失败容错与 BindToClose 全量兜底零丢数且不重复计数", function()
    local failCountdown = 3
    local committedTotals = { kill = {}, respawn = {} }
    local host = FakeHost.new({ start_time = 0.0, seed = 807 })
    local rt = Runtime.new(host.ports)
    host.ports.platform.bind_to_close(function()
      rt:on_close()
    end)

    host:set_save_board_scores(function(entries)
      if failCountdown > 0 then
        failCountdown = failCountdown - 1
        if failCountdown == 2 then
          error("DataStore 429 rate limited")
        end
        local failed = {}
        for i, entry in ipairs(entries) do
          if i % 2 == 1 then
            failed[#failed + 1] = entry
          else
            committedTotals[entry.board][entry.userId] = (committedTotals[entry.board][entry.userId] or 0) + entry.delta
          end
        end
        return false, failed
      end
      for _, entry in ipairs(entries) do
        committedTotals[entry.board][entry.userId] = (committedTotals[entry.board][entry.userId] or 0) + entry.delta
      end
      return true
    end)

    local function park_slot(index)
      local col = (index - 1) % 10
      local row = math.floor((index - 1) / 10)
      return -180.0 + col * 20.0, 2.0, -180.0 + row * 20.0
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

  it("SE Host 通过 OrderedDataStore 端口增量写榜、查 Top10，并在 BindToClose 兜底", function()
    local _, driver = HostTestEnv.create({ enableOrderedDataStore = true })

    local started = driver.start_host()
    local _, charK = driver.add_player("se_k", "se_k")
    local _, charV = driver.add_player("se_v", "se_v")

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

    driver.run_close_callbacks()

    assert.are.equal(1, driver.orderedStores[Config.BOARD_STORE_NAMES.KILL].data.se_k)
    assert.are.equal(1, driver.orderedStores[Config.BOARD_STORE_NAMES.RESPAWN].data.se_v)

    local topKills = started.host.storage.load_board_top("kill", 10)
    assert.are.equal(1, #topKills)
    assert.are.equal("se_k", topKills[1].userId)
    assert.are.equal(1, topKills[1].score)
  end)

  it("SE 全服榜显示真实玩家 ID，并兼容历史合法键", function()
    local _, driver = HostTestEnv.create({ enableOrderedDataStore = true })
    local storage = driver.start_host().host.storage
    local kill = driver.orderedStores[Config.BOARD_STORE_NAMES.KILL]
    kill.data.player_1 = 2

    assert.is_true(storage.save_board_scores({
      { board = "kill", userId = "user+/1", delta = 3 },
      { board = "kill", userId = "user__1", delta = 1 },
      { board = "kill", userId = "enc_2b", delta = 4 },
      { board = "kill", userId = "player_1", delta = 3 },
      { board = "respawn", userId = "0123456789abcdefghijkl+/==", delta = 7 },
    }))

    local rows = storage.load_board_top("kill", 4)
    assert.same({
      { rank = 1, userId = "player_1", score = 5 },
      { rank = 2, userId = "enc_2b", score = 4 },
      { rank = 3, userId = "user+/1", score = 3 },
      { rank = 4, userId = "user__1", score = 1 },
    }, rows)
    assert.same({
      { rank = 1, userId = "0123456789abcdefghijkl+/==", score = 7 },
    }, storage.load_board_top("respawn", 10))
  end)

  it("SE 全服榜句柄缺失时报告写入失败，不吞增量", function()
    local _, driver = HostTestEnv.create()
    local storage = driver.start_host().host.storage
    local ok, failed = storage.save_board_scores({
      { key = "real#kill", board = "kill", userId = "real", delta = 1 },
    })
    assert.is_false(ok)
    assert.are.equal("real#kill", failed[1].key)
  end)

  it("SE 周期写榜可挂起而不阻塞帧，关服等待在途增量后只刷未提交项", function()
    local writer
    local reads = 0
    local _, driver = HostTestEnv.create({
      enableOrderedDataStore = true,
      onOrderedOperation = function(kind)
        assert.is_true(coroutine.isyieldable())
        if kind == "read" then
          reads = reads + 1
        elseif not writer then
          writer = coroutine.running()
          coroutine.yield()
        end
      end,
    })
    local started = driver.start_host()
    assert.are.equal(2, reads)
    local store = started.runtime.leaderboardStore
    local enginePlayer = driver.add_player("real+/1", "真人")
    local player = started.runtime.players[enginePlayer.UserId]
    store:on_respawn(player, 0)
    store.flushTicks = Config.BOARD_FLUSH_TICKS - 1
    driver.tick(Config.FIXED_DT)
    assert.is_not_nil(writer)

    local tick = started.runtime.tick
    driver.tick(Config.FIXED_DT)
    assert.are.equal(tick + 1, started.runtime.tick)
    store:on_respawn(player, 1)
    driver.remove_player(enginePlayer)
    assert.are.equal(0, player.dirtyRespawnDelta)

    local closing = coroutine.create(driver.run_close_callbacks)
    assert(coroutine.resume(closing))
    assert.are.equal("suspended", coroutine.status(closing))
    assert(coroutine.resume(writer))
    assert(coroutine.resume(closing))
    assert.are.equal("dead", coroutine.status(closing))
    local reader = coroutine.wrap(function()
      return started.host.storage.load_board_top("respawn", 10)
    end)
    assert.same({ { rank = 1, userId = player.userId, score = 2 } }, reader())
  end)

  it("SE 拉榜失败保留最后一次成功快照", function()
    local _, driver = HostTestEnv.create({ enableOrderedDataStore = true })
    local started = driver.start_host()
    local kill = driver.orderedStores[Config.BOARD_STORE_NAMES.KILL]
    kill.data.real = 5
    local store = started.runtime.leaderboardStore
    store:refresh_global_boards()
    kill.GetSortedAsync = function()
      error("存储暂不可用")
    end
    store:refresh_global_boards()
    assert.same({ { rank = 1, userId = "real", score = 5 } }, store.globalKillBoard)
  end)

  it("初始化拉取初始全服 Top10，且 60s 周期即使无脏增量 (skipped) 仍调用 refresh_global_boards 刷新全服 Top10", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local HudController = require("client.hud.api").HudController

    local host = FakeHost.new({
      start_time = 0.0,
      seed = 808,
      board_tops = {
        kill = {
          { rank = 1, userId = "champ_1", score = 99 },
          { rank = 2, userId = "champ_2", score = 50 },
        },
        respawn = {
          { rank = 1, userId = "phoenix_1", score = 120 },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    local hud = HudController.new({ localUserId = "u1" })
    local origBroadcastUi = host.ports.net.broadcast_ui
    host.ports.net.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      hud:on_state_message(payload)
    end

    assert.is_true(host:get_board_top_reads() >= 2)
    rt:on_player_join("u1", "P1")
    host:tick_frames(rt, 90, 1 / 30)
    local boardsInit = hud.signals.leaderboards:now()
    assert.is_not_nil(boardsInit)
    assert.are.equal(2, #boardsInit.boards.kill.global)
    assert.are.equal("champ_1", boardsInit.boards.kill.global[1].userId)
    assert.are.equal(1, #boardsInit.boards.respawn.global)
    assert.are.equal("phoenix_1", boardsInit.boards.respawn.global[1].userId)

    host:set_board_tops({
      kill = {
        { rank = 1, userId = "new_king", score = 150 },
      },
      respawn = {
        { rank = 1, userId = "new_phoenix", score = 200 },
      },
    })
    local writesBefore = #host:get_board_writes()
    local readsBefore = host:get_board_top_reads()

    host:tick_frames(rt, 1710, 1 / 30)
    assert.are.equal(writesBefore, #host:get_board_writes())
    assert.is_true(host:get_board_top_reads() >= readsBefore + 2)

    host:tick_frames(rt, 90, 1 / 30)
    local boardsAfter = hud.signals.leaderboards:now()
    assert.are.equal("new_king", boardsAfter.boards.kill.global[1].userId)
    assert.are.equal(150, boardsAfter.boards.kill.global[1].score)
    assert.are.equal("new_phoenix", boardsAfter.boards.respawn.global[1].userId)

    local store = LeaderboardStore.new(host.ports.storage, host.ports.clock)
    host:set_board_tops({
      kill = { { rank = 1, userId = "direct_top", score = 300 } },
      respawn = {},
    })
    for _ = 1, Config.BOARD_FLUSH_TICKS - 1 do
      local due = store:step_flush({}, 1.0, host.ports.storage)
      assert.is_false(due)
    end
    local due, flushRes = store:step_flush({}, 60.0, host.ports.storage)
    assert.is_true(due)
    assert.is_true(flushRes.skipped)
    assert.are.equal("direct_top", store.globalKillBoard[1].userId)
  end)

  it("LeaderboardStore 仅依赖 storage 与 clock 窄子端口即可拉榜、刷盘与抽取榜首悬赏 (#140)", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local writes = {}
    local killTopRows = { { rank = 1, userId = "king_1", score = 88 } }
    local storagePort = setmetatable({
      save_board_scores = function(entries)
        writes[#writes + 1] = entries
        return true
      end,
      load_board_top = function(kind)
        if kind == "kill" then
          return killTopRows
        end
        return {}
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
    assert.are.equal("king_1", store.globalKillBoard[1].userId)

    local pA = { userId = "uA", name = "A", killCount = 0, respawnCount = 0 }
    local pB = { userId = "uB", name = "B", killCount = 0, respawnCount = 0 }
    store:on_player_join(pA, 1.0)
    store:on_player_join(pB, 1.0)
    pA.killCount = 1
    store:on_kill(pA, pB, 2.0)

    local flushRes = store:flush_dirty_batch({ uA = pA, uB = pB }, "close", 3.0, true)
    assert.are.equal(1, flushRes.flushed)
    assert.are.equal(1, #writes)
    assert.are.equal("uA", writes[1][1].userId)

    local rolled = store:roll_bounty_upgrade()
    assert.is_number(rolled)
    assert.is_true(rolled >= Config.LEADER_BOUNTY_UPGRADE_MIN and rolled <= Config.LEADER_BOUNTY_UPGRADE_MAX)
  end)
end)
