local Binding = require("official.anim.player_binding")
local Driver = require("official.anim.driver")
local LayerFader = require("official.anim.layer_fader")
local SessionState = require("official.anim.session_state")

local Anim = {}
Anim.Reason = Driver.Reason

local DEFAULT_PLAY_RETRY_SECONDS = 0.25
local nextSessionSeq = 0

local function extractStopOptions(actorOrOpts)
    if type(actorOrOpts) == "table" and actorOrOpts.GetBoneTransform == nil and actorOrOpts.actorID == nil
        and actorOrOpts.GetComponentsInChildren == nil and actorOrOpts.GetComponent == nil then
        return actorOrOpts.actor, actorOrOpts.fadeSeconds
    end
    return actorOrOpts, nil
end

local function resolveSessionTarget(session, explicitActor)
    if session._targetKind == "object" then
        return Driver.resolveTarget(session._target, "object")
    end
    return Driver.resolveTarget(explicitActor, "actor")
end

-- ===== 第一层：无状态底层读写与状态辅助 =====

function Anim.isReady(target)
    local targetKind, resolvedTarget = Driver.resolveTarget(target)
    return targetKind ~= nil and Driver.resolve(targetKind, resolvedTarget) ~= nil
end

function Anim.isGrounded(actor) return SessionState.isGrounded(actor) end
function Anim.isStill(actor, maxSpeed) return SessionState.isStill(actor, maxSpeed) end

local function statelessWrite(kind, param, value, target)
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return false, err end
    return Driver.writeParam(kind, param, value, targetKind, resolvedTarget)
end

local function statelessRead(kind, param, target)
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return nil, err end
    return Driver.readParam(kind, param, targetKind, resolvedTarget)
end

function Anim.setBool(param, value, target) return statelessWrite("Bool", param, value, target) end
function Anim.setInt(param, value, target) return statelessWrite("Int", param, value, target) end
function Anim.setFloat(param, value, target) return statelessWrite("Float", param, value, target) end
function Anim.setTrigger(param, target) return statelessWrite("Trigger", param, true, target) end
function Anim.resetTrigger(param, target) return statelessWrite("ResetTrigger", param, false, target) end
function Anim.getBool(param, target) return statelessRead("Bool", param, target) end
function Anim.getInt(param, target) return statelessRead("Int", param, target) end
function Anim.getFloat(param, target) return statelessRead("Float", param, target) end

function Anim.getLayerIndex(layerName, target)
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return -1, err end
    return Driver.getLayerIndex(layerName, targetKind, resolvedTarget)
end

function Anim.getLayerWeight(layerIndex, target)
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return nil, err end
    return Driver.getLayerWeight(layerIndex, targetKind, resolvedTarget)
end

function Anim.setLayerWeight(layerIndex, weight, target)
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return false, err end
    return Driver.setLayerWeight(layerIndex, weight, targetKind, resolvedTarget)
end

function Anim.play(stateName, target)
    if target == nil then return false, Driver.Reason.TargetNotReady end
    local targetKind, resolvedTarget, err = Driver.resolveTarget(target)
    if err ~= nil then return false, err end
    return Driver.playState(stateName, targetKind, resolvedTarget)
end

-- ===== 第二层：统一会话控制器 =====

local function cancelPendingPlay(session)
    Driver.cancelTimer(session._playRetryTimer)
    session._playRetryTimer = nil
    session._pendingPlay = nil
end

local function attemptPendingPlay(session)
    local req = session._pendingPlay
    if req == nil or session._released then cancelPendingPlay(session); return end
    if not Driver.isTargetAlive("object", session._target) then cancelPendingPlay(session); return end
    local ok, reason = Driver.playState(req.stateName, "object", session._target)
    if ok then
        session._currentState = req.stateName
        cancelPendingPlay(session)
    elseif reason ~= Driver.Reason.DriverNotReady then
        cancelPendingPlay(session)
    end
end

local function schedulePendingPlay(session)
    if session._pendingPlay == nil or session._released or session._externalTicked then return end
    Driver.cancelTimer(session._playRetryTimer)
    session._playRetryTimer = Driver.scheduleTimer(function()
        session._playRetryTimer = nil
        attemptPendingPlay(session)
        if session._pendingPlay ~= nil then schedulePendingPlay(session) end
    end, DEFAULT_PLAY_RETRY_SECONDS)
end

