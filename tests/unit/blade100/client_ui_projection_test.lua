local UiProjection = require("client.ui_kit.api").UiProjection
local RelayoutEnv = require("tests.support.relayout_test_env")
local WorldAdapter = require("client.world_fx.api").WorldAdapter

local function new_state(overrides)
  local state = {
    vpW = 1254,
    vpH = 564,
    devW = 2402,
    devH = 1080,
    sx = 600.0,
    sy = 200.0,
    depth = 15.0,
    vpCalls = 0,
    uiCalls = 0,
    convertCalls = 0,
    convertMode = "engine",
  }
  for k, v in pairs(overrides or {}) do
    state[k] = v
  end
  return state
end

local function new_projector(state)
  local bridge = {
    read_viewport_size = function()
      state.vpCalls = state.vpCalls + 1
      return state.vpW, state.vpH
    end,
    read_ui_canvas_size = function()
      state.uiCalls = state.uiCalls + 1
      return state.devW, state.devH
    end,
    world_to_screen = function()
      if state.worldToScreenFail then
        return nil
      end
      return state.sx, state.sy, state.depth
    end,
    convert_screen_to_ui = function(sx, sy)
      state.convertCalls = state.convertCalls + 1
      if state.convertMode == "error" then
        error("engine screen convert failed")
      end
      if state.convertMode == "nan" then
        return 0 / 0, 0 / 0
      end
      return sx * (state.devW / state.vpW), (state.vpH - sy) * (state.devH / state.vpH)
    end,
  }
  if state.convertMode == "missing" then
    bridge.convert_screen_to_ui = nil
  end
  return UiProjection.new(bridge)
end

