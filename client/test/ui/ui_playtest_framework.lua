-- client/test/ui/ui_playtest_framework.lua
-- 唯一真源位于 .codemaker/skills/eggy-se-ui-dev/references/playtest/references/ui-playtest-framework.lua
-- 复制到 client/test/ui/ui_playtest_framework.lua 使用
-- Studio-only: 非 Studio 环境不初始化、不创建节点、不注册计时器
local TF = {}
local RunService = game:GetService("RunService")
if not RunService:IsStudio() then return TF end

local function Studio()
    if not RunService:IsStudio() then error("NOT_STUDIO") end
end

-- EuiManager
local initOk, initErr = pcall(function()
    local localPlayer = game:GetService("Players").LocalPlayer
    TF.localPlayer = localPlayer
    TF.euiManager = localPlayer.PlayerGui.EuiManager
    TF.rootNode = TF.euiManager:GetRootNode()
end)
if not initOk then
    print("[TEST:ERROR] framework_init | " .. tostring(initErr))
end
local rootNode = TF.rootNode

-- runner
function TF.createRunner(suiteName)
    Studio()
    local runner = {
        suiteName = suiteName,
        passed = 0,
        failed = 0,
        shared = {},  -- 步骤间共享数据，替代 _G 全局变量
    }

    print("[TEST:BEGIN] " .. suiteName)

    function runner:assert(name, condition, detail)
        if condition then
            self.passed = self.passed + 1
            print("[TEST:PASS] " .. name)
        else
            self.failed = self.failed + 1
            local msg = "[TEST:FAIL] " .. name
            if detail then
                msg = msg .. " | " .. tostring(detail)
            end
            print(msg)
        end
    end

    function runner:assertNotNil(name, value)
        self:assert(name, value ~= nil, "got nil")
    end

    function runner:assertEqual(name, actual, expected, detail)
        local ok = actual == expected
        local info = detail or ("expected " .. tostring(expected) .. " actual " .. tostring(actual))
        self:assert(name, ok, info)
    end

    function runner:assertInRange(name, actual, expected, tolerance, detail)
        tolerance = tolerance or 0.01
        local ok = math.abs(actual - expected) <= tolerance
        local info = detail or ("expected " .. tostring(expected) .. " +/-" .. tostring(tolerance) .. " actual " .. tostring(actual))
        self:assert(name, ok, info)
    end

    function runner:assertVisible(name, node)
        if node == nil then
            self:assert(name, false, "node is nil")
        else
            self:assert(name, node.Visible == true, "Visible=" .. tostring(node.Visible))
        end
    end

    function runner:assertHidden(name, node)
        if node == nil then
            self:assert(name, false, "node is nil")
        else
            self:assert(name, node.Visible == false, "Visible=" .. tostring(node.Visible))
        end
    end

    function runner:assertText(name, node, expected)
        if node == nil then
            self:assert(name, false, "node is nil")
        else
            local actual = node.Text
            self:assert(name, actual == expected,
                "expected '" .. tostring(expected) .. "' actual '" .. tostring(actual) .. "'")
        end
    end

    function runner:assertNodeRemoved(name, nodeName)
        local node = TF.findNode(nodeName)
        self:assert(name, node == nil,
            "node '" .. tostring(nodeName) .. "' still exists")
    end

    function runner:assertTouchEnabled(name, node, expected)
        if node == nil then
            self:assert(name, false, "node is nil")
        else
            self:assert(name, node.TouchEnabled == expected,
                "expected TouchEnabled=" .. tostring(expected) .. " actual " .. tostring(node.TouchEnabled))
        end
    end

    function runner:assertOpacity(name, node, expected, tolerance)
        if node == nil then
            self:assert(name, false, "node is nil")
        else
            tolerance = tolerance or 0.05
            self:assertInRange(name, node.Opacity, expected, tolerance)
        end
    end

    function runner:finish()
        print("[TEST:END] " .. self.suiteName ..
            " | passed=" .. self.passed ..
            " failed=" .. self.failed)
    end

    return runner
end

-- 当前公开 UserInputService 没有输入注入接口。
-- 这里直接触发 OnClicked Signal，只验证回调与业务状态，不验证命中测试。
function TF.dispatchClick(node)
    Studio()
    if node == nil then
        return false, "node is nil"
    end
    if node.OnClicked == nil then
        return false, "node has no OnClicked signal"
    end
    return pcall(function()
        node.OnClicked:Fire(TF.localPlayer)
    end)
end

-- 拖拽/滑动处理函数应由业务模块导出，并以可构造的领域参数测试。
-- EUITouchInfo 只能由真实输入回调提供，测试不得伪造。
function TF.runAction(action, ...)
    if type(action) ~= "function" then
        return false, "action must be a function"
    end
    return pcall(action, ...)
end

-- findNode
function TF.findNode(name)
    Studio()
    return rootNode:FindFirstChild(name, true)
end

function TF.findAndClick(name)
    local node = TF.findNode(name)
    if node == nil then
        print("[TEST:FAIL] findAndClick_" .. tostring(name) .. " | node not found: " .. tostring(name))
        return
    end
    return TF.dispatchClick(node)
end

