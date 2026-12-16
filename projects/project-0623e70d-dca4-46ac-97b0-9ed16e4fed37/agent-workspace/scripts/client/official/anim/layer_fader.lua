local Driver = require("official.anim.driver")

local LayerFader = {}
local FADE_STEP_SECONDS = 0.016

-- 按 targetKey -> layerName 保存活动渐变任务与会话层所有权，确保同一附加层同一时刻只有一个驱动者。
local tasksByTarget = {}
local ownedLayersByTarget = {}

local function stopTaskTimer(task)
    if task == nil then return end
    Driver.cancelTimer(task.timerId)
    task.timerId = nil
end

local function removeTask(task)
    if task == nil then return end
    task.active = false
    stopTaskTimer(task)
    local bucket = tasksByTarget[task.targetKey]
    if bucket ~= nil and bucket[task.layerName] == task then
        bucket[task.layerName] = nil
        if next(bucket) == nil then tasksByTarget[task.targetKey] = nil end
    end
end

local function recordLayerOwnership(session, targetKind, target, targetKey, layerName, goalWeight)
    local bucket = ownedLayersByTarget[targetKey]
    if goalWeight <= 1e-4 then
        if bucket ~= nil and bucket[layerName] ~= nil and bucket[layerName].session == session then
            bucket[layerName] = nil
            if next(bucket) == nil then ownedLayersByTarget[targetKey] = nil end
        end
        return
    end
    ownedLayersByTarget[targetKey] = bucket or {}
    ownedLayersByTarget[targetKey][layerName] = {
        session = session,
        targetKind = targetKind,
        target = target,
    }
end

local function stepTask(task, dt)
    if not task.active then return true end
    if not Driver.isTargetAlive(task.targetKind, task.target) then
        removeTask(task)
        return true
    end
    local idx = Driver.getLayerIndex(task.layerName, task.targetKind, task.target)
    if idx <= 0 then
        removeTask(task)
        return true
    end
    if dt > 0 then
        local step = task.speed * dt
        if task.current < task.goal then
            task.current = math.min(task.goal, task.current + step)
        else
            task.current = math.max(task.goal, task.current - step)
        end
    end
    Driver.setLayerWeight(idx, task.current, task.targetKind, task.target)
    if math.abs(task.current - task.goal) <= 1e-4 then
        Driver.setLayerWeight(idx, task.goal, task.targetKind, task.target)
        recordLayerOwnership(task.session, task.targetKind, task.target, task.targetKey, task.layerName, task.goal)
        local onComplete = task.onComplete
        removeTask(task)
        if type(onComplete) == "function" then pcall(onComplete) end
        return true
    end
    return false
end

local function scheduleAutoStep(task)
    if not task.active or task.session._externalTicked then return end
    task.timerId = Driver.scheduleTimer(function()
        task.timerId = nil
        if not task.active or task.session._externalTicked then return end
        local now = Driver.nowTime()
        local dt = math.max(0, now - task.lastTime)
        task.lastTime = now
        if not stepTask(task, dt) then
            scheduleAutoStep(task)
        end
    end, FADE_STEP_SECONDS)
end

