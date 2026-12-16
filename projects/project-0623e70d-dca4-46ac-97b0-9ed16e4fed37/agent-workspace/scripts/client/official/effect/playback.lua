local Logger = require("official.core.logger")
local Utils = require("official.effect.playback_utils")
local Backend = require("official.effect.playback_backend")
local Envelope = require("official.effect.playback_envelope")

local logger = Logger.create("official-effect")

local Effect = {}
Effect.Reason = Utils.Reason

-- 加载时一次性选定后端；两者都没有时整个模块降级为空操作，绝不能让 require 或调用打断 chunk。
local backend = Backend.create()

-- 与生成侧「发射时长 ≤30 秒」预算及宿主池的超时回收一致。
local PLAYBACK_LIMIT_SECONDS = 30
local PLAYBACK_MARGIN_SECONDS = 1

local function sweep()
    if backend ~= nil and backend.sweep ~= nil then
        pcall(backend.sweep)
    end
end

local function isReady(template)
    if not Utils.isObjectAlive(template) then
        return false
    end
    local ok, ready = pcall(backend.isReady, template)
    return ok and ready == true
end

local function isLooping(template)
    if not Utils.isObjectAlive(template) then
        return false
    end
    local ok, looping = pcall(backend.isLooping, template)
    return ok and looping == true
end

local function resolveTemplate(context, key)
    if backend == nil then
        logger:warnOnce(Effect.Reason.Unavailable, "effect playback disabled: host has no EffectSystem")
        return nil, Effect.Reason.Unavailable
    end
    sweep()

    local gameObject = Utils.resolveGameObject(context)
    if gameObject == nil then
        return nil, Effect.Reason.InvalidContext
    end
    if type(key) ~= "string" then
        -- 只有 GameObject 的 gameObject 指回自身；客户端 xLua 没有生成 System.Type 的包装，不调用它的方法。
        local valid, isGameObject = pcall(function()
            return key.gameObject == key
        end)
        if not valid or not isGameObject then
            return nil, Effect.Reason.InvalidKey
        end
        local ok, template, reason = pcall(backend.resolveReferenced, key)
        if not ok then
            return nil, Effect.Reason.NotFound
        end
        return template, reason
    end
    if key == "" then
        return nil, Effect.Reason.InvalidKey
    end

    local ok, template = pcall(backend.resolve, gameObject, key)
    if not ok or template == nil then
        logger:warnOnce("not-found:" .. key, "effect not found in this resource:", key)
        return nil, Effect.Reason.NotFound
    end
    return template
end

-- 复制模板并摆好激活，供播放或静默预备共用；失败时销毁副本并返回原因。
local function instantiateCopy(context, template, key, position, options)
    local copy = nil
    local ok, failure = pcall(function()
        local source = template.transform
        local rotation = options ~= nil and options.rotation or source.rotation
        local scale = options ~= nil and options.scale or 1
        local parent = options ~= nil and Utils.resolveTransform(options.parent) or nil
        if parent == nil and backend.copyParent ~= nil then
            -- 取不到池节点时退回场景根，不让收纳失败挡住播放。
            local found, pool = pcall(backend.copyParent, context)
            parent = found and pool or nil
        end
        copy = CS.UnityEngine.Object.Instantiate(template, position or source.position, rotation)
        backend.adopt(template, copy)
        local transform = copy.transform
        if parent ~= nil then
            transform:SetParent(parent, true)
        end
        local baseScale = source.localScale
        transform.localScale = CS.UnityEngine.Vector3(baseScale.x * scale, baseScale.y * scale, baseScale.z * scale)
        -- 副本沿用模板的激活状态；studio 激活时由 MonoChain.Awake 按复制来源接管特效资源。
        copy:SetActive(true)
    end)
    if ok and copy ~= nil then
        if not Utils.isActiveInHierarchy(copy) then
            Utils.destroyObject(copy)
            return nil, Effect.Reason.Inactive
        end
        if position ~= nil and options ~= nil and options.centerOnPosition == true then
            Utils.alignEmitterCenter(copy, backend, position)
        end
        return copy
    end
    Utils.destroyObject(copy)
    logger:warnOnce("copy-failed:" .. tostring(key), "effect copy failed:", key, failure)
    return nil, Effect.Reason.SpawnFailed
end

-- 复制模板并摆好后播放；失败时销毁副本并返回原因。
local function playCopy(context, template, key, position, options)
    local copy, reason = instantiateCopy(context, template, key, position, options)
    if copy == nil then
        return nil, reason
    end
    local played, result = pcall(backend.play, copy)
    if played and result == true and Utils.isActiveInHierarchy(copy) then
        return copy
    end
    local inactive = not Utils.isActiveInHierarchy(copy)
    Utils.destroyObject(copy)
    if inactive then
        return nil, Effect.Reason.Inactive
    end
    logger:warnOnce("copy-failed:" .. tostring(key), "effect copy failed:", key, "instance did not play")
    return nil, Effect.Reason.SpawnFailed
