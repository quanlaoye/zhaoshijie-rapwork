local Logger = require("official.core.logger")

local logger = Logger.create("official-anim-player-binding")
local Binding = {}

-- 占位表是 xLua 对命名空间或缺失 C# 类型返回的伪对象（带 .fqn），仅可用于具体 C# 类型或实例，不可传入 CS.UnityEngine 等命名空间表。
function Binding.isRealCsValue(value)
    if value == nil then return false end
    if type(value) ~= "table" then return true end
    local ok, fqn = pcall(rawget, value, ".fqn")
    return ok and fqn == nil
end

function Binding.resolveCs(getter)
    local ok, value = pcall(getter)
    if ok and Binding.isRealCsValue(value) then return value end
    return nil
end

function Binding.alive(value)
    if value == nil then return false end
    local ok, isNil = pcall(function()
        return value.Equals ~= nil and value:Equals(nil) or false
    end)
    return ok and isNil ~= true
end

function Binding.isActorAlive(actor)
    if actor == nil then return false end
    local ok, alive = pcall(function() return Binding.alive(actor.gameObject) end)
    return ok and alive == true
end

function Binding.safeTypeOf(csType)
    if not Binding.isRealCsValue(csType) then return nil end
    if typeof == nil then return csType end
    local ok, systemType = pcall(typeof, csType)
    if not ok or systemType == nil or not Binding.isRealCsValue(systemType) then return nil end
    return systemType
end

function Binding.iterateArray(collection)
    if collection == nil then return nil end
    local okLen, len = pcall(function() return collection.Length end)
    if not (okLen and type(len) == "number") then
        okLen, len = pcall(function() return collection.Count end)
    end
    if okLen and type(len) == "number" then
        local index = -1
        return function()
            index = index + 1
            return index < len and collection[index] or nil
        end
    end
    if type(collection) == "table" then
        local index = 0
        return function()
            index = index + 1
            return collection[index]
        end
    end
    return nil
end

--- 通过 Hips 骨骼定位渲染层 Avatar 上已初始化的人形 Animator。
function Binding.resolveAnimator(actor)
    if actor == nil then return nil end
    local bones = Binding.resolveCs(function() return CS.UnityEngine.HumanBodyBones end)
    local animatorType = Binding.safeTypeOf(Binding.resolveCs(function() return CS.UnityEngine.Animator end))
    if bones == nil or animatorType == nil then return nil end
    local ok, animator = pcall(function()
        if not Binding.alive(actor.gameObject) then return nil end
        local hips = actor:GetBoneTransform(bones.Hips)
        if not Binding.alive(hips) then return nil end
        local comp = hips:GetComponentInParent(animatorType)
        if not Binding.alive(comp) or not comp.isInitialized or not comp.isHuman then return nil end
        if not Binding.alive(comp.avatar) or not comp.avatar.isValid then return nil end
        return comp
    end)
    return ok and animator or nil
end

