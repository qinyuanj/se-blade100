local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function kill_by_pvp(host, rt, killerId, victimId, parkOthers)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)

  if parkOthers then
    for idx, uid in ipairs(parkOthers) do
      local col = (idx - 1) % 10
      local row = math.floor((idx - 1) / 10)
      host:set_player_position(uid, -180.0 + col * 16.0, 2.0, -180.0 + row * 16.0)
    end
  end

  victim.blades = {}
  for i = 1, victim.stats.bladeCount do
    victim.blades[i] = 0
  end
  victim.health = math.min(victim.health, killer.stats.bladeMaxDur)

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.now()
    local immuneEnd = math.max(
      killer.invulnerableEnd or 0.0,
      killer.protectedEnd or 0.0,
      victim.invulnerableEnd or 0.0,
      victim.protectedEnd or 0.0
    )
    if immuneEnd > now then
      host:set_player_position(killerId, -160.0, 2.0, 160.0)
      host:set_player_position(victimId, 160.0, 2.0, -160.0)
      host:tick_frames(rt, 1, 1 / 30)
    else
      local ang = Geometry.base_angle(killer.anchor, now + 1 / 60)
      host:set_player_position(killerId, 0.0, 2.0, 30.0)
      host:set_player_position(victimId, 2.0 * math.cos(ang), 2.0, 30.0 + 2.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      if victim.state == Config.PLAYER_STATE.ALIVE then
        host:set_player_position(victimId, 160.0, 2.0, -160.0)
        host:tick_frames(rt, 8, 1 / 30)
      end
    end
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
end

describe("blade100 leader selection & no-nerf contract (R-029b)", function()
  it("房间击杀 >= 1 的第 1 名成为榜首，同分按先达成时间升序，离房或被反超时即时转移且属性不削弱", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 801 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    rt:on_player_join("p3", "Carol")

    assert.is_nil(rt:get_leader_user_id())
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)
    assert.is_false(host:get_character("p3").attrs.B_IsLeader)

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    local char1 = host:get_character("p1")
    local p1 = rt:get_player("p1")
    assert.is_true(char1.attrs.B_IsLeader)
    assert.are.equal("leader", char1.fresnel.mode)
    assert.are.equal(6.0, p1.stats.walkSpeed)
    assert.are.equal(100, p1.stats.maxHealth)
    assert.are.equal(10, p1.stats.bladeMaxDur)
    assert.are.equal(2, p1.stats.bladeCount)

    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal(1, rt:get_player("p1").killCount)
    assert.are.equal(1, rt:get_player("p2").killCount)
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)

    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p2", rt:get_leader_user_id())
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("none", host:get_character("p1").fresnel.mode)
    assert.is_true(host:get_character("p2").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p2").fresnel.mode)

    rt:on_player_leave("p2")
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p1").fresnel.mode)

    rt:on_player_leave("p1")
    assert.is_nil(rt:get_leader_user_id())
  end)
end)

