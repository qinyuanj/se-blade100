local seam = require("tools.seam")
local workspace = require("tools.eggy_workspace")

describe("eggy_workspace", function()
  local original
  before_each(function() original = seam.windows_env end)
  after_each(function() seam.windows_env = original end)

  local function with_value(value)
    seam.windows_env = function() return value end
  end

  it("未设置时没有隐式宿主", function()
    with_value(nil)
    local path, err = workspace.resolve()
    assert.is_nil(path)
    assert.matches("必须显式设置", err)
  end)

  it("空串等同未设置", function()
    with_value("")
    assert.is_nil(workspace.resolve())
  end)

  it("相对路径被拒绝", function()
    with_value("relative/host")
    local path, err = workspace.resolve()
    assert.is_nil(path)
    assert.matches("绝对路径", err)
  end)

  it("接受 Windows 与 UNC 绝对路径", function()
    with_value("D:/maps/blade")
    assert.are.equal("D:/maps/blade", workspace.resolve())
    with_value("//server/share/blade")
    assert.are.equal("//server/share/blade", workspace.resolve())
  end)
end)
