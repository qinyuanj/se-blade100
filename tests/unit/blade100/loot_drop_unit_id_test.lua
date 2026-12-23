local Host = require("server.app.api").Host
local Config = require("common.kernel.api").Config
local SettlementProbe = require("server.app.settlement_probe")
local HostTestEnv = require("tests.support.host_test_env")

local function make_cframe_lib()
  local CFrame = {}
  local mt = {}
  mt.__index = mt

  local function new_cf(posX, posY, posZ, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    return setmetatable({
      x = posX or 0.0,
      y = posY or 0.0,
      z = posZ or 0.0,
      Position = { x = posX or 0.0, y = posY or 0.0, z = posZ or 0.0 },
      r00 = r00 or 1.0, r01 = r01 or 0.0, r02 = r02 or 0.0,
      r10 = r10 or 0.0, r11 = r11 or 1.0, r12 = r12 or 0.0,
      r20 = r20 or 0.0, r21 = r21 or 0.0, r22 = r22 or 1.0,
    }, mt)
  end

  function mt.__mul(lhs, rhs)
    local nx = lhs.x + lhs.r00 * rhs.x + lhs.r01 * rhs.y + lhs.r02 * rhs.z
    local ny = lhs.y + lhs.r10 * rhs.x + lhs.r11 * rhs.y + lhs.r12 * rhs.z
    local nz = lhs.z + lhs.r20 * rhs.x + lhs.r21 * rhs.y + lhs.r22 * rhs.z
    return new_cf(
      nx, ny, nz,
      lhs.r00 * rhs.r00 + lhs.r01 * rhs.r10 + lhs.r02 * rhs.r20,
      lhs.r00 * rhs.r01 + lhs.r01 * rhs.r11 + lhs.r02 * rhs.r21,
      lhs.r00 * rhs.r02 + lhs.r01 * rhs.r12 + lhs.r02 * rhs.r22,
      lhs.r10 * rhs.r00 + lhs.r11 * rhs.r10 + lhs.r12 * rhs.r20,
      lhs.r10 * rhs.r01 + lhs.r11 * rhs.r11 + lhs.r12 * rhs.r21,
      lhs.r10 * rhs.r02 + lhs.r11 * rhs.r12 + lhs.r12 * rhs.r22,
      lhs.r20 * rhs.r00 + lhs.r21 * rhs.r10 + lhs.r22 * rhs.r20,
      lhs.r20 * rhs.r01 + lhs.r21 * rhs.r11 + lhs.r22 * rhs.r21,
      lhs.r20 * rhs.r02 + lhs.r21 * rhs.r12 + lhs.r22 * rhs.r22
    )
  end

  function CFrame.New(posX, posY, posZ)
    if type(posX) == "table" then
      return new_cf(posX.x, posX.y, posX.z)
    end
    return new_cf(posX, posY, posZ)
  end

  function CFrame.FromEulerAnglesXYZ(rx, ry, rz)
    local cx, sx = math.cos(rx or 0.0), math.sin(rx or 0.0)
    local cy, sy = math.cos(ry or 0.0), math.sin(ry or 0.0)
    local cz, sz = math.cos(rz or 0.0), math.sin(rz or 0.0)
    return new_cf(
      0.0, 0.0, 0.0,
      cy * cz, -cy * sz, sy,
      sx * sy * cz + cx * sz, -sx * sy * sz + cx * cz, -sx * cy,
      -cx * sy * cz + sx * sz, cx * sy * sz + sx * cz, cx * cy
    )
  end

  return CFrame
end

local function create_aoi_replication_harness(opts)
  opts = opts or {}
  local env, driver = HostTestEnv.create(opts)
  env.CFrame = make_cframe_lib()
  local worldSvc = env.game:GetService("World")
  local baseCreateUnit = worldSvc.CreateUnit

  local listenerX = opts.listenerX or 15.0
  local listenerZ = opts.listenerZ or 15.0
  local aoiEnterRadius = opts.aoiEnterRadius or 80.0
  local aoiLeaveRadius = opts.aoiLeaveRadius or 90.0
  local crossAoiTeleportDist = opts.crossAoiTeleportDist or 35.0
  local nextUnitId = (opts.firstUnitId or 753) - 1

  local clientUnits = {}
  local serverInAoi = {}
  local duplicateWarnings = {}
  local removeErrors = {}
  local renderUnits = {}

  local function in_enter_aoi(pos)
    if not pos then return false end
    local dx, dz = (pos.x or 0.0) - listenerX, (pos.z or 0.0) - listenerZ
    return (dx * dx + dz * dz) <= (aoiEnterRadius * aoiEnterRadius)
  end

  local function out_leave_aoi(pos)
    if not pos then return false end
    local dx, dz = (pos.x or 0.0) - listenerX, (pos.z or 0.0) - listenerZ
    return (dx * dx + dz * dz) > (aoiLeaveRadius * aoiLeaveRadius)
  end

  local function replicate_enter(unit)
    local uid = unit.UnitId
    if clientUnits[uid] ~= nil then
      duplicateWarnings[#duplicateWarnings + 1] = string.format(
        "Duplicated UnitID %d, revoking <%s><RenderUnit>(RenderUnit)",
        uid,
        tostring(unit.Name)
      )
      clientUnits[uid].revoked = true
      return
    end
    clientUnits[uid] = {
      unitId = uid,
      name = unit.Name,
      revoked = false,
    }
  end

  local function replicate_remove(unit, forceDestroy)
    local uid = unit.UnitId
    local proxy = clientUnits[uid]
    if not proxy then
      return
    end
    if proxy.revoked and not forceDestroy then
      removeErrors[#removeErrors + 1] = string.format(
        "onDestroySingleGameObjectCallback _RemoveUnitByServer error: %d attempt to write to a destroyed RenderUnit object",
        uid
      )
      return
    end
    clientUnits[uid] = nil
  end

  local function on_transform_write(unit, prevPos, nextPos, writeKind)
    unit.transformWrites = unit.transformWrites + 1
    unit.lastTransformKind = writeKind
    if unit.destroyed then
      return
    end
    local wasIn = serverInAoi[unit.UnitId] == true
    if wasIn and out_leave_aoi(nextPos) then
      serverInAoi[unit.UnitId] = false
      local jumpSq = 0.0
      if prevPos then
        local jx = (nextPos.x or 0.0) - (prevPos.x or 0.0)
        local jz = (nextPos.z or 0.0) - (prevPos.z or 0.0)
        jumpSq = jx * jx + jz * jz
      end
      if jumpSq <= (crossAoiTeleportDist * crossAoiTeleportDist) then
        replicate_remove(unit, false)
      end
    elseif (not wasIn) and in_enter_aoi(nextPos) then
      serverInAoi[unit.UnitId] = true
      replicate_enter(unit)
    end
  end

  worldSvc.CreateUnit = function(self, unitType, values)
    local raw = baseCreateUnit(self, unitType, values)
    if unitType ~= "RenderUnit" then
      return raw
    end
    nextUnitId = nextUnitId + 1
    local currentPos = raw.Position
    local state = {
      UnitId = nextUnitId,
      transformWrites = 0,
      pivotCalls = 0,
      positionWrites = 0,
    }
    raw.UnitId = state.UnitId
    raw.transformWrites = 0
    raw.pivotCalls = 0
    raw.positionWrites = 0

    local baseDestroy = raw.Destroy
    raw.Destroy = function(targetUnit)
      baseDestroy(targetUnit)
      serverInAoi[targetUnit.UnitId] = false
      replicate_remove(targetUnit, true)
    end

    raw.PivotTo = function(targetUnit, cf)
      local prev = currentPos
      currentPos = { x = cf.x, y = cf.y, z = cf.z }
      targetUnit.pivotCalls = targetUnit.pivotCalls + 1
      targetUnit.lastCFrame = cf
      on_transform_write(targetUnit, prev, currentPos, "PivotTo")
    end

    local proxy = setmetatable({}, {
      __index = function(_, propKey)
        if propKey == "Position" then
          return currentPos
        end
        return raw[propKey]
      end,
      __newindex = function(_, propKey, propVal)
        if propKey == "Position" then
          local prev = currentPos
          currentPos = propVal
          raw.positionWrites = raw.positionWrites + 1
          on_transform_write(raw, prev, currentPos, "Position")
        else
          raw[propKey] = propVal
        end
      end,
    })

    if in_enter_aoi(currentPos) then
      serverInAoi[raw.UnitId] = true
      replicate_enter(raw)
    end

    renderUnits[#renderUnits + 1] = proxy
    return proxy
  end

  return {
    env = env,
    driver = driver,
    renderUnits = renderUnits,
    clientUnits = clientUnits,
    duplicateWarnings = duplicateWarnings,
    removeErrors = removeErrors,
  }
end

describe("loot drop RenderUnit UnitID replication & locality pooling (#206)", function()
  after_each(function()
    SettlementProbe.stop()
  end)

  it("跨 AOI 远距掉落不跨场瞬移复用旧 RenderUnit，消除连续 4 条 Duplicated UnitID 753 警告且保持近距池化复用", function()
    local sim = create_aoi_replication_harness({
      firstUnitId = 753,
      listenerX = 15.0,
      listenerZ = 15.0,
    })
    local host = Host.create(sim.env)
    local world = host.world

    world.upsert_world_drop({
      id = "drop_250",
      rewardKind = "upgrade",
      rewardId = "blade_count",
      x = 49.26,
      y = 0.0,
      z = 8.91,
    })
    assert.are.equal(1, #sim.renderUnits)
    local nearUnit = sim.renderUnits[1]
    assert.are.equal(753, nearUnit.UnitId)
    assert.are.equal("LootDrop_drop_250", nearUnit.Name)
    world.remove_world_drop("drop_250")

    for round = 1, 4 do
      local farId = "drop_far_" .. tostring(round)
      local nearId = "drop_near_" .. tostring(round)
      world.upsert_world_drop({
        id = farId,
        rewardKind = "upgrade",
        rewardId = "blade_count",
        x = -78.0,
        y = 0.0,
        z = -68.0,
      })
      world.remove_world_drop(farId)

      world.upsert_world_drop({
        id = nearId,
        rewardKind = "upgrade",
        rewardId = "blade_count",
        x = 52.0 + round,
        y = 0.0,
        z = 11.0,
      })
      if round < 4 then
        world.remove_world_drop(nearId)
      end
    end

    assert.are.same({}, sim.duplicateWarnings, "跨 AOI 掉落交替生成复用时不得触发 Duplicated UnitID")
    assert.are.same({}, sim.removeErrors)
    assert.are.equal(2, #sim.renderUnits, "近区与远区应各自就近池化复用，仅创建 2 个 RenderUnit")
    assert.are.equal(753, nearUnit.UnitId)
    assert.are.equal("LootDrop_drop_250", nearUnit.Name)
    assert.are.equal("drop_near_4", nearUnit.attrs[Config.ATTRS.DROP_ID])
    assert.is_true(nearUnit.ModelVisible)
  end)

  it("多轮接力复用不产生跨全场的累积漂移，单个 RenderUnit 始终约束在初始创建邻域内", function()
    local sim = create_aoi_replication_harness({ firstUnitId = 900 })
    local host = Host.create(sim.env)
    local world = host.world

    for step = 0, 8 do
      local id = "drop_chain_" .. tostring(step)
      local posX = -48.0 + step * 12.0
      world.upsert_world_drop({
        id = id,
        rewardKind = "upgrade",
        rewardId = "blade_speed",
        x = posX,
        y = 0.0,
        z = 0.0,
      })
      world.remove_world_drop(id)
    end

    assert.is_true(#sim.renderUnits >= 3, "跨 96m 的多跳接力不得由同一个 RenderUnit 漂移横跨全场")
    local first = sim.renderUnits[1]
    local driftFromOrigin = math.abs((first.Position.x or 0.0) - (-48.0))
    assert.is_true(driftFromOrigin <= 25.0, "单个池化 RenderUnit 偏离初始落点不得超过邻域半径")
  end)

  it("池化复用在支持 PivotTo 的引擎环境中只执行一次位姿写入，避免 Position 与 PivotTo 同帧双写", function()
    local sim = create_aoi_replication_harness({ firstUnitId = 1000 })
    local host = Host.create(sim.env)
    local world = host.world

    world.upsert_world_drop({
      id = "drop_hp_1",
      rewardKind = "upgrade",
      rewardId = "max_health",
      x = 10.0,
      y = 0.0,
      z = 10.0,
    })
    local unit = sim.renderUnits[1]
    world.remove_world_drop("drop_hp_1")

    local writesBeforeReuse = unit.transformWrites
    local posWritesBeforeReuse = unit.positionWrites
    local pivotsBeforeReuse = unit.pivotCalls

    world.upsert_world_drop({
      id = "drop_hp_2",
      rewardKind = "upgrade",
      rewardId = "max_health",
      x = 14.0,
      y = 0.0,
      z = 12.0,
    })

    assert.are.equal(1, #sim.renderUnits)
    assert.are.equal(1, unit.transformWrites - writesBeforeReuse, "复用时应只提交一次位姿变换")
    assert.are.equal(0, unit.positionWrites - posWritesBeforeReuse, "支持 PivotTo 时不应先额外写 Position")
    assert.are.equal(1, unit.pivotCalls - pivotsBeforeReuse)
  end)

  it("满 MAX_WORLD_DROPS 池上限后热区迁移会淘汰远端陈旧空闲实例，不卡死热区池化且不超出池上限", function()
    local sim = create_aoi_replication_harness({ firstUnitId = 2000 })
    local host = Host.create(sim.env)
    local world = host.world
    SettlementProbe.arm(function() return 0.0 end)

    local cap = Config.MAX_WORLD_DROPS
    for idx = 1, cap do
      local id = "cold_" .. tostring(idx)
      world.upsert_world_drop({
        id = id,
        rewardKind = "upgrade",
        rewardId = "blade_level",
        x = -80.0,
        y = 0.0,
        z = -80.0,
      })
    end
    for idx = 1, cap do
      world.remove_world_drop("cold_" .. tostring(idx))
    end
    assert.are.equal(cap, #sim.renderUnits)
    assert.are.equal(0, SettlementProbe.active.renderDestroyed)

    world.upsert_world_drop({
      id = "hot_1",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      x = 70.0,
      y = 0.0,
      z = 70.0,
    })
    assert.are.equal(cap + 1, #sim.renderUnits)
    local hotUnit = sim.renderUnits[cap + 1]
    world.remove_world_drop("hot_1")

    assert.are.equal(1, SettlementProbe.active.renderDestroyed, "超出空闲池上限时应销毁 1 个陈旧空闲实例")
    assert.is_true(sim.renderUnits[1].destroyed, "最旧的冷区空闲实例应被优先淘汰销毁")
    assert.is_false(hotUnit.destroyed, "刚回收的热区实例应留在池内供后续热区掉落复用")

    world.upsert_world_drop({
      id = "hot_2",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      x = 73.0,
      y = 0.0,
      z = 72.0,
    })
    assert.are.equal(cap + 1, #sim.renderUnits, "热区后续掉落应直接复用热区空闲实例")
    assert.are.equal("hot_2", hotUnit.attrs[Config.ATTRS.DROP_ID])

    local aliveIdleCount = 0
    for _, unit in ipairs(sim.renderUnits) do
      if (not unit.destroyed) and unit.ModelVisible == false then
        aliveIdleCount = aliveIdleCount + 1
      end
    end
    assert.is_true(aliveIdleCount <= cap, "存活空闲池实例数不得超过 MAX_WORLD_DROPS")
  end)
end)
