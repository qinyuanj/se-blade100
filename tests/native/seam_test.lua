local lfs = require("lfs")
local fs = require("tests.support.fs_fixture")
local interpreter = require("tests.support.interpreter")
local seam = require("tools.seam")

local REPO = fs.repo_root()
local SANDBOX_REL = "tmp/seam-spawn-unit"
local SANDBOX = REPO .. "/" .. SANDBOX_REL
local CHILD_CWD = SANDBOX .. "/child-cwd"

describe("tools.seam M.spawn 重定向路径解析", function()
  local orig_cwd

  before_each(function()
    orig_cwd = lfs.currentdir()
    assert(lfs.chdir(REPO))
    fs.rmrf(SANDBOX)
    fs.mkdirp(CHILD_CWD)
  end)

  after_each(function()
    if orig_cwd then lfs.chdir(orig_cwd) end
    fs.rmrf(SANDBOX)
  end)

  it("同时传入 spec.cwd 与相对 stdout/stderr 时按调用方工作目录绝对化而非落入 spec.cwd", function()
    local rel_out = SANDBOX_REL .. "/out.log"
    local rel_err = SANDBOX_REL .. "/err.log"
    local script = "local lfs = require('lfs'); io.stdout:write(lfs.currentdir()); io.stderr:write('err-token')"

    local code = seam.spawn({
      argv = { interpreter.path(), "-e", script },
      cwd = CHILD_CWD,
      stdout = rel_out,
      stderr = rel_err,
    })

    assert.are.equal(0, code)
    assert.are.equal(seam.normalize(CHILD_CWD), seam.normalize(fs.slurp(SANDBOX .. "/out.log")))
    assert.are.equal("err-token", fs.slurp(SANDBOX .. "/err.log"))
    assert.is_false(fs.exists(CHILD_CWD .. "/" .. rel_out))
    assert.is_false(fs.exists(CHILD_CWD .. "/" .. rel_err))
  end)

  it("等价相对路径的 stdout 与 stderr 经绝对化后合并为单文件 2>&1 重定向", function()
    local rel_merged = SANDBOX_REL .. "/merged.log"
    local script = "io.stdout:write('out-part|'); io.stdout:flush(); io.stderr:write('err-part')"

    local code = seam.spawn({
      argv = { interpreter.path(), "-e", script },
      cwd = CHILD_CWD,
      stdout = rel_merged,
      stderr = "./" .. rel_merged,
    })

    assert.are.equal(0, code)
    local body = fs.slurp(SANDBOX .. "/merged.log") or ""
    assert.matches("out%-part|", body)
    assert.matches("err%-part", body)
  end)

  it("空字符串 stdout 或 stderr 立即断言失败而非拼出非法重定向", function()
    local function capture_error(fn)
      local ok, err = pcall(fn)
      assert.is_false(ok)
      return tostring(err)
    end
    assert.are.equal("spawn.stdout 无效: 路径为空", capture_error(function()
      seam.spawn({ argv = { interpreter.path(), "-e", "" }, stdout = "" })
    end))
    assert.are.equal("spawn.stderr 无效: 路径为空", capture_error(function()
      seam.spawn({ argv = { interpreter.path(), "-e", "" }, stderr = "" })
    end))
  end)
end)

