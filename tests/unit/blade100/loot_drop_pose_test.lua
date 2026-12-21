local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local WorldAdapter = require("client.world_fx.api").WorldAdapter

local function make_signal()
  local listeners = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    listeners[#listeners + 1] = entry
    return { Disconnect = function() entry.active = false end }
  end
  function sig:Fire(...)
    for i = 1, #listeners do
      if listeners[i].active then
        listeners[i].fn(...)
      end
    end
  end
  return sig
end

local function make_matrix_cframe_lib(exposeGetComponents, yawSign)
  local sign = yawSign or 1.0
  local mt = {}
  local function wrap(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    local cf = {
      x = x, y = y, z = z,
      r00 = r00, r01 = r01, r02 = r02,
      r10 = r10, r11 = r11, r12 = r12,
      r20 = r20, r21 = r21, r22 = r22,
    }
    if exposeGetComponents then
      function cf:GetComponents()
        return self.x, self.y, self.z,
          self.r00, self.r01, self.r02,
          self.r10, self.r11, self.r12,
          self.r20, self.r21, self.r22
      end
    end
    return setmetatable(cf, mt)
  end
  mt.__mul = function(a, b)
    return wrap(
      a.x + a.r00 * b.x + a.r01 * b.y + a.r02 * b.z,
      a.y + a.r10 * b.x + a.r11 * b.y + a.r12 * b.z,
      a.z + a.r20 * b.x + a.r21 * b.y + a.r22 * b.z,
      a.r00 * b.r00 + a.r01 * b.r10 + a.r02 * b.r20,
      a.r00 * b.r01 + a.r01 * b.r11 + a.r02 * b.r21,
      a.r00 * b.r02 + a.r01 * b.r12 + a.r02 * b.r22,
      a.r10 * b.r00 + a.r11 * b.r10 + a.r12 * b.r20,
      a.r10 * b.r01 + a.r11 * b.r11 + a.r12 * b.r21,
      a.r10 * b.r02 + a.r11 * b.r12 + a.r12 * b.r22,
      a.r20 * b.r00 + a.r21 * b.r10 + a.r22 * b.r20,
      a.r20 * b.r01 + a.r21 * b.r11 + a.r22 * b.r21,
      a.r20 * b.r02 + a.r21 * b.r12 + a.r22 * b.r22
    )
  end
  local lib = {}
  function lib.New(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    if type(x) == "table" then
      return wrap(x.x, x.y, x.z, 1, 0, 0, 0, 1, 0, 0, 0, 1)
    end
    if r00 ~= nil then
      return wrap(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    end
    return wrap(x, y, z, 1, 0, 0, 0, 1, 0, 0, 0, 1)
  end
  function lib.FromEulerAnglesXYZ(rx, ry, rz)
    local cx, sx = math.cos(rx), math.sin(rx)
    local cy, sy = math.cos(ry), math.sin(ry)
    local cz, sz = math.cos(rz), math.sin(rz)
    local mx = wrap(0, 0, 0, 1, 0, 0, 0, cx, -sx, 0, sx, cx)
    local my = wrap(0, 0, 0, cy, 0, sign * sy, 0, 1, 0, -sign * sy, 0, cy)
    local mz = wrap(0, 0, 0, cz, -sz, 0, sz, cz, 0, 0, 0, 1)
    return mx * my * mz
  end
  return lib
end

local function make_minimal_adapter_env(cframeLib)
  local worldChildAdded = make_signal()
  local worldChildRemoved = make_signal()
  local world = {
    ChildAdded = worldChildAdded,
    ChildRemoved = worldChildRemoved,
    GetChildren = function() return {} end,
    GetServerTime = function() return 100.0 end,
  }
  local players = {
    LocalPlayer = nil,
    GetPlayers = function() return {} end,
    PlayerAdded = make_signal(),
    PlayerRemoving = make_signal(),
  }
  return {
    env = {
      game = {
        GetService = function(_, name)
          if name == "World" then return world end
          if name == "Players" then return players end
          return nil
        end,
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      CFrame = cframeLib,
    },
    worldChildAdded = worldChildAdded,
    worldChildRemoved = worldChildRemoved,
  }
end

describe("loot drop pose & matrix composition", function()
  it("loot_drop_visual_spec 零分配透传姿态配置引用", function()
    local spec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    local cfg = Config.LOOT_DROP_VISUALS.max_health
    assert.are.equal(cfg.rotationOffset, spec.rotationOffset)
    assert.are.equal(cfg.pivotOffset, spec.pivotOffset)
    assert.is_true(Protocol.is_nonzero_vec3(spec.rotationOffset))
    assert.is_true(Protocol.is_nonzero_vec3(spec.pivotOffset))
    assert.is_false(Protocol.is_nonzero_vec3(nil))
    assert.is_false(Protocol.is_nonzero_vec3({ x = 0, y = 0, z = 0 }))
  end)

  it("compose_yaw_rest_components 在 yawSign = +1 与 -1 及多组 3 轴欧拉角下保持刚体正交、零偏心且与 CFrame 乘法严格一致", function()
    local testRotations = {
      Config.LOOT_DROP_VISUALS.max_health.rotationOffset,
      { x = 0.4, y = -0.7, z = 1.1 },
    }
    local px, py, pz = 0.15, 0.525, -0.2
    for _, yawSign in ipairs({ 1.0, -1.0 }) do
      local cfLib = make_matrix_cframe_lib(true, yawSign)
      for _, rot in ipairs(testRotations) do
        local restCf = cfLib.FromEulerAnglesXYZ(rot.x, rot.y, rot.z)
        local _, _, _, a00, a01, a02, a10, a11, a12, a20, a21, a22 = restCf:GetComponents()
        for _, deg in ipairs({ 0, 45, 90, 180, 270, 315 }) do
          local rad = math.rad(deg)
          local tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22 = Protocol.compose_yaw_rest_components(
            10.0, 2.0, -5.0, rad, yawSign,
            a00, a01, a02, a10, a11, a12, a20, a21, a22,
            px, py, pz
          )
          local refCf = cfLib.New(10.0, 2.0, -5.0) * cfLib.FromEulerAnglesXYZ(0.0, rad, 0.0) * restCf * cfLib.New(-px, -py, -pz)
          local expected = { refCf:GetComponents() }
          local actual = { tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22 }
          for i = 1, 12 do
            assert.is_true(math.abs(actual[i] - expected[i]) < 1e-6)
          end
          local wx = tx + m00 * px + m01 * py + m02 * pz
          local wy = ty + m10 * px + m11 * py + m12 * pz
          local wz = tz + m20 * px + m21 * py + m22 * pz
          assert.is_true(math.abs(wx - 10.0) < 1e-6)
          assert.is_true(math.abs(wy - 2.0) < 1e-6)
          assert.is_true(math.abs(wz - (-5.0)) < 1e-6)
          local det = m00 * (m11 * m22 - m12 * m21)
            - m01 * (m10 * m22 - m12 * m20)
            + m02 * (m10 * m21 - m11 * m20)
          assert.is_true(math.abs(det - 1.0) < 1e-6)
        end
      end
    end
  end)

  it("WorldAdapter 快速 12 分量路径与欧拉回退路径在 yawSign=+1/-1 下严格一致，且精确还原服务端首帧偏移", function()
    local mhSpec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    local px, py, pz = mhSpec.pivotOffset.x, mhSpec.pivotOffset.y, mhSpec.pivotOffset.z
    local phase = VisualAssets.loot_drop_hover_phase("mh_1")

    local function run_adapter_path(exposeGetComponents, yawSign)
      local lib = make_matrix_cframe_lib(exposeGetComponents, yawSign)
      local fx = make_minimal_adapter_env(lib)
      local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
      local initCf = lib.New(8.0, mhSpec.offsetY, -4.0)
        * lib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
        * lib.New(-px, -py, -pz)
      local pivots = {}
      local drop = {
        Name = "LootDrop_mh_1",
        Parent = true,
        Position = { x = initCf.x, y = initCf.y, z = initCf.z },
        GetPivot = function() return initCf end,
        GetAttribute = function(_, k)
          if k == Config.ATTRS.DROP_REWARD_ID then
            return "max_health"
          end
          return nil
        end,
        PivotTo = function(_, cf) pivots[#pivots + 1] = cf end,
      }
      adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
      fx.worldChildAdded:Fire(drop)
      for i = 0, 7 do
        adapter.visuals.step_loot_drop_hover(i * 0.5, 0.0, 0.0)
      end
      adapter.destroy()
      return pivots
    end

    for _, yawSign in ipairs({ 1.0, -1.0 }) do
      local fastPivots = run_adapter_path(true, yawSign)
      local fallbackPivots = run_adapter_path(false, yawSign)
      assert.are.equal(8, #fastPivots)
      assert.are.equal(#fastPivots, #fallbackPivots)
      for i = 1, #fastPivots do
        local a, b = fastPivots[i], fallbackPivots[i]
        for _, field in ipairs({ "x", "y", "z", "r00", "r01", "r02", "r10", "r11", "r12", "r20", "r21", "r22" }) do
          assert.is_true(math.abs(a[field] - b[field]) < 1e-5, "fast vs fallback mismatch on " .. field)
        end
        local expectedY = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, (i - 1) * 0.5, phase)
        local wx = a.x + a.r00 * px + a.r01 * py + a.r02 * pz
        local wy = a.y + a.r10 * px + a.r11 * py + a.r12 * pz
        local wz = a.z + a.r20 * px + a.r21 * py + a.r22 * pz
        assert.is_true(math.abs(wx - 8.0) < 1e-5)
        assert.is_true(math.abs(wy - expectedY) < 1e-5)
        assert.is_true(math.abs(wz - (-4.0)) < 1e-5)
      end
    end
  end)

  it("B_DropRewardId 迟到同步时通过属性变更信号确定性解析并精确还原初始锚点，且不产生每帧轮询", function()
    local lib = make_matrix_cframe_lib(true, 1.0)
    local fx = make_minimal_adapter_env(lib)
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local mhSpec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    local px, py, pz = mhSpec.pivotOffset.x, mhSpec.pivotOffset.y, mhSpec.pivotOffset.z
    local phase = VisualAssets.loot_drop_hover_phase("late_1")
    local initCf = lib.New(8.0, mhSpec.offsetY, -4.0)
      * lib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
      * lib.New(-px, -py, -pz)
    local curCf = initCf
    local currentRewardId = nil
    local attrCalls = 0
    local disconnected = false
    local attrSignalCb = nil
    local lastPivot = nil
    local drop = {
      Name = "LootDrop_late_1",
      Parent = true,
      Position = { x = initCf.x, y = initCf.y, z = initCf.z },
      GetPivot = function() return curCf end,
      GetAttribute = function(_, k)
        if k == Config.ATTRS.DROP_REWARD_ID then
          attrCalls = attrCalls + 1
          return currentRewardId
        end
        return nil
      end,
      GetAttributeChangedSignal = function(_, k)
        if k ~= Config.ATTRS.DROP_REWARD_ID then
          return nil
        end
        return {
          Connect = function(_, cb)
            attrSignalCb = cb
            return {
              Disconnect = function()
                disconnected = true
                attrSignalCb = nil
              end,
            }
          end,
        }
      end,
      PivotTo = function(_, cf)
        curCf = cf
        lastPivot = cf
      end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)
    assert.is_function(attrSignalCb)
    for i = 1, 10 do
      adapter.visuals.step_loot_drop_hover(i * 0.1, 0.0, 0.0)
    end
    assert.are.equal(1, attrCalls)
    assert.is_false(disconnected)

    currentRewardId = "max_health"
    attrSignalCb("max_health")
    assert.is_true(disconnected)
    local tLate = 2.5
    adapter.visuals.step_loot_drop_hover(tLate, 0.0, 0.0)
    local expectedY = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, tLate, phase)
    local wx = lastPivot.x + lastPivot.r00 * px + lastPivot.r01 * py + lastPivot.r02 * pz
    local wy = lastPivot.y + lastPivot.r10 * px + lastPivot.r11 * py + lastPivot.r12 * pz
    local wz = lastPivot.z + lastPivot.r20 * px + lastPivot.r21 * py + lastPivot.r22 * pz
    assert.is_true(math.abs(wx - 8.0) < 1e-5)
    assert.is_true(math.abs(wy - expectedY) < 1e-5)
    assert.is_true(math.abs(wz - (-4.0)) < 1e-5)
    adapter.destroy()
  end)

  it("池化复用不改名时按 B_DropId 属性重新登记掉落身份并刷新悬浮落点", function()
    local lib = make_matrix_cframe_lib(true, 1.0)
    local fx = make_minimal_adapter_env(lib)
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local mhSpec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    local px, py, pz = mhSpec.pivotOffset.x, mhSpec.pivotOffset.y, mhSpec.pivotOffset.z
    local function pose_cframe(x, z)
      return lib.New(x, mhSpec.offsetY, z)
        * lib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
        * lib.New(-px, -py, -pz)
    end
    local function world_pos_of(cf)
      return cf.x + cf.r00 * px + cf.r01 * py + cf.r02 * pz,
        cf.y + cf.r10 * px + cf.r11 * py + cf.r12 * pz,
        cf.z + cf.r20 * px + cf.r21 * py + cf.r22 * pz
    end
    local attrs = {
      [Config.ATTRS.DROP_ID] = "drop_1",
      [Config.ATTRS.DROP_REWARD_ID] = "max_health",
    }
    local dropIdSignal = make_signal()
    local anchorSignal = make_signal()
    local nameSignal = make_signal()
    local visibleSignal = make_signal()
    local pivots = {}
    local curCf = pose_cframe(8.0, -4.0)
    local drop = {
      Name = "LootDrop_drop_1",
      Parent = true,
      ModelVisible = true,
      Position = { x = curCf.x, y = curCf.y, z = curCf.z },
      GetPivot = function() return curCf end,
      GetAttribute = function(_, k) return attrs[k] end,
      GetAttributeChangedSignal = function(_, k)
        if k == Config.ATTRS.DROP_ID then
          return dropIdSignal
        elseif k == "B_DropAnchor" then
          return anchorSignal
        end
        return nil
      end,
      GetPropertyChangedSignal = function(_, prop)
        if prop == "Name" then
          return nameSignal
        end
        if prop == "ModelVisible" then
          return visibleSignal
        end
        return nil
      end,
      PivotTo = function(_, cf) pivots[#pivots + 1] = cf end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)
    adapter.visuals.step_loot_drop_hover(0.5, 0.0, 0.0)
    assert.are.equal(1, #pivots)
    local wx, wy, wz = world_pos_of(pivots[1])
    assert.is_true(math.abs(wx - 8.0) < 1e-5)
    assert.is_true(math.abs(wz - (-4.0)) < 1e-5)
    local expectedY1 = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, 0.5, VisualAssets.loot_drop_hover_phase("drop_1"))
    assert.is_true(math.abs(wy - expectedY1) < 1e-5)

    -- 池化复用：服务端不得改名，只同步 B_DropId 与新落点
    attrs[Config.ATTRS.DROP_ID] = "drop_2"
    curCf = pose_cframe(30.0, 6.0)
    drop.Position = { x = curCf.x, y = curCf.y, z = curCf.z }
    dropIdSignal:Fire("drop_2")
    pivots = {}
    local tReuse = 1.0
    adapter.visuals.step_loot_drop_hover(tReuse, 0.0, 0.0)
    assert.are.equal(1, #pivots, "旧身份记录必须注销，只保留当前掉落")
    local rx, ry, rz = world_pos_of(pivots[1])
    assert.is_true(math.abs(rx - 30.0) < 1e-5)
    assert.is_true(math.abs(rz - 6.0) < 1e-5)
    local expectedY = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, tReuse, VisualAssets.loot_drop_hover_phase("drop_2"))
    assert.is_true(math.abs(ry - expectedY) < 1e-5)

    -- SE 可能先同步编号，悬浮一帧后才收到新落点。
    attrs[Config.ATTRS.DROP_ID] = "drop_3"
    dropIdSignal:Fire("drop_3")
    adapter.visuals.step_loot_drop_hover(1.1, 0.0, 0.0)
    attrs.B_DropAnchor = { x = -12.0, y = 2.0 + mhSpec.offsetY, z = 18.0 }
    anchorSignal:Fire(attrs.B_DropAnchor)
    for _, t in ipairs({ 1.2, 1.3 }) do
      adapter.visuals.step_loot_drop_hover(t, 0.0, 0.0)
      local x, y, z = world_pos_of(pivots[#pivots])
      local hoverY = VisualAssets.loot_drop_hover_pose(2.0 + mhSpec.offsetY, t, VisualAssets.loot_drop_hover_phase("drop_3"))
      assert.is_near(-12.0, x, 1e-5)
      assert.is_near(hoverY, y, 1e-5)
      assert.is_near(18.0, z, 1e-5)
    end
    adapter.destroy()
  end)

  it("无 GetAttributeChangedSignal 的回退环境在缺少 B_DropRewardId 时精确探测有界次数后负缓存", function()
    local lib = make_matrix_cframe_lib(true, 1.0)
    local fx = make_minimal_adapter_env(lib)
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local attrCalls = 0
    local drop = {
      Name = "LootDrop_no_attr",
      Parent = true,
      Position = { x = 1.0, y = 0.0, z = 2.0 },
      GetAttribute = function()
        attrCalls = attrCalls + 1
        return nil
      end,
      PivotTo = function() end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)
    for i = 1, 20 do
      adapter.visuals.step_loot_drop_hover(i * 0.1, 0.0, 0.0)
    end
    adapter.destroy()
    assert.are.equal(3, attrCalls)
  end)

  it("B_DropRewardId 同步重入 Connect 回调不覆写已解析姿态标记并立即释放连接", function()
    local lib = make_matrix_cframe_lib(true, 1.0)
    local fx = make_minimal_adapter_env(lib)
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local mhSpec = Protocol.loot_drop_visual_spec("upgrade", "max_health")
    local px, py, pz = mhSpec.pivotOffset.x, mhSpec.pivotOffset.y, mhSpec.pivotOffset.z
    local phase = VisualAssets.loot_drop_hover_phase("reentrant_1")
    local initCf = lib.New(8.0, mhSpec.offsetY, -4.0)
      * lib.FromEulerAnglesXYZ(mhSpec.rotationOffset.x, mhSpec.rotationOffset.y, mhSpec.rotationOffset.z)
      * lib.New(-px, -py, -pz)
    local curCf = initCf
    local disconnected = false
    local lastPivot = nil
    local drop = {
      Name = "LootDrop_reentrant_1",
      Parent = true,
      Position = { x = initCf.x, y = initCf.y, z = initCf.z },
      GetPivot = function() return curCf end,
      GetAttribute = function()
        return nil
      end,
      GetAttributeChangedSignal = function(_, k)
        if k ~= Config.ATTRS.DROP_REWARD_ID then
          return nil
        end
        return {
          Connect = function(_, cb)
            cb("max_health")
            return {
              Disconnect = function()
                disconnected = true
              end,
            }
          end,
        }
      end,
      PivotTo = function(_, cf)
        curCf = cf
        lastPivot = cf
      end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)
    assert.is_true(disconnected, "同步重入解析后应立即释放属性连接")
    local tLate = 2.5
    adapter.visuals.step_loot_drop_hover(tLate, 0.0, 0.0)
    assert.is_not_nil(lastPivot)
    local expectedY = VisualAssets.loot_drop_hover_pose(mhSpec.offsetY, tLate, phase)
    local wx = lastPivot.x + lastPivot.r00 * px + lastPivot.r01 * py + lastPivot.r02 * pz
    local wy = lastPivot.y + lastPivot.r10 * px + lastPivot.r11 * py + lastPivot.r12 * pz
    local wz = lastPivot.z + lastPivot.r20 * px + lastPivot.r21 * py + lastPivot.r22 * pz
    assert.is_true(math.abs(wx - 8.0) < 1e-5)
    assert.is_true(math.abs(wy - expectedY) < 1e-5)
    assert.is_true(math.abs(wz - (-4.0)) < 1e-5)
    adapter.destroy()
  end)

  it("掉落物属性变更连接随世界宿主销毁级联释放", function()
    local lib = make_matrix_cframe_lib(true, 1.0)
    local fx = make_minimal_adapter_env(lib)
    local adapter = WorldAdapter.new({ env = fx.env, isStudio = true })
    local connected = false
    local disconnected = false
    local drop = {
      Name = "LootDrop_cascade_1",
      Parent = true,
      Position = { x = 1.0, y = 0.0, z = 2.0 },
      GetAttribute = function() return nil end,
      GetAttributeChangedSignal = function(_, k)
        if k ~= Config.ATTRS.DROP_REWARD_ID then
          return nil
        end
        return {
          Connect = function()
            connected = true
            return {
              Disconnect = function()
                disconnected = true
              end,
            }
          end,
        }
      end,
      PivotTo = function() end,
    }
    adapter.visuals.step_loot_drop_hover(0.0, 0.0, 0.0)
    fx.worldChildAdded:Fire(drop)
    assert.is_true(connected)
    assert.is_false(disconnected)
    adapter.destroy()
    assert.is_true(disconnected, "宿主销毁后掉落物属性连接须随收纳 Dock 级联释放")
  end)
end)
