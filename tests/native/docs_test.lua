local docs = require("tools.docs")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")
local interpreter = require("tests.support.interpreter")

local REPO = fs.repo_root()
local ROOT = REPO .. "/tmp/docs-unit"
local DRIVER = REPO .. "/tests/support/module_driver.lua"

local STUB = table.concat({
  "---部件对象",
  "---@class Widget",
  "---@field name string 名称",
  "---@field count number 数量",
  "Widget = {}",
  "",
  "---打开部件",
  "---@return boolean",
  "function Widget.Open() end",
  "",
  "---关闭部件",
  "function Widget:Close() end",
  "",
  "---模式枚举",
  "---@enum WidgetMode",
  "WidgetMode = {",
  "  A = 1,",
  "  B = 2,",
  "}",
  "",
}, "\n")

local function run_docs(root, args)
  local argv = { interpreter.path(), DRIVER, "tools.docs", root, "docs" }
  for _, arg in ipairs(args) do argv[#argv + 1] = arg end
  return seam.capture({ argv = argv, cwd = REPO, tmp_dir = REPO .. "/tmp" })
end

describe("tools.docs 存根解析与查询", function()
  local index

  before_each(function()
    index = docs.parse_stub(STUB)
  end)

  it("提取类声明、字段、方法摘要与枚举", function()
    local cls = index.classes.Widget
    assert.is_not_nil(cls)
    assert.are.equal(2, #cls.fields)
    assert.are.equal(2, #cls.methods)
    assert.is_not_nil(index.enums.WidgetMode)
    assert.are.same({ "Widget", "WidgetMode" }, (function()
      local joined = {}
      for _, name in ipairs(index.class_names) do joined[#joined + 1] = name end
      for _, name in ipairs(index.enum_names) do joined[#joined + 1] = name end
      return joined
    end)())
  end)

  it("按类型名查询返回声明、字段与方法签名", function()
    local ok, out = docs.query_stub(index, "widget")
    assert.is_true(ok)
    assert.matches("---@field name string 名称", out)
    assert.matches("function Widget%.Open%(%)", out)
    assert.matches("字段: 2 | 方法: 2", out)
  end)

  it("按类型点成员或冒号成员查询只返回对应方法或字段", function()
    local ok, method_out = docs.query_stub(index, "widget.open")
    assert.is_true(ok)
    assert.matches("function Widget%.Open%(%)", method_out)
    assert.is_nil(method_out:find("function Widget:Close", 1, true))
    assert.matches("打开部件", method_out)

    local field_ok, field_out = docs.query_stub(index, "Widget.name")
    assert.is_true(field_ok)
    assert.matches("---@field name string 名称", field_out)
  end)

  it("枚举支持全名与短名查询", function()
    local ok, out = docs.query_stub(index, "WidgetMode")
    assert.is_true(ok)
    assert.matches("A = 1", out)
    local short_ok, short_out = docs.query_stub(index, "widgetmode")
    assert.is_true(short_ok)
    assert.matches("---@enum WidgetMode", short_out)
  end)

  it("未知类型或成员返回失败并附带近似候选", function()
    local ok, err = docs.query_stub(index, "Widgt")
    assert.is_false(ok)
    assert.matches("Widgt", err, 1, true)
    assert.matches("Widget", err, 1, true)

    local member_ok, member_err = docs.query_stub(index, "Widget.nme")
    assert.is_false(member_ok)
    assert.matches("name", member_err, 1, true)
  end)
end)

describe("tools.docs 离线检索、读取与存根命令", function()
  before_each(function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT)
  end)

  after_each(function()
    fs.rmrf(ROOT)
  end)

  it("search 在本地缓存中大小写不敏感检索并给出 get 提示", function()
    fs.write_file(ROOT .. "/.toolcache/se-manual/lua/00-intro.txt", table.concat({
      "---",
      "title: 入门",
      "source: https://example.invalid/a",
      "---",
      "Hello World",
      "第二行 hello 再次出现",
      "",
    }, "\n"))
    local code, out = run_docs(ROOT, { "search", "HELLO" })
    assert.are.equal(0, code, out)
    assert.matches("2 条命中", out, 1, true)
    assert.matches("查看: lua tools/cli.lua docs get lua/00-intro", out, 1, true)
    assert.matches("Hello World", out, 1, true)
  end)

  it("search 缺查询文本退出 2，空缓存退出 1", function()
    local code, out = run_docs(ROOT, { "search" })
    assert.are.equal(2, code, out)
    code, out = run_docs(ROOT, { "search", "hello" })
    assert.are.equal(1, code, out)
    assert.matches("本地缓存为空", out, 1, true)
  end)

  it("get 读取缓存原文并拒绝非法文档键", function()
    fs.write_file(ROOT .. "/.toolcache/se-manual/lua/00-intro.txt", "Hello World\n")
    local code, out = run_docs(ROOT, { "get", ".toolcache/se-manual/lua/00-intro.txt" })
    assert.are.equal(0, code, out)
    assert.matches("Hello World", out, 1, true)

    code, out = run_docs(ROOT, { "get", "../escape" })
    assert.are.equal(2, code, out)
    assert.matches("非法文档键", out, 1, true)
  end)

  it("get 未命中时退出 1 并提示相似文档键", function()
    fs.write_file(ROOT .. "/.toolcache/se-manual/lua/00-intro.txt", "Hello\n")
    local code, out = run_docs(ROOT, { "get", "lua/00-intr" })
    assert.are.equal(1, code, out)
    assert.matches("找不到已缓存文档", out, 1, true)
    assert.matches("lua/00-intro", out, 1, true)
  end)

  it("stub 读取仓库根 EggyAPI.lua 并按成员输出", function()
    fs.write_file(ROOT .. "/EggyAPI.lua", STUB)
    local code, out = run_docs(ROOT, { "stub", "Widget.Open" })
    assert.are.equal(0, code, out)
    assert.matches("function Widget%.Open%(%)", out)
    assert.is_nil(out:find("function Widget:Close", 1, true))

    code, out = run_docs(ROOT, { "stub" })
    assert.are.equal(2, code, out)
  end)

  it("stub 缺少 EggyAPI.lua 时退出 1", function()
    local code, out = run_docs(ROOT, { "stub", "Widget" })
    assert.are.equal(1, code, out)
    assert.matches("找不到 EggyAPI.lua", out, 1, true)
  end)

  it("参数错误与帮助输出遵循退出码契约", function()
    local code, out = run_docs(ROOT, { "--help" })
    assert.are.equal(0, code, out)
    assert.matches("用法", out, 1, true)
    code = run_docs(ROOT, { "unknown" })
    assert.are.equal(2, code)
    code = run_docs(ROOT, {})
    assert.are.equal(2, code)
    code = run_docs(ROOT, { "stub", "Widget", "extra" })
    assert.are.equal(2, code)
    code = run_docs(ROOT, { "get" })
    assert.are.equal(2, code)
  end)
end)

describe("tools.docs 同步失败保旧缓存与外部工具缺失", function()
  before_each(function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT)
  end)

  after_each(function()
    fs.rmrf(ROOT)
  end)

  it("下载失败时旧缓存保持不变且退出 1", function()
    local old_path = ROOT .. "/.toolcache/se-manual/game_api/Legacy.txt"
    fs.write_file(old_path, "旧缓存内容\n")
    local orig_which, orig_capture = seam.which, seam.capture
    seam.which = function(name)
      if name == "curl" then return "curl" end
      return orig_which(name)
    end
    seam.capture = function() return 22, "mock network down" end
    local ok, code = pcall(docs.main, {
      "sync", "api", "https://u5-creator.s3.game.163.com/manual/se/game_api/Legacy.html",
    }, { repo_root = ROOT })
    seam.which, seam.capture = orig_which, orig_capture
    assert.is_true(ok)
    assert.are.equal(1, code)
    assert.are.equal("旧缓存内容\n", fs.slurp(old_path))
  end)

  it("核心批次中途下载失败时旧缓存保持不变且退出 1", function()
    local old_path = ROOT .. "/.toolcache/se-manual/lua/00-lesson.txt"
    fs.write_file(old_path, "旧核心缓存\n")
    local lua_url = "https://u5-creator.s3.game.163.com/manual/se/lua/README.html"
    local api_url = "https://u5-creator.s3.game.163.com/manual/se/game_api/README.html"
    local links = {}
    for number = 0, 22 do
      links[#links + 1] = string.format('<a href="%02d-lesson.html">第 %02d 课</a>', number, number)
    end
    local lua_html = '<main class="vp-doc"><h1>Lua 索引</h1>' .. table.concat(links) .. "</main>"
    local api_html = '<main class="vp-doc"><h1>API 索引</h1><a href="changelog/changelog_10.html">更新</a></main>'
    local orig_which, orig_capture = seam.which, seam.capture
    seam.which = function(name)
      if name == "curl" then return "curl" end
      return orig_which(name)
    end
    seam.capture = function(spec)
      local url = spec.argv[#spec.argv]
      if url == lua_url then return 0, lua_html end
      if url == api_url then return 0, api_html end
      return 22, "mock tutorial down"
    end
    local ok, code = pcall(docs.main, { "sync" }, { repo_root = ROOT })
    seam.which, seam.capture = orig_which, orig_capture
    assert.is_true(ok)
    assert.are.equal(1, code)
    assert.are.equal("旧核心缓存\n", fs.slurp(old_path))
    assert.is_false(seam.exists(old_path .. ".new"))
  end)

  it("拒绝非官方 API URL 且不触碰缓存", function()
    local code, out = run_docs(ROOT, { "sync", "api", "https://example.invalid/api.html" })
    assert.are.equal(1, code, out)
    assert.matches("官方", out, 1, true)
  end)

  it("缺少 curl 时退出 3", function()
    local orig_which = seam.which
    seam.which = function() return nil end
    local ok, code = pcall(docs.main, { "sync" }, { repo_root = ROOT })
    seam.which = orig_which
    assert.is_true(ok)
    assert.are.equal(3, code)
  end)
end)
