local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local BladeRenderer = require("client.blade100.blade_renderer")
local HudController = require("client.blade100.hud_controller")
local ClientInit = require("client.blade100.init")

local function make_fake_client_host(opts)
  opts = opts or {}
  local now = opts.start_time or 0.0
  local localPos = opts.local_pos or { x = 0.0, y = 2.0, z = 0.0 }
  local snapshots = opts.snapshots or {}
  local iceInputs = opts.ice_inputs or {}

  local nextBladeId = 0
  local nextIceId = 0
  local createdBlades = {}
  local createdIces = {}

  local host = {}
  function host.get_server_time() return now end
  function host.get_local_position() return localPos.x, localPos.y, localPos.z end
  function host.get_player_render_inputs() return snapshots end
  function host.get_ice_render_inputs() return iceInputs end

  function host.create_blade_unit()
    nextBladeId = nextBladeId + 1
    local u = { id = nextBladeId, visible = false, lastSpec = nil }
    createdBlades[#createdBlades + 1] = u
    return u
  end

  function host.update_blade_unit(unit, spec)
    unit.visible = true
    unit.lastSpec = spec
  end

  function host.hide_blade_unit(unit)
    unit.visible = false
  end

  function host.create_ice_unit()
    nextIceId = nextIceId + 1
    local u = { id = nextIceId, visible = false, lastSpec = nil }
    createdIces[#createdIces + 1] = u
    return u
  end

  function host.update_ice_unit(unit, spec)
    unit.visible = true
    unit.lastSpec = spec
  end

  function host.hide_ice_unit(unit)
    unit.visible = false
  end

  function host:set_snapshots(s) snapshots = s end
  function host:set_ice_inputs(i) iceInputs = i end
  function host:get_created_blades() return createdBlades end
  function host:get_created_ices() return createdIces end
  return host
end

describe("blade100 client visual tiers & HUD controller", function()
  it("按刀等级渲染不同外观分级（tier、颜色与刀身宽度缩放）", function()
    local function snap_with_level(lv)
      return {
        userId = "p1",
        x = 0.0,
        y = 2.0,
        z = 0.0,
        attrs = {
          B_State = Config.PLAYER_STATE.ALIVE,
          B_AnchorTime = 0.0,
          B_AnchorTheta = 0.0,
          B_Omega = math.rad(90),
          B_Count = 1,
          B_Len = 3.0,
          B_Level = lv,
          B_Mask = 1,
          B_ShieldEnd = 0.0,
          B_IsLeader = false,
        },
      }
    end

    local cHost = make_fake_client_host({ snapshots = { snap_with_level(1) } })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local u = cHost:get_created_blades()[1]
    assert.are.equal(1, u.lastSpec.tier)
    local tier1Color = u.lastSpec.color

    cHost:set_snapshots({ snap_with_level(4) })
    renderer:on_frame()
    assert.are.equal(2, u.lastSpec.tier)
    assert.are_not.same(tier1Color, u.lastSpec.color)

    cHost:set_snapshots({ snap_with_level(6) })
    renderer:on_frame()
    assert.are.equal(3, u.lastSpec.tier)

    cHost:set_snapshots({ snap_with_level(10) })
    renderer:on_frame()
    assert.are.equal(4, u.lastSpec.tier)
    assert.is_true(u.lastSpec.thicknessScale > 1.0)
    assert.is_true(u.lastSpec.glowIntensity > 0)
  end)

  it("按普通/稀有冰封分层池化渲染外观差异（金紫发光与尺度）", function()
    local cHost = make_fake_client_host({
      ice_inputs = {
        { id = "ice_1", kind = "normal", x = 10.0, y = 2.0, z = 0.0, hp = 30, maxHp = 30 },
        { id = "ice_2", kind = "rare", x = 15.0, y = 2.0, z = 0.0, hp = 80, maxHp = 80 },
        { id = "ice_far", kind = "rare", x = 120.0, y = 2.0, z = 0.0, hp = 80, maxHp = 80 },
      },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local ices = cHost:get_created_ices()
    assert.are.equal(2, #ices) -- ice_far 超出 60m 不创建

    local byId = {}
    for _, u in ipairs(ices) do
      byId[u.lastSpec.id] = u.lastSpec
    end
    assert.is_false(byId.ice_1.glow)
    assert.is_true(byId.ice_2.glow)
    assert.is_true(byId.ice_2.glowIntensity > 0)
    assert.is_true(byId.ice_2.scale > byId.ice_1.scale)
    assert.are_not.same(byId.ice_1.color, byId.ice_2.color)

    -- 移除 ice_1 后隐藏回收，再次出现复用池化单位
    cHost:set_ice_inputs({
      { id = "ice_2", kind = "rare", x = 15.0, y = 2.0, z = 0.0, hp = 40, maxHp = 80 },
    })
    renderer:on_frame()
    local visibleCnt = 0
    for _, u in ipairs(ices) do
      if u.visible then visibleCnt = visibleCnt + 1 end
    end
    assert.are.equal(1, visibleCnt)
  end)

  it("HudController 响应服务器属性同步更新战斗 HUD 并展示破冰/溢出/持有道具飘字", function()
    local hudUpdates = {}
    local tips = {}
    local hud = HudController.new({
      localUserId = "p1",
      update_hud = function(state) hudUpdates[#hudUpdates + 1] = state end,
      show_tips = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
    })

    hud:on_state_message({
      kind = "hud_stats",
      bladeLevel = 3,
      bladeMaxDur = 20,
      bladeCount = 4,
      aliveBladeCount = 4,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 6.9,
      health = 130,
      maxHealth = 130,
      shieldRemain = 5.0,
      heldItem = "Teleport",
      caps = { bladeLevel = false },
    })
    assert.are.equal(1, #hudUpdates)
    assert.are.equal(3, hud:get_hud_state().bladeLevel)
    assert.are.equal(20, hud:get_hud_state().bladeMaxDur)
    assert.are.equal("Teleport", hud:get_hud_state().heldItem)

    hud:on_fx_message({
      events = {
        { type = "ice_break", killerId = "other", dropKind = "upgrade", dropId = "blade_level", overflow = false },
        { type = "ice_break", killerId = "p1", dropKind = "upgrade", dropId = "blade_level", overflow = true, healAmount = 26 },
        { type = "ice_break", killerId = "p1", dropKind = "held", dropId = "Snowball" },
      },
    })
    assert.are.equal(2, #tips)
    assert.matches("溢出", tips[1].msg)
    assert.matches("冰雪球", tips[2].msg)
  end)

  it("ClientInit.start 绑定 RemoteEvent 状态/FX 通道并驱动 HUD 与渲染", function()
    local cHost = make_fake_client_host()
    local stateCb, fxCb
    local hudUpdates = {}

    local handles = ClientInit.start({
      clientHost = cHost,
      uiHost = {
        localUserId = "p1",
        update_hud = function(s) hudUpdates[#hudUpdates + 1] = s end,
        show_tips = function() end,
      },
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(onState, onFx)
        stateCb = onState
        fxCb = onFx
      end,
    })

    assert.is_not_nil(handles.hud)
    assert.is_not_nil(stateCb)
    assert.is_not_nil(fxCb)
    stateCb({ kind = "hud_stats", bladeLevel = 5, bladeMaxDur = 38 })
    assert.are.equal(1, #hudUpdates)
    assert.are.equal(5, handles.hud:get_hud_state().bladeLevel)
  end)
end)
