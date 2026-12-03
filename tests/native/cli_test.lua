local cli = require("tools.cli")
local fs = require("tests.support.fs_fixture")
local interpreter = require("tests.support.interpreter")
local seam = require("tools.seam")

describe("CLI", function()
  it("公开命令封闭为 deploy sync test", function()
    local names = {}
    for _, command in ipairs(cli.commands) do names[#names + 1] = command.name end
    assert.same({ "test", "deploy", "sync" }, names)
  end)

  it("顶层与子命令帮助都可从真实入口运行", function()
    for _, args in ipairs({ { "--help" }, { "deploy", "--help" }, { "sync", "--help" }, { "test", "--help" } }) do
      local argv = { interpreter.path(), fs.repo_root() .. "/tools/cli.lua" }
      for _, arg in ipairs(args) do argv[#argv + 1] = arg end
      local code, out = seam.capture({ argv = argv, cwd = fs.repo_root(), tmp_dir = fs.repo_root() .. "/tmp" })
      assert.are.equal(0, code, out)
      assert.matches("用法", out)
    end
  end)
end)
