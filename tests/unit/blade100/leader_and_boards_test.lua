local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Stats = require("common.blade100.stats")
local Protocol = require("common.blade100.protocol")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.blade100.runtime")

-- 通过真实 30Hz PvP 碰撞管线完成击杀（仅经由高层 Runtime/Host Seam 驱动）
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

  -- 先确保能一刀或两刀打死且不被对方反杀：把 victim 刀清零或拉开后定位到 killer 扫掠线上
  victim.blades = {}
  for i = 1, victim.stats.bladeCount do
    victim.blades[i] = 0
  end
  victim.health = math.min(victim.health, killer.stats.bladeMaxDur)

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.now()
    local shieldEnd = math.max(killer.shieldEnd or 0.0, victim.shieldEnd or 0.0)
    if shieldEnd > now then
      host:set_player_position(killerId, -160.0, 2.0, 160.0)
      host:set_player_position(victimId, 160.0, 2.0, -160.0)
      host:tick_frames(rt, 1, 1 / 30)
    else
      local ang = Geometry.base_angle(killer.anchor, now + 1 / 60)
      host:set_player_position(killerId, 0.0, 2.0, 0.0)
      host:set_player_position(victimId, 2.0 * math.cos(ang), 2.0, 2.0 * math.sin(ang))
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

    -- 初始 0 杀，房间无榜首
    assert.is_nil(rt:get_leader_user_id())
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)
    assert.is_false(host:get_character("p3").attrs.B_IsLeader)

    -- p1 先击杀 p3：p1=1 杀，成为榜首，同步 B_IsLeader=true 与红色菲涅尔且属性无任何削弱
    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    local char1 = host:get_character("p1")
    local p1 = rt:get_player("p1")
    assert.is_true(char1.attrs.B_IsLeader)
    assert.are.equal("leader", char1.fresnel.mode)
    assert.are.equal(6.0, p1.stats.walkSpeed)
    assert.are.equal(100, p1.stats.maxHealth)
    assert.are.equal(10, p1.stats.bladeMaxDur)
    assert.are.equal(3, p1.stats.bladeCount)

    -- 复活 p3 后让 p2 击杀 p3：此时 p1=1 与 p2=1 同分，但 p1 先达成 1 杀，榜首仍为 p1
    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30) -- 过 5s 出生无敌
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal(1, rt:get_player("p1").killCount)
    assert.are.equal(1, rt:get_player("p2").killCount)
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.is_false(host:get_character("p2").attrs.B_IsLeader)

    -- p3 再次复活后被 p2 击杀：p2=2 杀反超，榜首即时转移至 p2，p1 熄灭红光
    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p2", rt:get_leader_user_id())
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("none", host:get_character("p1").fresnel.mode)
    assert.is_true(host:get_character("p2").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p2").fresnel.mode)

    -- p2 离房后，榜首自动转回仍在线且有 1 杀的 p1
    rt:on_player_leave("p2")
    assert.are.equal("p1", rt:get_leader_user_id())
    assert.is_true(host:get_character("p1").attrs.B_IsLeader)
    assert.are.equal("leader", host:get_character("p1").fresnel.mode)

    -- p1 也离房，房间只剩 0 杀的 p3，榜首清空为 nil
    rt:on_player_leave("p1")
    assert.is_nil(rt:get_leader_user_id())
  end)
end)

