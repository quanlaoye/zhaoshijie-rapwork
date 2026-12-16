-- Runtime UI 舞台布局 ModuleScript。
-- 读取 emit-ui-html 生成的 UI_SPEC.groups：CanvasScaler 按高度匹配，宽于 16:9 的屏幕画布更宽；
-- 带锚点的顶层组整体等比缩放并贴到对应角落或边，stretch 组保留 ConvertJsonToUgui 的拉伸锚点。
-- 每个 ui.lua 调用一次 Layout.create()，实例状态不跨 UI 共享。

local Vector2 = CS.UnityEngine.Vector2
local Vector3 = CS.UnityEngine.Vector3
local RectTransformType = typeof(CS.UnityEngine.RectTransform)
local Logger = require("official.core.logger")

local Layout = {}
local LayoutInstance = {}
LayoutInstance.__index = LayoutInstance

-- 锚点在设计坐标（y 向下）中的比例位置；stretch 不在表中，表示不接管。
local ANCHOR_FACTORS = {
    topLeft = { 0, 0 },
    top = { 0.5, 0 },
    topRight = { 1, 0 },
    left = { 0, 0.5 },
    center = { 0.5, 0.5 },
    right = { 1, 0.5 },
    bottomLeft = { 0, 1 },
    bottom = { 0.5, 1 },
    bottomRight = { 1, 1 },
}

local function resolveGroups(self)
    if self.resolved then
        return
    end
    self.resolved = true
    if self.scope == nil then
        self.logger:warnOnce("scope", "runtime scope unavailable; layout disabled")
        return
    end
    for _, group in ipairs(self.spec.groups or {}) do
        local go, reason = self.scope:GetGameObjectByPath(group.path)
        local rect = go ~= nil and go:GetComponent(RectTransformType) or nil
        if rect == nil then
            self.logger:warnOnce("missing-" .. group.path, "layout group unavailable", group.path, "reason=" .. tostring(reason))
        else
            self.groups[#self.groups + 1] = { rect = rect, data = group, factors = ANCHOR_FACTORS[group.anchor] }
        end
    end
    -- 顶层组的父节点即 UI 画布；只查一次，之后每帧只读它的尺寸。
    local parent = self.groups[1] ~= nil and self.groups[1].rect.parent or nil
    self.canvasRect = parent ~= nil and parent:GetComponent(RectTransformType) or nil
end

local function canvasSize(self)
    if self.canvasRect == nil then
        return nil
    end
    local size = self.canvasRect.rect
    if size.width <= 0 or size.height <= 0 then
        return nil
    end
    return size.width, size.height
end

-- 按当前画布尺寸重新放置全部顶层组；画布未就绪时返回 false，下一帧 update 会重试。
function LayoutInstance:apply()
    resolveGroups(self)
    local width, height = canvasSize(self)
    if width == nil then
        return false
    end
    self.lastWidth, self.lastHeight = width, height
    local designWidth, designHeight = self.spec.canvas[1], self.spec.canvas[2]
    local scale = math.min(width / designWidth, height / designHeight)
    for _, group in ipairs(self.groups) do
        local factors = group.factors
        if factors ~= nil then
            local ax, ay = factors[1], factors[2]
            local x, y, w, h = group.data.rect[1], group.data.rect[2], group.data.rect[3], group.data.rect[4]
            -- 设计坐标到实际画布：actual = offset + scale * design，与 HTML 预览的变换一致。
            local pivotX = ax * (width - designWidth * scale) + scale * (x + ax * w)
            local pivotY = ay * (height - designHeight * scale) + scale * (y + ay * h)
            local rect = group.rect
            rect.anchorMin = Vector2(ax, 1 - ay)
            rect.anchorMax = Vector2(ax, 1 - ay)
            rect.pivot = Vector2(ax, 1 - ay)
            rect.sizeDelta = Vector2(w, h)
            rect.localScale = Vector3(scale, scale, 1)
            rect.anchoredPosition = Vector2(pivotX - ax * width, -(pivotY - ay * height))
        end
    end
    return true
end

-- 由 ui.lua 的 Update() 每帧调用；只有画布尺寸变化（旋转、窗口缩放）时才重新布局。
function LayoutInstance:update()
    if self.lastWidth == nil then
        self:apply()
        return
    end
    local width, height = canvasSize(self)
    if width ~= nil and (math.abs(width - self.lastWidth) > 0.5 or math.abs(height - self.lastHeight) > 0.5) then
        self:apply()
    end
end

function Layout.create(runtimeScope, spec, loggerTag)
    return setmetatable({
        scope = runtimeScope,
        spec = spec or {},
        logger = Logger.create(loggerTag or "runtime-ui-layout"),
        groups = {},
        resolved = false,
    }, LayoutInstance)
end

return Layout
