-- official.effect.playback 的内部基础工具与错误原因常量；外部脚本统一 require("official.effect.playback")。
local Utils = {}

Utils.Reason = {
    Unavailable = "effect-system-unavailable",
    InvalidContext = "effect-invalid-context",
    InvalidKey = "effect-invalid-key",
    InvalidOptions = "effect-invalid-options",
    NotFound = "effect-not-found",
    AmbiguousTemplate = "effect-ambiguous-template",
    NotReady = "effect-not-ready",
    -- spawn 已能播放循环特效、不再返回；保留供旧脚本比较。
    Looping = "effect-spawn-rejected-looping",
    SpawnFailed = "effect-spawn-failed",
    Inactive = "effect-inactive-hierarchy",
    UnsupportedEmitter = "effect-unsupported-emitter",
    PlaybackLost = "effect-playback-lost",
}

-- 占位表是 xLua 对缺失 C# 类型返回的伪对象（带 .fqn），不能当作真实类型或实例。
function Utils.isRealCsValue(value)
    if value == nil then
        return false
    end
    if type(value) ~= "table" then
        return true
    end
    local ok, fqn = pcall(rawget, value, ".fqn")
    return ok and fqn == nil
end

function Utils.isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

function Utils.withinRange(value, maximum)
    return Utils.isFiniteNumber(value) and value >= 0 and value <= maximum
end

-- 被销毁的 UnityEngine.Object 在 xLua 里不等于 nil，只能靠 Equals(nil)；访问出错同样视为已销毁。
function Utils.isDestroyed(object)
    if object == nil then
        return true
    end
    local ok, destroyed = pcall(function()
        return object:Equals(nil)
    end)
    return not ok or destroyed == true
end

-- 兼容未提供 Equals 方法的轻量化宿主替身：访问 Equals 异常视为已销毁，有 Equals 时以 Equals(nil) 判断。
function Utils.isObjectAlive(object)
    if object == nil then
        return false
    end
    local hasEquals, equalsFn = pcall(function()
        return object.Equals
    end)
    if not hasEquals then
        return false
    end
    if equalsFn ~= nil then
        local ok, destroyed = pcall(function()
            return object:Equals(nil)
        end)
        return ok and destroyed ~= true
    end
    return true
end

function Utils.resolveGameObject(value)
    if value == nil then
        return nil
    end
    local ok, gameObject = pcall(function()
        return value.gameObject
    end)
    if ok and gameObject ~= nil then
        return gameObject
    end
    ok, gameObject = pcall(function()
        return value.transform ~= nil and value or nil
    end)
    return ok and gameObject or nil
end

function Utils.resolveTransform(value)
    local gameObject = Utils.resolveGameObject(value)
    if gameObject == nil then
        return nil
    end
    local ok, transform = pcall(function()
        return gameObject.transform
    end)
    return ok and transform or nil
end

function Utils.isActiveInHierarchy(gameObject)
    local ok, active = pcall(function()
        return gameObject.activeInHierarchy
    end)
    return ok and active == true
end

-- 跳过效果根下原本关闭的辅助粒子层，不检查效果根自身（Play 稍后才激活）。
function Utils.isActiveWithinRoot(gameObject, root)
    if gameObject == nil or root == nil then
        return false
    end
    local ok, active = pcall(function()
        local node = gameObject.transform
        local rootTransform = root.transform
        while node ~= nil and node ~= rootTransform do
            if not node.gameObject.activeSelf then
                return false
            end
            node = node.parent
        end
        return node == rootTransform
    end)
    return ok and active == true
end

function Utils.destroyObject(gameObject, delay)
    if gameObject == nil then
        return
    end
    pcall(function()
        if delay == nil then
            CS.UnityEngine.Object.Destroy(gameObject)
        else
            CS.UnityEngine.Object.Destroy(gameObject, delay)
        end
    end)
end

