local emmylua = require("tools.emmylua")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")

local REPO = fs.repo_root()
local ROOT = REPO .. "/tmp/emmylua-unit"
local BASELINE = ROOT .. "/tools/emmylua_baseline.txt"
local DIAG_OUTPUT = table.concat({
  "--- common/foo.lua [2 errors]",
  "error: 未定义全局符号 [undefined-global]",
  "  --> common/foo.lua:12:3",
  "error: 另一处未定义符号 [undefined-global]",
  "  --> common/foo.lua:20:1",
  "warning: 未使用局部变量 [unused-local]",
  "  --> server/bar.lua:5:2",
  "error: 范围外诊断 [undefined-global]",
  "  --> tools/x.lua:1:1",
  "error: 包内诊断 [undefined-global]",
  "  --> common/packages/spoke/a.lua:3:1",
  "",
}, "\n")

local function run_main(args, opts)
  opts = opts or {}
  local orig_which, orig_capture = seam.which, seam.capture
  seam.which = function()
    if opts.missing_tool then return nil end
    return "C:/fake/emmylua_check.exe"
  end
  seam.capture = function(spec)
    if spec.argv[2] == "--version" then
      return 0, opts.version or "emmylua_check 0.25.1\n"
    end
    return opts.code or 0, opts.output or ""
  end
  local ok, code = pcall(emmylua.main, args, { repo_root = ROOT })
  seam.which, seam.capture = orig_which, orig_capture
  assert.is_true(ok, tostring(code))
  return code
end

describe("tools.emmylua 参数与扫描范围", function()
  it("parse 接受检查、更新基线、帮助并拒绝未知与重复参数", function()
    assert.are.equal("check", emmylua.parse({}).mode)
    assert.are.equal("update", emmylua.parse({ "--update-baseline" }).mode)
    assert.is_true(emmylua.parse({ "--help" }).help)
    assert.is_true(emmylua.parse({ "-h" }).help)
    local opts, err = emmylua.parse({ "--bad" })
    assert.is_nil(opts)
    assert.matches("未知参数", err, 1, true)
    opts, err = emmylua.parse({ "--update-baseline", "--update-baseline" })
    assert.is_nil(opts)
    assert.matches("重复指定", err, 1, true)
  end)

  it("in_scope 只纳入三端业务目录并排除测试、包与编辑器触发目录", function()
    assert.is_true(emmylua.in_scope("client/app/main.lua"))
    assert.is_true(emmylua.in_scope("common/kernel/api.lua"))
    assert.is_true(emmylua.in_scope("server/core/foo.lua"))
    assert.is_false(emmylua.in_scope("tests/native/x.lua"))
    assert.is_false(emmylua.in_scope("tools/docs.lua"))
    assert.is_false(emmylua.in_scope("data/Foo.lua"))
    assert.is_false(emmylua.in_scope("docs/a.md"))
    assert.is_false(emmylua.in_scope("common/packages/spoke/api.lua"))
    assert.is_false(emmylua.in_scope("client/packages/p/a.lua"))
    assert.is_false(emmylua.in_scope("server/_trigger/a.lua"))
  end)
end)

