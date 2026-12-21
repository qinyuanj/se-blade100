local screenshot = require("tools.screenshot")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")

local REPO = fs.repo_root()
local ROOT = REPO .. "/tmp/screenshot-unit"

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

describe("tools.screenshot 参数解析与互斥", function()
  it("接受合法开关、值与后端选项", function()
    local opts = screenshot.parse({ "--window", "client", "--screen", "--out", "a.png" })
    assert.are.equal("client", opts.window)
    assert.is_true(opts.screen)
    assert.are.equal("a.png", opts.out)
    assert.are.equal("auto", screenshot.parse({ "--backend", "auto" }).backend)
    assert.are.equal("editor-cli", screenshot.parse({ "--backend", "editor-cli" }).backend)
    assert.is_true(screenshot.parse({ "--help" }).help)
    assert.are.equal(42, screenshot.parse({ "--hwnd", "0x2A" }).hwnd)
    assert.are.equal(42, screenshot.parse({ "--hwnd", "42" }).hwnd)
    assert.are.equal("-50,0,120,100", screenshot.parse({ "--rect", "-50,0,120,100" }).rect)
  end)

  it("拒绝非法后端、缺失值与非法句柄", function()
    local opts, err = screenshot.parse({ "--backend", "bad" })
    assert.is_nil(opts)
    assert.matches("--backend", err, 1, true)

    opts, err = screenshot.parse({ "--window" })
    assert.is_nil(opts)
    assert.matches("需要一个值", err, 1, true)

    for _, raw in ipairs({ "0", "-1", "xyz" }) do
      opts, err = screenshot.parse({ "--hwnd", raw })
      assert.is_nil(opts, raw)
      assert.matches("--hwnd", err, 1, true)
    end
  end)

  it("拒绝冲突的选项组合", function()
    local cases = {
      { { "--list", "--info" }, "--list 只能搭配 --window" },
      { { "--list", "--out", "x.png" }, "--list 只能搭配 --window" },
      { { "--hwnd", "123", "--window", "x" }, "--hwnd 不能与" },
      { { "--all", "--verify-fresh" }, "--verify-fresh" },
      { { "--verify-fresh", "--info" }, "--verify-fresh" },
      { { "--backend", "editor-cli", "--window", "x" }, "--backend editor-cli" },
    }
    for _, case in ipairs(cases) do
      local opts, err = screenshot.parse(case[1])
      assert.is_nil(opts, case[2])
      assert.matches(case[2], err, 1, true)
    end
  end)

  it("parse_rect 校验四元组与正宽高", function()
    local rect = screenshot.parse_rect("-10,20,300,400")
    assert.are.same({ x = -10, y = 20, w = 300, h = 400 }, rect)
    local bad, err = screenshot.parse_rect("1,2,3")
    assert.is_nil(bad)
    assert.matches("X,Y,W,H", err, 1, true)
    bad, err = screenshot.parse_rect("1,2,0,4")
    assert.is_nil(bad)
    assert.matches("为正", err, 1, true)
  end)

  it("indexed_out 在扩展名前插入序号，无扩展名直接追加", function()
    assert.are.equal("a/b/foo-2.png", screenshot.indexed_out("a/b/foo.png", 2))
    assert.are.equal("foo-2", screenshot.indexed_out("foo", 2))
    assert.are.equal("foo.tar-2.gz", screenshot.indexed_out("foo.tar.gz", 2))
  end)

  it("framing 优先矩形并校验格式", function()
    local frame = screenshot.framing({ rect = "1,2,300,400" })
    assert.are.equal("-Rect", frame.flag)
    assert.are.equal("1,2,300,400", frame.value)
    assert.are.equal(300, frame.rect.w)
    frame = screenshot.framing({ window = "abc" })
    assert.are.equal("-Window", frame.flag)
    assert.are.equal("abc", frame.value)
    local bad, err = screenshot.framing({ rect = "bad" })
    assert.is_nil(bad)
    assert.matches("X,Y,W,H", err, 1, true)
  end)
end)

