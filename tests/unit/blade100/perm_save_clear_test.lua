local Config = require("common.kernel.api").Config
local ServerAppApi = require("server.app.api")
local HostTestEnv = require("tests.support.host_test_env")

local LUA_STD_GLOBALS = {
  "assert",
  "error",
  "ipairs",
  "math",
  "next",
  "pairs",
  "pcall",
  "require",
  "select",
  "setmetatable",
  "string",
  "table",
  "tonumber",
  "tostring",
  "type",
  "xpcall",
}

local ENGINE_GLOBAL_KEYS = {
  "CFrame",
  "Color",
  "Color3",
  "DataStoreGetOptions",
  "Enums",
  "RaycastParams",
  "RemoteEvent",
  "Vector3",
  "game",
}

local function join_and_read_hud(driver, started, userId)
  local player = driver.add_player(userId)
  local messages = driver.get_remote_event(Config.EVENTS.STATE).sentClient
  local hud = nil
  for index = #messages, 1, -1 do
    local entry = messages[index]
    if entry.userId == userId and entry.args and entry.args.kind == "hud_stats" then
      hud = entry.args
      break
    end
  end
  assert.is_table(hud)
  assert.are.equal("hud_stats", hud.kind)
  assert.is_false(started.runtime:get_player_snapshot(userId).permLoadFailed)
  return player, hud
end

local function load_sandboxed_host(extraGlobals)
  local sandboxEnv = {}
  for _, stdName in ipairs(LUA_STD_GLOBALS) do
    sandboxEnv[stdName] = rawget(_G, stdName)
  end
  if extraGlobals then
    for field, value in pairs(extraGlobals) do
      sandboxEnv[field] = value
    end
  end
  assert.is_nil(rawget(sandboxEnv, "_G"))
  assert.is_nil(getmetatable(sandboxEnv))
  local chunk = assert(loadfile("server/app/host.lua", "t", sandboxEnv))
  return chunk()
