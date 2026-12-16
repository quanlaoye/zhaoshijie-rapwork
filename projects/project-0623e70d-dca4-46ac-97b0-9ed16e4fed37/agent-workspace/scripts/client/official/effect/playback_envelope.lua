-- official.effect.playback 的内部时序包络、粒子调制与状态读数模块。
local Utils = require("official.effect.playback_utils")

local Envelope = {}

local OPTION_KEYS = {
    delay = true,
    fadeIn = true,
    hold = true,
    fadeOut = true,
    repeatPlayback = true,
    intensity = true,
    emissionRate = true,
    speedMultiplier = true,
    sizeMultiplier = true,
}

local function pick(source, base, key, fallback)
    if source[key] ~= nil then
        return source[key]
    end
    if base ~= nil and base[key] ~= nil then
        return base[key]
    end
    return fallback
end

function Envelope.hasOptions(options)
    if type(options) ~= "table" then
        return false
    end
    for key in pairs(OPTION_KEYS) do
        if options[key] ~= nil then
            return true
        end
    end
    return false
end

function Envelope.parseOptions(options, base)
    if options ~= nil and type(options) ~= "table" then
        return nil, Utils.Reason.InvalidOptions
    end
    local source = options or {}
    local intensity = pick(source, base, "intensity", 1)
    local emissionRate = pick(source, base, "emissionRate", nil)
    -- 单次 Play 显式指定 intensity 时覆盖继承的 emissionRate，反之亦然。
    if source.intensity ~= nil and source.emissionRate == nil then
        emissionRate = nil
    elseif source.emissionRate ~= nil and source.intensity == nil then
        intensity = 1
    end
    local merged = {
        delay = pick(source, base, "delay", 0),
        fadeIn = pick(source, base, "fadeIn", 0),
        hold = pick(source, base, "hold", nil),
        fadeOut = pick(source, base, "fadeOut", 0),
        repeatPlayback = pick(source, base, "repeatPlayback", false),
        intensity = intensity,
        emissionRate = emissionRate,
        speedMultiplier = pick(source, base, "speedMultiplier", 1),
        sizeMultiplier = pick(source, base, "sizeMultiplier", 1),
    }
    if
        not Utils.withinRange(merged.delay, 600)
        or not Utils.withinRange(merged.fadeIn, 600)
        or (merged.hold ~= nil and not Utils.withinRange(merged.hold, 600))
        or not Utils.withinRange(merged.fadeOut, 600)
        or type(merged.repeatPlayback) ~= "boolean"
        or not Utils.withinRange(merged.intensity, 5)
        or (merged.emissionRate ~= nil and not Utils.withinRange(merged.emissionRate, 200))
        or not Utils.withinRange(merged.speedMultiplier, 5)
        or not Utils.withinRange(merged.sizeMultiplier, 5)
    then
        return nil, Utils.Reason.InvalidOptions
    end
    if merged.repeatPlayback and (merged.hold == nil or (merged.delay + merged.fadeIn + merged.hold + merged.fadeOut) <= 0) then
        return nil, Utils.Reason.InvalidOptions
    end
    return merged
end