describe("blade100 leader fresnel & edge direction arrow (R-029b)", function()
  local BladeRenderer = require("client.world_fx.api").BladeRenderer
  local HudController = require("client.hud.api").HudController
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
    local rt = Runtime.new(host)

    local arrowsP1 = {}
    local arrowsP2 = {}
    local fresnelP2Calls = {}

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

    local function make_client_for(uid, arrowSink, fresnelSink)
      local cHost = MemoryWorldFxAdapter.new({
        local_user_id = uid,
        get_server_time = function() return host.now() end,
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
        arrowSink[#arrowSink + 1] = tracker:compute(renderer.hud:get_leader_state(), snapshots, nil, lx, ly, lz)
      end
      return renderer, step_client
    end

    local renderer1, frame1 = make_client_for("p1", arrowsP1)
    local renderer2, frame2 = make_client_for("p2", arrowsP2, fresnelP2Calls)

    local origBroadcastUi = host.broadcast_ui
    host.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      renderer1.hud:on_state_message(payload)
      renderer2.hud:on_state_message(payload)
    end
    local origSendUi = host.send_ui
    host.send_ui = function(uid, payload)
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
    local rt = Runtime.new(host)

    local SessionUiTips = require("client.hud.api").SessionUiTips
    local tips = {}
    local hud = HudController.new({
      localUserId = "p2",
      on_fx = function(ev, localId)
        local msg, dur = SessionUiTips.format_fx_tip(ev, localId)
        if msg then
          tips[#tips + 1] = { msg = msg, dur = dur }
        end
      end,
    })
    local origBroadcastFx = host.broadcast_fx
    host.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("p1", "Leader")
    rt:on_player_join("p2", "Hunter")
    rt:on_player_join("p3", "Fodder")

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)

    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p1", rt:get_leader_user_id())

    local p2 = rt:get_player("p2")
    p2.health = 45
    p2.blades = { 10, 0 }
    rt:sync_player(p2, host.now())

    host:set_rand_seq({ 0.4 })
    local preAnchor = {
      anchorTime = p2.anchor.anchorTime,
      anchorTheta = p2.anchor.anchorTheta,
      omegaRad = p2.anchor.omegaRad,
    }
    kill_by_pvp(host, rt, "p2", "p1", { "p3" })

    assert.are.equal(Config.PLAYER_STATE.ALIVE, p2.state)
    assert.are.equal(p2.stats.maxHealth, p2.health)
    assert.same({ 10, 10 }, p2.blades)
    assert.are.equal(90, p2.stats.bladeSpeedDeg)
    local expectedThetaAtSwitch = Geometry.base_angle(preAnchor, p2.anchor.anchorTime)
    local actualThetaAtSwitch = Geometry.base_angle(p2.anchor, p2.anchor.anchorTime)
    assert.is_true(
      Geometry.angle_diff(actualThetaAtSwitch, expectedThetaAtSwitch) < 1e-6,
      "speed upgrade must preserve phase continuity"
    )
    assert.are.equal(2, p2.killCount)
    assert.are.equal("p2", rt:get_leader_user_id())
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

    local p1 = rt:get_player("p1")
    local p3 = rt:get_player("p3")
    rt:respawn_player("p1", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    for _ = 1, 3 do
      if p1.state == Config.PLAYER_STATE.DEAD then
        rt:respawn_player("p1", Config.RESPAWN_MODE.AUTO, host.now())
        host:tick_frames(rt, 160, 1 / 30)
      end
      kill_by_pvp(host, rt, "p3", "p1", { "p2" })
    end
    assert.are.equal("p3", rt:get_leader_user_id())

    for _ = 1, 10 do
      Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    p2.health = 50
    p2.blades = { 110, 0 }
    rt:sync_player(p2, host.now())
    host:set_rand_seq({ 0.0 })
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })

    assert.are.equal(11, p2.stats.bladeLevel)
    assert.are.equal(p2.stats.maxHealth, p2.health)
    assert.same({ 110, 110 }, p2.blades)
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
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Red Leader")
    rt:on_player_join("p2", "Hunter")
    rt:on_player_join("p3", "Fodder")

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    local leader = rt:get_player("p1")
    leader.killStreak = 5
    leader.isRedName = true
    local hunter = rt:get_player("p2")
    hunter.health = 40
    hunter.blades = { 10, 0 }
    host:set_rand_seq({ 0.4 })

    kill_by_pvp(host, rt, "p2", "p1", { "p3" })

    assert.are.equal(hunter.stats.maxHealth, hunter.health)
    assert.same({ 10, 10 }, hunter.blades)
    assert.are.equal(90, hunter.stats.bladeSpeedDeg)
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

  it("同帧双杀榜首时：双方计杀并正常死亡，不向已死亡的攻击者发放回血复活悬赏", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 804 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Leader")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30)

    rt:on_player_join("p2", "Challenger")
    rt:on_player_join("p3", "Fodder")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:set_player_position("p3", -160.0, 2.0, -160.0)
    host:tick_frames(rt, 180, 1 / 30)

    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)
    while math.abs(Geometry.base_angle(rt:get_player("p1").anchor, host.now())) > 0.08 do
      host:set_player_position("p1", -100.0, 2.0, 0.0)
      host:set_player_position("p2", 100.0, 2.0, 0.0)
      host:tick_frames(rt, 1, 1 / 30)
    end
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    local ang = Geometry.base_angle(p1.anchor, host.now() + 1 / 60)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx
    p2.anchor = Geometry.create_anchor(host.now(), Geometry.base_angle(p1.anchor, host.now()) + math.pi, p2.stats.bladeSpeedRad)
    p1.health = 10
    p2.health = 10
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    rt:sync_player(p1, host.now())
    rt:sync_player(p2, host.now())

    host:set_player_position("p1", 0.25 * nx, 2.0, 30.0 + 0.25 * nz)
    host:set_player_position("p2", 2.5 * dx - 0.25 * nx, 2.0, 30.0 + 2.5 * dz - 0.25 * nz)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2.state)
    assert.are.equal(2, p1.killCount)
    assert.are.equal(1, p2.killCount)
    assert.are.equal(0, p2.health)
  end)
end)

