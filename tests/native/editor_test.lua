local editor = require("tools.editor")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")

local REPO = fs.repo_root()
local ROOT = REPO .. "/tmp/editor-unit"

local function with_seam(overrides, fn)
  local saved = {}
  for key, value in pairs(overrides) do
    saved[key] = seam[key]
    seam[key] = value
  end
  local ok, err = pcall(fn)
  for key, value in pairs(saved) do seam[key] = value end
  if not ok then error(err, 0) end
end

local OPEN_JSON = '{"running":true,"ready":true,"role":"editor","map_name":"测试图","map_id":"m1","editor_mode":"play"}'

describe("tools.editor 解析与摘要", function()
  it("parse_json 忽略前置告警并解析首个 JSON 对象", function()
    local value = editor.parse_json('warning: x\n{"running":true,"ready":true}')
    assert.is_true(value.running)
    assert.is_true(value.ready)

    local bad, err = editor.parse_json("no json here")
    assert.is_nil(bad)
    assert.matches("JSON", err, 1, true)

    local empty, empty_err = editor.parse_json(nil)
    assert.is_nil(empty)
    assert.matches("没有输出", empty_err, 1, true)
  end)

  it("parse_map_ledger 取最近更新的 SE 地图并忽略非 SE 与坏时间", function()
    local text = [[{
      "a": {"is_se": false, "updated_at": 999, "map_dir": "/a"},
      "b": {"is_se": true, "updated_at": 100, "map_dir": "/b"},
      "c": {"is_se": true, "updated_at": 300, "map_dir": "C:/maps/c"},
      "d": {"is_se": true, "updated_at": "bad", "map_dir": "/d"},
      "e": {"is_se": "false", "updated_at": 999, "map_dir": "/e"},
      "f": {"is_se": true, "updated_at": 300, "map_dir": "/f"}
    }]]
    local best = editor.parse_map_ledger(text)
    assert.are.equal("c", best.id)
    assert.are.equal("C:/maps/c", best.dir)
    assert.is_nil(editor.parse_map_ledger("not json"))
    assert.is_nil(editor.parse_map_ledger('{"x":{"is_se":false,"updated_at":1}}'))
  end)

  it("summary 区分未运行、已打开与运行未进图", function()
    assert.are.equal("没有运行中的编辑器实例", editor.summary({ running = false }))
    assert.matches("地图已打开", editor.summary({
      running = true, ready = true, role = "editor", map_name = "测试图",
      editor_mode = "play", map_id = "m1",
    }))
    local pending = editor.summary({
      running = true, ready = false, role = "launcher", lifecycle = "starting", editor_mode = "edit",
    })
    assert.matches("未进图", pending, 1, true)
    assert.matches("role=launcher", pending, 1, true)
  end)
end)