local function collectEmitters(target, backend, profile)
    local ok, playable = pcall(backend.ownedPlayable, target)
    if not ok or playable == nil or #playable == 0 then
        return nil, Utils.Reason.UnsupportedEmitter
    end
    local entries, continuous, totalBaseRate = {}, {}, 0
    for _, system in ipairs(playable) do
        local goOk, systemGo = pcall(function()
            return system.gameObject
        end)
        if goOk and Utils.isActiveWithinRoot(systemGo, target) then
            local readOk, enabled, curve = pcall(function()
                local emission = system.emission
                return emission ~= nil and emission.enabled ~= false, emission and emission.rateOverTime or nil
            end)
            if readOk and enabled then
                local baseRate = math.max(0, Utils.readCurveRate(curve))
                local entry = { system = system, baseCurve = curve, baseRate = baseRate, peakRate = 0, baseline = { main = {} } }
                entries[#entries + 1] = entry
                if baseRate > 0 then
                    continuous[#continuous + 1] = entry
                    totalBaseRate = totalBaseRate + baseRate
                end
            end
        end
    end
    local selected = continuous
    if profile.emissionRate ~= nil then
        if #continuous > 0 then
            for _, entry in ipairs(continuous) do
                entry.peakRate = profile.emissionRate * (entry.baseRate / totalBaseRate)
            end
        elseif #entries == 1 then
            selected = entries
            entries[1].peakRate = profile.emissionRate
        else
            return nil, Utils.Reason.UnsupportedEmitter
        end
    else
        if #continuous == 0 then
            return nil, Utils.Reason.UnsupportedEmitter
        end
        for _, entry in ipairs(continuous) do
            entry.peakRate = entry.baseRate * profile.intensity
        end
    end
    return selected
end

local function setEmitterRate(entry, value)
    if entry.currentRate == value then
        return
    end
    entry.system.emission.rateOverTime = Utils.makeMinMaxCurve(value)
    entry.currentRate = value
end

local function configureEmitter(entry, profile)
    local main = entry.system.main
    local saved = entry.baseline.main
    entry.baseline.rateOverTime = entry.baseCurve

    local function setField(field, nextValue)
        local ok, current = pcall(function()
            return main[field]
        end)
        if ok and current ~= nil then
            main[field] = nextValue
            saved[field] = current
        end
    end

    local function scaleField(field, multiplier)
        if multiplier == 1 then
            return
        end
        local ok, current = pcall(function()
            return main[field]
        end)
        if ok and Utils.isFiniteNumber(current) then
            main[field] = current * multiplier
            saved[field] = current
        end
    end

    setField("loop", true)
    setField("playOnAwake", false)
    setField("prewarm", false)
    setField("startDelay", Utils.makeMinMaxCurve(0))
    scaleField("startSpeedMultiplier", profile.speedMultiplier)
    local size3DOk, isSize3D = pcall(function()
        return main.startSize3D == true
    end)
    if size3DOk and isSize3D then
        scaleField("startSizeXMultiplier", profile.sizeMultiplier)
        scaleField("startSizeYMultiplier", profile.sizeMultiplier)
        scaleField("startSizeZMultiplier", profile.sizeMultiplier)
    else
        scaleField("startSizeMultiplier", profile.sizeMultiplier)
    end
end

local function restoreEmitters(emitters)
    for _, entry in ipairs(emitters or {}) do
        local baseline = entry.baseline
        if baseline ~= nil and Utils.isObjectAlive(entry.system) then
            if baseline.rateOverTime ~= nil then
                pcall(function()
                    entry.system.emission.rateOverTime = baseline.rateOverTime
                end)
                baseline.rateOverTime = nil
                entry.currentRate = nil
            end
            if baseline.main ~= nil and next(baseline.main) ~= nil then
                local mainOk, main = pcall(function()
                    return entry.system.main
                end)
                if mainOk and main ~= nil then
                    for field, value in pairs(baseline.main) do
                        pcall(function()
                            main[field] = value
                        end)
                    end
                end
                baseline.main = {}
            end
        end
    end
end

local function stopEmitters(emitters, behavior)
    for _, entry in ipairs(emitters or {}) do
        if Utils.isObjectAlive(entry.system) then
            pcall(setEmitterRate, entry, 0)
            pcall(function()
                entry.system:Stop(false, behavior)
            end)
        end
    end
end

local function applyFactor(state, factor)
    local clamped = math.max(0, math.min(1, factor))
    state.currentFactor = clamped
    for _, entry in ipairs(state.emitters) do
        setEmitterRate(entry, entry.peakRate * clamped)
    end
end

local function applyPhase(handle)
    local state = handle.envelope
    local profile = state.profile
    if state.cycleElapsed < profile.delay then
        state.phase = "waiting"
        state.currentFactor = 0
        return
    end
    local fadeInEnd = profile.delay + profile.fadeIn
    local nextPhase, factor
    if profile.fadeIn > 0 and state.cycleElapsed < fadeInEnd then
        nextPhase = "fade_in"
        factor = (state.cycleElapsed - profile.delay) / profile.fadeIn
    elseif profile.hold == nil then
        nextPhase = "holding"
        factor = 1
    else
        local holdEnd = fadeInEnd + profile.hold
        local cycleEnd = holdEnd + profile.fadeOut
        if state.cycleElapsed < holdEnd or profile.fadeOut <= 0 then
            nextPhase = "holding"
            factor = 1
        else
            nextPhase = "fade_out"
            factor = (cycleEnd - state.cycleElapsed) / profile.fadeOut
        end
    end
    -- 先写发射率再启动，避免首帧按资源默认发射率闪现。
    applyFactor(state, factor)
    if not state.emittersStarted then
        for _, entry in ipairs(state.emitters) do
            entry.system:Play(false)
        end
        state.emittersStarted = true
    end
    state.phase = nextPhase
end

function Envelope.finish(handle, backend, logger, finalPhase, immediate, reason)
    local state = handle.envelope
    if state == nil then
        return true
    end
    local emitters = state.emitters
    state.playing = false
    state.stoppingFade = false
    state.emittersStarted = false
    state.currentFactor = 0
    state.emitters = nil

    local target = handle.target
    if target ~= nil and Utils.isObjectAlive(target) then
        if immediate then
            stopEmitters(emitters, CS.UnityEngine.ParticleSystemStopBehavior.StopEmittingAndClear)
        else
            for _, entry in ipairs(emitters or {}) do
                if Utils.isObjectAlive(entry.system) then
                    pcall(setEmitterRate, entry, 0)
                end
            end
        end
        pcall(backend.stop, target, immediate == true)
    end
    restoreEmitters(emitters)
    state.phase = finalPhase
    state.error = reason
    if finalPhase == "failed" then
        logger:warnOnce(tostring(reason), "effect envelope failed:", reason)
        return false, reason
    end
    return true
end

function Envelope.play(handle, backend, logger, options)
    local target = handle.target
    if not Utils.isObjectAlive(target) then
        return false, Utils.Reason.PlaybackLost
    end
    local profile, invalidReason = Envelope.parseOptions(options, handle.defaultProfile)
    if profile == nil then
        return false, invalidReason
    end
    if handle.envelope ~= nil and handle.envelope.emitters ~= nil then
        Envelope.finish(handle, backend, logger, "idle", true)
    end
    if backend.sweep ~= nil then
        pcall(backend.sweep)
    end
    local readyOk, ready = pcall(backend.isReady, target)
    if not readyOk or ready ~= true then
        return false, Utils.Reason.NotReady
    end
    local emitters, emitterReason = collectEmitters(target, backend, profile)
    if emitters == nil then
        return false, emitterReason
    end
    local state = {
        profile = profile,
        emitters = emitters,
        phase = "waiting",
        error = nil,
        elapsed = 0,
        cycleElapsed = 0,
        currentFactor = 0,
        playing = false,
        emittersStarted = false,
        stoppingFade = false,
    }
    handle.envelope = state
    local ok, activatedOrErr = pcall(function()
        for _, entry in ipairs(emitters) do
            configureEmitter(entry, profile)
            setEmitterRate(entry, 0)
        end
        local activated = backend.activateForEnvelope(target)
        -- 激活后立即清零，防止 EffectRuntimeRoot.OnEnable 或 PlayTemplate 在等待期抢跑。
        stopEmitters(emitters, CS.UnityEngine.ParticleSystemStopBehavior.StopEmittingAndClear)
        return activated
    end)
    if not ok then
        return Envelope.finish(handle, backend, logger, "failed", true, "effect-runtime-error:" .. tostring(activatedOrErr))
    end
    if not Utils.isActiveInHierarchy(target) then
        Envelope.finish(handle, backend, logger, "failed", true, Utils.Reason.Inactive)
        return false, Utils.Reason.Inactive
    end
    if activatedOrErr ~= true then
        Envelope.finish(handle, backend, logger, "failed", true, Utils.Reason.SpawnFailed)
        return false, Utils.Reason.SpawnFailed
    end
    if profile.hold ~= nil and (profile.delay + profile.fadeIn + profile.hold + profile.fadeOut) == 0 then
        return Envelope.finish(handle, backend, logger, "completed", true)
    end
    state.playing = true
    local applyOk, applyErr = pcall(applyPhase, handle)
    if not applyOk then
        return Envelope.finish(handle, backend, logger, "failed", true, "effect-runtime-error:" .. tostring(applyErr))
    end
    return true
end

function Envelope.tick(handle, backend, logger, dt)
    local state = handle.envelope
    if state == nil or not state.playing then
        return true
    end
    local target = handle.target
    if target == nil or not Utils.isObjectAlive(target) or not Utils.isActiveInHierarchy(target) then
        return Envelope.finish(handle, backend, logger, "failed", true, Utils.Reason.PlaybackLost)
    end
    if dt == nil then
        local dtOk, frameDt = pcall(function()
            return CS.UnityEngine.Time.deltaTime
        end)
        dt = dtOk and frameDt or 0
    end
    if not Utils.isFiniteNumber(dt) or dt < 0 then
        return Envelope.finish(handle, backend, logger, "failed", true, Utils.Reason.InvalidOptions)
    end
    local ok, result, reason = pcall(function()
        if state.stoppingFade then
            local remaining = state.stopFadeOut - state.stopElapsed
            if dt >= remaining then
                state.elapsed = state.elapsed + math.max(0, remaining)
                state.stopElapsed = state.stopFadeOut
                return Envelope.finish(handle, backend, logger, "cancelled", state.stopImmediate)
            end
            state.elapsed = state.elapsed + dt
            state.stopElapsed = state.stopElapsed + dt
            applyFactor(state, state.stopStartFactor * (1 - (state.stopElapsed / state.stopFadeOut)))
            state.phase = "fade_out"
            return true
        end
        local profile = state.profile
        if profile.hold == nil then
            state.elapsed = state.elapsed + dt
            state.cycleElapsed = state.cycleElapsed + dt
            applyPhase(handle)
            return true
        end
        local cycleEnd = profile.delay + profile.fadeIn + profile.hold + profile.fadeOut
        local remaining = cycleEnd - state.cycleElapsed
        if not profile.repeatPlayback and dt >= remaining then
            state.elapsed = state.elapsed + math.max(0, remaining)
            state.cycleElapsed = cycleEnd
            return Envelope.finish(handle, backend, logger, "completed", false)
        end
        state.elapsed = state.elapsed + dt
        state.cycleElapsed = state.cycleElapsed + dt
        if state.cycleElapsed >= cycleEnd then
            state.cycleElapsed = state.cycleElapsed % cycleEnd
            if profile.delay > 0 and state.cycleElapsed < profile.delay then
                stopEmitters(state.emitters, CS.UnityEngine.ParticleSystemStopBehavior.StopEmitting)
                state.emittersStarted = false
            end
        end
        applyPhase(handle)
        return true
    end)
    if not ok then
        return Envelope.finish(handle, backend, logger, "failed", true, "effect-runtime-error:" .. tostring(result))
    end
    return result, reason
end

function Envelope.stop(handle, backend, logger, options)
    local fadeOut = options.fadeOut == nil and 0 or options.fadeOut
    local immediate = options.immediate == true
    if not Utils.withinRange(fadeOut, 600) then
        return false, Utils.Reason.InvalidOptions
    end
    local target = handle.target
    local state = handle.envelope
    if state ~= nil then
        if state.playing then
            if fadeOut > 0 and Utils.isObjectAlive(target) and Utils.isActiveInHierarchy(target) and state.emittersStarted and state.currentFactor > 0 then
                state.stoppingFade = true
                state.stopStartFactor = state.currentFactor
                state.stopElapsed = 0
                state.stopFadeOut = fadeOut
                state.stopImmediate = immediate
                state.phase = "fade_out"
                return true
            end
            return Envelope.finish(handle, backend, logger, "cancelled", immediate)
        end
        if immediate then
            if backend.sweep ~= nil then
                pcall(backend.sweep)
            end
            return pcall(backend.stop, target, true)
        end
        return true
    end
    if backend.sweep ~= nil then
        pcall(backend.sweep)
    end
    return pcall(backend.stop, target, immediate)
end

function Envelope.getState(handle, backend)
    local target = handle.target
    local alive = target ~= nil and Utils.isObjectAlive(target)
    local active = alive and Utils.isActiveInHierarchy(target)
    local ready = false
    if alive then
        local readyOk, readyValue = pcall(backend.isReady, target)
        ready = readyOk and readyValue == true
    end
    local state = handle.envelope
    local current = {
        phase = state and state.phase or (active and "holding" or "idle"),
        ready = ready,
        active = active,
        error = state and state.error or nil,
        elapsed = state and state.elapsed or 0,
        cycleElapsed = state and state.cycleElapsed or 0,
        emissionRate = 0,
        particleCount = 0,
    }
    if not alive then
        return current
    end
    local systems = nil
    if state ~= nil and state.emitters ~= nil then
        systems = {}
        for _, entry in ipairs(state.emitters) do
            systems[#systems + 1] = entry.system
        end
    else
        local ok, owned = pcall(backend.ownedPlayable, target)
        if ok and owned ~= nil then
            systems = {}
            for _, system in ipairs(owned) do
                local goOk, systemGo = pcall(function()
                    return system.gameObject
                end)
                if goOk and Utils.isActiveWithinRoot(systemGo, target) then
                    systems[#systems + 1] = system
                end
            end
        end
    end
    for _, system in ipairs(systems or {}) do
        if Utils.isObjectAlive(system) then
            pcall(function()
                local emission = system.emission
                if emission ~= nil and emission.enabled ~= false then
                    current.emissionRate = current.emissionRate + Utils.readCurveRate(emission.rateOverTime)
                end
            end)
            pcall(function()
                current.particleCount = current.particleCount + (system.particleCount or 0)
            end)
        end
    end
    return current
end

return Envelope