describe("blade100 room leaderboards, 3s Top10 broadcast & 2-board client view (R-054)", function()
  local HudController = require("client.hud.api").HudController

  it("房间人屠榜与复活榜按降序与先达成时间升序稳定排序、截断 Top10、每 3.0s 广播，且仅保留人屠榜与复活榜", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 805 })
    local rt = Runtime.new(host)

    local boardUpdates = {}
    local hud = HudController.new({
      localUserId = "u1",
      on_state_change = function(snapshot, dirty)
        if dirty and dirty.leaderboards then
          boardUpdates[#boardUpdates + 1] = snapshot.leaderboards
        end
      end,
    })

    local origBroadcastUi = host.broadcast_ui
    host.broadcast_ui = function(payload)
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

    local victim = rt:get_player("u12")
    local function give_kills(kid, count)
      for _ = 1, count do
        if victim.state == Config.PLAYER_STATE.DEAD then
          rt:respawn_player("u12", Config.RESPAWN_MODE.AUTO, host.now())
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
        rt:respawn_player(uid, Config.RESPAWN_MODE.AUTO, host.now())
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

    local boards = hud:get_leaderboards()
    assert.is_not_nil(boards)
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
    assert.are.equal(0, rt:get_player("u02").respawnCount)
  end)
end)