describe("tools.seam 可执行文件与路径接缝", function()
  local function env_of(map)
    return function(name) return map[name] end
  end

  it("editor_cli 优先取 EGGITOR_CLI 指向的存在文件并归一路径", function()
    local existing = {
      ["D:/custom/editor-cli.exe"] = true,
      ["C:/Users/demo/.eggitor/cli/editor-cli.exe"] = true,
    }
    local path = seam.editor_cli({
      env = env_of({ EGGITOR_CLI = "D:\\custom\\editor-cli.exe", USERPROFILE = "C:/Users/demo" }),
      exists = function(p) return existing[p] == true end,
    })
    assert.are.equal("D:/custom/editor-cli.exe", path)
  end)

  it("editor_cli 在 EGGITOR_CLI 缺失时落到 USERPROFILE 默认路径", function()
    local path = seam.editor_cli({
      env = env_of({ EGGITOR_CLI = "D:/missing/editor-cli.exe", USERPROFILE = "C:\\Users\\demo" }),
      exists = function(p) return p == "C:/Users/demo/.eggitor/cli/editor-cli.exe" end,
    })
    assert.are.equal("C:/Users/demo/.eggitor/cli/editor-cli.exe", path)
  end)

  it("editor_cli 在默认路径缺失时按 PATH 顺序回退", function()
    local calls = {}
    local path = seam.editor_cli({
      env = env_of({ PATH = "C:\\tools;D:\\bin" }),
      exists = function(p)
        calls[#calls + 1] = p
        return p == "D:/bin/editor-cli.exe"
      end,
    })
    assert.are.equal("D:/bin/editor-cli.exe", path)
    assert.are.same({
      "C:/tools/editor-cli.exe",
      "C:/tools/editor-cli",
      "D:/bin/editor-cli.exe",
      "D:/bin/editor-cli",
    }, calls)
  end)

  it("editor_cli 找不到时返回 nil 与包含 EGGITOR_CLI 提示的原因", function()
    local path, err = seam.editor_cli({
      env = env_of({ USERPROFILE = "C:/Users/demo", PATH = "" }),
      exists = function() return false end,
    })
    assert.is_nil(path)
    assert.matches("EGGITOR_CLI", err, 1, true)
    assert.matches("C:/Users/demo/.eggitor/cli/editor-cli.exe", err, 1, true)
    assert.matches("PATH", err, 1, true)
  end)

  it("quote 引用参数并转义内部双引号与尾随反斜杠", function()
    assert.are.equal("\"a b\"", seam.quote("a b"))
    assert.are.equal("\"a\"\"b\"", seam.quote("a" .. string.char(34) .. "b"))
    local trailing = "dir" .. string.char(92)
    assert.are.equal("\"dir" .. string.char(92, 92) .. "\"", seam.quote(trailing))
  end)

  it("windows_temp 返回归一化的 TEMP 环境变量值", function()
    local expected = os.getenv("TEMP")
    if expected == nil then
      assert.is_nil(seam.windows_temp())
    else
      assert.are.equal(seam.normalize(expected), seam.windows_temp())
    end
  end)
end)

describe("tools.seam 路径存在性与删除表参数", function()
  local PATH_SANDBOX = REPO .. "/tmp/seam-path-unit"

  before_each(function()
    fs.rmrf(PATH_SANDBOX)
    fs.mkdirp(PATH_SANDBOX)
  end)

  after_each(function()
    fs.rmrf(PATH_SANDBOX)
  end)

  it("lexists 能识别普通文件、目录与缺失路径", function()
    assert.is_false(seam.lexists(PATH_SANDBOX .. "/missing.lua"))
    fs.write_file(PATH_SANDBOX .. "/a.lua", "return 1\n")
    assert.is_true(seam.lexists(PATH_SANDBOX .. "/a.lua"))
    assert.is_true(seam.lexists(PATH_SANDBOX))
    assert.is_false(seam.lexists(nil))
  end)

  it("lexists 把断开符号链接也视为名字被占用", function()
    local link = PATH_SANDBOX .. "/dangling"
    local target = PATH_SANDBOX .. "/missing-target"
    local _, _, code = os.execute('cmd /c mklink "' .. seam.normalize(link) .. '" "' .. seam.normalize(target) .. '" >nul 2>&1')
    if code == 0 then
      assert.is_true(seam.lexists(link))
    else
      assert.is_false(seam.lexists(link))
    end
  end)

  it("remove 兼容 { dst = path } 表参数并删除目标", function()
    local path = PATH_SANDBOX .. "/to-remove.lua"
    fs.write_file(path, "x")
    assert.is_true(seam.remove({ dst = path }))
    assert.is_false(seam.exists(path))
  end)
end)
