-- 同一个本地玩家只有一个对话框。皮肤只实现显示和关闭，会话持有输入与镜头。
local U = CS.UnityEngine
local log = require("official.core.logger").create("npc-dialogue")
local Session = {}
local current
local View = require("official.ui.dialogue_view")
local function alive(obj)
    return obj ~= nil and not obj:Equals(nil)
end

local function release(fn)
    local ok, err = pcall(fn)
    if not ok then log:error("释放对话状态失败", err) end
end

local function close(s)
    if current ~= s then return end
    current = nil
    if s.view then
        s.view.onRemoved = nil
        release(s.view.close)
    end
    for i = #s.undo, 1, -1 do release(s.undo[i]) end
    if alive(s.root) then U.Object.Destroy(s.root) end
end

local function hide(s, control)
    local go = control and control.gameObject
    if not alive(go) or not go.activeSelf then return end
    s.undo[#s.undo + 1] = function()
        if alive(go) then go:SetActive(true) end
    end
    go:SetActive(false)
end

local function lockLook(s)
    local input = CS.DouyinInputService
    if input.allowLookInput then
        input.allowLookInput = false
        s.undo[#s.undo + 1] = function() input.allowLookInput = true end
    end

    -- 桌面的 Mouse Look 独立于触控开关，宿主更新角度后会同步派发此事件。
    local camera = CS.DouyinCameraService
    local source = camera.GetCamera()
    if not alive(source) then return end
    local yaw, pitch = camera.GetYaw(), camera.GetPitch()
    local function keepView()
        if current ~= s or not alive(source) or camera.GetCamera() ~= source then return end
        if yaw ~= nil and camera.GetYaw() ~= yaw then camera.SetYaw(yaw) end
        if pitch ~= nil and camera.GetPitch() ~= pitch then camera.SetPitch(pitch) end
    end
    local look = input.onLookInputPerform
    look:AddListener(keepView)
    s.undo[#s.undo + 1] = function() look:RemoveListener(keepView) end
end

local function takeControls(s)
    local actor = s.actor
    local hud, kind = CS.DouyinUIService, CS.UIType
    hide(s, hud.GetJoyStickControl(kind.MoveJoyStick))
    hide(s, hud.GetInteractionButton(kind.Jump))
    hide(s, hud.GetInteractionButton(kind.HoldHands))
    hide(s, hud.GetInteractionButton(kind.StopHoldHands))
    if not actor:IsImmobilize() then
        s.undo[#s.undo + 1] = function()
            if alive(actor.gameObject) then actor:Immobilize(false) end
        end
        actor:Immobilize(true)
    end
    -- 中间位置牵手时 CanHoldHand 也可能为 false。先断开，再读取能力状态。
    if actor:IsHoldHand() then actor:StopHoldHand() end
    if actor:CanHoldHand() then
        s.undo[#s.undo + 1] = function()
            if alive(actor.gameObject) then actor:EnableHoldHand(false) end
        end
        actor:DisableHoldHand(false)
    end

    lockLook(s)
    local camera = CS.DouyinCameraService.GetCamera()
    if alive(camera) then
        local orthographic = camera.orthographic
        local original = orthographic and camera.orthographicSize or camera.fieldOfView
        local zoom = original * 0.8
        s.undo[#s.undo + 1] = function()
            if not alive(camera) then return end
            if orthographic and math.abs(camera.orthographicSize - zoom) < 0.001 then camera.orthographicSize = original end
            if not orthographic and math.abs(camera.fieldOfView - zoom) < 0.001 then camera.fieldOfView = original end
        end
        if orthographic then camera.orthographicSize = zoom else camera.fieldOfView = zoom end
    end
end

local function showLine(s)
    local line = s.lines[s.index]
    local speaker = line.character == "npc" and s.name or s.actor.displayName
    if not speaker or speaker == "" then speaker = "玩家" end
    local index = s.index
    s.view.show(speaker, line.content, function()
        if current ~= s or s.index ~= index or s.inputFrame == U.Time.frameCount then return end
        s.inputFrame = U.Time.frameCount
        if not line.successor then close(s); return end
        s.index = line.successor
        local ok, err = pcall(showLine, s)
        if not ok then close(s); log:error("更新对话框失败", err) end
    end)
end

function Session.isActive()
    return current ~= nil
end

function Session.open(owner, prefab, actor, name, lines)
    if current or not actor or #lines == 0 then return end
    if not alive(prefab) then
        log:warnOnce("missing-skin", "请为可对话 NPC 配置可加载的对话框 WPrefab")
        return
    end
    local s = {owner = owner, actor = actor, name = name, lines = lines, index = 1,
        deadline = U.Time.realtimeSinceStartup + 5, undo = {}}
    current = s
    local ok, err = pcall(function()
        s.root = U.Object.Instantiate(prefab)
        s.root:SetActive(true)
    end)
    if not ok then close(s); log:error("创建对话框失败", err) end
end

function Session.update(owner)
    local s = current
    if not s or s.owner ~= owner then return end
    if not alive(s.root) or not alive(s.actor.gameObject) then close(s); return end
    if s.view then return end
    local view = View.find(s.root)
    if view then
        s.view = view
        view.onRemoved = function() close(s) end
        local ok, err = pcall(function()
            showLine(s)
            if current == s then takeControls(s) end
        end)
        if not ok then close(s); log:error("打开对话失败", err) end
        return
    end
    if U.Time.realtimeSinceStartup >= s.deadline then
        close(s)
        log:warnOnce("unbound-skin", "对话框未绑定显示控件或未能完成初始化")
    end
end

function Session.close(owner)
    if current and current.owner == owner then close(current) end
end

return Session
