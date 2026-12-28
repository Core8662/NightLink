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

function M.tick(dt, connected, peers, puppets, npcs, friendlyFire)
    if not connected then
        M.lastSandy = false
        M.lastCamo = false
        M.incomingHack = nil
        return
    end

    -- Drain automatic scanner quickhack uploads captured by @wrapMethod(ScriptedPuppet) OnStatusEffectApplied
    for _ = 1, 6 do
        local okQ, ev = pcall(function() return NightLinkBridge.PopQuickhackEvent() end)
        if not (okQ and type(ev) == "string" and ev ~= "") then break end
        local bar = string.find(ev, "|", 1, true)
        if bar then
            local targetHash = tonumber(string.sub(ev, 1, bar - 1)) or 0
            local prog = string.sub(ev, bar + 1)
            if targetHash > 0 and prog ~= "" then
                local routed = false
                -- 1. Check mirrored NPCs
                if npcs and npcs.mirrors then
                    for _, m in pairs(npcs.mirrors) do
                        if m.id then
                            local okH, h = pcall(function() return NightLinkBridge.ShortHash(m.id) end)
                            if okH and h == targetHash then
                                M.uploadQuickhack(m.owner, m.netId, prog)
                                routed = true
                                break
                            end
                        end
                    end
                end
                -- 2. Check remote player puppets when Friendly Fire is ON
                if not routed and friendlyFire and puppets and puppets.puppets then
                    for peerId, p in pairs(puppets.puppets) do
                        if p.id then
                            local okH, h = pcall(function() return NightLinkBridge.ShortHash(p.id) end)
                            if okH and h == targetHash then
                                M.uploadQuickhack(peerId, 0, prog)
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    -- Progress active incoming PvP quickhack upload bar; cancel cleanly if attacker disconnects or is downed
    if M.incomingHack then
        local sid = M.incomingHack.senderId
        if sid ~= nil and peers then
            local attacker = peers[sid]
            if not attacker or attacker.downed then
                M.incomingHack = nil
            end
        end
    end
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

    -- M3 PvP Time-Dilation Override: prevent Sandevistan / Kerenzikov / Scanner from freezing remote players
    if friendlyFire and NightLinkBridge and NightLinkBridge.EnforcePvpNoDilation then
        local okD, kind = pcall(function() return NightLinkBridge.EnforcePvpNoDilation(true) end)
        if okD and type(kind) == "string" and kind ~= "" then
            -- Grant deterministic local buff feedback (afterimage VFX + brief stamina boost)
            local pl = Game.GetPlayer()
            if pl then
                pcall(function() GameObjectEffectHelper.StartEffectEvent(pl, CName.new("fx_sandevistan_versus_start")) end)
                pcall(function()
                    Game.GetStatPoolsSystem():RequestChangingStatPoolValue(pl:GetEntityID(), gamedataStatPoolType.Stamina, 25.0, nil, false, true)
                end)
            end
            if kind == "sandevistan" then
                pcall(NightLink_SendEvent, "cw", "sandevistan|1")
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

function M.handleQuickhack(payload, localId, friendlyFire, pushChat, senderName, senderId)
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
            senderId = senderId,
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
