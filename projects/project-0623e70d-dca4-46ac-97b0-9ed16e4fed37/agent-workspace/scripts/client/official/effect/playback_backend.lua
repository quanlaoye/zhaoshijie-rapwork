-- official.effect.playback 的内部宿主后端适配（编辑器 EffectSystem 与预览/发布态原生 ParticleSystem）。
local Utils = require("official.effect.playback_utils")

local Backend = {}

-- 编辑器宿主：转调 C# EffectSystem。
local function createStudioBackend(system)
    local Studio = { system = system }

    function Studio.resolve(gameObject, key)
        return Studio.system:ResolvePoolTemplate(gameObject, key)
    end

    function Studio.resolveReferenced(gameObject)
        return Utils.findMarkedRoot(gameObject, function(candidate)
            return Studio.system:GetComponent(candidate) ~= nil
        end)
    end

    function Studio.isReady(template)
        return Studio.system:IsPoolTemplateReady(template)
    end

    function Studio.isLooping(template)
        return Studio.system:IsPoolTemplateLooping(template)
    end

    -- 副本激活时由 MonoChain.Awake 按复制来源接管特效资源，这里不必处理。
    function Studio.adopt()
    end

    function Studio.play(template)
        return Studio.system:PlayTemplate(template)
    end

    -- 通过 PlayTemplate 激活并取消 EffectSystem 挂起的自然停播收尾监听，不触及嵌套独立效果根。
    function Studio.activateForEnvelope(target)
        return Studio.system:PlayTemplate(target) == true
    end

    function Studio.stop(template, immediate)
        Studio.system:StopTemplate(template, immediate)
    end

    function Studio.ownedPlayable(target)
        return Utils.collectOwnedSystems(
            target,
            function(go)
                local comp = Studio.system:GetComponent(go)
                return comp ~= nil and comp.Systems or nil
            end,
            function(go)
                return Studio.system:GetComponent(go) ~= nil
            end
        ).playable
    end

    function Studio.spawn(gameObject, template, key, position, options)
        if type(key) ~= "string" then
            -- 公开池接口按名称解析；确认仍是引用对象，避免同名模板导致误播。
            gameObject = template
            key = template.name
            local resolved, exact = pcall(function()
                local candidate = Studio.system:ResolvePoolTemplate(gameObject, key)
                return candidate ~= nil and candidate:Equals(template)
            end)
            if not resolved or not exact then
                return nil, Utils.Reason.NotFound
            end
        end
        if position == nil then
            return Studio.system:Spawn(gameObject, key)
        end
        local rotation = options ~= nil and options.rotation or template.transform.rotation
        local scale = options ~= nil and options.scale or 1
        local parent = options ~= nil and Utils.resolveTransform(options.parent) or nil
        return Studio.system:SpawnAt(gameObject, key, position, rotation, scale, parent)
    end

    return Studio
end