end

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
      return join_and_read_hud(driver, started, "buyer")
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
    started.stop()
  end)

  it("默认无参入口从脚本全局组装 DataStoreGetOptions 并向 GetAsync 传入 UseCache=false", function()
    local env, driver = HostTestEnv.create({
      permTable = {
        buyer = { permStats = { lv = 2, cnt = 1 } },
      },
    })
    local cachedRecord = nil
    local getCalls = {}
    driver.permDataStore.GetAsync = function(_, key, ...)
      local extraArgCount = select("#", ...)
      local options = ...
      getCalls[#getCalls + 1] = {
        key = key,
        extraArgCount = extraArgCount,
        options = options,
      }
      if cachedRecord and (not options or options.UseCache ~= false) then
        return cachedRecord
      end
      return driver.permTable[key]
    end

    local injectedGlobals = {}
    for field, value in pairs(env) do
      injectedGlobals[field] = value
    end
    injectedGlobals.DataStoreGetOptions = {
      New = function()
        return {}
      end,
    }

    local savedGlobals = {}
    for _, field in ipairs(ENGINE_GLOBAL_KEYS) do
      savedGlobals[field] = rawget(_G, field)
      rawset(_G, field, injectedGlobals[field])
    end

    local started = nil
    local okRun, runErr = pcall(function()
      started = ServerAppApi.start()
      local firstPlayer, upgraded = join_and_read_hud(driver, started, "buyer")
      assert.are.equal(1, #getCalls)
      assert.are.equal("buyer", getCalls[1].key)
      assert.are.equal(1, getCalls[1].extraArgCount)
      assert.is_table(getCalls[1].options)
      assert.is_false(getCalls[1].options.UseCache)
      assert.are.equal(3, upgraded.bladeLevel)
      assert.are.equal(30, upgraded.bladeMaxDur)
      assert.are.equal(3, upgraded.bladeCount)
      driver.remove_player(firstPlayer)

      cachedRecord = driver.permTable.buyer
      driver.permTable.buyer = nil
      local _, cleared = join_and_read_hud(driver, started, "buyer")
      assert.are.equal(2, #getCalls)
      assert.is_table(getCalls[2].options)
      assert.is_false(getCalls[2].options.UseCache)
      assert.are.equal(1, cleared.bladeLevel)
      assert.are.equal(10, cleared.bladeMaxDur)
      assert.are.equal(2, cleared.bladeCount)
    end)
    if started then
      pcall(started.stop)
    end
    for _, field in ipairs(ENGINE_GLOBAL_KEYS) do
      rawset(_G, field, savedGlobals[field])
    end
    assert.is_true(okRun, tostring(runErr))
  end)

  it("无 _G 的沙盒脚本环境与缺省 DataStoreGetOptions 的自定义 env 均正常读档且不误标 permLoadFailed", function()
    local sandboxGlobals, sandboxDriver = HostTestEnv.create({
      permTable = {
        buyer = { permStats = { lv = 2, cnt = 1 } },
      },
    })
    sandboxGlobals.DataStoreGetOptions = {
      New = function()
        return {}
      end,
    }
    local sandboxCached = nil
    local sandboxCalls = {}
    sandboxDriver.permDataStore.GetAsync = function(_, key, ...)
      local options = ...
      sandboxCalls[#sandboxCalls + 1] = {
        key = key,
        extraArgCount = select("#", ...),
        options = options,
      }
      if sandboxCached and (not options or options.UseCache ~= false) then
        return sandboxCached
      end
      return sandboxDriver.permTable[key]
    end

    local SandboxedHost = load_sandboxed_host(sandboxGlobals)
    local startedSandbox = SandboxedHost.start(nil, { aiEnabled = false })
    local firstPlayer, upgraded = join_and_read_hud(sandboxDriver, startedSandbox, "buyer")
    assert.are.equal(1, #sandboxCalls)
    assert.are.equal(1, sandboxCalls[1].extraArgCount)
    assert.is_table(sandboxCalls[1].options)
    assert.is_false(sandboxCalls[1].options.UseCache)
    assert.are.equal(3, upgraded.bladeLevel)
    assert.are.equal(30, upgraded.bladeMaxDur)
    assert.are.equal(3, upgraded.bladeCount)
    sandboxDriver.remove_player(firstPlayer)

    sandboxCached = sandboxDriver.permTable.buyer
    sandboxDriver.permTable.buyer = nil
    local _, cleared = join_and_read_hud(sandboxDriver, startedSandbox, "buyer")
    assert.are.equal(2, #sandboxCalls)
    assert.is_false(sandboxCalls[2].options.UseCache)
    assert.are.equal(1, cleared.bladeLevel)
    assert.are.equal(10, cleared.bladeMaxDur)
    assert.are.equal(2, cleared.bladeCount)
    startedSandbox.stop()

    local fallbackEnv, fallbackDriver = HostTestEnv.create({
      permTable = {
        buyer = { permStats = { lv = 2, cnt = 1 } },
      },
    })
    assert.is_nil(fallbackEnv.DataStoreGetOptions)
    local fallbackCalls = {}
    fallbackDriver.permDataStore.GetAsync = function(_, key, ...)
      fallbackCalls[#fallbackCalls + 1] = {
        key = key,
        extraArgCount = select("#", ...),
      }
      return fallbackDriver.permTable[key]
    end

    local SandboxedFallbackHost = load_sandboxed_host(nil)
    local startedFallback = SandboxedFallbackHost.start(fallbackEnv, { aiEnabled = false })
    local _, fallbackHud = join_and_read_hud(fallbackDriver, startedFallback, "buyer")
    assert.are.equal(1, #fallbackCalls)
    assert.are.equal("buyer", fallbackCalls[1].key)
    assert.are.equal(0, fallbackCalls[1].extraArgCount)
    assert.are.equal(3, fallbackHud.bladeLevel)
    assert.are.equal(30, fallbackHud.bladeMaxDur)
    assert.are.equal(3, fallbackHud.bladeCount)
    startedFallback.stop()
  end)
end)