describe("tools.emmylua 诊断聚合与基线读写", function()
  it("parse_diagnostics 按路径与诊断码聚合并剔除范围外条目", function()
    local counts, details, total = emmylua.parse_diagnostics(DIAG_OUTPUT, ".")
    assert.are.equal(2, counts["common/foo.lua:undefined-global"])
    assert.are.equal(1, counts["server/bar.lua:unused-local"])
    assert.is_nil(counts["tools/x.lua:undefined-global"])
    assert.is_nil(counts["common/packages/spoke/a.lua:undefined-global"])
    assert.are.equal(3, total)
    assert.are.equal(2, #details["common/foo.lua:undefined-global"])
    assert.matches("common/foo.lua:12", details["common/foo.lua:undefined-global"][1], 1, true)
  end)

  it("parse_diagnostics 剥掉仓库根前缀并对同行同码去重", function()
    local text = table.concat({
      "error: 重复位置 [undefined-global]",
      "  --> D:/repo/common/foo.lua:12:3",
      "  --> D:/repo/common/foo.lua:12:3",
      "",
    }, "\n")
    local counts, _, total = emmylua.parse_diagnostics(text, "D:/repo")
    assert.are.equal(1, counts["common/foo.lua:undefined-global"])
    assert.are.equal(1, total)
  end)

  it("parse_diagnostics 区分同行不同列并只去重同位置", function()
    local text = table.concat({
      "error: 同码多列 [undefined-global]",
      "  --> common/foo.lua:12:3",
      "  --> common/foo.lua:12:15",
      "  --> common/foo.lua:12:3",
      "",
    }, "\n")
    local counts, _, total = emmylua.parse_diagnostics(text, ".")
    assert.are.equal(2, counts["common/foo.lua:undefined-global"])
    assert.are.equal(2, total)
  end)

  it("read_baseline 与 write_baseline 往返保持排序与总数", function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT .. "/tools")
    local missing, err = emmylua.read_baseline(ROOT)
    assert.is_nil(missing)
    assert.matches("缺少基线文件", err, 1, true)

    local counts = {
      ["common/b.lua:code2"] = 2,
      ["common/a.lua:code1"] = 1,
      ["common/zero.lua:code0"] = 0,
    }
    assert.is_true(emmylua.write_baseline(ROOT, counts))
    local body = fs.slurp(BASELINE)
    assert.is_true(body:sub(1, 2) == "--")
    assert.is_true(body:find("common/a.lua:code1:1", 1, true) < body:find("common/b.lua:code2:2", 1, true))
    assert.is_nil(body:find("common/zero.lua", 1, true))

    local loaded, load_err, total = emmylua.read_baseline(ROOT)
    assert.is_nil(load_err)
    assert.are.same({ ["common/a.lua:code1"] = 1, ["common/b.lua:code2"] = 2 }, loaded)
    assert.are.equal(3, total)
  end)

  it("read_baseline 拒绝格式错误与重复桶", function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT .. "/tools")
    fs.write_file(BASELINE, "-- 注释\nbad line\n")
    local counts, err = emmylua.read_baseline(ROOT)
    assert.is_nil(counts)
    assert.matches("格式无效", err, 1, true)

    fs.write_file(BASELINE, "common/a.lua:code1:1\ncommon/a.lua:code1:2\n")
    counts, err = emmylua.read_baseline(ROOT)
    assert.is_nil(counts)
    assert.matches("重复桶", err, 1, true)
  end)
end)

describe("tools.emmylua 门禁与基线棘轮", function()
  before_each(function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT .. "/tools")
  end)

  after_each(function()
    fs.rmrf(ROOT)
  end)

  it("基线内诊断通过，超出基线退出 1", function()
    fs.write_file(BASELINE, "common/foo.lua:undefined-global:2\nserver/bar.lua:unused-local:1\n")
    assert.are.equal(0, run_main({}, { output = DIAG_OUTPUT }))

    fs.write_file(BASELINE, "common/foo.lua:undefined-global:1\nserver/bar.lua:unused-local:1\n")
    assert.are.equal(1, run_main({}, { output = DIAG_OUTPUT }))
  end)

  it("存在超额诊断时拒绝更新基线且不改写文件", function()
    fs.write_file(BASELINE, "common/foo.lua:undefined-global:1\n")
    local before = fs.slurp(BASELINE)
    assert.are.equal(2, run_main({ "--update-baseline" }, { output = DIAG_OUTPUT }))
    assert.are.equal(before, fs.slurp(BASELINE))
  end)

  it("诊断减少时允许更新基线收窄计数", function()
    fs.write_file(BASELINE, "common/foo.lua:undefined-global:2\n")
    assert.are.equal(0, run_main({ "--update-baseline" }, { output = "" }))
    local counts, err, total = emmylua.read_baseline(ROOT)
    assert.is_nil(err)
    assert.are.same({}, counts)
    assert.are.equal(0, total)
  end)

  it("基线缺失时允许生成初始基线，之后回归检查可通过", function()
    assert.are.equal(0, run_main({ "--update-baseline" }, { output = DIAG_OUTPUT }))
    local counts = emmylua.read_baseline(ROOT)
    assert.are.equal(2, counts["common/foo.lua:undefined-global"])
    assert.are.equal(0, run_main({}, { output = DIAG_OUTPUT }))
  end)

  it("工具缺失、版本不符与诊断器运行失败分别给出 3、3、1", function()
    assert.are.equal(3, run_main({}, { missing_tool = true }))
    assert.are.equal(3, run_main({}, { version = "emmylua_check 0.24.0\n" }))
    assert.are.equal(3, run_main({}, { version = "emmylua_check 0.25.10\n" }))
    assert.are.equal(1, run_main({}, { code = 1, output = "Failed to load workspace\n" }))
  end)

  it("格式损坏的既有基线不会被静默重写", function()
    fs.write_file(BASELINE, "bad line\n")
    local before = fs.slurp(BASELINE)
    assert.are.equal(1, run_main({ "--update-baseline" }, { output = "" }))
    assert.are.equal(before, fs.slurp(BASELINE))
  end)

  it("帮助退出 0，未知参数退出 2", function()
    assert.are.equal(0, run_main({ "--help" }, {}))
    assert.are.equal(2, run_main({ "unknown" }, {}))
  end)
end)