describe("blade100 global OrderedDataStore throttling, 100-player flush & BindToClose (R-054)", function()
  local SeHost = require("server.app.api").SeHost

  it("严格节流：击杀不直写库，仅死亡结算(有脏数据时)/离房/60s批量刷盘触发写入", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 806 })
    local rt = Runtime.new(host)

    rt:on_player_join("k1", "Killer")
    rt:on_player_join("v1", "Victim")
    rt:on_player_join("idle", "Idle")

    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(0, #host:get_board_writes())

    rt:respawn_player("v1", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    assert.are.equal(0, #host:get_board_writes())

    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(1, #host:get_board_writes())
    assert.are.equal(1, #host:get_board_writes()[1])
    assert.are.equal("v1", host:get_board_writes()[1][1].userId)
    assert.are.equal("respawn", host:get_board_writes()[1][1].board)
    assert.are.equal(1, host:get_board_writes()[1][1].delta)

    local writesBefore60 = #host:get_board_writes()
    rt:on_player_leave("v1")
    local writesAfterLeave = #host:get_board_writes()
    assert.are.equal(writesBefore60, writesAfterLeave)

    local remainTicks = 1800 - (rt:get_tick() % 1800)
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
    local rt = Runtime.new(host)
    host.bind_to_close(function()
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

    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      rt:on_player_join(uid, "P" .. tostring(i))
      local px, py, pz = park_slot(i)
      host:set_player_position(uid, px, py, pz)
    end
    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      local vicIdx = (i % 100) + 1
      local vicId = string.format("p%03d", vicIdx)
      local killer = rt:get_player(uid)
      local vic = rt:get_player(vicId)
      killer.invulnerableEnd = 0.0
      killer.protectedEnd = 0.0
      vic.invulnerableEnd = 0.0
      vic.protectedEnd = 0.0
      vic.blades = {}
      for b = 1, vic.stats.bladeCount do
        vic.blades[b] = 0
      end
      vic.health = 1
      local ang = Geometry.base_angle(killer.anchor, host.now() + Config.FIXED_DT * 0.5)
      host:set_player_position(uid, 175.0, 2.0, 175.0)
      host:set_player_position(vicId, 175.0 + 2.0 * math.cos(ang), 2.0, 175.0 + 2.0 * math.sin(ang))
      host:tick_frames(rt, 1, Config.FIXED_DT)
      assert.are.equal(Config.PLAYER_STATE.DEAD, vic.state)

      local kx, ky, kz = park_slot(i)
      host:set_player_position(uid, kx, ky, kz)
      rt:respawn_player(vicId, Config.RESPAWN_MODE.AUTO, host.now())
      local vx, vy, vz = park_slot(vicIdx)
      host:set_player_position(vicId, vx, vy, vz)
    end

    for i = 1, 50 do
      local uid = string.format("p%03d", i)
      rt:on_player_leave(uid)
    end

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

  it("SeHost 接入真实 OrderedDataStore 实现增量写入与全服 Top10 查询及 BindToClose 兜底", function()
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
    local closeCallbacks = {}
    local playerById = {}
    local orderedStores = {}

    local function get_mock_ordered(name)
      if not orderedStores[name] then
        local data = {}
        orderedStores[name] = {
          data = data,
          IncrementAsync = function(_, key, delta)
            data[key] = (data[key] or 0) + delta
            return data[key]
          end,
          GetSortedAsync = function(_, ascending, pageSize)
            local list = {}
            for k, v in pairs(data) do
              list[#list + 1] = { Key = k, Value = v }
            end
            table.sort(list, function(a, b)
              if ascending then return a.Value < b.Value end
              return a.Value > b.Value
            end)
            local page = {}
            for i = 1, math.min(#list, pageSize or 10) do
              page[i] = list[i]
            end
            return {
              GetCurrentPage = function() return page end,
            }
          end,
        }
      end
      return orderedStores[name]
    end

    local services = {
      World = {
        GetServerTime = function() return serverTime end,
        CreateUnit = function() return { SetAttribute = function() end, Destroy = function() end } end,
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
      DataStoreService = {
        GetDataStore = function()
          return {
            GetAsync = function() return nil end,
            SetAsync = function() end,
          }
        end,
        GetOrderedDataStore = function(_, name)
          return get_mock_ordered(name)
        end,
      },
    }

    local env = {
      Enums = {
        ControllerStateType = { EggyLiftStart = 1, Climbing = 2, EggyRush = 3, EggyRoll = 4, Jumping = 5 },
        RaycastFilterType = { Exclude = 0 },
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function()
          return {
            OnServerEvent = make_signal(),
            FireAllClients = function() end,
            FireClient = function() end,
          }
        end,
      },
      game = {
        GetService = function(_, name) return services[name] end,
        BindToClose = function(_, fn) closeCallbacks[#closeCallbacks + 1] = fn end,
      },
    }

    local function add_se_player(uid)
      local char = {
        pos = { x = 0, y = 2, z = 0 },
        yaw = 0,
        Controller = { Health = 0, MaxHealth = 0, WalkSpeed = 0, SetStateEnabled = function() end },
        GetPosition = function(self) return self.pos end,
        GetYaw = function(self) return self.yaw end,
        SetPosition = function(self, v) self.pos = v end,
        SetAttribute = function() end,
        EnableFresnelEffect = function() end,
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
      return p
    end

    local started = SeHost.start(env)
    add_se_player("se_k")
    add_se_player("se_v")
    local pk = started.runtime:get_player("se_k")
    local pv = started.runtime:get_player("se_v")

    pk.invulnerableEnd = 0.0
    pk.protectedEnd = 0.0
    pv.invulnerableEnd = 0.0
    pv.protectedEnd = 0.0
    pv.blades = {}
    for b = 1, pv.stats.bladeCount do
      pv.blades[b] = 0
    end
    pv.health = 1
    serverTime = serverTime + Config.FIXED_DT
    local ang = Geometry.base_angle(pk.anchor, serverTime - Config.FIXED_DT * 0.5)
    playerById["se_k"].Character.pos = { x = 0.0, y = 2.0, z = 45.0 }
    playerById["se_v"].Character.pos = { x = 2.0 * math.cos(ang), y = 2.0, z = 45.0 + 2.0 * math.sin(ang) }
    heartbeat:Fire(Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.DEAD, pv.state)
    started.runtime:respawn_player("se_v", Config.RESPAWN_MODE.AUTO, serverTime)

    for _, fn in ipairs(closeCallbacks) do
      fn()
    end

    assert.are.equal(1, orderedStores[Config.BOARD_STORE_NAMES.KILL].data.se_k)
    assert.are.equal(1, orderedStores[Config.BOARD_STORE_NAMES.RESPAWN].data.se_v)

    local topKills = started.host.load_board_top("kill", 10)
    assert.are.equal(1, #topKills)
    assert.are.equal("se_k", topKills[1].userId)
    assert.are.equal(1, topKills[1].score)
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
    local rt = Runtime.new(host)
    local hud = HudController.new({ localUserId = "u1" })
    local origBroadcastUi = host.broadcast_ui
    host.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      hud:on_state_message(payload)
    end

    assert.is_true(host:get_board_top_reads() >= 2)
    rt:on_player_join("u1", "P1")
    host:tick_frames(rt, 90, 1 / 30)
    local boardsInit = hud:get_leaderboards()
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
    local boardsAfter = hud:get_leaderboards()
    assert.are.equal("new_king", boardsAfter.boards.kill.global[1].userId)
    assert.are.equal(150, boardsAfter.boards.kill.global[1].score)
    assert.are.equal("new_phoenix", boardsAfter.boards.respawn.global[1].userId)

    local store = LeaderboardStore.new(host)
    host:set_board_tops({
      kill = { { rank = 1, userId = "direct_top", score = 300 } },
      respawn = {},
    })
    for _ = 1, Config.BOARD_FLUSH_TICKS - 1 do
      local due = store:step_flush({}, 1.0, host)
      assert.is_false(due)
    end
    local due, flushRes = store:step_flush({}, 60.0, host)
    assert.is_true(due)
    assert.is_true(flushRes.skipped)
    assert.are.equal("direct_top", store.globalKillBoard[1].userId)
  end)
end)