describe("tools.screenshot 抓屏输出解析与诊断", function()
  it("parse_info 提取 INFO 行与 RESULT 值", function()
    local lines, result = screenshot.parse_info("INFO 屏幕 DISPLAY1\nRESULT=OK INFO 非虚拟屏\n")
    assert.are.same({ "屏幕 DISPLAY1" }, lines)
    assert.are.equal("OK INFO 非虚拟屏", result)
  end)

  it("parse_windows 与 format_window 按固定字段解析候选窗口", function()
    local wins = screenshot.parse_windows(table.concat({
      "WIN 12345 678 10,20,800,600 client 测试 标题",
      "WIN 99 7 -10,-20,100,100 ? 无进程名",
      "",
    }, "\n"))
    assert.are.equal(2, #wins)
    assert.are.equal(12345, wins[1].hwnd)
    assert.are.equal(678, wins[1].pid)
    assert.are.equal(10, wins[1].x)
    assert.are.equal(800, wins[1].w)
    assert.are.equal("client", wins[1].proc)
    assert.are.equal("测试 标题", wins[1].title)
    assert.are.equal("", wins[2].proc)
    assert.are.equal("无进程名", wins[2].title)
    assert.are.equal(
      "1 hwnd=0x3039 pid=678 rect=10,20,800,600 proc=client title=测试 标题",
      screenshot.format_window(1, wins[1])
    )
  end)

  it("显示路径判定区分物理 PCI 与虚拟屏", function()
    local pci = "INFO 判定 非虚拟屏\nINFO 显卡 PCI pci=1 non_pci=0\n"
    assert.is_true(screenshot.is_pci_host(pci))
    assert.is_false(screenshot.is_virtual_display_info(pci))
    local virtual = "INFO 判定 虚拟屏\nINFO 显卡 非PCI pci=0 non_pci=1\n"
    assert.is_false(screenshot.is_pci_host(virtual))
    assert.is_true(screenshot.is_virtual_display_info(virtual))
  end)

  it("parse_editor_cli_result 解析成功与失败两种 JSON 形态", function()
    local meta = screenshot.parse_editor_cli_result(0,
      '{"success":true,"data":{"width":1280,"height":720,"validation":"FRAME_VALID"}}')
    assert.are.same({ width = 1280, height = 720, validation = "FRAME_VALID" }, meta)

    meta = screenshot.parse_editor_cli_result(0, '{"success":true,"width":640,"height":480}')
    assert.are.equal(640, meta.width)
    assert.are.equal("FRAME_VALID", meta.validation)

    local bad, err = screenshot.parse_editor_cli_result(0,
      '{"success":false,"error":{"code":"FRAME_NEAR_BLACK","message":"画面过暗"}}')
    assert.is_nil(bad)
    assert.matches("FRAME_NEAR_BLACK", err, 1, true)
    assert.matches("画面过暗", err, 1, true)

    bad, err = screenshot.parse_editor_cli_result(1,
      '{"error":{"code":"WINDOW_NOT_FOUND","message":"找不到窗口"}}')
    assert.is_nil(bad)
    assert.matches("WINDOW_NOT_FOUND", err, 1, true)

    bad, err = screenshot.parse_editor_cli_result(1, "plain failure")
    assert.is_nil(bad)
    assert.are.equal("plain failure", err)

    bad, err = screenshot.parse_editor_cli_result(0, "not json")
    assert.is_nil(bad)
    assert.matches("未返回合法 JSON", err, 1, true)
  end)

  it("file_digest 返回字节数与 SHA-256", function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT)
    fs.write_file(ROOT .. "/abc.bin", "abc")
    local size, digest = screenshot.file_digest(ROOT .. "/abc.bin")
    assert.are.equal(3, size)
    assert.are.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", digest)
    local missing_size, missing_digest, err = screenshot.file_digest(ROOT .. "/missing.bin")
    assert.is_nil(missing_size)
    assert.is_nil(missing_digest)
    assert.is_string(err)
    fs.rmrf(ROOT)
  end)

  it("classify_not_found 区分虚拟屏、跨桌面与无客户端窗口", function()
    local cross_reason = "WINDOW_NOT_FOUND 找不到窗口；当前可见窗口: "
    assert.is_true(screenshot.is_cross_desktop_unreachable(cross_reason))
    assert.is_false(screenshot.is_cross_desktop_unreachable("WINDOW_NOT_FOUND；当前可见窗口: foo"))
    assert.is_false(screenshot.is_cross_desktop_unreachable("other failure"))

    local virtual_info = "INFO 判定 虚拟屏\n"
    local diag = screenshot.classify_not_found(cross_reason, virtual_info)
    assert.are.equal("VIRTUAL_DISPLAY_NO_SURFACE", diag.diag)
    diag = screenshot.classify_not_found(cross_reason, "INFO 判定 非虚拟屏\n")
    assert.are.equal("CROSS_DESKTOP_UNREACHABLE", diag.diag)
    diag = screenshot.classify_not_found(
      "WINDOW_NOT_FOUND 当前无运行中的 client.exe；当前可见窗口: foo", virtual_info)
    assert.are.equal("NO_CLIENT_WINDOW", diag.diag)
    diag = screenshot.classify_not_found(
      "WINDOW_NOT_FOUND 当前无运行中的 client.exe；当前可见窗口: foo", "INFO 判定 非虚拟屏\n")
    assert.are.equal("NO_CLIENT_WINDOW", diag.diag)
    diag = screenshot.classify_not_found("WINDOW_NOT_FOUND", "INFO 判定 非虚拟屏\n")
    assert.are.equal("NO_CLIENT_WINDOW", diag.diag)
    assert.is_nil(screenshot.classify_not_found("other failure", "INFO 判定 非虚拟屏\n"))
  end)
end)

