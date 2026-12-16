local Logger = require("official.core.logger")
local Binding = require("official.anim.player_binding")

local logger = Logger.create("official-anim-driver")
local Driver = {}

Driver.Reason = {
    TargetNotReady = "anim-target-not-ready",
    ActorNotReady = "anim-actor-not-ready",
    DriverNotReady = "anim-driver-not-ready",
    ParamNotFound = "anim-param-not-found",
    TypeMismatch = "anim-type-mismatch",
    ReservedParam = "anim-reserved-param",
    InvalidParam = "anim-invalid-param",
    NotOwner = "anim-not-owner",
    Debounced = "anim-debounced",
    Queued = "anim-queued",
    LayerNotFound = "anim-layer-not-found",
    StateNotFound = "anim-state-not-found",
    UnsupportedOperation = "anim-unsupported-operation",
}

local RESERVED_PLAYER_PARAMS = { OnGround = true, Forward = true, Turn = true, WalkAniSpeed = true }

local SETTERS = {
    Bool = function(d, k, v) return d:SetBool(k, v == true) end,
    Int = function(d, k, v) return d:SetInteger(k, math.floor(v)) end,
    Float = function(d, k, v) return d:SetFloat(k, v) end,
    Trigger = function(d, k) return d:SetTrigger(k) end,
    ResetTrigger = function(d, k) return d:ResetTrigger(k) end,
}

local GETTERS = {
    Bool = function(d, k) return d:GetBool(k) end,
    Int = function(d, k) return d:GetInteger(k) end,
    Float = function(d, k) return d:GetFloat(k) end,
}

function Driver.isFiniteNumber(value)
    return type(value) == "number" and value == value and math.abs(value) ~= math.huge
end

function Driver.nowTime()
    local timeType = Binding.resolveCs(function() return CS.UnityEngine.Time end)
    if timeType ~= nil then
        local ok, value = pcall(function() return timeType.time end)
        if ok and type(value) == "number" then return value end
    end
    return os.clock()
end

function Driver.scheduleTimer(callback, seconds)
    if setTimeout == nil then return nil end
    local ok, id = pcall(setTimeout, callback, math.max(1, math.ceil(seconds * 1000)))
    return ok and id or nil
end

function Driver.cancelTimer(id)
    if id ~= nil and clearTimeout ~= nil then pcall(clearTimeout, id) end
end

local function isDriverActive(comp)
    if not Binding.alive(comp) then return false end
    local okActive, active = pcall(function() return comp.isActiveAndEnabled end)
    if okActive and type(active) == "boolean" then return active end
    local okEnabled, enabled = pcall(function() return comp.enabled end)
    return (not okEnabled) or enabled ~= false
end

local function resolveGameObject(value)
    if not Binding.alive(value) then return nil end
    local okHasQuery, hasQuery = pcall(function()
        return value.GetComponentsInChildren ~= nil or value.GetComponent ~= nil
    end)
    if okHasQuery and hasQuery then return value end
    local okGo, go = pcall(function() return value.gameObject end)
    if okGo and Binding.alive(go) then return go end
    return nil
end

local function isActorLike(value)
    if value == nil then return false end
    local ok, matched = pcall(function()
        if value.GetComponentsInChildren ~= nil then return false end
        return value.GetBoneTransform ~= nil or value.actorID ~= nil
    end)
    return ok and matched == true
end

function Driver.resolveActor(actor)
    if actor ~= nil then return actor end
    return Binding.resolveCs(function() return CS.DouyinActorService.GetLocalActor() end)
end

--- 将缺省目标或显式传入的 GameObject / DouyinActor 规范为统一目标描述。
function Driver.resolveTarget(target, forcedKind)
    if forcedKind == "object" then
        local go = resolveGameObject(target)
        if go == nil then return nil, nil, Driver.Reason.TargetNotReady end
        return "object", go, nil
    end
    if forcedKind == "actor" or target == nil or isActorLike(target) then
        local actor = Driver.resolveActor(target)
        if actor == nil then return nil, nil, Driver.Reason.ActorNotReady end
        return "actor", actor, nil
    end
    local go = resolveGameObject(target)
    if go == nil then return nil, nil, Driver.Reason.TargetNotReady end
    return "object", go, nil