end

-- 循环特效没有结束信号：关闭副本自身粒子的循环，完整发射一个周期后停止、自然消散。
local function stopLoopingAfterOneCycle(copy)
    pcall(function()
        local systems = copy:GetComponentsInChildren(typeof(CS.UnityEngine.ParticleSystem), true)
        for index = 0, systems.Length - 1 do
            local system = systems[index]
            system.main.loop = false
            -- 预热把开播时刻推到周期末尾，关闭循环后会立即停发；拨回起点以保留预热外观并完整发射一个周期。
            if system.isPlaying then
                system.time = 0
            end
        end
    end)
end

-- Studio 循环副本的延时销毁估算：延迟 + 发射时长 + 寿命倍率，按 simulationSpeed 换算并累加子发射器。
local function playbackSeconds(copy)
    local ok, seconds = pcall(function()
        local array = copy:GetComponentsInChildren(typeof(CS.UnityEngine.ParticleSystem), true)
        local systems, spans, parents = {}, {}, {}
        for index = 0, array.Length - 1 do
            local system = array[index]
            local main = system.main
            local simulated = main.startDelayMultiplier + main.duration + main.startLifetimeMultiplier
            spans[system] = simulated / math.max(0.01, main.simulationSpeed)
            systems[#systems + 1] = system
        end
        for _, system in ipairs(systems) do
            pcall(function()
                local module = system.subEmitters
                if not module.enabled then
                    return
                end
                for subIndex = 0, module.subEmittersCount - 1 do
                    local target = module:GetSubEmitterSystem(subIndex)
                    if target ~= nil and spans[target] ~= nil then
                        parents[target] = parents[target] or {}
                        table.insert(parents[target], system)
                    end
                end
            end)
        end
        local finish = {}
        local function finishOf(system, depth)
            if finish[system] == nil then
                local start = 0
                if depth < #systems then
                    for _, parent in ipairs(parents[system] or {}) do
                        start = math.max(start, finishOf(parent, depth + 1))
                    end
                end
                finish[system] = start + spans[system]
            end
            return finish[system]
        end
        local longest = 0
        for _, system in ipairs(systems) do
            longest = math.max(longest, finishOf(system, 0))
        end
        return longest + PLAYBACK_MARGIN_SECONDS
    end)
    if not ok or type(seconds) ~= "number" then
        return PLAYBACK_LIMIT_SECONDS
    end
    return math.min(seconds, PLAYBACK_LIMIT_SECONDS)
end

local function parseHandleOptions(options)
    if options ~= nil and type(options) ~= "table" then
        return nil, Effect.Reason.InvalidOptions
    end
    if options ~= nil and options.autoStart ~= nil and type(options.autoStart) ~= "boolean" then
        return nil, Effect.Reason.InvalidOptions
    end
    if options ~= nil and options.centerOnPosition ~= nil and type(options.centerOnPosition) ~= "boolean" then
        return nil, Effect.Reason.InvalidOptions
    end
    if Envelope.hasOptions(options) then
        local parsed, err = Envelope.parseOptions(options)
        if parsed == nil then
            return nil, err
        end
        return parsed
    end
    return nil
end

--- 播放一次，结束后自动回收，调用方不销毁返回的副本。
--- key 支持效果根名称或 GameObject 引用；position 省略时使用模板位置，此时忽略 options。
--- options 支持 rotation / scale / parent。
function Effect.spawn(context, key, position, options)
    local template, reason = resolveTemplate(context, key)
    if template == nil then
        return nil, reason
    end
    if not isReady(template) then
        logger:warnOnce("not-ready:" .. tostring(key), "effect is still loading:", key)
        return nil, Effect.Reason.NotReady
    end
    local looping = isLooping(template)
    if looping or backend.spawn == nil then
        local copy, failure = playCopy(context, template, key, position, position ~= nil and options or nil)
        if copy == nil then
            return nil, failure
        end
        if looping then
            stopLoopingAfterOneCycle(copy)
        end
        if backend.finishSpawn ~= nil then
            pcall(backend.finishSpawn, copy)
        else
            Utils.destroyObject(copy, playbackSeconds(copy))
        end
        if backend.track ~= nil then
            pcall(backend.track, template, copy)
        end
        return copy
    end

    local gameObject = Utils.resolveGameObject(context)
    local ok, instance, failure = pcall(backend.spawn, gameObject, template, key, position, options)
    if ok and instance == nil and failure ~= nil then
        return nil, failure
    end
    if not ok or instance == nil then
        logger:warnOnce("spawn-failed:" .. tostring(key), "effect spawn failed:", key, ok and "pool exhausted" or instance)
        return nil, Effect.Reason.SpawnFailed
    end
    return instance
end

local Handle = {}
Handle.__index = Handle

--- 播放句柄控制的那一个对象；重复调用会打断上一次。返回是否实际在播放。
--- 传入时序/倍率参数（或句柄已配置默认参数）时启用渐强/保持/渐弱包络，需在 Update 中调用 handle:Tick()。
function Handle:Play(options)
    local target = self.target
    if target == nil then
        return false
    end
    if options == nil and self.defaultProfile == nil then
        if self.envelope ~= nil and self.envelope.emitters ~= nil then
            Envelope.finish(self, backend, logger, "idle", true)
        end
        self.envelope = nil
        sweep()
        local ok, played = pcall(backend.play, target)
        return ok and played == true and Utils.isActiveInHierarchy(target)
    end
    return Envelope.play(self, backend, logger, options)
end

--- 推进时序包络或平滑渐弱收尾；仅在使用包络参数或 Stop({ fadeOut }) 时在 Update 中调用。
function Handle:Tick(dt)
    return Envelope.tick(self, backend, logger, dt)
end

--- 默认停止发射，粒子消散后隐藏；传 true 立即清空并隐藏；包络播放中传 { fadeOut = 秒数, immediate? } 平滑渐弱收尾。
function Handle:Stop(immediateOrOptions)
    local target = self.target
    if target == nil then
        return false
    end
    if type(immediateOrOptions) == "table" then
        return Envelope.stop(self, backend, logger, immediateOrOptions)
    end
    if self.envelope ~= nil and self.envelope.emitters ~= nil then
        return Envelope.finish(self, backend, logger, "cancelled", immediateOrOptions == true)
    end
    sweep()
    return pcall(backend.stop, target, immediateOrOptions == true)
end

--- 返回当前播放阶段、就绪状态与粒子实时读数，供业务判断和运行验证。
function Handle:GetState()
    return Envelope.getState(self, backend)
end

--- 销毁 Effect.create 创建的实例，残留粒子一并清除。find 句柄不拥有模板，仅恢复粒子基线并返回 false。
function Handle:Release()
    local target = self.target
    if self.envelope ~= nil and self.envelope.emitters ~= nil then
        Envelope.finish(self, backend, logger, "cancelled", true)
    end
    if not self.owned or target == nil then
        return false
    end
    self.target = nil
    Utils.destroyObject(target)
    return true
end

function Handle:IsReady()
    return self.target ~= nil and isReady(self.target)
end

function Handle:IsLooping()
    return self.target ~= nil and isLooping(self.target)
end

function Handle:GetGameObject()
    return self.target
end

--- 按名称或 GameObject 引用取模板自身的句柄，用于控制场景中已有的效果根。
--- 可选 options 支持 autoStart（默认 false）与时序/倍率包络参数。
function Effect.find(context, key, options)
    local profile, optError = parseHandleOptions(options)
    if optError ~= nil then
        return nil, optError
    end
    local template, reason = resolveTemplate(context, key)
    if template == nil then
        return nil, reason
    end
    local handle = setmetatable({ key = key, target = template, defaultProfile = profile }, Handle)
    if options ~= nil then
        if options.autoStart == true then
            local ok, startReason = handle:Play()
            if not ok then
                return nil, startReason or Effect.Reason.SpawnFailed
            end
        elseif options.autoStart == false then
            pcall(backend.stop, template, true)
            pcall(function()
                if template.activeSelf then
                    template:SetActive(false)
                end
            end)
        end
    end
    return handle
end

--- 复制模板得到调用方独占的实例，默认摆好后立即播放；循环与一次性特效都可用。
--- position 省略时使用模板位置；options 支持 rotation / scale / parent、autoStart（默认 true）与时序/倍率包络参数。
function Effect.create(context, key, position, options)
    local profile, optError = parseHandleOptions(options)
    if optError ~= nil then
        return nil, optError
    end
    local template, reason = resolveTemplate(context, key)
    if template == nil then
        return nil, reason
    end
    if not isReady(template) then
        logger:warnOnce("not-ready:" .. tostring(key), "effect is still loading:", key)
        return nil, Effect.Reason.NotReady
    end
    local autoStart = options == nil or options.autoStart ~= false
    if autoStart and profile == nil then
        local copy, failure = playCopy(context, template, key, position, options)
        if copy == nil then
            return nil, failure
        end
        return setmetatable({ key = key, target = copy, owned = true }, Handle)
    end
    local copy, failure = instantiateCopy(context, template, key, position, options)
    if copy == nil then
        return nil, failure
    end
    if not isReady(copy) then
        Utils.destroyObject(copy)
        return nil, Effect.Reason.SpawnFailed
    end
    pcall(backend.stop, copy, true)
    pcall(function()
        if copy.activeSelf then
            copy:SetActive(false)
        end
    end)
    local handle = setmetatable({ key = key, target = copy, owned = true, defaultProfile = profile }, Handle)
    if autoStart then
        local started, startReason = handle:Play()
        if not started then
            handle:Release()
            return nil, startReason or Effect.Reason.SpawnFailed
        end
    end
    return handle
end

--- 宿主是否提供特效播放能力（编辑器 EffectSystem，或预览端、发布态的原生 ParticleSystem）。
function Effect.isAvailable()
    return backend ~= nil
end

return Effect