describe("tools.screenshot 抓图命令与模拟接缝", function()
  before_each(function()
    fs.rmrf(ROOT)
    fs.mkdirp(ROOT)
  end)

  after_each(function()
    fs.rmrf(ROOT)
  end)

  it("帮助输出退出 0，--info 与 --rect 同用退出 2", function()
    assert.are.equal(0, screenshot.main({ "--help" }, { repo_root = REPO }))
    assert.are.equal(2, screenshot.main({ "--info", "--rect", "1,2,3,4" }, { repo_root = REPO }))
  end)

  it("缺少 pwsh 或抓屏脚本时在抓图前退出 3", function()
    with_seam({ which = function() return nil end }, function()
      assert.are.equal(3, screenshot.main({ "--out", ROOT .. "/a.png" }, { repo_root = REPO }))
    end)
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      exists = function() return false end,
    }, function()
      assert.are.equal(3, screenshot.main({ "--out", ROOT .. "/a.png" }, { repo_root = REPO }))
    end)
  end)

  it("缺 editor-cli 时退出 3", function()
    with_seam({
      editor_cli = function() return nil, "找不到 editor-cli" end,
    }, function()
      assert.are.equal(3, screenshot.main({ "--backend", "editor-cli", "--out", ROOT .. "/e.png" }, {
        repo_root = REPO,
      }))
    end)
  end)

  it("--list 透传 -List 并按候选行输出", function()
    local captured
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      capture = function(spec)
        captured = spec.argv
        return 0, table.concat({
          "WIN 12345 678 10,20,800,600 client 甲",
          "WIN 99 7 -10,-20,100,100 ? 乙",
          "RESULT=OK LIST 2",
          "",
        }, "\n")
      end,
    }, function()
      assert.are.equal(0, screenshot.main({ "--list" }, { repo_root = REPO }))
    end)
    assert.is_true(table.concat(captured, " "):find("-List", 1, true) ~= nil)
  end)

  it("--info 透传 -Info 并返回 0", function()
    local captured
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      capture = function(spec)
        captured = spec.argv
        return 0, "INFO 判定 非虚拟屏\nINFO 显卡 PCI pci=1 non_pci=0\nRESULT=OK INFO 非虚拟屏\n"
      end,
    }, function()
      assert.are.equal(0, screenshot.main({ "--info" }, { repo_root = REPO }))
    end)
    assert.is_true(table.concat(captured, " "):find("-Info", 1, true) ~= nil)
  end)

  it("--hwnd 规范成十进制并透传 -Hwnd 参数", function()
    local captured
    local out = ROOT .. "/hwnd.png"
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      capture = function(spec)
        captured = spec.argv
        local out_path
        for index = 1, #spec.argv do
          if spec.argv[index] == "-Out" then out_path = spec.argv[index + 1] end
        end
        fs.write_file(out_path, "frame")
        return 0, "RESULT=OK 1,2,3,4 标题 bg " .. out_path
      end,
    }, function()
      assert.are.equal(0, screenshot.main({ "--hwnd", "0x2A", "--out", out }, { repo_root = REPO }))
    end)
    local found_hwnd
    for index = 1, #captured do
      if captured[index] == "-Hwnd" then found_hwnd = captured[index + 1] end
    end
    assert.are.equal("42", found_hwnd)
    assert.are.equal("frame", fs.slurp(out))
  end)

  it("--verify-fresh 连拍两帧并保留第二帧", function()
    local frames = { "first-frame", "second-frame" }
    local calls = 0
    local out = ROOT .. "/fresh.png"
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      sleep = function() end,
      capture = function(spec)
        calls = calls + 1
        local out_path
        for index = 1, #spec.argv do
          if spec.argv[index] == "-Out" then out_path = spec.argv[index + 1] end
        end
        fs.write_file(out_path, frames[calls])
        return 0, "RESULT=OK 1,2,3,4 标题 bg " .. out_path
      end,
    }, function()
      assert.are.equal(0, screenshot.main({ "--verify-fresh", "--out", out }, { repo_root = REPO }))
    end)
    assert.are.equal(2, calls)
    assert.are.equal("second-frame", fs.slurp(out))
  end)

  it("--all 按序号模板落盘并核对回执张数", function()
    local out = ROOT .. "/all.png"
    local captured_argv
    with_seam({
      which = function() return "C:/fake/pwsh.exe" end,
      capture = function(spec)
        captured_argv = spec.argv
        local template
        for index = 1, #spec.argv do
          if spec.argv[index] == "-Out" then template = spec.argv[index + 1] end
        end
        for number = 1, 2 do
          fs.write_file(template:gsub("{n}", tostring(number)), "shot-" .. number)
        end
        return 0, table.concat({
          "SHOT=OK 1,2,3,4 甲 bg " .. ROOT .. "/all-1.png",
          "SHOT=OK 1,2,3,4 乙 bg " .. ROOT .. "/all-2.png",
          "RESULT=OK ALL 2",
          "",
        }, "\n")
      end,
    }, function()
      assert.are.equal(0, screenshot.main({ "--all", "--out", out }, { repo_root = REPO }))
    end)
    assert.are.equal("-All", captured_argv[5])
    assert.are.equal("shot-1", fs.slurp(ROOT .. "/all-1.png"))
    assert.are.equal("shot-2", fs.slurp(ROOT .. "/all-2.png"))
  end)
end)
