local Binding = require("official.anim.player_binding")
local Driver = require("official.anim.driver")
local LayerFader = require("official.anim.layer_fader")

local SessionState = {}

local DEFAULT_STILL_SPEED = 0.08
local DEFAULT_INTERRUPT_SPEED = 0.08
local DEFAULT_GRACE_SECONDS = 0.12
local DEFAULT_POLL_SECONDS = 0.08
local DEFAULT_TRIGGER_COOLDOWN = 0.12

local leasesByTarget, floatOwnersByTarget, pendingByTarget, triggerClockByTarget, boundTargets = {}, {}, {}, {}, {}
local nextPendingSeq = 0

local function boolOption(value, fallback)
    if value ~= nil then return value == true end
    return fallback
end

local function resetValueOf(kind)
    if kind == "Bool" then return false end
    return 0
end

local function normalizeLayerKey(layer)
    return (type(layer) == "string" and layer ~= "") and layer or ""
end

function SessionState.isGrounded(actor)
    local target = Driver.resolveActor(actor)
    if not Binding.isActorAlive(target) then return false end
    local ok, grounded = pcall(function()
        if target.IsGrounded ~= nil then return target:IsGrounded() end
        return nil
    end)
    if ok and type(grounded) == "boolean" then return grounded end
    local onGround = Driver.readParam("Bool", "OnGround", "actor", target)
    return onGround == true
end

function SessionState.isStill(actor, maxSpeed)
    local target = Driver.resolveActor(actor)
    if not Binding.isActorAlive(target) then return false end
    local limit = Driver.isFiniteNumber(maxSpeed) and maxSpeed or DEFAULT_STILL_SPEED
    local ok, speed = pcall(function()
        local v = target.velocity
        return v ~= nil and math.sqrt(v.x * v.x + v.z * v.z) or nil
    end)
    if ok and type(speed) == "number" and speed > limit then return false end
    local forward = Driver.readParam("Float", "Forward", "actor", target)
    return type(forward) ~= "number" or math.abs(forward) <= limit
end

local function teardownLeaseWatchers(lease)
    if lease == nil then return end
    lease.active = false
    Driver.cancelTimer(lease.timerId)
    lease.timerId = nil
    if lease.jumpListener ~= nil and lease.target ~= nil then
        pcall(function()
            if lease.target.onJump ~= nil then lease.target.onJump:RemoveListener(lease.jumpListener) end
        end)
        lease.jumpListener = nil
    end
end

local function detachLease(targetKey, param, expectedLease)
    local bucket = leasesByTarget[targetKey]
    if bucket == nil then return nil end
    local lease = bucket[param]
    if lease == nil or (expectedLease ~= nil and lease ~= expectedLease) then return nil end
    bucket[param] = nil
    if next(bucket) == nil then leasesByTarget[targetKey] = nil end
    return lease
end

local function writeLeaseReset(lease, allowInactiveUgc)
    if lease.target ~= nil and Driver.isTargetAlive(lease.targetKind, lease.target) then
        Driver.writeParam(lease.kind, lease.param, resetValueOf(lease.kind), lease.targetKind, lease.target, allowInactiveUgc)
    end
end

local function clearLease(targetKey, param, resetDriver, immediate, fadeOverride, allowInactiveUgc)
    local bucket = leasesByTarget[targetKey]
    local lease = bucket ~= nil and bucket[param] or nil
    if lease == nil then return false end
    teardownLeaseWatchers(lease)
    if not resetDriver then
        detachLease(targetKey, param, lease)
        return true
    end
    local hasLayer = lease.layer ~= nil and lease.layer ~= ""
    local fade = immediate and 0 or (fadeOverride ~= nil and fadeOverride or lease.fadeSeconds or 0)
    if hasLayer and fade > 0 then
        -- 淡出期间保留租约并标记 stopping，保证重复停止幂等且 releaseAll 能同步归零权重并复位参数。
        lease.stopping = true
        local function finishFadeOut()
            detachLease(targetKey, param, lease)
            writeLeaseReset(lease, false)
        end
        if lease.target == nil or not Driver.isTargetAlive(lease.targetKind, lease.target) then
            detachLease(targetKey, param, lease)
            return true
        end
        local ok = LayerFader.fadeTo(lease.session, lease.targetKind, lease.target, lease.targetKey, lease.layer, 0, fade, finishFadeOut)
        if not ok then finishFadeOut() end
        return true
    end
    detachLease(targetKey, param, lease)
    if lease.target == nil or not Driver.isTargetAlive(lease.targetKind, lease.target) then return true end
    if hasLayer then
        local ok = LayerFader.fadeTo(lease.session, lease.targetKind, lease.target, lease.targetKey, lease.layer, 0, 0, function()
            writeLeaseReset(lease, allowInactiveUgc)
        end, allowInactiveUgc)
        if not ok then writeLeaseReset(lease, allowInactiveUgc) end
        return true
    end
    writeLeaseReset(lease, allowInactiveUgc)
    return true
