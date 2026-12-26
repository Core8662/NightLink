-- NightLink v1.1.0 - Cyberware & Quickhack event sync (Sandevistan, Optical Camo, Quickhacks).

local M = {}

M.timer = 0
M.INTERVAL = 0.2 -- 5 Hz
M.lastSandy = false
M.lastCamo = false
M.incomingHack = nil -- { program, sender, elapsed, duration }
M.UPLOAD_DURATION = 2.0

M.QUICKHACKS = { "Overheat", "ShortCircuit", "RebootOptics", "Contagion" }

local QH_EFFECTS = {
    Overheat = "BaseStatusEffect.Overheat",
    ShortCircuit = "BaseStatusEffect.EMPOverload",
    RebootOptics = "BaseStatusEffect.Blind",
    Contagion = "BaseStatusEffect.ContagionPoison",
}

function M.tick(dt, connected)
    if not connected then
        M.lastSandy = false
        M.lastCamo = false
        M.incomingHack = nil
        return
    end

    -- Progress active incoming PvP quickhack upload bar before applying effect
    if M.incomingHack then
        M.incomingHack.elapsed = M.incomingHack.elapsed + (dt or 0)
        if M.incomingHack.elapsed >= M.incomingHack.duration then
            local eff = QH_EFFECTS[M.incomingHack.program] or QH_EFFECTS.Overheat
            M.incomingHack = nil
            local player = Game.GetPlayer()
            if player then
                pcall(function() StatusEffectHelper.ApplyStatusEffect(player, TweakDBID.new(eff)) end)
            end
        end
    end

    M.timer = M.timer + (dt or 0)
    if M.timer < M.INTERVAL then return end
    M.timer = 0

    local okS, sandy = pcall(function() return NightLinkBridge.IsSandevistanActive() end)
    sandy = okS and sandy == true
    if sandy ~= M.lastSandy then
        M.lastSandy = sandy
        pcall(NightLink_SendEvent, "cw", "sandevistan|" .. (sandy and "1" or "0"))
    end

    local okC, camo = pcall(function() return NightLinkBridge.IsOpticalCamoActive() end)
    camo = okC and camo == true
    if camo ~= M.lastCamo then
        M.lastCamo = camo
        pcall(NightLink_SendEvent, "cw", "camo|" .. (camo and "1" or "0"))
    end
end

function M.handleCyberware(peerId, payload, puppets)
    local bar = string.find(payload, "|", 1, true)
    if not bar then return end
    local kind = string.sub(payload, 1, bar - 1)
    local on = (string.sub(payload, bar + 1) == "1")
    if not (puppets and peerId) then return end
    local p = puppets.puppets[peerId]
    if not (p and p.id) then return end
    local ent = Game.FindEntityByID(p.id)
    if not ent then return end

    if kind == "sandevistan" and on then
        pcall(function()
            GameObjectEffectHelper.StartEffectEvent(ent, CName.new("fx_sandevistan_versus_start"))
        end)
    elseif kind == "camo" then
        pcall(function()
            GameObjectEffectHelper.StartEffectEvent(ent, CName.new(on and "optical_camo_enter" or "optical_camo_exit"))
        end)
    end
end

function M.uploadQuickhack(ownerId, netId, programName)
    if not (ownerId ~= nil and netId ~= nil and programName and programName ~= "") then return end
    pcall(NightLink_SendEvent, "qh", string.format("%d|%d|%s", ownerId, netId, programName))
end

function M.handleQuickhack(payload, localId, friendlyFire, pushChat, senderName)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local ownerId = tonumber(parts[1]) or -1
    local netId = tonumber(parts[2]) or 0
    local program = parts[3] or "Overheat"
    if ownerId == localId and netId > 0 then
        pcall(function() NightLinkBridge.ApplyQuickhackOnNpc(netId, program) end)
    elseif ownerId == localId and netId == 0 and friendlyFire then
        M.incomingHack = {
            program = program,
            sender = senderName or "Player",
            elapsed = 0.0,
            duration = M.UPLOAD_DURATION,
        }
        pcall(function() Game.GetAudioSystem():Play(CName.new("ui_hacking_start")) end)
        if pushChat then
            pushChat(string.format("! %s is uploading %s (%.1fs)...", senderName or "Player", program, M.UPLOAD_DURATION))
        end
    end
end

function M.reset()
    M.timer = 0
    M.lastSandy = false
    M.lastCamo = false
    M.incomingHack = nil
end

return M