-- 同一父节点坐标系内的 AABB（考虑 Anchor、Scale、Rotation）。
-- 当前公开 EUI API 没有 GetWorldPosition；不同父节点不可直接比较此结果。
function TF.getAABB(node)
    if not node then return nil end
    local position = node.Position
    local sz = node.Size
    local an = node.Anchor
    local scale = node.Scale
    local rot = node.Rotation or 0

    -- 缩放后的尺寸
    local scaledW = sz.x * scale.x
    local scaledH = sz.y * scale.y

    -- 四个角相对于锚点的偏移（缩放后、旋转前）
    local corners = {
        { x = -scaledW * an.x,       y = -scaledH * an.y },
        { x =  scaledW * (1 - an.x), y = -scaledH * an.y },
        { x =  scaledW * (1 - an.x), y =  scaledH * (1 - an.y) },
        { x = -scaledW * an.x,       y =  scaledH * (1 - an.y) },
    }

    -- 若有旋转，对每个角应用旋转变换
    if math.abs(rot) > 0.01 then
        local rad = math.rad(rot)
        local cosR = math.cos(rad)
        local sinR = math.sin(rad)
        for i, c in ipairs(corners) do
            corners[i] = {
                x = c.x * cosR - c.y * sinR,
                y = c.x * sinR + c.y * cosR,
            }
        end
    end

    -- 求旋转后的 AABB
    local minX, maxX = corners[1].x, corners[1].x
    local minY, maxY = corners[1].y, corners[1].y
    for i = 2, 4 do
        if corners[i].x < minX then minX = corners[i].x end
        if corners[i].x > maxX then maxX = corners[i].x end
        if corners[i].y < minY then minY = corners[i].y end
        if corners[i].y > maxY then maxY = corners[i].y end
    end

    return {
        left   = position.x + minX,
        right  = position.x + maxX,
        bottom = position.y + minY,
        top    = position.y + maxY,
    }
end

function TF.isOverlap(a, b)
    return a.left < b.right  and a.right  > b.left
       and a.bottom < b.top  and a.top    > b.bottom
end

-- ============ 高级 API (v2) ============

--- 查找节点并断言非 nil（合并 findNode + assertNotNil）
function TF.findNodeOrFail(runner, name, stepPrefix)
    local node = TF.findNode(name)
    local prefix = stepPrefix or name
    runner:assertNotNil(prefix .. "_exists", node)
    return node
end

--- 安全派发点击信号：查找 + 断言存在 + OnClicked:Fire
function TF.safeClick(runner, name)
    local node = TF.findNode(name)
    if node == nil then
        runner:assert(name .. "_click", false, name .. " not found, skip click")
        return false
    end
    local ok, err = TF.dispatchClick(node)
    runner:assert(name .. "_clicked", ok, err)
    return ok
end

--- 安全调用业务动作：用于拖拽、滑动等无法公开注入真实输入的逻辑测试
function TF.safeAction(runner, name, action, ...)
    local ok, err = TF.runAction(action, ...)
    runner:assert(name, ok, err)
    return ok
end

--- 场景分隔标记：插入到 steps 数组中，在日志输出 [TEST:SCENE] 标记
function TF.scene(name)
    return {
        name = "scene_" .. name,
        delay = 0,
        fn = function(r)
            print("[TEST:SCENE] === " .. name .. " ===")
        end,
    }
end

--- 验证节点 Transform（Position/Rotation/Anchor/Scale），nil 字段跳过
function TF.assertTransform(runner, stepName, node, expectations)
    if not node then
        runner:assert(stepName .. "_node_exists", false, "node is nil, cannot check transform")
        return
    end
    local e = expectations
    if e.x ~= nil then
        runner:assertInRange(stepName .. "_pos_x", node.Position.x, e.x, 1)
    end
    if e.y ~= nil then
        runner:assertInRange(stepName .. "_pos_y", node.Position.y, e.y, 1)
    end
    if e.rotation ~= nil then
        runner:assertInRange(stepName .. "_rotation", node.Rotation, e.rotation, 0.1)
    end
    if e.anchorX ~= nil then
        runner:assertInRange(stepName .. "_anchor_x", node.Anchor.x, e.anchorX, 0.01)
    end
    if e.anchorY ~= nil then
        runner:assertInRange(stepName .. "_anchor_y", node.Anchor.y, e.anchorY, 0.01)
    end
    if e.scaleX ~= nil then
        local scale = node.Scale
        runner:assertInRange(stepName .. "_scale_x", scale.x, e.scaleX, 0.01)
    end
    if e.scaleY ~= nil then
        local scale = node.Scale
        runner:assertInRange(stepName .. "_scale_y", scale.y, e.scaleY, 0.01)
    end
end

--- 获取根节点直接子节点数量（泄漏检测用）
function TF.getRootChildCount()
    local children = rootNode:GetChildren()
    if type(children) == "table" then
        return #children
    end
    return 0
end

-- ScreenGui 没有公开 TakeScreenshot；这里只输出由外部 CLI 消费的检查点。
function TF.screenshot(label)
    Studio()
    label = label or "unnamed"
    print("[TEST:SCREENSHOT_REQUEST] " .. label)
end

function TF.screenshotStep(label)
    return {
        name = "ss_" .. (label or "unnamed"),
        delay = 0,
        fn = function(r)
            TF.screenshot(label)
        end,
    }
end

-- runSteps (同步串行执行)
-- steps: { { name, delay, fn } }
-- step.fn 必须是同步函数，不支持异步等待
function TF.runSteps(runner, steps)
    Studio()
    local timerService = game:GetService("TimerService")
    local index = 1

    local function runNext()
        if index > #steps then
            runner:finish()
            return
        end

        local step = steps[index]
        index = index + 1
        local delay = step.delay or 0

        timerService:CreateTimer(1, delay, false, function()
            print("[TEST:STEP] " .. tostring(step.name))
            local ok, err = pcall(step.fn, runner)
            if not ok then
                print("[TEST:ERROR] step=" .. tostring(step.name) .. " | " .. tostring(err))
                runner.failed = runner.failed + 1
            end
            runNext()
        end)
    end

    runNext()
end

return TF