end

-- 仅互斥同一层的独占参数租约，避免附加层（如 UpperBody）动作或非独占移动开关被误停。
local function interruptSameLayerLeases(targetKey, exceptParam, layerName)
    local bucket = leasesByTarget[targetKey]
    if bucket == nil then return end
    local scopeLayer = normalizeLayerKey(layerName)
    local stale = {}
    for otherParam, lease in pairs(bucket) do
        if otherParam ~= exceptParam and lease.exclusive ~= false and normalizeLayerKey(lease.layer) == scopeLayer then
            stale[#stale + 1] = { param = otherParam, lease = lease }
        end
    end
    for _, item in ipairs(stale) do
        local currentBucket = leasesByTarget[targetKey]
        if currentBucket ~= nil and currentBucket[item.param] == item.lease then
            -- 同附加层切新动作时直接复位旧参数，保留层权重交由新动作继续控制。
            local keepLayer = scopeLayer ~= ""
            clearLease(targetKey, item.param, not keepLayer, true)
            if keepLayer then writeLeaseReset(item.lease, false) end
            if not item.lease.stopping and type(item.lease.onInterrupt) == "function" then
                pcall(item.lease.onInterrupt, item.lease.target, item.param)
            end
        end
    end
end

local function attachInterruptWatcher(lease)
    if lease.targetKind ~= "actor" or (not lease.resetOnMove and not lease.resetOnJump) then return end
    local function onInterrupted()
        local bucket = leasesByTarget[lease.targetKey]
        if not lease.active or bucket == nil or bucket[lease.param] ~= lease then
            teardownLeaseWatchers(lease)
            return
        end
        clearLease(lease.targetKey, lease.param, true, false)
        if type(lease.onInterrupt) == "function" then pcall(lease.onInterrupt, lease.target, lease.param) end
    end
    if lease.resetOnJump then
        pcall(function()
            if lease.target.onJump ~= nil then
                lease.jumpListener = onInterrupted
                lease.target.onJump:AddListener(onInterrupted)
            end
        end)
    end
    local function poll()
        lease.timerId = nil
        local bucket = leasesByTarget[lease.targetKey]
        if not lease.active or bucket == nil or bucket[lease.param] ~= lease then
            teardownLeaseWatchers(lease)
            return
        end
        if not Binding.isActorAlive(lease.target) then
            clearLease(lease.targetKey, lease.param, false, true)
            return
        end
        local jumpBroken = lease.resetOnJump and not SessionState.isGrounded(lease.target)
        local moveBroken = lease.resetOnMove and not SessionState.isStill(lease.target, lease.moveSpeed)
        if Driver.nowTime() >= lease.graceUntil and (jumpBroken or moveBroken) then
            onInterrupted()
            return
        end
        lease.timerId = Driver.scheduleTimer(poll, DEFAULT_POLL_SECONDS)
    end
    lease.timerId = Driver.scheduleTimer(poll, DEFAULT_POLL_SECONDS)
end

local function clearPending(targetKey, param)
    local bucket = targetKey ~= nil and pendingByTarget[targetKey] or nil
    if bucket == nil or bucket[param] == nil then return end
    bucket[param] = nil
    if next(bucket) == nil then pendingByTarget[targetKey] = nil end
end

local function removePending(session, targetKey, param)
    local removed = false
    local function drop(key, bucket)
        if bucket[param] ~= nil and bucket[param].session == session then
            bucket[param] = nil
            removed = true
            if next(bucket) == nil then pendingByTarget[key] = nil end
        end
    end
    if targetKey ~= nil then
        if pendingByTarget[targetKey] ~= nil then drop(targetKey, pendingByTarget[targetKey]) end
        return removed
    end
    for key, bucket in pairs(pendingByTarget) do drop(key, bucket) end
    return removed
end

function SessionState.executeWrite(session, resolveTarget, kind, param, value, opts)
    opts = opts or {}
    if kind == "Int" and (not Driver.isFiniteNumber(value) or math.floor(value) ~= value or value == 0) then
        return false, Driver.Reason.InvalidParam
    end
    local targetKind, target, err = resolveTarget(session, opts.actor)
    if err ~= nil then return false, err end
    local targetKey = Driver.targetKeyOf(targetKind, target)
    local layerName = (type(opts.layer) == "string" and opts.layer ~= "") and opts.layer or nil
    local fadeSeconds = Driver.isFiniteNumber(opts.fadeSeconds) and opts.fadeSeconds or 0

    if kind == "Trigger" then
        local cooldown = Driver.isFiniteNumber(opts.cooldown) and opts.cooldown or DEFAULT_TRIGGER_COOLDOWN
        local clock = triggerClockByTarget[targetKey]
        if cooldown > 0 and clock ~= nil and clock[param] ~= nil and (Driver.nowTime() - clock[param]) < cooldown then
            return false, Driver.Reason.Debounced
        end
    end

    if layerName ~= nil then
        local layerIdx, layerErr = Driver.getLayerIndex(layerName, targetKind, target)
        if layerIdx < 0 then
            local canQueueLayer = targetKind == "actor"
                and opts.queueUntilReady ~= false
                and (layerErr == Driver.Reason.DriverNotReady or (layerErr == Driver.Reason.LayerNotFound and not boundTargets[targetKey]))
            if canQueueLayer then
                nextPendingSeq = nextPendingSeq + 1
                pendingByTarget[targetKey] = pendingByTarget[targetKey] or {}
                pendingByTarget[targetKey][param] = {
                    seq = nextPendingSeq, session = session, resolveTarget = resolveTarget,
                    kind = kind, param = param, value = value, opts = opts,
                }
                return true, Driver.Reason.Queued
            end
            return false, layerErr or Driver.Reason.LayerNotFound
        end
        if layerIdx == 0 then return false, Driver.Reason.ReservedParam end
    end

    local ok, reason = Driver.writeParam(kind, param, value, targetKind, target)
    if not ok then
        local canQueue = targetKind == "actor"
            and opts.queueUntilReady ~= false
            and (reason == Driver.Reason.DriverNotReady or (reason == Driver.Reason.ParamNotFound and not boundTargets[targetKey]))
        if canQueue then
            nextPendingSeq = nextPendingSeq + 1
            pendingByTarget[targetKey] = pendingByTarget[targetKey] or {}
            pendingByTarget[targetKey][param] = {
                seq = nextPendingSeq, session = session, resolveTarget = resolveTarget,
                kind = kind, param = param, value = value, opts = opts,
            }
            return true, Driver.Reason.Queued
        end
        return false, reason
    end

    clearPending(targetKey, param)
    if layerName ~= nil then
        LayerFader.fadeTo(session, targetKind, target, targetKey, layerName, 1, fadeSeconds)
    end
    if kind == "Trigger" then
        triggerClockByTarget[targetKey] = triggerClockByTarget[targetKey] or {}
        triggerClockByTarget[targetKey][param] = Driver.nowTime()
        interruptSameLayerLeases(targetKey, param, layerName)
        return true, nil
    end

    local bucket = leasesByTarget[targetKey] or {}
    leasesByTarget[targetKey] = bucket
    local previous = bucket[param]
    teardownLeaseWatchers(previous)
    -- 主角 Base 层持续动作默认随移动/起跳打断；附加层（如 UpperBody）常与走跑跳叠加，默认不自动打断，显式选项仍优先。
    local defaultAutoReset = targetKind == "actor" and layerName == nil
    local defaultReset = targetKind == "actor" and boolOption(opts.autoResetOnInterrupt, defaultAutoReset)
    local exclusive = opts.exclusive ~= false
    local lease = {
        active = true, stopping = false, exclusive = exclusive,
        session = session, targetKind = targetKind, target = target, targetKey = targetKey,
        kind = kind, param = param, value = value, layer = layerName, fadeSeconds = fadeSeconds,
        resetOnMove = targetKind == "actor" and boolOption(opts.resetOnMove, defaultReset) or false,
        resetOnJump = targetKind == "actor" and boolOption(opts.resetOnJump, defaultReset) or false,
        moveSpeed = Driver.isFiniteNumber(opts.interruptMoveSpeed) and opts.interruptMoveSpeed or DEFAULT_INTERRUPT_SPEED,
        graceUntil = Driver.nowTime() + (Driver.isFiniteNumber(opts.graceSeconds) and opts.graceSeconds or DEFAULT_GRACE_SECONDS),
        onInterrupt = opts.onInterrupt,
    }
    bucket[param] = lease
    attachInterruptWatcher(lease)
    if previous ~= nil and not previous.stopping and type(previous.onInterrupt) == "function"
        and (previous.session ~= session or (previous.kind == "Int" and previous.value ~= value)) then
        pcall(previous.onInterrupt, previous.target, param)
    end
    if exclusive then interruptSameLayerLeases(targetKey, param, layerName) end
    return true, nil
end

function SessionState.stopContinuous(session, resolveTarget, kind, param, explicitActor, fadeOverride, requireLease)
    local targetKind, target, err = resolveTarget(session, explicitActor)
    local targetKey = err == nil and Driver.targetKeyOf(targetKind, target) or nil
    local removed = removePending(session, targetKey, param)
    if err ~= nil then return false, err end
    local lease = leasesByTarget[targetKey] ~= nil and leasesByTarget[targetKey][param] or nil
    if lease ~= nil and lease.session ~= session then return false, Driver.Reason.NotOwner end
    if lease ~= nil then
        if lease.stopping then
            -- 正在淡出时重复停止保持幂等；显式传入 fadeSeconds <= 0 才升级为立即同步清零与复位。
            if Driver.isFiniteNumber(fadeOverride) and fadeOverride <= 0 then
                clearLease(targetKey, param, true, true, 0)
            end
            return true, nil
        end
        clearLease(targetKey, param, true, false, fadeOverride)
        return true, nil
    end
    if requireLease then return false, Driver.Reason.NotOwner end
    local ok, reason = Driver.writeParam(kind, param, resetValueOf(kind), targetKind, target)
    if not ok and removed and (reason == Driver.Reason.DriverNotReady or (reason == Driver.Reason.ParamNotFound and not boundTargets[targetKey])) then
        return true, nil
    end
    return ok, reason
end

function SessionState.resetTrigger(session, resolveTarget, param, explicitActor)
    local targetKind, target, err = resolveTarget(session, explicitActor)
    local targetKey = err == nil and Driver.targetKeyOf(targetKind, target) or nil
    local removed = removePending(session, targetKey, param)
    if err ~= nil then return false, err end
    local ok, reason = Driver.writeParam("ResetTrigger", param, false, targetKind, target)
    if not ok and removed and (reason == Driver.Reason.DriverNotReady or (reason == Driver.Reason.ParamNotFound and not boundTargets[targetKey])) then
        return true, nil
    end
    return ok, reason
end

function SessionState.setFloat(session, targetKind, target, param, value, resolvedReset)
    local key = Driver.targetKeyOf(targetKind, target)
    local bucket = floatOwnersByTarget[key]
    local existing = bucket ~= nil and bucket[param] or nil
    local reset = resolvedReset ~= nil and resolvedReset or (existing ~= nil and existing.session == session and existing.resetValue or 0)
    if value == reset and existing ~= nil and existing.session ~= session then
        return false, Driver.Reason.NotOwner
    end
    local ok, reason = Driver.writeParam("Float", param, value, targetKind, target)
    if ok then
        if value == reset then
            if bucket ~= nil then
                bucket[param] = nil
                if next(bucket) == nil then floatOwnersByTarget[key] = nil end
            end
        else
            floatOwnersByTarget[key] = bucket or {}
            floatOwnersByTarget[key][param] = { session = session, targetKind = targetKind, target = target, resetValue = reset }
        end
    end
    return ok, reason
end

function SessionState.stopFloat(session, targetKind, target, param, resolvedReset)
    local key = Driver.targetKeyOf(targetKind, target)
    local bucket = floatOwnersByTarget[key]
    local existing = bucket ~= nil and bucket[param] or nil
    if existing ~= nil and existing.session ~= session then return false, Driver.Reason.NotOwner end
    local reset = resolvedReset ~= nil and resolvedReset or (existing ~= nil and existing.resetValue or 0)
    if bucket ~= nil and existing ~= nil then
        bucket[param] = nil
        if next(bucket) == nil then floatOwnersByTarget[key] = nil end
    end
    return Driver.writeParam("Float", param, reset, targetKind, target)
end

function SessionState.isOwnedLease(session, targetKey, param)
    local bucket = leasesByTarget[targetKey]
    return bucket ~= nil and bucket[param] ~= nil and bucket[param].session == session and not bucket[param].stopping
end

function SessionState.releaseSession(session)
    for key, bucket in pairs(pendingByTarget) do
        for param, req in pairs(bucket) do if req.session == session then bucket[param] = nil end end
        if next(bucket) == nil then pendingByTarget[key] = nil end
    end
    for key, bucket in pairs(leasesByTarget) do
        local owned = {}
        for param, lease in pairs(bucket) do if lease.session == session then owned[#owned + 1] = param end end
        for _, param in ipairs(owned) do clearLease(key, param, true, true, nil, true) end
    end
    local ownedFloats = {}
    for key, bucket in pairs(floatOwnersByTarget) do
        for param, entry in pairs(bucket) do
            if entry.session == session then
                ownedFloats[#ownedFloats + 1] = {
                    param = param, targetKind = entry.targetKind, target = entry.target, resetValue = entry.resetValue or 0,
                }
                bucket[param] = nil
            end
        end
        if next(bucket) == nil then floatOwnersByTarget[key] = nil end
    end
    for _, item in ipairs(ownedFloats) do
        if Driver.isTargetAlive(item.targetKind, item.target) then
            Driver.writeParam("Float", item.param, item.resetValue, item.targetKind, item.target, true)
        end
    end
end

function SessionState.notifyActorBound(actor)
    local targetKey = Driver.targetKeyOf("actor", actor)
    if targetKey == nil then return end
    boundTargets[targetKey] = true
    local bucket = pendingByTarget[targetKey]
    if bucket == nil then return end
    pendingByTarget[targetKey] = nil
    local ordered = {}
    for _, req in pairs(bucket) do ordered[#ordered + 1] = req end
    table.sort(ordered, function(left, right) return (left.seq or 0) < (right.seq or 0) end)
    for _, req in ipairs(ordered) do
        if req.session ~= nil and not req.session._released then
            local replayOpts = { actor = actor, queueUntilReady = false }
            for k, v in pairs(req.opts or {}) do if k ~= "actor" and k ~= "queueUntilReady" then replayOpts[k] = v end end
            SessionState.executeWrite(req.session, req.resolveTarget, req.kind, req.param, req.value, replayOpts)
        end
    end
end

function SessionState.cleanupActor(actorId)
    local targetKey = "actor:" .. tostring(actorId)
    boundTargets[targetKey], pendingByTarget[targetKey], triggerClockByTarget[targetKey], floatOwnersByTarget[targetKey] = nil, nil, nil, nil
    LayerFader.cleanupTarget(targetKey)
    local bucket = leasesByTarget[targetKey]
    if bucket == nil then return end
    local params = {}
    for param in pairs(bucket) do params[#params + 1] = param end
    for _, param in ipairs(params) do clearLease(targetKey, param, false, true) end
end

return SessionState
