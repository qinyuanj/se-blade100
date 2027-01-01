local git_hooks = require("tools.git_hooks")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")

local REPO = fs.repo_root()
local SANDBOX = REPO .. "/tmp/git-hooks-unit"

local function init_repo()
  fs.rmrf(SANDBOX)
  fs.mkdirp(SANDBOX)
  local git = assert(seam.which("git"), "测试需要 git")
  local code, out = seam.capture({
    argv = { git, "init", "-q", "." },
    cwd = SANDBOX,
    tmp_dir = REPO .. "/tmp",
  })
  assert.are.equal(0, code, out)
  return git
end

describe("tools.git_hooks hook 路径与安装", function()
  before_each(function()
    init_repo()
  end)

  after_each(function()
    fs.rmrf(SANDBOX)
  end)

  it("hook_path 经 git rev-parse 解析绝对 pre-commit 路径", function()
    local path, err, code = git_hooks.hook_path(SANDBOX)
    assert.is_nil(err)
    assert.is_nil(code)
    assert.is_string(path)
    assert.matches("/%.git/hooks/pre%-commit$", path)
  end)

  it("首次安装写入托管内容，重复执行幂等返回 unchanged", function()
    local path, status, code = git_hooks.install(SANDBOX)
    assert.are.equal(0, code)
    assert.are.equal("installed", status)
    local body = fs.slurp(path)
    assert.matches(git_hooks.MANAGED_HEADER, body, 1, true)
    assert.matches("lua tools/cli.lua test fast --compact", body, 1, true)
    assert.matches("exec lua tools/cli.lua emmylua", body, 1, true)
    assert.matches("unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE", body, 1, true)
    assert.are.equal(git_hooks.HOOK_BODY, body)
    assert.is_true(body:find("#!/bin/sh", 1, true) == 1)
    local fast_pos = body:find("lua tools/cli.lua test fast --compact || exit $?", 1, true)
    local emmy_pos = body:find("exec lua tools/cli.lua emmylua", 1, true)
    assert.is_not_nil(fast_pos)
    assert.is_not_nil(emmy_pos)
    assert.is_true(fast_pos < emmy_pos, "pre-commit 必须先跑 fast 再跑 emmylua")

    local again_path, again_status, again_code = git_hooks.install(SANDBOX)
    assert.are.equal(path, again_path)
    assert.are.equal("unchanged", again_status)
    assert.are.equal(0, again_code)
  end)

  it("自家旧版托管 hook 升级为当前内容并清理备份", function()
    local path = assert(git_hooks.hook_path(SANDBOX))
    fs.write_file(path, "#!/bin/sh\n" .. git_hooks.MANAGED_HEADER .. "\nold body\n")
    local upgraded, status, code = git_hooks.install(SANDBOX)
    assert.are.equal(path, upgraded)
    assert.are.equal("updated", status)
    assert.are.equal(0, code)
    assert.are.equal(git_hooks.HOOK_BODY, fs.slurp(path))
    assert.is_false(seam.exists(path .. ".bak"))
    assert.is_false(seam.exists(path .. ".partial"))
  end)

  it("拒绝覆盖非托管 pre-commit 且保留原内容", function()
    local path = assert(git_hooks.hook_path(SANDBOX))
    local custom = "#!/bin/sh\necho custom\n"
    fs.write_file(path, custom)
    local installed, err, code = git_hooks.install(SANDBOX)
    assert.is_nil(installed)
    assert.matches("拒绝覆盖", err, 1, true)
    assert.are.equal(1, code)
    assert.are.equal(custom, fs.slurp(path))
    assert.is_false(seam.exists(path .. ".partial"))
  end)

  it("安装与升级都不触碰既有 pre-push 钩子", function()
    local hook = assert(git_hooks.hook_path(SANDBOX))
    local pre_push = hook:gsub("pre%-commit$", "pre-push")
    fs.write_file(pre_push, "#!/bin/sh\necho keep-push\n")
    assert.are.equal(0, select(3, git_hooks.install(SANDBOX)))
    assert.are.equal("#!/bin/sh\necho keep-push\n", fs.slurp(pre_push))
    fs.write_file(hook, "#!/bin/sh\n" .. git_hooks.MANAGED_HEADER .. "\nold\n")
    assert.are.equal(0, select(3, git_hooks.install(SANDBOX)))
    assert.are.equal("#!/bin/sh\necho keep-push\n", fs.slurp(pre_push))
  end)
end)

describe("tools.git_hooks 命令入口", function()
  local orig_which

  before_each(function()
    orig_which = seam.which
    init_repo()
  end)

  after_each(function()
    seam.which = orig_which
    fs.rmrf(SANDBOX)
  end)

  it("help 退出 0，未知参数退出 2", function()
    assert.are.equal(0, git_hooks.main({ "--help" }, {}))
    assert.are.equal(2, git_hooks.main({ "--bad" }, {}))
    assert.are.equal(2, git_hooks.main({ "--root" }, {}))
  end)

  it("--root 指向检出根时幂等安装并返回 0", function()
    assert.are.equal(0, git_hooks.main({ "--root", SANDBOX }, {}))
    assert.are.equal(0, git_hooks.main({ "--root", SANDBOX }, {}))
  end)

  it("找不到 git 时退出 3", function()
    seam.which = function() return nil end
    assert.are.equal(3, git_hooks.main({ "--root", SANDBOX }, {}))
  end)
end)