describe("tools.editor 命令行为", function()
  before_each(function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT .. "/.eggitor/cli")
  end)

  after_each(function()
    fs.rmrf(ROOT)
  end)

  it("default_map 从 USERPROFILE 下 map_ledger.json 取最近更新的 SE 地图", function()
    fs.write_file(ROOT .. "/.eggitor/cli/map_ledger.json",
      '{"old":{"is_se":true,"updated_at":10,"map_dir":"/old"},"new":{"is_se":true,"updated_at":20,"map_dir":"/new"}}')
    with_seam({
      windows_env = function(name)
        if name == "USERPROFILE" then return ROOT end
      end,
    }, function()
      local map = editor.default_map()
      assert.are.equal("new", map.id)
      assert.are.equal("/new", map.dir)
    end)
  end)

  it("status 调 editor-cli --json status 并按就绪状态返回 0 或 1", function()
    local captured_argv
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function(spec)
        captured_argv = spec.argv
        return 0, OPEN_JSON
      end,
    }, function()
      assert.are.equal(0, editor.main({ "status" }))
      assert.are.same({ "C:/fake/editor-cli.exe", "--json", "status" }, captured_argv)
    end)
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function() return 0, '{"running":true,"ready":false,"role":"launcher"}' end,
    }, function()
      assert.are.equal(1, editor.main({ "status" }))
    end)
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function() return 0, "broken output" end,
    }, function()
      assert.are.equal(1, editor.main({ "status" }))
    end)
  end)

  it("找不到 editor-cli 时 status、open、stop 均退出 3", function()
    with_seam({
      editor_cli = function() return nil, "找不到 editor-cli：设置 EGGITOR_CLI" end,
    }, function()
      assert.are.equal(3, editor.main({ "status" }))
      assert.are.equal(3, editor.main({}))
      assert.are.equal(3, editor.main({ "stop", "123" }))
    end)
  end)

  it("open 在已打开时不重复启动", function()
    local captures = {}
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function(spec)
        captures[#captures + 1] = spec.argv
        return 0, OPEN_JSON
      end,
    }, function()
      assert.are.equal(0, editor.main({ "open", "--map", "m1" }))
    end)
    assert.are.equal(1, #captures)
  end)

  it("open 指定另一张地图时即使当前已打开也会发起启动", function()
    local start_argv
    local status_calls = 0
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function(spec)
        if spec.argv[3] == "status" then
          status_calls = status_calls + 1
          if status_calls == 1 then return 0, OPEN_JSON end
          return 0, '{"running":true,"ready":true,"role":"editor","map_name":"另一图","map_id":"m2","editor_mode":"play"}'
        end
        start_argv = spec.argv
        return 0, '{"success":true}'
      end,
    }, function()
      assert.are.equal(0, editor.main({ "open", "--map", "m2" }))
    end)
    assert.are.equal("m2", start_argv[5])
  end)

  it("open 传地图与等待参数并在就绪后返回 0", function()
    local start_argv
    local status_calls = 0
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      capture = function(spec)
        if spec.argv[3] == "status" then
          status_calls = status_calls + 1
          if status_calls == 1 then return 0, '{"running":false}' end
          return 0, OPEN_JSON
        end
        start_argv = spec.argv
        return 0, '{"success":true}'
      end,
    }, function()
      assert.are.equal(0, editor.main({ "open", "--map", "m1", "--wait", "45" }))
    end)
    assert.are.same({
      "C:/fake/editor-cli.exe", "--json", "start", "--map", "m1",
      "--wait-timeout", "45", "--keep-on-timeout",
    }, start_argv)
  end)

  it("open 无 --map 时自动采用账本中最近 SE 地图", function()
    fs.write_file(ROOT .. "/.eggitor/cli/map_ledger.json",
      '{"m1":{"is_se":true,"updated_at":5,"map_dir":"/maps/m1"}}')
    local start_argv
    local status_calls = 0
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      windows_env = function(name)
        if name == "USERPROFILE" then return ROOT end
      end,
      capture = function(spec)
        if spec.argv[3] == "status" then
          status_calls = status_calls + 1
          if status_calls == 1 then return 0, '{"running":false}' end
          return 0, OPEN_JSON
        end
        start_argv = spec.argv
        return 0, '{"success":true}'
      end,
    }, function()
      assert.are.equal(0, editor.main({ "open" }))
    end)
    assert.are.equal("m1", start_argv[5])
  end)

  it("open 无地图可用或启动后未就绪时退出 1", function()
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      windows_env = function(name)
        if name == "USERPROFILE" then return ROOT end
      end,
      capture = function() return 0, '{"running":false}' end,
    }, function()
      assert.are.equal(1, editor.main({ "open" }))
    end)
    local status_calls = 0
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      windows_env = function(name)
        if name == "USERPROFILE" then return ROOT end
      end,
      capture = function(spec)
        if spec.argv[3] == "status" then
          status_calls = status_calls + 1
          return 0, '{"running":false}'
        end
        return 0, '{"success":true}'
      end,
    }, function()
      assert.are.equal(1, editor.main({ "open", "--map", "m1" }))
    end)
    assert.are.equal(2, status_calls)
  end)

  it("stop 需要目标并把目标透传给 editor-cli", function()
    local spawn_args
    local spawn_code = 0
    with_seam({
      editor_cli = function() return "C:/fake/editor-cli.exe" end,
      spawn = function(spec)
        spawn_args = spec.argv
        return spawn_code
      end,
    }, function()
      assert.are.equal(2, editor.main({ "stop" }))
      assert.are.equal(0, editor.main({ "stop", "12345" }))
      assert.are.same({ "C:/fake/editor-cli.exe", "stop", "12345" }, spawn_args)
      spawn_code = 1
      assert.are.equal(1, editor.main({ "stop", "127.0.0.1:99" }))
    end)
  end)

  it("拒绝未知参数与非正等待时间并支持帮助", function()
    assert.are.equal(0, editor.main({ "--help" }))
    assert.are.equal(2, editor.main({ "open", "--wait", "abc" }))
    assert.are.equal(2, editor.main({ "open", "--wait", "0" }))
    assert.are.equal(2, editor.main({ "open", "--unknown" }))
    assert.are.equal(2, editor.main({ "open", "--map" }))
  end)
end)
