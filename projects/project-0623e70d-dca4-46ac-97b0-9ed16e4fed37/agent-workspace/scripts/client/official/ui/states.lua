-- Runtime UI 状态 ModuleScript。
-- 按 emit-ui-html 生成的 UI_SPEC 切换视图显隐与控件状态（换图、显隐、换文字），并配置填充型动态件。
-- 游戏 Lua 只写「玩法状态 → 视图/控件状态」；preview(view, state) 供原生实拍自检逐状态采集。
-- 每个 ui.lua 调用一次 States.create()，记录的原始值与当前状态不跨 UI 共享。

local UI = CS.UnityEngine.UI
local ImageType = typeof(UI.Image)
local TextType = typeof(UI.Text)
local Logger = require("official.core.logger")

local States = {}
local StatesInstance = {}
StatesInstance.__index = StatesInstance

local FILL_METHODS = {
    x = { method = UI.Image.FillMethod.Horizontal, origin = UI.Image.OriginHorizontal.Left },
    xReverse = { method = UI.Image.FillMethod.Horizontal, origin = UI.Image.OriginHorizontal.Right },
    y = { method = UI.Image.FillMethod.Vertical, origin = UI.Image.OriginVertical.Bottom },
    yReverse = { method = UI.Image.FillMethod.Vertical, origin = UI.Image.OriginVertical.Top },
    radial = { method = UI.Image.FillMethod.Radial360, origin = UI.Image.Origin360.Top },
}

local function node(self, path)
    local cached = self.nodes[path]
    if cached ~= nil then
        return cached
    end
    if self.scope == nil then
        return nil
    end
    local go, reason = self.scope:GetGameObjectByPath(path)
    if go == nil then
        self.logger:warnOnce("node-" .. path, "UI node unavailable", path, "reason=" .. tostring(reason))
        return nil
    end
    self.nodes[path] = go
    return go
end

local COMPONENT_TYPES = { Image = ImageType, Text = TextType }

-- 按路径缓存 Image/Text 组件；fill 每帧调用，不重复 GetComponent。
local function component(self, path, kind)
    local cache = self.components[kind]
    local found = cache[path]
    if found == nil then
        local go = node(self, path)
        found = go ~= nil and go:GetComponent(COMPONENT_TYPES[kind]) or nil
        cache[path] = found
    end
    return found
end

-- 第一次改动某个节点前记住它的默认值，状态撤销时恢复。
local function remember(self, path, field)
    local original = self.originals[path]
    if original == nil then
        original = {}
        self.originals[path] = original
    end
    if original[field] ~= nil then
        return
    end
    if field == "active" then
        local go = node(self, path)
        if go ~= nil then
            original.active = go.activeSelf
        end
    elseif field == "sprite" then
        local image = component(self, path, "Image")
        if image ~= nil then
            original.sprite = { value = image.sprite }
        end
    elseif field == "text" then
        local text = component(self, path, "Text")
        if text ~= nil then
            original.text = text.text
        end
    end
end

local function setActive(self, path, active)
    local go = node(self, path)
    if go ~= nil then
        go:SetActive(active)
    end
end

local function revert(self, state)
    for path in pairs(state.sprite or {}) do
        local original = self.originals[path]
        local image = component(self, path, "Image")
        if original ~= nil and original.sprite ~= nil and image ~= nil then
            image.sprite = original.sprite.value
        end
    end
    for _, list in ipairs({ state.show or {}, state.hide or {} }) do
        for _, path in ipairs(list) do
            local original = self.originals[path]
            if original ~= nil and original.active ~= nil then
                setActive(self, path, original.active)
            end
        end
    end
    for path in pairs(state.text or {}) do
        local original = self.originals[path]
        local text = component(self, path, "Text")
        if original ~= nil and original.text ~= nil and text ~= nil then
            text.text = original.text
        end
    end
end

local function applyState(self, state)
    for path, cut in pairs(state.sprite or {}) do
        remember(self, path, "sprite")
        local image = component(self, path, "Image")
        local sprite = self.sprites ~= nil and self.sprites:get(cut) or nil
        if image == nil or sprite == nil then
            self.logger:warnOnce("sprite-" .. path .. "-" .. cut, "state sprite unavailable", path, cut)
        else
            image.sprite = sprite
        end
    end
    for _, path in ipairs(state.show or {}) do
        remember(self, path, "active")
        setActive(self, path, true)
    end
    for _, path in ipairs(state.hide or {}) do
        remember(self, path, "active")
        setActive(self, path, false)
    end
    for path, value in pairs(state.text or {}) do
        remember(self, path, "text")
        local text = component(self, path, "Text")
        if text ~= nil then
            text.text = tostring(value)
        end
    end
