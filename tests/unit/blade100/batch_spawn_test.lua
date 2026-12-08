local GmSandbox = require("server.devtools.gm.api").GmSandbox
local BatchSpawn = GmSandbox
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Rng = require("server.core.api").Rng

describe("blade100 批量撒点纯逻辑（BatchSpawn）", function()
  local function count_presets(list)
    local counts = {}
    for _, key in ipairs(list) do
      counts[key] = (counts[key] or 0) + 1
    end
    return counts
  end

  local function make_opts(overrides)
    local opts = {
      count = 1,
      rng = Rng.new(42),
      presets = { "normal" },
      onCreate = function()
        return {}
      end,
      jitter = 0.0,
    }
    for k, v in pairs(overrides or {}) do
      opts[k] = v
    end
    return opts
  end

  it("混合档构成：两成桶向下取整，余数归普通", function()
    local c8 = count_presets(BatchSpawn.build_presets("mixed", 8, Rng.new(1)))
    assert.are.equal(6, c8.normal)
    assert.are.equal(1, c8.zero_blade)
    assert.are.equal(1, c8.maxed)

    local c13 = count_presets(BatchSpawn.build_presets("mixed", 13, Rng.new(1)))
    assert.are.equal(9, c13.normal)
    assert.are.equal(2, c13.zero_blade)
    assert.are.equal(2, c13.maxed)
  end)

  it("非混合档整批同预设，且同种子序列可复现", function()
    local a = BatchSpawn.build_presets("maxed", 5, Rng.new(7))
    assert.are.equal(5, #a)
    for _, key in ipairs(a) do
      assert.are.equal("maxed", key)
    end

    local m1 = BatchSpawn.build_presets("mixed", 10, Rng.new(99))
    local m2 = BatchSpawn.build_presets("mixed", 10, Rng.new(99))
    for i = 1, #m1 do
      assert.are.equal(m1[i], m2[i])
    end
  end)

  it("棋盘格覆盖安全区且格心唯一", function()
    local cells = BatchSpawn.build_grid(10)
    assert.are.equal(16, #cells)
    local seen = {}
    for _, cell in ipairs(cells) do
      assert.is_true(math.abs(cell.x) <= Config.SAFE_HALF_EXTENT)
      assert.is_true(math.abs(cell.z) <= Config.SAFE_HALF_EXTENT)
      local key = string.format("%.3f,%.3f", cell.x, cell.z)
      assert.is_nil(seen[key])
      seen[key] = true
    end
  end)

  it("落点避开撒点禁区（改选其它格）", function()
    local cells = {
      { x = -100.0, z = 0.0, size = 10.0 },
      { x = 100.0, z = 0.0, size = 10.0 },
    }
    local spawnedAt = nil
    local spawned = BatchSpawn.place(make_opts({
      count = 1,
      rng = Rng.new(3),
      cells = cells,
      exclusionZones = { { x = -100.0, z = 0.0, r = 50.0 } },
      onCreate = function(x, z)
        spawnedAt = { x = x, z = z }
        return {}
      end,
    }))
    assert.are.equal(1, spawned)
    assert.is_near(100.0, spawnedAt.x, 1e-9)
    assert.is_near(0.0, spawnedAt.z, 1e-9)
  end)

  it("禁区随 onCreate 返回的 zoneRadius 增长并约束后续落点", function()
    local cells = {
      { x = 100.0, z = 0.0, size = 10.0 },
      { x = 130.0, z = 0.0, size = 10.0 },
    }
    local spawned = BatchSpawn.place(make_opts({
      count = 2,
      rng = Rng.new(5),
      cells = cells,
      onCreate = function(x, z)
        if x > 0 then
          -- 第一格以自身为禁区中心，半径 40m 覆盖第二格
          return { zoneRadius = 40.0 }
        end
        return {}
      end,
    }))
    -- 两格均在首个满配禁区覆盖下，需等禁区半径减半的阶段才能落下第二格
    assert.are.equal(2, spawned)
  end)

  it("安全区外坐标被夹回，玩家最小距离生效", function()
    local cells = { { x = 999.0, z = -999.0, size = 10.0 } }
    local spawnedAt = nil
    local spawned = BatchSpawn.place(make_opts({
      count = 1,
      rng = Rng.new(11),
      cells = cells,
      onCreate = function(x, z)
        spawnedAt = { x = x, z = z }
        return {}
      end,
    }))
    assert.are.equal(1, spawned)
    assert.is_true(math.abs(spawnedAt.x) <= Config.SAFE_HALF_EXTENT)
    assert.is_true(math.abs(spawnedAt.z) <= Config.SAFE_HALF_EXTENT)

    local blocked = BatchSpawn.place(make_opts({
      count = 1,
      rng = Rng.new(11),
      cells = cells,
      playerPositions = { { x = spawnedAt.x, z = spawnedAt.z } },
      playerMinDist = 50.0,
    }))
    -- 只有一个格子且被玩家占住，任何阶段都无法满足玩家距离
    assert.are.equal(0, blocked)
  end)

  it("软约束耗尽时允许同格微偏移补足数量", function()
    local cells = { { x = 0.0, z = 0.0, size = 4.0 } }
    local placed = {}
    local spawned = BatchSpawn.place(make_opts({
      count = 2,
      rng = Rng.new(13),
      cells = cells,
      jitter = Config.GM_BATCH_CELL_JITTER,
      presets = { "zero_blade", "zero_blade" },
      onCreate = function(x, z)
        placed[#placed + 1] = { x = x, z = z }
        return {}
      end,
    }))
    -- 同格只能靠最后一阶段 dist=0 补上第二个
    assert.are.equal(2, spawned)
    assert.are.equal(2, #placed)
    local dist = math.sqrt(Geometry.xz_distance_sq(placed[1].x, placed[1].z, placed[2].x, placed[2].z))
    assert.is_true(dist > 0.0)
    assert.is_true(dist < Config.GM_BATCH_DUMMY_MIN_DIST_TIERS[3])
  end)

  it("onCreate 失败时返回实际落点数", function()
    local calls = 0
    local spawned = BatchSpawn.place(make_opts({
      count = 5,
      rng = Rng.new(17),
      cells = { { x = 0.0, z = 0.0, size = 10.0 } },
      onCreate = function()
        calls = calls + 1
        return nil
      end,
    }))
    assert.are.equal(0, spawned)
    -- 每阶段每格最多尝试一次（共 5 个阶段）
    assert.are.equal(5, calls)
  end)
end)