-- 引用可能指向预制体外层；只接受其子树中的唯一效果根，不拆分根内的粒子。
function Utils.findMarkedRoot(gameObject, isRoot)
    local pending = { gameObject }
    local found = nil
    while #pending > 0 do
        local candidate = table.remove(pending)
        if isRoot(candidate) then
            if found ~= nil then
                return nil, Utils.Reason.AmbiguousTemplate
            end
            found = candidate
        else
            local transform = candidate.transform
            for index = 0, transform.childCount - 1 do
                pending[#pending + 1] = transform:GetChild(index).gameObject
            end
        end
    end
    return found, found == nil and Utils.Reason.NotFound or nil
end

function Utils.particleType()
    local particleSystem = CS.UnityEngine.ParticleSystem
    if typeof ~= nil then
        return typeof(particleSystem)
    end
    return particleSystem
end

-- 子发射器目标只由父系统触发，不能单独 Play 或调发射率。
function Utils.classifySystems(all)
    local targets = {}
    for _, system in ipairs(all) do
        pcall(function()
            local module = system.subEmitters
            if not module.enabled then
                return
            end
            for subIndex = 0, module.subEmittersCount - 1 do
                local target = module:GetSubEmitterSystem(subIndex)
                if target ~= nil then
                    targets[target:GetInstanceID()] = true
                end
            end
        end)
    end
    local playable = {}
    for _, system in ipairs(all) do
        if not targets[system:GetInstanceID()] then
            playable[#playable + 1] = system
        end
    end
    return { all = all, playable = playable }
end

-- 收集效果根自己拥有的粒子（Studio 与 Native 共用）：优先取组件暴露的 Systems，否则沿子树遇嵌套效果根即停。
function Utils.collectOwnedSystems(target, getSystems, isNestedRoot)
    if getSystems ~= nil then
        local ok, array = pcall(getSystems, target)
        if ok and array ~= nil then
            local all = {}
            for index = 0, array.Length - 1 do
                if array[index] ~= nil then
                    all[#all + 1] = array[index]
                end
            end
            return Utils.classifySystems(all)
        end
    end
    local particleType = Utils.particleType()
    local all, pending = {}, { target.transform }
    while #pending > 0 do
        local node = table.remove(pending)
        local go = node.gameObject
        local getOk, system = pcall(function()
            return go:GetComponent(particleType)
        end)
        if getOk and system ~= nil then
            all[#all + 1] = system
        end
        for index = node.childCount - 1, 0, -1 do
            local child = node:GetChild(index)
            local nestedOk, nested = pcall(isNestedRoot, child.gameObject)
            if not (nestedOk and nested) then
                pending[#pending + 1] = child
            end
        end
    end
    return Utils.classifySystems(all)
end

function Utils.makeMinMaxCurve(value)
    return CS.UnityEngine.ParticleSystem.MinMaxCurve(value)
end

-- 按内部活动发射器的世界几何中心反向平移效果根，使发射区域中心严格落在 targetPosition。
function Utils.alignEmitterCenter(copy, backend, targetPosition)
    pcall(function()
        local owned = backend.ownedPlayable(copy)
        if owned == nil or #owned == 0 then
            return
        end
        local minX, minY, minZ, maxX, maxY, maxZ
        for _, system in ipairs(owned) do
            if Utils.isObjectAlive(system) and Utils.isActiveWithinRoot(system.gameObject, copy) then
                local emOk, emEnabled = pcall(function()
                    local emission = system.emission
                    return emission == nil or emission.enabled ~= false
                end)
                if emOk and emEnabled then
                    local transform = system.gameObject.transform
                    local center = transform.position
                    local shapeOk, shape = pcall(function()
                        return system.shape
                    end)
                    if shapeOk and shape ~= nil and shape.enabled == true and shape.position ~= nil and transform.TransformPoint ~= nil then
                        local worldOk, worldCenter = pcall(function()
                            return transform:TransformPoint(shape.position)
                        end)
                        if worldOk and worldCenter ~= nil then
                            center = worldCenter
                        end
                    end
                    if center ~= nil then
                        minX = minX == nil and center.x or math.min(minX, center.x)
                        minY = minY == nil and center.y or math.min(minY, center.y)
                        minZ = minZ == nil and center.z or math.min(minZ, center.z)
                        maxX = maxX == nil and center.x or math.max(maxX, center.x)
                        maxY = maxY == nil and center.y or math.max(maxY, center.y)
                        maxZ = maxZ == nil and center.z or math.max(maxZ, center.z)
                    end
                end
            end
        end
        if minX == nil then
            return
        end
        local rootTransform = copy.transform
        local rootPos = rootTransform.position
        rootTransform.position = CS.UnityEngine.Vector3(
            rootPos.x + (targetPosition.x - (minX + maxX) * 0.5),
            rootPos.y + (targetPosition.y - (minY + maxY) * 0.5),
            rootPos.z + (targetPosition.z - (minZ + maxZ) * 0.5)
        )
    end)
end

-- 优先用 Unity MinMaxCurve:Evaluate(t, 1)（原生覆盖全部 4 种曲线模式），无 Evaluate 时回退读常量或倍率。
function Utils.readCurveRate(curve)
    if type(curve) == "number" then
        return Utils.isFiniteNumber(curve) and curve or 0
    end
    if curve == nil then
        return 0
    end
    local evalOk, peak = pcall(function()
        if curve.Evaluate == nil then
            return nil
        end
        local result = nil
        for _, t in ipairs({ 0, 0.5, 1 }) do
            local sample = curve:Evaluate(t, 1)
            if Utils.isFiniteNumber(sample) then
                result = result == nil and sample or math.max(result, sample)
            end
        end
        return result
    end)
    if evalOk and Utils.isFiniteNumber(peak) then
        return peak
    end
    local constOk, constant = pcall(function()
        return curve.constant
    end)
    local mulOk, multiplier = pcall(function()
        return curve.curveMultiplier
    end)
    if constOk and Utils.isFiniteNumber(constant) and (constant > 0 or not (mulOk and Utils.isFiniteNumber(multiplier))) then
        return constant
    end
    if mulOk and Utils.isFiniteNumber(multiplier) then
        return multiplier
    end
    return 0
end

return Utils
