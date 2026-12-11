local Config = require("common.kernel.api").Config
local UiLayout = require("client.ui_kit.api").UiLayout
local LeaderTracker = require("client.world_fx.api").LeaderTracker
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

local function make_alive_snapshot(userId, x, z, y, isLeader)
  return {
    userId = userId,
    x = x,
    y = y or 2.0,
    z = z,
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_IsLeader = isLeader == true,
    },
  }
end

describe("blade100 LeaderTracker 单步榜首追踪与凹角安全区裁剪", function()
  it("构造校验：必须注入包含 world 端口的 WorldFx 适配器", function()
    assert.has_error(function()
      LeaderTracker.new(nil)
    end)
    assert.has_error(function()
      LeaderTracker.new({})
    end)
  end)

  it("优先匹配世界渲染快照中的实时榜首坐标，未命中时回退本局榜首状态；自身为榜首/阵亡/近距/无位置时隐藏", function()
    local renderInputCalls = 0
    local currentSnapshots = {}
    local cHost = MemoryWorldFxAdapter.new({
      local_user_id = "local_p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      get_player_render_inputs = function()
        renderInputCalls = renderInputCalls + 1
        return currentSnapshots
      end,
    })

    local tracker = LeaderTracker.new(cHost)

    -- 1. 快照为空时回退本局 fallbackLeader
    local fallbackLeader = {
      userId = "leader_remote",
      x = 40.0,
      y = 2.0,
      z = 0.0,
      state = Config.PLAYER_STATE.ALIVE,
    }
    local spec1 = tracker:compute(fallbackLeader)
    assert.are.equal(1, renderInputCalls)
    assert.is_true(spec1.visible)
    assert.is_near(1.0, spec1.alpha, 1e-6)
    assert.is_near(40.0, spec1.distance, 1e-6)
    assert.are.equal(40, spec1.distMeters)
    assert.are.equal("leader_remote", spec1.leaderUserId)
    assert.is_true(spec1.clamped)

    -- 2. 自身即为榜首（仅经 WorldFx 端口解析 localUserId）时隐藏
    local selfLeader = {
      userId = "local_p1",
      x = 50.0,
      y = 2.0,
      z = 0.0,
      state = Config.PLAYER_STATE.ALIVE,
    }
    local specSelf = tracker:compute(selfLeader)
    assert.is_false(specSelf.visible)
    assert.is_near(0.0, specSelf.alpha, 1e-6)

    -- 3. 世界快照中存在带 B_IsLeader 的实时单位时优先使用快照，且外部传入 snapshots 时零重复查询
    local snapLeader = make_alive_snapshot("leader_live", 0.0, 25.0, 2.0, true)
    local prevCalls = renderInputCalls
    local specLive = tracker:compute(selfLeader, { snapLeader })
    assert.are.equal(prevCalls, renderInputCalls, "外部传入 snapshots 时不得重复查询 get_player_render_inputs")
    assert.is_true(specLive.visible)
    assert.is_near(25.0, specLive.distance, 1e-6)
    assert.are.equal("leader_live", specLive.leaderUserId)

    -- 4. 榜首在快照中处于阵亡态时隐藏（不误用过期的本局存活态）
    local deadSnapLeader = {
      userId = "leader_live",
      x = 60.0,
      y = 2.0,
      z = 0.0,
      attrs = {
        B_State = Config.PLAYER_STATE.DEAD,
        B_IsLeader = true,
      },
    }
    local specDead = tracker:compute(fallbackLeader, { deadSnapLeader })
    assert.is_false(specDead.visible)
    assert.is_near(0.0, specDead.alpha, 1e-6)

    -- 5. 距离小于淡出阈值或同位置时隐藏
    local nearLeader = {
      userId = "leader_near",
      x = Config.LEADER_ARROW_FADE_DIST - 0.5,
      y = 2.0,
      z = 0.0,
      state = Config.PLAYER_STATE.ALIVE,
    }
    local specNear = tracker:compute(nearLeader, {})
    assert.is_false(specNear.visible)
    assert.is_near(0.0, specNear.alpha, 1e-6)

    -- 6. 无榜首或无本地位置时安全隐藏
    local specNone = tracker:compute(nil, {})
    assert.is_false(specNone.visible)

    local noPosHost = MemoryWorldFxAdapter.new({
      local_user_id = "local_p1",
      allow_nil_local_pos = true,
    })
    local noPosTracker = LeaderTracker.new(noPosHost)
    local specNoPos = noPosTracker:compute(fallbackLeader, {})
    assert.is_false(specNoPos.visible)
  end)

  it("结合 WorldFx 投影参数完成 3D 到 UI 投影（含相机背后 z<0 翻转）与多画幅凹角安全区裁剪", function()
    local cases = {
      { name = "16:9", sw = 1920, sh = 1080 },
      { name = "20:9", sw = 2402, sh = 1080 },
      { name = "4:3",  sw = 1920, sh = 1441 },
      { name = "19:9", sw = 2280, sh = 1080 },
    }

    for _, cfg in ipairs(cases) do
      local layout = UiLayout.Compute(cfg.sw, cfg.sh)
      local scale = layout.scale
      local arrowHalf = 21 * scale
      local distHalfW = 34 * scale
      local distHalfH = 11 * scale
      local joy = layout.zones.joystick
      local jump = layout.zones.jump

      local currentScreenPoint = { x = cfg.sw * 0.5, y = cfg.sh * 0.5, z = 10.0 }
      local cHost = MemoryWorldFxAdapter.new({
        local_user_id = "local_p1",
        local_pos = { x = 0.0, y = 2.0, z = 0.0 },
        get_leader_view_params = function()
          return {
            localUserId = "local_p1",
            viewportWidth = cfg.sw,
            viewportHeight = cfg.sh,
            screenPoint = currentScreenPoint,
          }
        end,
      })
      local tracker = LeaderTracker.new(cHost)
      local leader = {
        userId = "leader_1",
        x = 60.0,
        y = 2.0,
        z = 0.0,
        state = Config.PLAYER_STATE.ALIVE,
      }

      -- 360° 全方向（含左下摇杆凹角与右下跳跃键凹角）扫描校验
      for deg = 0, 355, 10 do
        local rad = math.rad(deg)
        currentScreenPoint.x = cfg.sw * (0.5 + 0.9 * math.cos(rad))
        currentScreenPoint.y = cfg.sh * (0.5 + 0.9 * math.sin(rad))
        currentScreenPoint.z = 15.0

        local spec = tracker:compute(leader, {}, layout)
        assert.is_true(spec.visible, cfg.name .. "@" .. deg)
        assert.is_true(spec.clamped, cfg.name .. "@" .. deg)
        assert.is_near(spec.edgeX, spec.clampedX, 1e-6)
        assert.is_near(spec.edgeY, spec.clampedY, 1e-6)

        -- 与 UiLayout.ClampLeaderArrow(rawEdgeX, rawEdgeY, layout, 46*scale) 像素级一致
        local expectX, expectY = UiLayout.ClampLeaderArrow(spec.rawEdgeX, spec.rawEdgeY, layout, 46 * scale)
        assert.is_near(expectX, spec.clampedX, 1e-6, cfg.name .. "@" .. deg)
        assert.is_near(expectY, spec.clampedY, 1e-6, cfg.name .. "@" .. deg)

        -- 箭头整体不侵入左下摇杆与右下跳跃键凹角
        local ax, ay = spec.clampedX, spec.clampedY
        assert.is_true(ax - arrowHalf >= layout.safeX - 0.5, cfg.name .. "@" .. deg .. " left")
        assert.is_true(ax + arrowHalf <= cfg.sw - layout.safeX + 0.5, cfg.name .. "@" .. deg .. " right")
        assert.is_true(ay + arrowHalf <= layout.topSafeY + 0.5, cfg.name .. "@" .. deg .. " top")
        assert.is_true(ay - arrowHalf >= (layout.safeBottom or 0) - 0.5, cfg.name .. "@" .. deg .. " bottom")

        local overlapJoy = (ax - arrowHalf < joy.x2 - 0.5) and (ay - arrowHalf < joy.y2 - 0.5)
        assert.is_false(overlapJoy, cfg.name .. "@" .. deg .. " 箭头侵入左下摇杆凹角")
        local overlapJump = (ax + arrowHalf > jump.x1 + 0.5) and (ay - arrowHalf < jump.y2 - 0.5)
        assert.is_false(overlapJump, cfg.name .. "@" .. deg .. " 箭头侵入右下跳跃键凹角")

        -- 距离胶囊不超出安全底边与左右安全边
        assert.is_true(spec.distY - distHalfH >= (layout.safeBottom or 0) - 0.5, cfg.name .. "@" .. deg .. " distY")
        assert.is_true(ax - distHalfW >= layout.safeX - 0.5, cfg.name .. "@" .. deg .. " distLeft")
        assert.is_true(ax + distHalfW <= cfg.sw - layout.safeX + 0.5, cfg.name .. "@" .. deg .. " distRight")
      end

      -- 相机背后（z < 0）：投影点在 EUI 右上象限，翻转后应落到左下安全区且朝向第三象限
      currentScreenPoint.x = cfg.sw * 0.85
      currentScreenPoint.y = cfg.sh * 0.80
      currentScreenPoint.z = -12.0
      local behindSpec = tracker:compute(leader, {}, layout)
      assert.is_true(behindSpec.visible)
      assert.is_true(behindSpec.clampedX < cfg.sw * 0.5)
      assert.is_true(behindSpec.clampedY < cfg.sh * 0.5)
      assert.is_true(behindSpec.screenAngleDeg > 90 and behindSpec.screenAngleDeg < 180)
    end
  end)
end)
