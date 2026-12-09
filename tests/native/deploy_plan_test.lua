local plan = require("tools.deploy_plan")

local WS = "fixture-host"
local ENTRIES = {
  client = { { name = "main.lua", dir = false }, { name = "packages", dir = true } },
  common = { { name = "packages", dir = true } },
  server = { { name = "_trigger", dir = true }, { name = "main.lua", dir = false } },
}
local HOST_ENTRIES

local function list_entries(path)
  local prefix = WS .. "/"
  if path:sub(1, #prefix) == prefix then
    return HOST_ENTRIES[path:sub(#prefix + 1)] or {}
  end
  return ENTRIES[path] or {}
end

describe("deploy_plan", function()
  before_each(function()
    HOST_ENTRIES = { client = ENTRIES.client, common = ENTRIES.common, server = ENTRIES.server }
  end)

  it("枚举三端全部一级条目", function()
    local targets = plan.targets(WS, list_entries)
    assert.are.equal(5, #targets)
    assert.are.equal("client/main.lua", targets[1].rel)
    assert.are.equal(WS .. "/server/_trigger", targets[4].dst)
    assert.is_true(targets[4].dir)
  end)

  it("只把宿主三端根中的多余一级条目列为删除", function()
    HOST_ENTRIES.client = {
      { name = "legacy.lua", dir = false },
      { name = "main.lua", dir = false },
      { name = "old", dir = true },
      { name = "packages", dir = true },
    }
    local stale = plan.stale(WS, list_entries)
    assert.are.equal(2, #stale)
    assert.are.equal("client/legacy.lua", stale[1].rel)
    assert.are.equal("client/old", stale[2].rel)
  end)

  it("宿主端根不存在时没有残留", function()
    HOST_ENTRIES = {}
    assert.same({}, plan.stale(WS, list_entries))
  end)

  it("显式传入空 realms 列表时返回空计划而非隐式回退三端", function()
    assert.same({}, plan.targets(WS, list_entries, {}))
    assert.same({}, plan.stale(WS, list_entries, {}))
  end)

  it("排除端根非 lua 文件并把宿主残留非 lua 文件列为删除", function()
    local custom = {
      client = {
        { name = "main.lua", dir = false },
        { name = "notes.md", dir = false },
        { name = "mock.html", dir = false },
        { name = "packages", dir = true },
      },
      common = {},
      server = {},
    }
    local host = {
      client = {
        { name = "main.lua", dir = false },
        { name = "mock.html", dir = false },
        { name = "packages", dir = true },
      },
      common = {},
      server = {},
    }
    local function list_custom(path)
      local prefix = WS .. "/"
      if path:sub(1, #prefix) == prefix then
        return host[path:sub(#prefix + 1)] or {}
      end
      return custom[path] or {}
    end
    local targets = plan.targets(WS, list_custom)
    assert.are.equal(2, #targets)
    assert.are.equal("client/main.lua", targets[1].rel)
    assert.are.equal("client/packages", targets[2].rel)

    local stale = plan.stale(WS, list_custom)
    assert.are.equal(1, #stale)
    assert.are.equal("client/mock.html", stale[1].rel)

    assert.same({ "a.lua", "sub/B.LUA" }, plan.filter_lua_files({ "a.lua", "mock.html", ".lua", "sub/B.LUA", "log.txt" }))
  end)
end)