describe("Issue #184 共享世界坐标→UI 画布投影能力", function()
  it("有效投影输出 UI 画布坐标与深度，镜头背后与无效投影返回不可见", function()
    local state = new_state()
    local projector = new_projector(state)
    local ux, uy, depth, visible = projector:project(1.0, 2.0, 3.0)
    assert.is_true(visible)
    assert.are.equal(15.0, depth)
    assert.is_near(state.sx * (state.devW / state.vpW), ux, 1e-6)
    assert.is_near((state.vpH - state.sy) * (state.devH / state.vpH), uy, 1e-6)
    assert.are.equal(1, state.convertCalls)

    state.depth = -8.0
    local bx, by, bd, bv = projector:project(1.0, 2.0, 3.0)
    assert.is_false(bv)
    assert.are.equal(-8.0, bd)
    assert.is_near(ux, bx, 1e-6)
    assert.is_near(uy, by, 1e-6)

    state.depth = 0.0
    local _, _, _, zeroVisible = projector:project(1.0, 2.0, 3.0)
    assert.is_false(zeroVisible)

    state.depth = 15.0
    state.worldToScreenFail = true
    local nx, ny, nd, nv = projector:project(1.0, 2.0, 3.0)
    assert.is_nil(nx)
    assert.is_nil(ny)
    assert.is_nil(nd)
    assert.is_false(nv)

    state.worldToScreenFail = false
    local _, _, _, nanVisible = projector:project(0 / 0, 2.0, 3.0)
    assert.is_false(nanVisible)
  end)

  it("屏幕到 UI 画布换算优先引擎路径，缺失、抛错或非有限值时按比例缩放与 Y 轴翻转兜底一致", function()
    local priority = new_state()
    local priorityProjector = UiProjection.new({
      read_viewport_size = function() return priority.vpW, priority.vpH end,
      read_ui_canvas_size = function() return priority.devW, priority.devH end,
      world_to_screen = function() return priority.sx, priority.sy, priority.depth end,
      convert_screen_to_ui = function(sx, sy) return sx + 7.0, sy + 9.0 end,
    })
    local pux, puy = priorityProjector:project(1.0, 2.0, 3.0)
    assert.are.equal(priority.sx + 7.0, pux)
    assert.are.equal(priority.sy + 9.0, puy)

    local configs = {
      { vpW = 1254, vpH = 564, devW = 2402, devH = 1080 },
      { vpW = 1185, vpH = 889, devW = 1920, devH = 1441 },
    }
    local samples = {
      { 0.90, 0.15, 10.0 },
      { 0.10, 0.85, 10.0 },
      { 0.50, 0.05, 10.0 },
      { 1.25, -0.15, 10.0 },
      { 0.80, 0.25, -8.0 },
    }
    for _, cfg in ipairs(configs) do
      for _, sp in ipairs(samples) do
        local es = new_state(cfg)
        es.sx, es.sy, es.depth = cfg.vpW * sp[1], cfg.vpH * sp[2], sp[3]
        local eux, euy, ed, ev = new_projector(es):project(1.0, 2.0, 3.0)
        for _, mode in ipairs({ "missing", "error", "nan" }) do
          local fs = new_state(cfg)
          fs.sx, fs.sy, fs.depth = es.sx, es.sy, es.depth
          fs.convertMode = mode
          local fux, fuy, fd, fv = new_projector(fs):project(1.0, 2.0, 3.0)
          assert.is_near(eux, fux, 1e-6, mode .. " 兜底 x 须与引擎路径一致")
          assert.is_near(euy, fuy, 1e-6, mode .. " 兜底 y 须与引擎路径一致")
          assert.are.equal(ed, fd)
          assert.are.equal(ev, fv)
        end
        assert.is_near(cfg.devW * sp[1], eux, 1e-6)
        assert.is_near(cfg.devH * (1.0 - sp[2]), euy, 1e-6)
      end
    end
  end)

  it("同帧分辨率快照只读取一次视口与 EUI 设备分辨率并跨多次投影复用", function()
    local state = new_state()
    local projector = new_projector(state)
    projector:begin_frame()
    assert.are.equal(1, state.vpCalls)
    assert.are.equal(1, state.uiCalls)
    local uiW, uiH = projector:ui_canvas_size()
    assert.are.equal(state.devW, uiW)
    assert.are.equal(state.devH, uiH)
    for i = 1, 5 do
      local ux, uy, depth, visible = projector:project(i, 2.0, 3.0)
      assert.is_true(visible)
      assert.are.equal(15.0, depth)
      assert.is_true(ux ~= nil and uy ~= nil)
    end
    assert.are.equal(1, state.vpCalls)
    assert.are.equal(1, state.uiCalls)

    projector:end_frame()
    projector:project(1.0, 2.0, 3.0)
    assert.are.equal(2, state.vpCalls)
    assert.are.equal(2, state.uiCalls)
    projector:project(1.0, 2.0, 3.0)
    assert.are.equal(3, state.vpCalls)
  end)

  it("多画幅尺寸下共享投影按设备分辨率与视口比例换算一致", function()
    local configs = {
      { vpW = 1185, vpH = 889, devW = 1920, devH = 1441 },
      { vpW = 1254, vpH = 783, devW = 1920, devH = 1199 },
      { vpW = 1254, vpH = 705, devW = 1922, devH = 1080 },
      { vpW = 1254, vpH = 594, devW = 2280, devH = 1080 },
      { vpW = 1254, vpH = 564, devW = 2402, devH = 1080 },
      { vpW = 1362, vpH = 889, devW = 1920, devH = 1254 },
    }
    for _, cfg in ipairs(configs) do
      local state = new_state(cfg)
      state.convertMode = "missing"
      state.sx = cfg.vpW * 0.25
      state.sy = cfg.vpH * 0.75
      local ux, uy, depth, visible = new_projector(state):project(1.0, 2.0, 3.0)
      assert.is_true(visible)
      assert.are.equal(15.0, depth)
      assert.is_near(cfg.devW * 0.25, ux, 1e-6)
      assert.is_near(cfg.devH * 0.25, uy, 1e-6)
    end
  end)

  it("WorldAdapter 世界端口提供共享投影与同帧分辨率快照", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 2402, sh = 1080, camW = 1254, camH = 564 })
    local cam = fx.env.game:GetService("CameraService")
    local projectLookups = 0
    cam.WorldToScreenPoint = nil
    local function world_to_screen()
      return { x = 600.0, y = 200.0, z = 15.0 }, true
    end
    setmetatable(cam, {
      __index = function(_, key)
        if key == "WorldToScreenPoint" then
          projectLookups = projectLookups + 1
          return world_to_screen
        end
      end,
    })
    local uis = fx.env.game:GetService("UserInputService")
    uis.ConvertScreenToUIPosition = function(_, sp)
      return { x = sp.x * (2402 / 1254), y = (564 - sp.y) * (1080 / 564) }
    end
    local em = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager
    local origGetRes = em.GetDeviceResolution
    local resCalls = 0
    em.GetDeviceResolution = function()
      resCalls = resCalls + 1
      return origGetRes()
    end

    local adapter = WorldAdapter.new({ env = fx.env, isStudio = false })
    assert.is_function(adapter.world.begin_ui_projection_frame)
    assert.is_function(adapter.world.end_ui_projection_frame)
    assert.is_function(adapter.world.project_world_to_ui)
    adapter.world.begin_ui_projection_frame()
    assert.are.equal(1, resCalls)
    local ux, uy, depth, visible, supported = adapter.world.project_world_to_ui(1.0, 2.0, 3.0)
    assert.is_true(visible)
    assert.is_true(supported)
    assert.are.equal(15.0, depth)
    assert.is_near(600.0 * (2402 / 1254), ux, 1e-6)
    assert.is_near((564 - 200.0) * (1080 / 564), uy, 1e-6)
    assert.are.equal(1, projectLookups)
    adapter.world.project_world_to_ui(12.0, 3.0, 4.0)
    assert.are.equal(2, projectLookups)
    local vp = adapter.world.get_leader_view_params({ x = 1.0, y = 2.0, z = 3.0 })
    assert.are.equal(2402, vp.viewportWidth)
    assert.are.equal(1080, vp.viewportHeight)
    assert.is_table(vp.screenPoint)
    assert.is_near(ux, vp.screenPoint.x, 1e-6)
    assert.is_near(uy, vp.screenPoint.y, 1e-6)
    assert.are.equal(3, projectLookups)
    assert.are.equal(1, resCalls)
    adapter.world.end_ui_projection_frame()
    adapter.world.project_world_to_ui(1.0, 2.0, 3.0)
    assert.are.equal(4, projectLookups)
    assert.are.equal(2, resCalls)
    adapter.destroy()
  end)
end)