end

function Driver.targetKeyOf(kind, target)
    if target == nil then return nil end
    if kind == "actor" then
        local ok, id = pcall(function() return target.actorID end)
        return "actor:" .. ((ok and id ~= nil) and tostring(id) or tostring(target))
    end
    local okId, id = pcall(function()
        return target.GetInstanceID ~= nil and target:GetInstanceID() or nil
    end)
    return "go:" .. ((okId and id ~= nil) and tostring(id) or tostring(target))
end

function Driver.isTargetAlive(kind, target)
    if kind == "actor" then return Binding.isActorAlive(target) end
    return Binding.alive(target)
end

local function collectComponents(go, csType)
    if csType == nil or not Binding.alive(go) then return {}, false end
    local okAll, list = pcall(function()
        if go.GetComponentsInChildren ~= nil then return go:GetComponentsInChildren(csType, true) end
        return nil
    end)
    if okAll and list ~= nil then
        local items = {}
        local iter = Binding.iterateArray(list)
        if iter ~= nil then
            for comp in iter do
                if Binding.alive(comp) then items[#items + 1] = comp end
            end
        end
        return items, #items > 0
    end
    local okSingle, single = pcall(function()
        if go.GetComponent ~= nil then return go:GetComponent(csType) end
        return nil
    end)
    if okSingle and Binding.alive(single) then return { single }, true end
    return {}, false
end

local function isUgcControllerReady(comp)
    local okCtrl, ctrl = pcall(function() return comp.Controller end)
    return okCtrl and Binding.alive(ctrl)
end

--- 解析模型实例（含子对象）的跨端动画驱动；存在 UGCAnimator 但未启用或未就绪时不回退到空原生 Animator。
function Driver.resolveObjectDriver(gameObject, allowInactiveUgc)
    if not Binding.alive(gameObject) then return nil end
    local ugcType = Binding.safeTypeOf(Binding.resolveCs(function() return CS.ModularAnim.Runtime.UGCAnimator end))
    local ugcList, hasUgc = collectComponents(gameObject, ugcType)
    for _, comp in ipairs(ugcList) do
        if isDriverActive(comp) and isUgcControllerReady(comp) then
            return { driver = comp, kind = "ugc", hasUgc = true }
        end
    end
    if allowInactiveUgc == true then
        for _, comp in ipairs(ugcList) do
            if isUgcControllerReady(comp) then
                return { driver = comp, kind = "ugc", hasUgc = true }
            end
        end
    end
    if hasUgc then return nil end

    local animatorType = Binding.safeTypeOf(Binding.resolveCs(function() return CS.UnityEngine.Animator end))
    local nativeList = collectComponents(gameObject, animatorType)
    for _, native in ipairs(nativeList) do
        if isDriverActive(native) then
            local okCtrl, ctrl = pcall(function() return native.runtimeAnimatorController end)
            if okCtrl and Binding.alive(ctrl) then
                return { driver = native, kind = "native", hasUgc = false }
            end
        end
    end
    return nil
end

--- 解析主角（DouyinActor）的跨端动画驱动：预览优先 UGCAnimator，发布自动回退原生 Animator。
function Driver.resolveActorDriver(actor)
    local animator = Binding.resolveAnimator(actor)
    if animator == nil then return nil end
    local ugcType = Binding.safeTypeOf(Binding.resolveCs(function() return CS.ModularAnim.Runtime.UGCAnimator end))
    if ugcType ~= nil then
        local ok, ugc = pcall(function()
            local comp = animator.gameObject:GetComponent(ugcType)
            return isDriverActive(comp) and comp or nil
        end)
        if ok and ugc ~= nil then return { driver = ugc, kind = "ugc", hasUgc = true } end
    end
    return isDriverActive(animator) and { driver = animator, kind = "native", hasUgc = false } or nil
end

function Driver.resolve(targetKind, target, allowInactiveUgc)
    if targetKind == "actor" then return Driver.resolveActorDriver(target) end
    return Driver.resolveObjectDriver(target, allowInactiveUgc)
end

-- 通过 nameHash 核验参数存在性与类型，兼容无 .name 属性的 XLua 包装。
local function inspectParam(driver, param, expectedKind)
    local paramKind = expectedKind == "ResetTrigger" and "Trigger" or expectedKind
    local animatorType = Binding.resolveCs(function() return CS.UnityEngine.Animator end)
    local okHash, targetHash = pcall(function() return animatorType.StringToHash(param) end)
    if not okHash or targetHash == nil then targetHash = param end
    local okParams, parameters = pcall(function() return driver.parameters end)
    local iter = okParams and Binding.iterateArray(parameters) or nil
    if iter == nil then return true, nil, targetHash end

    local paramTypes = Binding.resolveCs(function() return CS.UnityEngine.AnimatorControllerParameterType end)
    local okEnum, targetType = pcall(function() return paramTypes[paramKind] end)
    if not okEnum or targetType == nil then targetType = paramKind end
    for entry in iter do
        if entry ~= nil then
            local okId, h = pcall(function() return entry.nameHash end)
            local okName, n = pcall(function() return entry.name end)
            if (okId and h == targetHash) or (okName and n == param) then
                local okType, t = pcall(function() return entry.type end)
                if okType and t ~= nil and t ~= targetType and t ~= paramKind then
                    return false, Driver.Reason.TypeMismatch, targetHash
                end
                return true, nil, targetHash
            end
        end
    end
    return false, Driver.Reason.ParamNotFound, targetHash
end

function Driver.writeParam(kind, param, value, targetKind, target, allowInactiveUgc)
    if type(param) ~= "string" or param == "" then return false, Driver.Reason.InvalidParam end
    if targetKind == "actor" and RESERVED_PLAYER_PARAMS[param] then
        logger:warnOnce("reserved:" .. param, "cannot write reserved player animation parameter:", param)
        return false, Driver.Reason.ReservedParam
    end
    if kind == "Float" and not Driver.isFiniteNumber(value) then return false, Driver.Reason.InvalidParam end
    if kind == "Int" and (not Driver.isFiniteNumber(value) or math.floor(value) ~= value) then
        return false, Driver.Reason.InvalidParam
    end
    local resolved = Driver.resolve(targetKind, target, allowInactiveUgc)
    if resolved == nil then return false, Driver.Reason.DriverNotReady end

    local okParam, reason, hashed = inspectParam(resolved.driver, param, kind)
    if not okParam then return false, reason end
    local setter = SETTERS[kind]
    local key = resolved.kind == "native" and hashed or param
    local ok, ret = pcall(setter, resolved.driver, key, value)
    if not ok and resolved.kind == "ugc" and key ~= hashed then
        ok, ret = pcall(setter, resolved.driver, hashed, value)
    end
    if not ok then return false, Driver.Reason.DriverNotReady end
    return ret ~= false, ret == false and Driver.Reason.ParamNotFound or nil
end

function Driver.readParam(kind, param, targetKind, target)
    if type(param) ~= "string" or param == "" then return nil, Driver.Reason.InvalidParam end
    local resolved = Driver.resolve(targetKind, target)
    if resolved == nil then return nil, Driver.Reason.DriverNotReady end
    local okParam, reason, hashed = inspectParam(resolved.driver, param, kind)
    if not okParam then return nil, reason end
    local getter = GETTERS[kind]
    local key = resolved.kind == "native" and hashed or param
    local ok, value = pcall(getter, resolved.driver, key)
    if not ok and resolved.kind == "ugc" and key ~= hashed then
        ok, value = pcall(getter, resolved.driver, hashed)
    end
    if not ok then return nil, Driver.Reason.DriverNotReady end
    return value, nil
end

local function readLayerCount(driver)
    local okProp, count = pcall(function() return driver.layerCount end)
    if okProp and type(count) == "number" then return count end
    local okFn, fnCount = pcall(function()
        return driver.GetLayerCount ~= nil and driver:GetLayerCount() or nil
    end)
    if okFn and type(fnCount) == "number" then return fnCount end
    return nil
end

function Driver.getLayerIndex(layerName, targetKind, target, allowInactiveUgc)
    if type(layerName) ~= "string" or layerName == "" then return -1, Driver.Reason.InvalidParam end
    local resolved = Driver.resolve(targetKind, target, allowInactiveUgc)
    if resolved == nil then return -1, Driver.Reason.DriverNotReady end
    local d = resolved.driver
    local okDirect, directIdx = pcall(function()
        return d.GetLayerIndex ~= nil and d:GetLayerIndex(layerName) or nil
    end)
    if okDirect and type(directIdx) == "number" then
        if directIdx >= 0 then return directIdx, nil end
        return directIdx, Driver.Reason.LayerNotFound
    end
    local count = readLayerCount(d)
    if type(count) == "number" then
        for i = 0, count - 1 do
            local okName, name = pcall(function() return d:GetLayerName(i) end)
            if okName and name == layerName then return i, nil end
        end
        return -1, Driver.Reason.LayerNotFound
    end
    -- 兼容仅暴露 GetLayerName(index) 但未提供 layerCount 的旧驱动，按有界上限扫描。
    for i = 0, 15 do
        local okName, name = pcall(function() return d:GetLayerName(i) end)
        if not okName or name == nil or name == "" then break end
        if name == layerName then return i, nil end
    end
    return -1, Driver.Reason.LayerNotFound
end

function Driver.getLayerWeight(layerIndex, targetKind, target)
    if not Driver.isFiniteNumber(layerIndex) or math.floor(layerIndex) ~= layerIndex or layerIndex < 0 then
        return nil, Driver.Reason.InvalidParam
    end
    local resolved = Driver.resolve(targetKind, target)
    if resolved == nil then return nil, Driver.Reason.DriverNotReady end
    local ok, weight = pcall(function() return resolved.driver:GetLayerWeight(layerIndex) end)
    if not ok or type(weight) ~= "number" then return nil, Driver.Reason.LayerNotFound end
    return weight, nil
end

function Driver.setLayerWeight(layerIndex, weight, targetKind, target, allowInactiveUgc)
    if not Driver.isFiniteNumber(layerIndex) or math.floor(layerIndex) ~= layerIndex or layerIndex < 0 then
        return false, Driver.Reason.InvalidParam
    end
    if layerIndex == 0 then return false, Driver.Reason.ReservedParam end
    if not Driver.isFiniteNumber(weight) then return false, Driver.Reason.InvalidParam end
    local clamped = math.max(0, math.min(1, weight))
    local resolved = Driver.resolve(targetKind, target, allowInactiveUgc)
    if resolved == nil then return false, Driver.Reason.DriverNotReady end
    local ok = pcall(function() resolved.driver:SetLayerWeight(layerIndex, clamped) end)
    if not ok then return false, Driver.Reason.LayerNotFound end
    return true, nil
end

--- 仅用于普通模型实例按已保存状态名直接播放；主角状态机禁止调用。
function Driver.playState(stateName, targetKind, target)
    if targetKind ~= "object" then return false, Driver.Reason.UnsupportedOperation end
    if type(stateName) ~= "string" or stateName == "" then return false, Driver.Reason.InvalidParam end
    local resolved = Driver.resolveObjectDriver(target)
    if resolved == nil then return false, Driver.Reason.DriverNotReady end
    local d = resolved.driver
    if resolved.kind == "ugc" then
        local okCtrl, ctrl = pcall(function() return d.Controller end)
        if not okCtrl or ctrl == nil then return false, Driver.Reason.DriverNotReady end
        local okPlay, played = pcall(function() return d:Play(stateName) end)
        if not okPlay then return false, Driver.Reason.DriverNotReady end
        if played ~= true then return false, Driver.Reason.StateNotFound end
        return true, nil
    end
    if resolved.hasUgc then return false, Driver.Reason.DriverNotReady end
    local animatorType = Binding.resolveCs(function() return CS.UnityEngine.Animator end)
    local okHash, stateHash = pcall(function() return animatorType.StringToHash(stateName) end)
    if not okHash or stateHash == nil then return false, Driver.Reason.DriverNotReady end
    local okHas, hasState = pcall(function() return d:HasState(0, stateHash) end)
    if not okHas or hasState ~= true then return false, Driver.Reason.StateNotFound end
    local okPlay = pcall(function() d:Play(stateName, 0, 0.0) end)
    if not okPlay then return false, Driver.Reason.DriverNotReady end
    return true, nil
end

return Driver
