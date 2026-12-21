local worktree_init = require("tools.worktree_init")
local git_hooks = require("tools.git_hooks")
local seam = require("tools.seam")
local fs = require("tests.support.fs_fixture")

local REPO = fs.repo_root()
local SANDBOX = REPO .. "/tmp/worktree-init-unit"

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
end

describe("tools.worktree_init", function()
  before_each(function()
    init_repo()
  end)

  after_each(function()
    fs.rmrf(SANDBOX)
  end)

  it("首次执行安装 pre-commit，重复执行幂等返回 0", function()
    assert.are.equal(0, worktree_init.main({ "--root", SANDBOX }))
    local path = assert(git_hooks.hook_path(SANDBOX))
    assert.are.equal(git_hooks.HOOK_BODY, fs.slurp(path))
    assert.are.equal(0, worktree_init.main({ "--root", SANDBOX }))
    assert.are.equal(git_hooks.HOOK_BODY, fs.slurp(path))
  end)

  it("已有非托管 pre-commit 时拒绝覆盖并退出 1", function()
    local path = assert(git_hooks.hook_path(SANDBOX))
    local custom = "#!/bin/sh\necho owner\n"
    fs.write_file(path, custom)
    assert.are.equal(1, worktree_init.main({ "--root", SANDBOX }))
    assert.are.equal(custom, fs.slurp(path))
  end)

  it("help 退出 0，未知参数与缺值退出 2", function()
    assert.are.equal(0, worktree_init.main({ "--help" }))
    assert.are.equal(2, worktree_init.main({ "--bad" }))
    assert.are.equal(2, worktree_init.main({ "--root" }))
  end)
end)