--- 创建统一动画控制会话：传入 { target = gameObject } 控制模型/NPC，省略则控制主角。
function Anim.create(ownerContext, options)
    options = options or {}
    nextSessionSeq = nextSessionSeq + 1
    local targetKind = options.target ~= nil and "object" or "actor"
    local session = {
        _id = nextSessionSeq,
        _owner = ownerContext,
        _targetKind = targetKind,
        _target = options.target,
        _released = false,
        _externalTicked = false,
        _currentState = nil,
        _pendingPlay = nil,
        _playRetryTimer = nil,
        _playRetryElapsed = 0,
    }

    function session:play(stateName, opts)
        self._released = false
        if self._targetKind ~= "object" then return false, Driver.Reason.UnsupportedOperation end
        if type(stateName) ~= "string" or stateName == "" then return false, Driver.Reason.InvalidParam end
        opts = opts or {}
        if opts.force ~= true and self._currentState == stateName and self._pendingPlay == nil then
            return true, nil
        end
        local _, target, err = resolveSessionTarget(self)
        if err ~= nil then return false, err end
        local ok, reason = Driver.playState(stateName, "object", target)
        if ok then
            self._currentState = stateName
            cancelPendingPlay(self)
            return true, nil
        end
        if reason == Driver.Reason.DriverNotReady and opts.queueUntilReady ~= false then
            self._pendingPlay = { stateName = stateName }
            self._playRetryElapsed = 0
            schedulePendingPlay(self)
            return true, Driver.Reason.Queued
        end
        return false, reason
    end

    function session:playBool(param, opts)
        self._released = false
        return SessionState.executeWrite(self, resolveSessionTarget, "Bool", param, true, opts)
    end

    function session:stopBool(param, actorOrOpts)
        local actor, fade = extractStopOptions(actorOrOpts)
        return SessionState.stopContinuous(self, resolveSessionTarget, "Bool", param, actor, fade, false)
    end

    function session:playInt(param, value, opts)
        self._released = false
        return SessionState.executeWrite(self, resolveSessionTarget, "Int", param, value, opts)
    end

    function session:stopInt(param, actorOrOpts)
        local actor, fade = extractStopOptions(actorOrOpts)
        return SessionState.stopContinuous(self, resolveSessionTarget, "Int", param, actor, fade, false)
    end

    function session:trigger(param, opts)
        self._released = false
        return SessionState.executeWrite(self, resolveSessionTarget, "Trigger", param, true, opts)
    end

    function session:resetTrigger(param, actor)
        return SessionState.resetTrigger(self, resolveSessionTarget, param, actor)
    end

    function session:release(param, actorOrOpts)
        local actor, fade = extractStopOptions(actorOrOpts)
        return SessionState.stopContinuous(self, resolveSessionTarget, nil, param, actor, fade, true)
    end

    function session:setFloat(param, value, actorOrReset, resetValue)
        self._released = false
        local explicitActor, resolvedReset = actorOrReset, resetValue
        if self._targetKind == "object" and type(actorOrReset) == "number" and resetValue == nil then
            explicitActor, resolvedReset = nil, actorOrReset
        end
        if resolvedReset ~= nil and not Driver.isFiniteNumber(resolvedReset) then return false, Driver.Reason.InvalidParam end
        local kind, target, err = resolveSessionTarget(self, explicitActor)
        if err ~= nil then return false, err end
        return SessionState.setFloat(self, kind, target, param, value, resolvedReset)
    end

    function session:stopFloat(param, actorOrReset, resetValue)
        local explicitActor, resolvedReset = actorOrReset, resetValue
        if self._targetKind == "object" and type(actorOrReset) == "number" and resetValue == nil then
            explicitActor, resolvedReset = nil, actorOrReset
        end
        if resolvedReset ~= nil and not Driver.isFiniteNumber(resolvedReset) then return false, Driver.Reason.InvalidParam end
        local kind, target, err = resolveSessionTarget(self, explicitActor)
        if err ~= nil then return false, err end
        return SessionState.stopFloat(self, kind, target, param, resolvedReset)
    end

    function session:getLayerIndex(layerName, actor)
        local kind, target, err = resolveSessionTarget(self, actor)
        if err ~= nil then return -1, err end
        return Driver.getLayerIndex(layerName, kind, target)
    end

    function session:getLayerWeight(layerName, actor)
        local kind, target, err = resolveSessionTarget(self, actor)
        if err ~= nil then return nil, err end
        local idx, idxErr = Driver.getLayerIndex(layerName, kind, target)
        if idx < 0 then return nil, idxErr end
        return Driver.getLayerWeight(idx, kind, target)
    end

    function session:setLayerWeight(layerName, weight, optsOrFade)
        self._released = false
        local explicitActor, fadeSeconds = nil, 0
        if type(optsOrFade) == "number" then
            fadeSeconds = optsOrFade
        elseif type(optsOrFade) == "table" then
            explicitActor = optsOrFade.actor
            fadeSeconds = Driver.isFiniteNumber(optsOrFade.fadeSeconds) and optsOrFade.fadeSeconds or 0
        end
        local kind, target, err = resolveSessionTarget(self, explicitActor)
        if err ~= nil then return false, err end
        return LayerFader.fadeTo(self, kind, target, Driver.targetKeyOf(kind, target), layerName, weight, fadeSeconds)
    end

    function session:tick(dt)
        local step = Driver.isFiniteNumber(dt) and dt or nil
        if step == nil then
            local timeType = Binding.resolveCs(function() return CS.UnityEngine.Time end)
            local ok, delta = pcall(function() return timeType ~= nil and timeType.deltaTime or 0 end)
            step = (ok and Driver.isFiniteNumber(delta)) and delta or 0
        end
        if step < 0 then step = 0 end
        LayerFader.tickSession(self, step)
        if self._pendingPlay ~= nil then
            Driver.cancelTimer(self._playRetryTimer)
            self._playRetryTimer = nil
            self._playRetryElapsed = self._playRetryElapsed + step
            if self._playRetryElapsed >= DEFAULT_PLAY_RETRY_SECONDS then
                self._playRetryElapsed = 0
                attemptPendingPlay(self)
            end
        end
    end

    function session:isPlaying(paramOrState, actor)
        if self._targetKind == "object" and self._currentState == paramOrState then return true end
        local kind, target, err = resolveSessionTarget(self, actor)
        if err ~= nil then return false end
        return SessionState.isOwnedLease(self, Driver.targetKeyOf(kind, target), paramOrState)
    end

    function session:releaseAll()
        self._released = true
        self._currentState = nil
        cancelPendingPlay(self)
        SessionState.releaseSession(self)
        LayerFader.releaseSession(self)
    end

    return session
end

--- 委托主角控制器绑定底座，自动接入就绪补发与角色离场清理。
function Anim.createBindingHost(options)
    local merged = {}
    for k, v in pairs(options or {}) do merged[k] = v end
    merged.onBound = SessionState.notifyActorBound
    merged.onDespawned = SessionState.cleanupActor
    return Binding.createHost(merged)
end

return Anim
