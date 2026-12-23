local Config = require("common.kernel.api").Config
local HostTestEnv = require("tests.support.host_test_env")

describe("永久强化读档", function()
  it("进房保留已购买的永久强化，删除 DataStore 键后重进恢复基础属性", function()
    local env, driver = HostTestEnv.create({ permTable = {} })
    env.DataStoreGetOptions = { New = function() return {} end }
    local cachedRecord
    driver.permDataStore.GetAsync = function(_, key, options)
      if cachedRecord and (not options or options.UseCache ~= false) then
        return cachedRecord
      end
      return driver.permTable[key]
    end

    local started = driver.start_host()
    local function join()
      local player = driver.add_player("buyer")
      local messages = driver.get_remote_event(Config.EVENTS.STATE).sentClient
      local hud = messages[#messages].args
      assert.are.equal("hud_stats", hud.kind)
      assert.is_false(started.runtime:get_player_snapshot("buyer").permLoadFailed)
      return player, hud
    end

    local buyer = join()
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 2, buyer)
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 1, buyer)
    driver.remove_player(buyer)

    local returning, upgraded = join()
    assert.are.equal(3, upgraded.bladeLevel)
    assert.are.equal(30, upgraded.bladeMaxDur)
    assert.are.equal(3, upgraded.bladeCount)
    assert.are.equal(Config.BASE_BLADE_SPEED_DEG, upgraded.bladeSpeedDeg)
    assert.are.equal(Config.BASE_BLADE_LENGTH, upgraded.bladeLength)
    assert.are.equal(Config.BASE_WALK_SPEED, upgraded.walkSpeed)
    assert.are.equal(Config.BASE_MAX_HEALTH, upgraded.maxHealth)
    driver.remove_player(returning)

    cachedRecord = driver.permTable.buyer
    driver.permTable.buyer = nil
    local _, cleared = join()
    assert.are.equal(1, cleared.bladeLevel)
    assert.are.equal(10, cleared.bladeMaxDur)
    assert.are.equal(2, cleared.bladeCount)
    assert.are.equal(0, cleared.permStats.lv)
    assert.are.equal(0, cleared.permStats.cnt)
  end)
end)
