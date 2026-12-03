local MODULES = { "tools.editor_finalize", "tools.seam" }
local saved, finalize, captures

local function load_with_diff(diff, editor_available)
  package.loaded["tools.editor_finalize"] = nil
  captures = {}
  package.loaded["tools.seam"] = {
    normalize = function(path) return path end,
    editor_cli = function() return editor_available == false and nil or "C:/fixture/editor-cli.exe" end,
    exists = function() return editor_available ~= false end,
    capture = function(spec)
      captures[#captures + 1] = spec.argv
      return 0, diff
    end,
  }
  finalize = require("tools.editor_finalize")
end

describe("editor_finalize 删除预检", function()
  before_each(function()
    saved = {}
    for _, name in ipairs(MODULES) do saved[name] = package.loaded[name] end
  end)
  after_each(function()
    for _, name in ipairs(MODULES) do package.loaded[name] = saved[name] end
    saved, finalize, captures = nil, nil, nil
  end)

  it("地图三端删除候选缺少授权时失败", function()
    load_with_diff("changelist: only-local=0 differs=0 only-on-map=1 unchanged=0\n  only-on-map  server/old.lua\n")
    local ok, err = finalize.preflight("D:/fixture", { allow_delete = false })
    assert.is_nil(ok)
    assert.matches("--allow-delete", err, 1, true)
    assert.are.equal(1, #captures)
  end)

  it("显式授权后允许三端删除候选", function()
    load_with_diff("changelist: only-local=0 differs=0 only-on-map=1 unchanged=0\n  only-on-map  server/old.lua\n")
    assert.is_true(finalize.preflight("D:/fixture", { allow_delete = true }))
  end)

  it("三端内外删除混合时即使授权也失败", function()
    load_with_diff("changelist: only-local=0 differs=0 only-on-map=2 unchanged=0\n  only-on-map  server/old.lua\n  only-on-map  temp/keep.lua\n")
    local ok, err = finalize.preflight("D:/fixture", { allow_delete = true })
    assert.is_nil(ok)
    assert.matches("三端外", err)
  end)

  it("没有编辑器时按跳过处理且不发起 diff", function()
    load_with_diff("", false)
    local ok, reason = finalize.preflight("D:/fixture", {})
    assert.is_true(ok)
    assert.are.equal("missing-editor-cli", reason)
    assert.are.equal(0, #captures)
  end)
end)