--- 启动或覆盖附加层权重渐变。fadeSeconds <= 0 时同步写入目标权重并立即触发 onComplete。
function LayerFader.fadeTo(session, targetKind, target, targetKey, layerName, goalWeight, fadeSeconds, onComplete, allowInactiveUgc)
    if type(layerName) ~= "string" or layerName == "" then return false, Driver.Reason.InvalidParam end
    if not Driver.isFiniteNumber(goalWeight) then return false, Driver.Reason.InvalidParam end
    local clampedGoal = math.max(0, math.min(1, goalWeight))
    local idx, idxReason = Driver.getLayerIndex(layerName, targetKind, target, allowInactiveUgc)
    if idx < 0 then return false, idxReason or Driver.Reason.LayerNotFound end
    if idx == 0 then return false, Driver.Reason.ReservedParam end

    local bucket = tasksByTarget[targetKey]
    if bucket ~= nil and bucket[layerName] ~= nil then
        -- 覆盖旧渐变任务时不触发旧 onComplete，避免取消淡出后旧回调把新动作参数清零。
        removeTask(bucket[layerName])
    end

    local duration = Driver.isFiniteNumber(fadeSeconds) and fadeSeconds or 0
    if duration <= 0 then
        local ok, reason = Driver.setLayerWeight(idx, clampedGoal, targetKind, target, allowInactiveUgc)
        if not ok then return false, reason end
        recordLayerOwnership(session, targetKind, target, targetKey, layerName, clampedGoal)
        if type(onComplete) == "function" then pcall(onComplete) end
        return true, nil
    end

    local currentWeight = Driver.getLayerWeight(idx, targetKind, target)
    if type(currentWeight) ~= "number" then currentWeight = clampedGoal end

    if math.abs(currentWeight - clampedGoal) <= 1e-4 then
        local ok, reason = Driver.setLayerWeight(idx, clampedGoal, targetKind, target)
        if not ok then return false, reason end
        recordLayerOwnership(session, targetKind, target, targetKey, layerName, clampedGoal)
        if type(onComplete) == "function" then pcall(onComplete) end
        return true, nil
    end

    if clampedGoal > 1e-4 then
        recordLayerOwnership(session, targetKind, target, targetKey, layerName, clampedGoal)
    end
    local task = {
        active = true,
        session = session,
        targetKind = targetKind,
        target = target,
        targetKey = targetKey,
        layerName = layerName,
        current = currentWeight,
        goal = clampedGoal,
        speed = 1 / duration,
        lastTime = Driver.nowTime(),
        timerId = nil,
        onComplete = onComplete,
    }
    tasksByTarget[targetKey] = tasksByTarget[targetKey] or {}
    tasksByTarget[targetKey][layerName] = task
    scheduleAutoStep(task)
    return true, nil
end

--- 由外部 Update() 逐帧接管当前会话的所有层权重渐变，自动取消对应内部定时器。
function LayerFader.tickSession(session, dt)
    session._externalTicked = true
    local active = {}
    for _, bucket in pairs(tasksByTarget) do
        for _, task in pairs(bucket) do
            if task.session == session then
                stopTaskTimer(task)
                active[#active + 1] = task
            end
        end
    end
    for _, task in ipairs(active) do
        stepTask(task, dt)
    end
end

--- 同步清零并取消某会话持有的全部附加层渐变与非零层权重（用于 OnDisable / OnDestroy 清理）。
function LayerFader.releaseSession(session)
    local zeroed = {}
    local ownedTasks = {}
    for _, bucket in pairs(tasksByTarget) do
        for _, task in pairs(bucket) do
            if task.session == session then ownedTasks[#ownedTasks + 1] = task end
        end
    end
    for _, task in ipairs(ownedTasks) do
        removeTask(task)
        zeroed[task.targetKey .. "\0" .. task.layerName] = true
        if Driver.isTargetAlive(task.targetKind, task.target) then
            local idx = Driver.getLayerIndex(task.layerName, task.targetKind, task.target, true)
            if idx > 0 then Driver.setLayerWeight(idx, 0, task.targetKind, task.target, true) end
        end
    end
    for targetKey, bucket in pairs(ownedLayersByTarget) do
        local layers = {}
        for layerName, entry in pairs(bucket) do
            if entry.session == session then layers[#layers + 1] = { layerName = layerName, entry = entry } end
        end
        for _, item in ipairs(layers) do
            bucket[item.layerName] = nil
            if not zeroed[targetKey .. "\0" .. item.layerName] and Driver.isTargetAlive(item.entry.targetKind, item.entry.target) then
                local idx = Driver.getLayerIndex(item.layerName, item.entry.targetKind, item.entry.target, true)
                if idx > 0 then Driver.setLayerWeight(idx, 0, item.entry.targetKind, item.entry.target, true) end
            end
        end
        if next(bucket) == nil then ownedLayersByTarget[targetKey] = nil end
    end
end

--- 目标离场或销毁时清理残留渐变任务与层所有权记录。
function LayerFader.cleanupTarget(targetKey)
    ownedLayersByTarget[targetKey] = nil
    local bucket = tasksByTarget[targetKey]
    if bucket == nil then return end
    local list = {}
    for _, task in pairs(bucket) do list[#list + 1] = task end
    for _, task in ipairs(list) do removeTask(task) end
end

return LayerFader
