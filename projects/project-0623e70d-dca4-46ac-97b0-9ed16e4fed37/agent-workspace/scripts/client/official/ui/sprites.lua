-- Runtime UI 精灵库 ModuleScript。
-- emit-ui-html 把状态切换用到的切图（精灵库模式下是全部切图）各放一份在隐藏的 uiSpriteLibrary 下；
-- 本模块按切图名取回 Sprite，精灵库模式下启动时给引用占位图的可见节点换回真实贴图。
-- 每个 ui.lua 调用一次 Sprites.create()，缓存不跨 UI 共享。

local ImageType = typeof(CS.UnityEngine.UI.Image)
local Logger = require("official.core.logger")

local Sprites = {}
local SpritesInstance = {}
SpritesInstance.__index = SpritesInstance

local function image(self, path)
    if self.scope == nil or path == nil then
        return nil
    end
    local go, reason = self.scope:GetGameObjectByPath(path)
    local component = go ~= nil and go:GetComponent(ImageType) or nil
    if component == nil then
        self.logger:warnOnce("image-" .. path, "UI image unavailable", path, "reason=" .. tostring(reason))
    end
    return component
end

-- 按切图名返回 Sprite；未登记在精灵库中的切图返回 nil。
function SpritesInstance:get(cut)
    local cached = self.cache[cut]
    if cached ~= nil then
        return cached
    end
    local holder = self.spec.holders ~= nil and self.spec.holders[cut] or nil
    if holder == nil then
        self.logger:warnOnce("cut-" .. tostring(cut), "sprite is not in the UI sprite library", tostring(cut))
        return nil
    end
    local component = image(self, holder)
    local sprite = component ~= nil and component.sprite or nil
    self.cache[cut] = sprite
    return sprite
end

-- 把 Image 换成指定切图；成功返回 true。
function SpritesInstance:assign(path, cut)
    local target = image(self, path)
    local sprite = self:get(cut)
    if target == nil or sprite == nil then
        return false
    end
    target.sprite = sprite
    return true
end

-- Start 时调用一次：隐藏精灵库容器，精灵库模式下给可见节点换回真实贴图。
function SpritesInstance:apply()
    if self.applied then
        return
    end
    self.applied = true
    if self.spec.library ~= nil and self.scope ~= nil then
        local library = self.scope:GetGameObjectByPath(self.spec.library)
        if library ~= nil then
            library:SetActive(false)
        end
    end
    -- nodes 只在精灵库模式下有内容。
    for path, cut in pairs(self.spec.nodes or {}) do
        self:assign(path, cut)
    end
end

function Sprites.create(runtimeScope, spec, loggerTag)
    return setmetatable({
        scope = runtimeScope,
        spec = (spec or {}).sprites or {},
        logger = Logger.create(loggerTag or "runtime-ui-sprites"),
        cache = {},
        applied = false,
    }, SpritesInstance)
end

return Sprites