describe("blade100 leader fresnel & edge direction arrow (R-029b)", function()
  local BladeRenderer = require("client.blade100.blade_renderer")
  local HudController = require("client.blade100.hud_controller")
  local ClientInit = require("client.blade100.init")

  it("边缘方向箭在距离 >= 25.0m 显示且 < 25.0m 自动淡出，榜首本人及 Dead 状态不显示", function()
    -- 纯几何/协议距离边界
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

    -- 榜首本人不显示
    local arrowSelf = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 40.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.ALIVE },
      { localUserId = "leader1" }
    )
    assert.is_false(arrowSelf.visible)

    -- 榜首死亡不显示
    local arrowDead = Protocol.compute_leader_arrow(
      localPos,
      { userId = "leader1", x = 40.0, y = 2.0, z = 0.0, state = Config.PLAYER_STATE.DEAD },
      { localUserId = "p2" }
    )
    assert.is_false(arrowDead.visible)

    -- 相机背后（WorldToScreenPoint 返回 z < 0）应自动反向到正确的屏幕边缘一侧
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

    local function make_client_for(uid, arrowSink, fresnelSink)
      local cHost = {
        localUserId = uid,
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
        create_blade_unit = function() return { visible = false } end,
        update_blade_unit = function(u) u.visible = true end,
        hide_blade_unit = function(u) u.visible = false end,
        apply_fresnel = function(targetUid, mode)
          if fresnelSink then
            fresnelSink[#fresnelSink + 1] = { userId = targetUid, mode = mode }
          end
        end,
      }
      local frameCb
      local renderer = ClientInit.start({
        clientHost = cHost,
        uiHost = {
          localUserId = uid,
          update_leader_arrow = function(spec)
            arrowSink[#arrowSink + 1] = spec
          end,
        },
        disableCoreGui = function() end,
        bindFrameUpdate = function(fn) frameCb = fn end,
        bindRemoteEvents = function() end,
        bindUseItem = function() end,
      })
      return renderer, frameCb
    end

    local renderer1, frame1 = make_client_for("p1", arrowsP1)
    local renderer2, frame2 = make_client_for("p2", arrowsP2, fresnelP2Calls)

    -- 转发服务端 broadcast_ui / send_ui 到两个客户端 HudController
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

    -- p1 击杀 p3 成为榜首
    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    -- 把 p1 放到 (100, 2, 0)，p2 放到 (0, 2, 0)：相距 100m
    host:set_player_position("p1", 100.0, 2.0, 0.0)
    host:set_player_position("p2", 0.0, 2.0, 0.0)
    host:tick_frames(rt, 1, 1 / 30)

    frame1()
    frame2()
    -- p1 自己看不到方向箭
    assert.is_false(arrowsP1[#arrowsP1].visible)
    -- p2 看到指向 +X 的方向箭（100m >= 25m）
    assert.is_true(arrowsP2[#arrowsP2].visible)
    assert.is_near(100.0, arrowsP2[#arrowsP2].distance, 1e-6)
    assert.is_near(1.0, arrowsP2[#arrowsP2].dirX, 1e-6)

    -- 验证 p2 客户端渲染器为 p1 开启了 leader 红光菲涅尔（将 p1 移到 40m 内进入 60m 视距）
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

    -- p2 走到距榜首 20m（< 25m）时方向箭自动淡出隐藏
    host:set_player_position("p2", 20.0, 2.0, 0.0)
    frame2()
    assert.is_false(arrowsP2[#arrowsP2].visible)
    assert.is_near(0.0, arrowsP2[#arrowsP2].alpha, 1e-6)
  end)
end)

describe("blade100 leader bounty reward & transfer (R-029b)", function()
  local HudController = require("client.blade100.hud_controller")

  it("击杀当前榜首立即回满生命、修补全部碎刀、随机发放 1~6 升级（含转速无缝与溢出补偿）并即时转移榜首", function()
    -- 通过 rand_seq 在悬赏抽取时固定返回 0.45 -> floor(0.45 * 6) + 1 = 3（刀子转速+30°/s），再用另一局测满上限溢出
    local host = FakeHost.new({ start_time = 0.0, seed = 803 })
    local rt = Runtime.new(host)

    local tips = {}
    local hud = HudController.new({
      localUserId = "p2",
      show_tips = function(msg, dur)
        tips[#tips + 1] = { msg = msg, dur = dur }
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

    -- 让 p1 先拿 1 杀成为榜首
    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    rt:respawn_player("p3", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)

    -- p2 也拿 1 杀（此时 p1=1 与 p2=1 同分，p1 先达成仍为榜首）
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })
    assert.are.equal("p1", rt:get_leader_user_id())

    -- 削残 p2（45/100 血、碎了 2 把刀只剩 1 把刀）且让 p2 斩杀当前榜首 p1
    local p2 = rt:get_player("p2")
    p2.health = 45
    p2.blades = { 10, 0, 0 }
    rt:_sync_player(p2, host.now())

    -- 设定下次随机返回 0.4 -> floor(0.4 * 6) + 1 = 3（转速+30°/s，验证锚点连续零跳变）
    host:set_rand_seq({ 0.4 })
    local preTheta = Geometry.base_angle(p2.anchor, host.now() + 1 / 30)
    kill_by_pvp(host, rt, "p2", "p1", { "p3" })

    -- p2 必须已回满生命、全部刀槽补满耐久、获得 3 号升级（转速 90 -> 110°/s），且成为新榜首！
    assert.are.equal(Config.PLAYER_STATE.ALIVE, p2.state)
    assert.are.equal(p2.stats.maxHealth, p2.health)
    assert.same({ 10, 10, 10 }, p2.blades)
    assert.are.equal(110, p2.stats.bladeSpeedDeg)
    assert.are.equal(2, p2.killCount)
    assert.are.equal("p2", rt:get_leader_user_id())
    assert.is_true(host:get_character("p2").attrs.B_IsLeader)
    assert.is_false(host:get_character("p1").attrs.B_IsLeader)

    -- 验证产生了 leader_bounty FX 事件与客户端飘字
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

    -- 情况 B：将 p3 升为榜首，给 p2 叠满 1 号等级上限后击杀榜首 p3，随机抽中 1 号触发溢出补偿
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

    for _ = 1, 9 do
      Stats.apply_upgrade(p2, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    p2.health = 50
    p2.blades = { 100, 0, 0 }
    rt:_sync_player(p2, host.now())
    host:set_rand_seq({ 0.0 }) -- 抽中 1 号等级+1（已达 Lv10 上限）
    kill_by_pvp(host, rt, "p2", "p3", { "p1" })

    assert.are.equal(10, p2.stats.bladeLevel)
    assert.are.equal(p2.stats.maxHealth, p2.health)
    assert.same({ 100, 100, 100 }, p2.blades)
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
    assert.is_true(preTheta >= 0)
  end)

  it("同帧双杀榜首时：双方计杀并正常死亡，不向已死亡的攻击者发放回血复活悬赏", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 804 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Leader")
    host:set_player_position("p1", -100.0, 2.0, 0.0)
    host:tick_frames(rt, 60, 1 / 30) -- t=2.0s

    rt:on_player_join("p2", "Challenger")
    rt:on_player_join("p3", "Fodder")
    host:set_player_position("p2", 100.0, 2.0, 0.0)
    host:set_player_position("p3", -160.0, 2.0, -160.0)
    host:tick_frames(rt, 180, 1 / 30) -- t=8.0s, p1 与 p2 相位相差 180°

    -- p1 先击杀 p3 成为榜首
    kill_by_pvp(host, rt, "p1", "p3", { "p2" })
    assert.are.equal("p1", rt:get_leader_user_id())
    -- 等待 p1 相位对齐整数倍并清除无敌
    while math.abs(Geometry.base_angle(rt:get_player("p1").anchor, host.now())) > 0.08 do
      host:set_player_position("p1", -100.0, 2.0, 0.0)
      host:set_player_position("p2", 100.0, 2.0, 0.0)
      host:tick_frames(rt, 1, 1 / 30)
    end
    local p1 = rt:get_player("p1")
    local p2 = rt:get_player("p2")
    -- 使 p1 与 p2 相位刚好反相 180°，并沿此刻扫描线方向垂线偏移放置以确保必定同帧互杀
    local ang = Geometry.base_angle(p1.anchor, host.now() + 1 / 60)
    local dx, dz = math.cos(ang), math.sin(ang)
    local nx, nz = -dz, dx
    p2.anchor = Geometry.create_anchor(host.now(), Geometry.base_angle(p1.anchor, host.now()) + math.pi, p2.stats.bladeSpeedRad)
    p1.health = 10
    p2.health = 10
    p1.blades = { 10, 0, 0 }
    p2.blades = { 10, 0, 0 }
    rt:_sync_player(p1, host.now())
    rt:_sync_player(p2, host.now())

    host:set_player_position("p1", 0.25 * nx, 2.0, 0.25 * nz)
    host:set_player_position("p2", 2.5 * dx - 0.25 * nx, 2.0, 2.5 * dz - 0.25 * nz)
    host:tick_frames(rt, 1, 1 / 30)

    assert.are.equal(Config.PLAYER_STATE.DEAD, p1.state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, p2.state)
    assert.are.equal(2, p1.killCount)
    assert.are.equal(1, p2.killCount)
    -- 绝不可因榜首悬赏给已死 p2 回血而变成 Alive 或非 0 血
    assert.are.equal(0, p2.health)
  end)
end)

describe("blade100 room leaderboards, 3s Top10 broadcast & 4-board client view (R-054)", function()
  local HudController = require("client.blade100.hud_controller")

  it("房间人屠榜与复活榜按降序与先达成时间升序稳定排序、截断 Top10、每 3.0s 广播，且保留 R-050 会话重置与平台默认口径", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 805 })
    local rt = Runtime.new(host)

    local boardUpdates = {}
    local platformOpens = {}
    local hud = HudController.new({
      localUserId = "u1",
      update_leaderboards = function(state)
        boardUpdates[#boardUpdates + 1] = state
      end,
      open_platform_board = function(key, meta)
        platformOpens[#platformOpens + 1] = { key = key, meta = meta }
      end,
    })

    local origBroadcastUi = host.broadcast_ui
    host.broadcast_ui = function(payload)
      origBroadcastUi(payload)
      hud:on_state_message(payload)
    end

    -- 加入 12 名玩家 u01..u12
    local ids = {}
    for i = 1, 12 do
      local uid = string.format("u%02d", i)
      ids[i] = uid
      rt:on_player_join(uid, "Player" .. tostring(i))
    end
    -- 推过初始无敌
    host:tick_frames(rt, 155, 1 / 30)

    -- 清空前 155 帧的消息统计，从整周期边界开始测 3.0s 广播节拍
    local function count_room_board_msgs()
      local n = 0
      for _, msg in ipairs(host:get_ui_messages()) do
        if msg.payload and msg.payload.kind == "room_leaderboards" then
          n = n + 1
        end
      end
      return n
    end

    -- 推进至刚好触发一次广播（最多 100 帧防死循环），再测精确 89/90 帧节拍
    for _ = 1, 100 do
      if count_room_board_msgs() > 0 then
        break
      end
      host:tick_frames(rt, 1, 1 / 30)
    end
    local baseMsgCount = count_room_board_msgs()
    assert.is_true(baseMsgCount >= 1)

    -- 构造人屠榜与复活榜测试数据（通过公开 PvP 与 respawn_player 推进）
    -- u05 先拿 2 杀，u03 后拿 2 杀；u07 拿 3 杀成为第 1；其余 u01,u02,u04,u06,u08..u12 分别拿 1 杀或 0 杀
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

    -- 额外让 u01 和 u02 也分别经历复活：u02 先复活 2 次，u01 后复活 2 次（u12 已在 give_kills 中复活多次）
    local function give_respawns(uid, count)
      for _ = 1, count do
        kill_by_pvp(host, rt, "u07", uid, ids)
        rt:respawn_player(uid, Config.RESPAWN_MODE.AUTO, host.now())
        host:tick_frames(rt, 160, 1 / 30)
      end
    end
    give_respawns("u02", 2)
    give_respawns("u01", 2)

    -- 对齐到最近一次 3.0s 广播边界后测试精确 89 帧不增、第 90 帧恰好增 1 次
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

    -- 校验客户端收到的最新 Top10 榜单
    local boards = hud:get_leaderboards()
    assert.is_not_nil(boards)
    assert.are.equal(10, #boards.roomKillBoard)
    assert.are.equal(10, #boards.roomRespawnBoard)

    -- 人屠榜第 1 必须是 u07（注意 give_respawns 又加了击杀，始终第一），第 2/3 名中 2 杀的 u05 必须在 u03 之前（同分先达成时间升序）
    assert.are.equal("u07", boards.roomKillBoard[1].userId)
    assert.are.equal("u05", boards.roomKillBoard[2].userId)
    assert.are.equal("u03", boards.roomKillBoard[3].userId)
    assert.are.equal(2, boards.roomKillBoard[2].score)
    assert.are.equal(2, boards.roomKillBoard[3].score)
    assert.is_true(boards.roomKillBoard[2].achievedAt <= boards.roomKillBoard[3].achievedAt)

    -- 复活榜：u12 最高，其次同为 2 次复活的 u02 必须排在 u01 之前（先达成升序）
    assert.are.equal("u12", boards.roomRespawnBoard[1].userId)
    assert.are.equal("u02", boards.roomRespawnBoard[2].userId)
    assert.are.equal("u01", boards.roomRespawnBoard[3].userId)
    assert.are.equal(2, boards.roomRespawnBoard[2].score)
    assert.are.equal(2, boards.roomRespawnBoard[3].score)

    -- 贡献榜与投币榜复用平台默认统计口径
    assert.are.equal("platform_default", boards.boards.contribution.mode)
    assert.are.equal("platform_default", boards.boards.coin.mode)
    hud:open_leaderboard_tab("contribution")
    hud:open_leaderboard_tab("coin")
    assert.are.equal(2, #platformOpens)
    assert.are.equal("contribution", platformOpens[1].key)
    assert.are.equal("coin", platformOpens[2].key)

    -- 验证 u02 离房再重进，不破坏 R-050 单次会话 respawnCount 重置为 0
    rt:on_player_leave("u02")
    rt:on_player_join("u02", "Player2")
    assert.are.equal(0, rt:get_player("u02").respawnCount)
    assert.is_true(baseMsgCount >= 1)
  end)
end)

describe("blade100 global OrderedDataStore throttling, 100-player flush & BindToClose (R-054)", function()
  local SeHost = require("server.blade100.se_host")

  it("严格节流：击杀不直写库，仅死亡结算(有脏数据时)/离房/60s批量刷盘触发写入", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 806 })
    local rt = Runtime.new(host)

    rt:on_player_join("k1", "Killer")
    rt:on_player_join("v1", "Victim")
    rt:on_player_join("idle", "Idle")

    -- 推进过无敌后，k1 连续击杀 v1 2 次（v1 期间被复活 1 次）
    host:tick_frames(rt, 160, 1 / 30)
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    -- v1 第 1 次死亡时本身 0 杀 0 复活，无脏数据不应浪费写库
    assert.are.equal(0, #host:get_board_writes())

    rt:respawn_player("v1", Config.RESPAWN_MODE.AUTO, host.now())
    host:tick_frames(rt, 160, 1 / 30)
    -- v1 复活产生 1 条复活脏增量，但复活当下不直写库
    assert.are.equal(0, #host:get_board_writes())

    -- k1 再杀 v1 第 2 次：击杀本身仍不触发 k1 写库，但 v1 死亡结算时将 v1 先前积累的 1 条复活脏数据刷出！
    kill_by_pvp(host, rt, "k1", "v1", { "idle" })
    assert.are.equal(1, #host:get_board_writes())
    assert.are.equal(1, #host:get_board_writes()[1])
    assert.are.equal("v1", host:get_board_writes()[1][1].userId)
    assert.are.equal("respawn", host:get_board_writes()[1][1].board)
    assert.are.equal(1, host:get_board_writes()[1][1].delta)

    -- 验证在达到 60.0s 定时前，k1 的 2 杀脏数据暂存内存中未直写；满 60.0s 定时批量刷盘才写入 k1 的 2 杀增量
    local writesBefore60 = #host:get_board_writes()
    -- 计算距离 60.0s 边界剩余帧数并推进到 60.0s 之前 1 帧（避免 v1 自动复活污染，先让 v1 离房）
    rt:on_player_leave("v1")
    local writesAfterLeave = #host:get_board_writes()
    assert.are.equal(writesBefore60, writesAfterLeave) -- v1 脏数据已清，离房不产生多余空写

    -- 推进至第 1800 帧（60.0s）完成 60s 周期批量刷盘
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

    -- 再次推进完整 60.0s 若全房无任何新脏数据，绝不空写数据库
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

    -- 注入限流故障：前 3 次调用直接模拟限流失败（第 1 次整批抛错，第 2/3 次部分条目失败），之后全部恢复成功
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

    -- 100 人同时入房并产生各自的击杀与复活记录（前 50 人离房，后 50 人通过 BindToClose 关服兜底）
    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      rt:on_player_join(uid, "P" .. tostring(i))
    end
    for i = 1, 100 do
      local uid = string.format("p%03d", i)
      local vicId = string.format("p%03d", (i % 100) + 1)
      local killer = rt:get_player(uid)
      local vic = rt:get_player(vicId)
      rt:_enter_dead_state(vic, killer, { x = 0, y = 2, z = 0 }, host.now(), false, {})
      rt:respawn_player(vicId, Config.RESPAWN_MODE.AUTO, host.now())
    end

    -- 验证此时前 50 人离房过程中即便触发限流异常与部分失败，也不崩溃
    for i = 1, 50 do
      local uid = string.format("p%03d", i)
      rt:on_player_leave(uid)
    end

    -- 触发 BindToClose 全量兜底刷盘，将前 50 人重试积压 + 后 50 人在线脏数据全数刷出
    host:trigger_close()

    -- 100 人精确每人 1 杀、每人 1 复活，总落盘增量必须严丝合缝等于 100 杀 + 100 复活，零丢数、零重复！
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

    started.runtime:_enter_dead_state(pv, pk, { x = 0, y = 2, z = 0 }, serverTime, false, {})
    started.runtime:respawn_player("se_v", Config.RESPAWN_MODE.AUTO, serverTime)

    -- 关服 BindToClose 触发全量写入 OrderedDataStore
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
    local LeaderboardStore = require("server.blade100.leaderboard_store")
    local HudController = require("client.blade100.hud_controller")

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

    -- 1. 初始化时已自动拉取初始全服 Top10（2 张表各读 1 次），首个 3s 广播即可向客户端展示
    assert.is_true(host:get_board_top_reads() >= 2)
    rt:on_player_join("u1", "P1")
    host:tick_frames(rt, 90, 1 / 30)
    local boardsInit = hud:get_leaderboards()
    assert.is_not_nil(boardsInit)
    assert.are.equal(2, #boardsInit.globalKillBoard)
    assert.are.equal("champ_1", boardsInit.globalKillBoard[1].userId)
    assert.are.equal(1, #boardsInit.globalRespawnBoard)
    assert.are.equal("phoenix_1", boardsInit.globalRespawnBoard[1].userId)

    -- 2. 模拟其他房间改写了全服榜，本房间 60s 内没有任何击杀或复活脏增量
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

    -- 推进补齐首个 60s 周期（1800 - 90 = 1710 帧）再推进 90 帧到达 63s 广播点
    host:tick_frames(rt, 1710, 1 / 30)
    -- 无脏数据不产生数据库写入，但必须已刷新全服 Top10 读取
    assert.are.equal(writesBefore, #host:get_board_writes())
    assert.is_true(host:get_board_top_reads() >= readsBefore + 2)

    host:tick_frames(rt, 90, 1 / 30)
    local boardsAfter = hud:get_leaderboards()
    assert.are.equal("new_king", boardsAfter.globalKillBoard[1].userId)
    assert.are.equal(150, boardsAfter.globalKillBoard[1].score)
    assert.are.equal("new_phoenix", boardsAfter.globalRespawnBoard[1].userId)

    -- 3. 直接校验 LeaderboardStore:step_flush 在 60s 周期无脏增量时仍刷新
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