-- 预览端与发布态没有 EffectSystem：直接驱动原生 ParticleSystem，并用宿主定时器收尾。
local function createNativeBackend()
    local Native = {
        CopyCapacity = 8,
        FadeGraceSeconds = 0.1,
        FadePollSeconds = 0.25,
        -- 与 studio 一致：发射时长 ≤30 秒是生成侧硬预算，超时强制收尾。
        FadeTimeoutSeconds = 30,
        PoolRootName = "__EffectPool",
        -- 发布转换（WorldSdkEffectPublisher）移除 EffectRuntimeRoot 时留下的空子节点标识。
        RootMarkerName = "__EffectRoot",
        copies = {},
        fades = {},
        -- 预览端效果根为热更类型，发布态取到占位表；按 System.Type 取组件避免字符串重载告警。
        runtimeRootType = nil,
    }

    do
        local ok, value = pcall(function()
            return CS.Hamlet.AIEffects.EffectRuntimeRoot
        end)
        if ok and Utils.isRealCsValue(value) and typeof ~= nil then
            local typed, systemType = pcall(typeof, value)
            if typed then
                Native.runtimeRootType = systemType
            end
        end
    end

    -- 整棵子树（含 inactive 与自身）的粒子：Stop 与收尾用这个范围，同 C# StopTemplate。
    function Native.collect(gameObject)
        local array = gameObject:GetComponentsInChildren(Utils.particleType(), true)
        local all = {}
        for index = 0, array.Length - 1 do
            if array[index] ~= nil then
                all[#all + 1] = array[index]
            end
        end
        return Utils.classifySystems(all)
    end

    -- 预览端效果根带 EffectRuntimeRoot；发布态已被移除，类型也不存在，返回 nil。
    function Native.runtimeRoot(gameObject)
        local rootType = Native.runtimeRootType
        if rootType == nil then
            return nil
        end
        local ok, root = pcall(function()
            return gameObject:GetComponent(rootType)
        end)
        if ok and Utils.isRealCsValue(root) and not Utils.isDestroyed(root) then
            return root
        end
        return nil
    end

    -- 预览端认 EffectRuntimeRoot，发布态认发布转换留下的标记子节点；不按层级猜测。
    function Native.isEffectRoot(gameObject)
        if Native.runtimeRoot(gameObject) ~= nil then
            return true
        end
        local ok, marker = pcall(function()
            return gameObject.transform:Find(Native.RootMarkerName)
        end)
        return ok and marker ~= nil
    end

    function Native.owned(template)
        return Utils.collectOwnedSystems(
            template,
            function(go)
                local root = Native.runtimeRoot(go)
                return root ~= nil and root.Systems or nil
            end,
            Native.isEffectRoot
        )
    end

    function Native.ownedPlayable(target)
        return Native.owned(target).playable
    end

    -- 预览端副本按复制来源逐节点配对接管效果资源；发布态无效果根时为空操作。
    function Native.adopt(template, copy)
        local pending = { { template.transform, copy.transform } }
        while #pending > 0 do
            local pair = table.remove(pending)
            local source, target = pair[1], pair[2]
            local sourceRoot = Native.runtimeRoot(source.gameObject)
            if sourceRoot ~= nil then
                local targetRoot = Native.runtimeRoot(target.gameObject)
                if targetRoot == nil then
                    error("effect copy lost its runtime root: " .. tostring(target.gameObject.name))
                end
                targetRoot:AdoptClone(sourceRoot)
            end
            for index = 0, source.childCount - 1 do
                pending[#pending + 1] = { source:GetChild(index), target:GetChild(index) }
            end
        end
    end

    -- 与 C# ResolvePoolTemplate 同规则：沿父链逐层找同名直接子节点，只认效果根。
    function Native.resolve(gameObject, key)
        local normalized = key:match("^%s*(.-)%s*$")
        if normalized == "" then
            return nil
        end
        local node = gameObject.transform
        while node ~= nil do
            for index = 0, node.childCount - 1 do
                local child = node:GetChild(index).gameObject
                if child.name == normalized and Native.isEffectRoot(child) then
                    return child
                end
            end
            node = node.parent
        end
        return nil
    end

    function Native.resolveReferenced(gameObject)
        return Utils.findMarkedRoot(gameObject, Native.isEffectRoot)
    end

    -- 预览端效果资源异步加载，未就绪前粒子尚未还原；发布态已落盘，存活即就绪。
    function Native.isReady(template)
        if not Utils.isObjectAlive(template) then
            return false
        end
        local root = Native.runtimeRoot(template)
        if root == nil then
            return true
        end
        local ok, ready = pcall(function()
            return root.IsReady
        end)
        return not ok or ready == true
    end

    function Native.isLooping(template)
        if not Utils.isObjectAlive(template) then
            return false
        end
        for _, system in ipairs(Native.owned(template).all) do
            if system.main.loop == true then
                return true
            end
        end
        return false
    end

    -- 先整体 Stop+Clear 再逐个 Play，只碰效果根自己的粒子，跳过未激活子节点。
    function Native.restart(info)
        local clear = CS.UnityEngine.ParticleSystemStopBehavior.StopEmittingAndClear
        for _, system in ipairs(info.all) do
            system:Stop(false, clear)
        end
        for _, system in ipairs(info.playable) do
            if system.gameObject.activeInHierarchy then
                system:Play(false)
            end
        end
    end

    function Native.schedule(callback, seconds)
        local set = setTimeout
        if set == nil then
            return nil
        end
        local ok, id = pcall(set, callback, math.max(1, math.ceil(seconds * 1000)))
        return ok and id or nil
    end

    function Native.unschedule(id)
        if id ~= nil and clearTimeout ~= nil then
            pcall(clearTimeout, id)
        end
    end

    function Native.removeFade(fade)
        Native.unschedule(fade.timer)
        fade.timer = nil
        for index = #Native.fades, 1, -1 do
            if Native.fades[index] == fade then
                table.remove(Native.fades, index)
            end
        end
    end

    function Native.cancelFade(gameObject)
        local id = gameObject:GetInstanceID()
        for index = #Native.fades, 1, -1 do
            local fade = Native.fades[index]
            if fade.id == id then
                Native.removeFade(fade)
            end
        end
    end

    function Native.isAlive(info)
        for _, system in ipairs(info.all) do
            local ok, alive = pcall(function()
                return system:IsAlive(true)
            end)
            if ok and alive then
                return true
            end
        end
        return false
    end

    -- 粒子飞完或超时就隐藏模板；返回这条收尾是否已了结。
    function Native.settleFade(fade, now)
        if Utils.isDestroyed(fade.go) then
            return true
        end
        local age = now - fade.startTime
        if age < Native.FadeGraceSeconds or (age < Native.FadeTimeoutSeconds and Native.isAlive(fade.info)) then
            return false
        end
        pcall(function()
            fade.go:SetActive(false)
        end)
        return true
    end

    function Native.watchFade(fade)
        local function tick()
            fade.timer = nil
            local pending = false
            for _, entry in ipairs(Native.fades) do
                pending = pending or entry == fade
            end
            if not pending then
                return
            end
            local ok, settled = pcall(Native.settleFade, fade, CS.UnityEngine.Time.time)
            if not ok or settled then
                Native.removeFade(fade)
                return
            end
            fade.timer = Native.schedule(tick, Native.FadePollSeconds)
        end
        fade.timer = Native.schedule(tick, Native.FadeGraceSeconds)
    end

    -- 资源未就绪时不激活、不播放，避免露出尚未还原参数的粒子。
    function Native.play(template)
        if not Native.isReady(template) then
            return false
        end
        Native.cancelFade(template)
        if not template.activeSelf then
            template:SetActive(true)
        end
        Native.restart(Native.owned(template))
        return true
    end

    function Native.activateForEnvelope(target)
        Native.cancelFade(target)
        if not target.activeSelf then
            target:SetActive(true)
        end
        return true
    end

    -- 自然收尾先停发射，粒子飞完后隐藏；immediate 为 true 时立即清空并隐藏。
    function Native.stop(template, immediate)
        Native.cancelFade(template)
        local info = Native.collect(template)
        local behavior = CS.UnityEngine.ParticleSystemStopBehavior
        if immediate then
            for _, system in ipairs(info.all) do
                system:Stop(false, behavior.StopEmittingAndClear)
            end
            template:SetActive(false)
            return
        end
        if not template.activeSelf then
            return
        end
        for _, system in ipairs(info.all) do
            system:Stop(false, behavior.StopEmitting)
        end
        local fade = { go = template, id = template:GetInstanceID(), info = info, startTime = CS.UnityEngine.Time.time }
        Native.fades[#Native.fades + 1] = fade
        Native.watchFade(fade)
    end

    -- 副本按整棵子树实际粒子结束销毁，并预先交给引擎 30 秒超时销毁兜底。
    function Native.finishSpawn(copy)
        Utils.destroyObject(copy, Native.FadeTimeoutSeconds)
        local info = Native.collect(copy)
        local startTime = CS.UnityEngine.Time.time
        local function tick()
            if Utils.isDestroyed(copy) then
                return
            end
            local ok, finished = pcall(function()
                return CS.UnityEngine.Time.time - startTime >= Native.FadeTimeoutSeconds or not Native.isAlive(info)
            end)
            if not ok then
                return
            end
            if finished then
                Utils.destroyObject(copy)
                return
            end
            Native.schedule(tick, Native.FadePollSeconds)
        end
        Native.schedule(tick, Native.FadeGraceSeconds)
    end

    -- 宿主没有定时器时由这里补做收尾，并清掉已销毁副本记录。
    function Native.sweep()
        local now = CS.UnityEngine.Time.time
        for index = #Native.fades, 1, -1 do
            local fade = Native.fades[index]
            if fade ~= nil and Native.settleFade(fade, now) then
                Native.removeFade(fade)
            end
        end
        for id, live in pairs(Native.copies) do
            for index = #live, 1, -1 do
                if Utils.isDestroyed(live[index]) then
                    table.remove(live, index)
                end
            end
            if #live == 0 then
                Native.copies[id] = nil
            end
        end
    end

    -- 未指定 parent 的副本挂到调用方所在世界根下的池节点，随世界一起销毁。
    function Native.copyParent(context)
        local transform = Utils.resolveTransform(context)
        if transform == nil then
            return nil
        end
        local root = transform.root
        if not root.gameObject.activeInHierarchy then
            return nil
        end
        local pool = root:Find(Native.PoolRootName)
        if pool == nil then
            pool = CS.UnityEngine.GameObject(Native.PoolRootName).transform
            pool:SetParent(root, false)
        end
        return pool
    end

    -- 每个模板最多保留 8 个在播副本，超出时销毁最早的。
    function Native.track(template, copy)
        local id = template:GetInstanceID()
        local live = Native.copies[id]
        if live == nil then
            live = {}
            Native.copies[id] = live
        end
        live[#live + 1] = copy
        while #live > Native.CopyCapacity do
            Utils.destroyObject(table.remove(live, 1))
        end
    end

    return Native
end

-- 按当前宿主环境选择后端；两者都没有时返回 nil，由调用方安全降级为空操作。
function Backend.create()
    local ok, value = pcall(function()
        return CS.EffectSystem.Ins
    end)
    if ok and Utils.isRealCsValue(value) then
        return createStudioBackend(value)
    end
    local typeOk, particleSystem = pcall(function()
        return CS.UnityEngine.ParticleSystem
    end)
    if typeOk and Utils.isRealCsValue(particleSystem) then
        return createNativeBackend()
    end
    return nil
end

return Backend