local function captureParameters(animator, paramTypes)
    local result, iter = {}, Binding.iterateArray(animator.parameters)
    if iter == nil or paramTypes == nil then return result end
    for param in iter do
        -- 使用已交付 XLua 包装支持的 nameHash，部分包装没有 name。
        local id, kind, value = param.nameHash, param.type, nil
        if kind == paramTypes.Float then value = animator:GetFloat(id)
        elseif kind == paramTypes.Int then value = animator:GetInteger(id)
        elseif kind == paramTypes.Bool then value = animator:GetBool(id) end
        if value ~= nil then result[#result + 1] = { id, kind, value } end
    end
    return result
end

local function restoreParameters(animator, values, paramTypes)
    local supported, iter = {}, Binding.iterateArray(animator.parameters)
    if iter == nil or paramTypes == nil then return end
    for param in iter do supported[param.nameHash] = param.type end
    for _, item in ipairs(values) do
        if supported[item[1]] == item[2] then
            if item[2] == paramTypes.Float then animator:SetFloat(item[1], item[3])
            elseif item[2] == paramTypes.Int then animator:SetInteger(item[1], item[3])
            else animator:SetBool(item[1], item[3]) end
        end
    end
end

local function overrideClip(controller, clip)
    -- 已交付 XLua 包装只支持字符串索引器，不支持 Clip 重载。
    local value = controller:get_Item(clip.name)
    return Binding.alive(value) and value or clip
end

local function readOption(fn, fallback)
    return type(fn) == "function" and fn() or fallback
end

--- 为 GameRoot/AvatarAnimProxy 薄壳脚本创建绑定宿主，负责全员控制器的探测、安装与释放。
function Binding.createHost(options)
    options = options or {}
    local watched, bindings, ugcBindings = {}, {}, {}
    local host = {}

    local function controllerKey() return readOption(options.getControllerKey, options.controllerKey) or "player.default" end
    local function inheritedSlots() return readOption(options.getInheritedSlots, options.inheritedSlots) or "" end
    local function nativeController() return readOption(options.getNativeController, options.nativeController) end

    local function releaseBinding(id)
        local ugc = ugcBindings[id]
        ugcBindings[id] = nil
        local api = Binding.resolveCs(function() return CS.ModularAnim.Runtime.PlayerAnimatorBinding end)
        if Binding.alive(ugc) and api ~= nil then pcall(function() api.Release(ugc) end) end
        local record = bindings[id]
        bindings[id] = nil
        if record == nil then return end
        local paramTypes = Binding.resolveCs(function() return CS.UnityEngine.AnimatorControllerParameterType end)
        local unityObject = Binding.resolveCs(function() return CS.UnityEngine.Object end)
        local current = Binding.alive(record.animator) and record.animator.runtimeAnimatorController or nil
        if Binding.alive(current) and current == record.installed then
            local snapshot = captureParameters(record.animator, paramTypes)
            pcall(function() record.actor:SetOverrideAnimationController(nil) end)
            record.animator.runtimeAnimatorController = record.baseline
            restoreParameters(record.animator, snapshot, paramTypes)
        end
        if unityObject ~= nil and Binding.alive(record.installed) then unityObject.Destroy(record.installed) end
    end

    local function tryNative(actor, key)
        local native = nativeController()
        if key ~= controllerKey() or not Binding.alive(native) then return false, "controller is not defined" end
        local animator = Binding.resolveAnimator(actor)
        local paramTypes = Binding.resolveCs(function() return CS.UnityEngine.AnimatorControllerParameterType end)
        local unityObject = Binding.resolveCs(function() return CS.UnityEngine.Object end)
        if animator == nil then return false, "Avatar is not ready" end
        if paramTypes == nil or unityObject == nil then return false, "UnityEngine is unavailable" end

        local old = bindings[actor.actorID]
        if old ~= nil and old.animator == animator and animator.runtimeAnimatorController == old.installed and old.key == key then
            return true
        end
        if old ~= nil then releaseBinding(actor.actorID) end

        local baseline = animator.runtimeAnimatorController
        local snapshot = captureParameters(animator, paramTypes)
        local overrideType = Binding.safeTypeOf(Binding.resolveCs(function() return CS.UnityEngine.AnimatorOverrideController end))
        local sourceIsOverride = overrideType ~= nil and overrideType:IsInstanceOfType(native)
        local baselineIsOverride = Binding.alive(baseline) and overrideType ~= nil and overrideType:IsInstanceOfType(baseline)
        local inherited, baselineNames, sourceNames, resolved = {}, {}, {}, {}
        for name in string.gmatch(inheritedSlots(), "[^\n]+") do inherited[name] = true end

        if baselineIsOverride then
            local baseClips = baseline.runtimeAnimatorController.animationClips
            for i = 0, baseClips.Length - 1 do
                local clip = baseClips[i]
                if baselineNames[clip.name] ~= nil and baselineNames[clip.name] ~= clip then error("ambiguous Avatar slot: " .. clip.name) end
                baselineNames[clip.name] = clip
            end
        end

        local clips = (sourceIsOverride and native.runtimeAnimatorController or native).animationClips
        for i = 0, clips.Length - 1 do
            local clip = clips[i]
            if sourceNames[clip.name] ~= nil and sourceNames[clip.name] ~= clip then error("ambiguous published slot: " .. clip.name) end
            local replacement = sourceIsOverride and overrideClip(native, clip) or clip
            if inherited[clip.name] and baselineNames[clip.name] ~= nil then replacement = overrideClip(baseline, baselineNames[clip.name]) end
            if sourceNames[clip.name] == nil then resolved[#resolved + 1] = { clip, replacement } end
            sourceNames[clip.name] = clip
        end

        local installed = nil
        local ok, failure = pcall(function()
            actor:SetOverrideAnimationController(native)
            installed = animator.runtimeAnimatorController
            if not Binding.alive(installed) or installed == baseline or overrideType == nil or not overrideType:IsInstanceOfType(installed) then
                error("SDK did not install an override controller")
            end
            for _, pair in ipairs(resolved) do
                installed:set_Item(pair[1].name, pair[2])
                if installed:get_Item(pair[1].name) ~= pair[2] then error("SDK did not apply animation slot: " .. pair[1].name) end
            end
            restoreParameters(animator, snapshot, paramTypes)
        end)
        if not ok then
            pcall(function() actor:SetOverrideAnimationController(nil) end)
            animator.runtimeAnimatorController = baseline
            pcall(function() restoreParameters(animator, snapshot, paramTypes) end)
            if Binding.alive(installed) and installed ~= baseline and installed ~= native then unityObject.Destroy(installed) end
            return false, tostring(failure)
        end
        bindings[actor.actorID] = { actor = actor, animator = animator, baseline = baseline, installed = installed, key = key }
        return true
    end

    local function notifyBound(actor)
        if type(options.onBound) == "function" then pcall(options.onBound, actor) end
    end

    function host:tryUseAnimationController(actor, key)
        if actor == nil or key == nil or key == "" then return false, "actor/key is missing" end
        local ok, applied = pcall(function() return actor:TryUseAnimationController(key) end)
        if ok and applied == true then notifyBound(actor); return true end

        local ugcOk, ugcApplied = pcall(function()
            if key ~= controllerKey() then return false end
            local animator = Binding.resolveAnimator(actor)
            local api = Binding.resolveCs(function() return CS.ModularAnim.Runtime.PlayerAnimatorBinding end)
            if animator == nil or api == nil then return false end
            if api.TryUseAnimationController(animator.gameObject, "__player/" .. key) then
                local prevUgc = ugcBindings[actor.actorID]
                if prevUgc ~= nil and prevUgc ~= animator.gameObject and Binding.alive(prevUgc) then
                    pcall(function() api.Release(prevUgc) end)
                end
                ugcBindings[actor.actorID] = animator.gameObject
                return true
            end
            return false
        end)
        if ugcOk and ugcApplied == true then notifyBound(actor); return true end

        local nativeOk, nativeApplied, reason = pcall(tryNative, actor, key)
        if nativeOk then
            if nativeApplied == true then notifyBound(actor) end
            return nativeApplied, reason
        end
        return false, tostring(nativeApplied)
    end

    local function bindReady(actor)
        local applied, reason = host:tryUseAnimationController(actor, controllerKey())
        if not applied then logger:warnOnce("keep-current:" .. tostring(reason), "keeping current player controller:", reason) end
    end

    local function watch(actor)
        if not Binding.isActorAlive(actor) then return end
        local existing = watched[actor.actorID]
        if existing == nil or existing.actor ~= actor then
            if existing ~= nil then pcall(function() existing.actor.onActorLoaded:RemoveListener(existing.callback) end) end
            local callback = function(loaded) bindReady(loaded) end
            pcall(function() actor.onActorLoaded:AddListener(callback) end)
            watched[actor.actorID] = { actor = actor, callback = callback }
        end
        -- 脚本启动晚于 Avatar 加载时立即执行一次补绑定。
        if Binding.resolveAnimator(actor) ~= nil then bindReady(actor) end
    end

    function host:start()
        local actors = Binding.resolveCs(function() return CS.DouyinActorService.GetActors() end)
        local iter = Binding.iterateArray(actors)
        if iter == nil then return end
        for actor in iter do watch(actor) end
    end

    function host:onActorSpawned(actor) watch(actor) end

    function host:onActorDespawned(actor)
        if actor == nil then return end
        local item = watched[actor.actorID]
        if item ~= nil then
            pcall(function() if item.actor.onActorLoaded ~= nil then item.actor.onActorLoaded:RemoveListener(item.callback) end end)
            watched[actor.actorID] = nil
        end
        if type(options.onDespawned) == "function" then pcall(options.onDespawned, actor.actorID) end
        releaseBinding(actor.actorID)
    end

    function host:destroy()
        local allIds, seen = {}, {}
        local function collect(map)
            for id in pairs(map) do
                if not seen[id] then
                    seen[id] = true
                    allIds[#allIds + 1] = id
                end
            end
        end
        collect(watched)
        collect(bindings)
        collect(ugcBindings)
        for _, item in pairs(watched) do
            pcall(function() if item.actor.onActorLoaded ~= nil then item.actor.onActorLoaded:RemoveListener(item.callback) end end)
        end
        watched = {}
        for _, id in ipairs(allIds) do
            if type(options.onDespawned) == "function" then pcall(options.onDespawned, id) end
            releaseBinding(id)
        end
    end

    return host
end

return Binding