end

local function viewState(self, view, stateName)
    local data = self.spec.views ~= nil and self.spec.views[view] or nil
    return data, data ~= nil and data.states ~= nil and data.states[stateName or "default"] or nil
end

local function resetControls(self)
    for controlPath in pairs(self.current) do
        self:set(controlPath, nil)
    end
end

-- 切换单个控件的状态；stateName 为 nil 或 "default" 时恢复默认外观。返回 true 表示已切换。
function StatesInstance:set(controlPath, stateName)
    local states = self.spec.controls ~= nil and self.spec.controls[controlPath] or nil
    if stateName == "default" then
        stateName = nil
    end
    local target = nil
    if stateName ~= nil then
        target = states ~= nil and states[stateName] or nil
        if target == nil then
            self.logger:warnOnce("state-" .. controlPath .. "-" .. tostring(stateName), "unknown UI state", controlPath, tostring(stateName))
            return false
        end
    end
    local current = self.current[controlPath]
    if current == stateName then
        return true
    end
    if current ~= nil then
        revert(self, states[current])
    end
    self.current[controlPath] = stateName
    if target ~= nil then
        applyState(self, target)
    end
    return true
end

function StatesInstance:get(controlPath)
    return self.current[controlPath] or "default"
end

-- 显示或隐藏一个视图的顶层组。
function StatesInstance:showView(view, visible)
    local data = viewState(self, view)
    if data == nil then
        self.logger:warnOnce("view-" .. tostring(view), "unknown UI view", tostring(view))
        return false
    end
    for _, root in ipairs(data.roots) do
        setActive(self, root, visible ~= false)
    end
    return true
end

function StatesInstance:hideView(view)
    return self:showView(view, false)
end

-- 按视图状态表一次切换多个控件；视图状态未列出的控件保持不变。
function StatesInstance:applyViewState(view, stateName)
    local _, mapping = viewState(self, view, stateName)
    if mapping == nil then
        self.logger:warnOnce("view-state-" .. tostring(view) .. "-" .. tostring(stateName), "unknown UI view state", tostring(view), tostring(stateName))
        return false
    end
    for controlPath, controlState in pairs(mapping) do
        self:set(controlPath, controlState)
    end
    return true
end

-- 实拍自检入口：只显示该视图，其它控件回到默认，再套用视图状态；与 HTML 预览的同名图对照。
function StatesInstance:preview(view, stateName)
    local data, mapping = viewState(self, view, stateName)
    if data == nil then
        return false, "unknown view " .. tostring(view)
    elseif mapping == nil then
        return false, "unknown state " .. tostring(stateName)
    end
    local shown = {}
    for _, root in ipairs(data.roots) do
        shown[root] = true
    end
    for _, group in ipairs(self.spec.groups or {}) do
        setActive(self, group.path, shown[group.path] == true)
    end
    resetControls(self)
    return self:applyViewState(view, stateName)
end

-- 填充型动态件（生命、冷却、进度）：首次调用时配置为 Filled，之后只写 fillAmount。
function StatesInstance:fill(path, ratio)
    local image = component(self, path, "Image")
    if image == nil then
        return false
    end
    if not self.configuredFills[path] then
        local kind = self.spec.fills ~= nil and self.spec.fills[path] or "x"
        local fill = FILL_METHODS[kind] or FILL_METHODS.x
        image.type = UI.Image.Type.Filled
        image.fillMethod = fill.method
        image.fillOrigin = fill.origin
        self.configuredFills[path] = true
    end
    image.fillAmount = math.max(0, math.min(1, tonumber(ratio) or 0))
    return true
end

-- Start 时调用：按规格隐藏初始不可见的节点，全部控件回到默认状态。
function StatesInstance:reset()
    resetControls(self)
    for _, path in ipairs(self.spec.hidden or {}) do
        setActive(self, path, false)
    end
end

function StatesInstance:dispose()
    self.nodes = {}
    self.components = { Image = {}, Text = {} }
    self.originals = {}
    self.current = {}
    self.configuredFills = {}
end

function States.create(runtimeScope, spec, sprites, loggerTag)
    return setmetatable({
        scope = runtimeScope,
        spec = spec or {},
        sprites = sprites,
        logger = Logger.create(loggerTag or "runtime-ui-states"),
        nodes = {},
        components = { Image = {}, Text = {} },
        originals = {},
        current = {},
        configuredFills = {},
    }, StatesInstance)
end

return States
