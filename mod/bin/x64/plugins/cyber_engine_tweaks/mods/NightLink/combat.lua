-- NightLink v0.2 - Weapon fire sync, configurable friendly fire, and Downed/Revive co-op loop.

local M = {}

M.friendlyFire = false
M.downed = false
M.lastAmmo = -1
M.lastStamina = 100.0
M.lastGrenades = -1
M.lastWeaponRec = ""
M.shotTimer = 0
M.REVIVE_RANGE = 4.0
M.BASE_SHOT_DAMAGE = 12.0
M.BASE_MELEE_DAMAGE = 18.0

local function getAmmoInMag(player)
    local ok, ammo = pcall(function()
        local ts = Game.GetTransactionSystem()
        if not ts then return -1 end
        local obj = ts:GetItemInSlot(player, TweakDBID.new("AttachmentSlots.WeaponRight"))
        if not obj then return -1 end
        return WeaponObject.GetMagazineAmmoCount(obj)
    end)
    return (ok and tonumber(ammo)) or -1
end

-- Simple crosshair cone check against remote puppets within 80 m.
local function findAimedPeer(player, peers)
    local okCam, cam = pcall(function() return Game.GetCameraSystem():GetActiveCameraForward() end)
    local okPos, pPos = pcall(function() return player:GetWorldPosition() end)
    if not (okCam and cam and okPos and pPos) then return -1 end

    local bestPeer = -1
    local bestDot = 0.992 -- ~7 degree cone
    for pid, p in pairs(peers) do
        if p.hasState then
            local dx = p.x - pPos.x
            local dy = p.y - pPos.y
            local dz = (p.z + 1.1) - (pPos.z + 1.5)
            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            if dist > 0.5 and dist <= 80.0 then
                local dot = (dx * cam.x + dy * cam.y + dz * cam.z) / dist
                if dot > bestDot then
                    bestDot = dot
                    bestPeer = pid
                end
            end
        end
    end
    return bestPeer
end

local function findAimedNpc(player, npcMirrors)
    if not npcMirrors then return nil, nil end
    local okCam, cam = pcall(function() return Game.GetCameraSystem():GetActiveCameraForward() end)
    local okPos, pPos = pcall(function() return player:GetWorldPosition() end)
    if not (okCam and cam and okPos and pPos) then return nil, nil end

    local bestOwner, bestNetId = nil, nil
    local bestDot = 0.992
    for _, m in pairs(npcMirrors) do
        local dx = m.x - pPos.x
        local dy = m.y - pPos.y
        local dz = (m.z + 1.1) - (pPos.z + 1.5)
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dist > 0.5 and dist <= 80.0 then
            local dot = (dx * cam.x + dy * cam.y + dz * cam.z) / dist
            if dot > bestDot then
                bestDot = dot
                bestOwner, bestNetId = m.owner, m.netId
            end
        end
    end
    return bestOwner, bestNetId
end

function M.tick(dt, connected, currentWeapon, peers, onDownedChanged, npcMirrors)
    if not connected then
        M.lastAmmo = -1
        M.lastWeaponRec = ""
        if M.downed then
            M.downed = false
            if onDownedChanged then onDownedChanged(false) end
        end
        return
    end

    local player = Game.GetPlayer()
    if not player then return end

    -- 1. Monitor Downed state based on local HP %
    local okHp, hp = pcall(function()
        return Game.GetStatPoolsSystem():GetStatPoolValue(player:GetEntityID(), gamedataStatPoolType.Health, true)
    end)
    hp = (okHp and tonumber(hp)) or 100.0
    if not M.downed and hp <= 2.0 then
        M.downed = true
        pcall(function() NightLinkBridge.HealToPct(2.0) end)
        pcall(NightLink_SendEvent, "downed", "1")
        if onDownedChanged then onDownedChanged(true) end
    elseif M.downed and hp > 10.0 then
        M.downed = false
        if onDownedChanged then onDownedChanged(false) end
    elseif M.downed and hp < 2.0 then
        pcall(function() NightLinkBridge.HealToPct(2.0) end)
    end

    -- 2. Detect shots fired by magazine ammo drop
    if currentWeapon ~= M.lastWeaponRec then
        M.lastWeaponRec = currentWeapon
        M.lastAmmo = getAmmoInMag(player)
        return
    end

    M.shotTimer = M.shotTimer + (dt or 0)
    if M.shotTimer < 0.05 then return end
    M.shotTimer = 0

    local ammo = getAmmoInMag(player)
    if M.lastAmmo >= 0 and ammo >= 0 and ammo < M.lastAmmo then
        local hitPeer = findAimedPeer(player, peers)
        local payload = string.format("%s|%d|%.1f", currentWeapon ~= "" and currentWeapon or "none", hitPeer, M.BASE_SHOT_DAMAGE)
        pcall(NightLink_SendEvent, "shot", payload)
        if hitPeer < 0 and npcMirrors then
            local npcOwner, npcNetId = findAimedNpc(player, npcMirrors)
            if npcOwner ~= nil and npcNetId ~= nil then
                pcall(NightLink_SendEvent, "npc_hit", string.format("%d|%d|%.1f", npcOwner, npcNetId, M.BASE_SHOT_DAMAGE))
            end
        end
    end
    M.lastAmmo = ammo

    -- 3. Melee swing detection (stamina drop while holding melee/knife)
    local okSt, stam = pcall(function() return NightLinkBridge.GetLocalStaminaPct() end)
    if okSt and tonumber(stam) then
        local s = tonumber(stam)
        local isMelee = false
        if currentWeapon ~= "none" then
            local lw = string.lower(currentWeapon)
            for _, kw in ipairs({ "katana", "knife", "machete", "baton", "crowbar", "hammer", "chainsword", "kukri", "bat" }) do
                if string.find(lw, kw, 1, true) then isMelee = true; break end
            end
        end
        if M.lastStamina - s >= 6.0 and isMelee then
            local hitPeer = findAimedPeer(player, peers)
            pcall(NightLink_SendEvent, "melee", string.format("%s|%d|%.1f", currentWeapon, hitPeer, M.BASE_MELEE_DAMAGE))
            if hitPeer < 0 and npcMirrors then
                local npcOwner, npcNetId = findAimedNpc(player, npcMirrors)
                if npcOwner ~= nil and npcNetId ~= nil then
                    pcall(NightLink_SendEvent, "npc_hit", string.format("%d|%d|%.1f", npcOwner, npcNetId, M.BASE_MELEE_DAMAGE))
                end
            end
        end
        M.lastStamina = s
    end

    -- 4. Grenade throw detection (gadget count drop)
    local okGr, gr = pcall(function() return NightLinkBridge.GetGrenadeCount() end)
    if okGr and tonumber(gr) then
        local g = tonumber(gr)
        if M.lastGrenades > 0 and g < M.lastGrenades then
            local pos = player:GetWorldPosition()
            local fwd = player:GetWorldForward()
            pcall(NightLink_SendEvent, "grenade", string.format("%.1f|%.1f|%.1f|frag", pos.x + fwd.x * 8.0, pos.y + fwd.y * 8.0, pos.z + 0.3))
        end
        M.lastGrenades = g
    end
end

local function applyNonLethalPvpDamage(dmg)
    local player = Game.GetPlayer()
    if not player or not dmg or dmg <= 0 then return end
    local pools = Game.GetStatPoolsSystem()
    local eid = player:GetEntityID()
    local okHp, hp = pcall(function()
        return pools:GetStatPoolValue(eid, gamedataStatPoolType.Health, true)
    end)
    local cur = (okHp and tonumber(hp)) or 100.0
    local maxDmg = math.max(0.0, cur - 2.0)
    local clamped = math.min(dmg, maxDmg)
    if clamped > 0.0 then
        -- 6th arg `true` = percentage of max HP (not flat HP points)
        pcall(function()
            pools:RequestChangingStatPoolValue(eid, gamedataStatPoolType.Health, -clamped, nil, false, true)
        end)
        pcall(function()
            GameObjectEffectHelper.StartEffectEvent(player, CName.new("fx_damage_high"))
        end)
    end
    if cur - clamped <= 2.05 and not M.downed then
        M.downed = true
        pcall(function()
            pools:RequestSettingStatPoolValue(eid, gamedataStatPoolType.Health, 2.0, nil, true)
        end)
        pcall(NightLink_SendEvent, "downed", "1")
    end
end

function M.handleMelee(shooterId, payload, localId, puppets)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local hitPeer = tonumber(parts[2]) or -1
    local dmg = tonumber(parts[3]) or M.BASE_MELEE_DAMAGE
    if puppets and hitPeer >= 0 and hitPeer ~= localId then
        local hp = puppets.puppets[hitPeer]
        if hp and hp.id then
            local ent = Game.FindEntityByID(hp.id)
            if ent then pcall(function() NightLinkBridge.PlayHitReaction(ent) end) end
        end
    end
    if M.friendlyFire and hitPeer == localId and dmg > 0 then
        applyNonLethalPvpDamage(dmg)
    end
end

function M.handleGrenade(payload, pushChat, senderName)
    if pushChat then
        pushChat(string.format("* %s threw a grenade!", senderName or "Player"))
    end
    local player = Game.GetPlayer()
    if player then
        pcall(function() GameObjectEffectHelper.StartEffectEvent(player, CName.new("explosion_frag")) end)
    end
end

function M.handleNpcHit(payload, localId)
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
    local dmg = tonumber(parts[3]) or M.BASE_SHOT_DAMAGE
    if ownerId == localId and netId > 0 and dmg > 0 then
        pcall(function() NightLinkBridge.ApplyNpcDamageByHash(netId, dmg) end)
    end
end

function M.handleShot(shooterId, payload, localId, puppets)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then
            table.insert(parts, string.sub(payload, start))
            break
        end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local hitPeer = tonumber(parts[2]) or -1
    local dmg = tonumber(parts[3]) or M.BASE_SHOT_DAMAGE

    -- Visual cue on shooter's equipped weapon entity (fallback to puppet entity)
    if puppets and shooterId then
        if puppets.pulseShot then puppets.pulseShot(shooterId) end
        local sp = puppets.puppets[shooterId]
        if sp and sp.id then
            local ent = Game.FindEntityByID(sp.id)
            if ent then
                pcall(function()
                    local target = ent
                    local ts = Game.GetTransactionSystem()
                    if ts then
                        local wpn = ts:GetItemInSlot(ent, TweakDBID.new("AttachmentSlots.WeaponRight"))
                        if wpn then target = wpn end
                    end
                    GameObjectEffectHelper.StartEffectEvent(target, CName.new("muzzle_flash"))
                end)
            end
        end
    end

    -- Visual hit reaction on hit puppet
    if puppets and hitPeer >= 0 and hitPeer ~= localId then
        if puppets.pulseHit then
            puppets.pulseHit(hitPeer)
        else
            local hp = puppets.puppets[hitPeer]
            if hp and hp.id then
                local ent = Game.FindEntityByID(hp.id)
                if ent then
                    pcall(function() NightLinkBridge.PlayHitReaction(ent) end)
                end
            end
        end
    end

    -- Friendly fire / PvP damage on local player (clamped at 2% to enter Downed cleanly)
    if M.friendlyFire and hitPeer == localId and dmg > 0 then
        applyNonLethalPvpDamage(dmg)
    end
end

function M.handleRevive(targetPeerId, localId)
    if targetPeerId == localId and M.downed then
        M.downed = false
        local player = Game.GetPlayer()
        if player then
            local eid = player:GetEntityID()
            pcall(function()
                Game.GetStatPoolsSystem():RequestSettingStatPoolValue(eid, gamedataStatPoolType.Health, 50.0, nil, true)
            end)
            pcall(function()
                StatusEffectHelper.RemoveStatusEffect(player, TweakDBID.new("BaseStatusEffect.Overheat"))
            end)
        end
        return true
    end
    return false
end

function M.findNearestDowned(peers)
    local player = Game.GetPlayer()
    if not player then return nil, nil end
    local okP, pos = pcall(function() return player:GetWorldPosition() end)
    if not (okP and pos) then return nil, nil end

    for pid, p in pairs(peers) do
        if p.downed and p.hasState then
            local dx = p.x - pos.x
            local dy = p.y - pos.y
            local dz = p.z - pos.z
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d <= M.REVIVE_RANGE then
                return pid, p
            end
        end
    end
    return nil, nil
end

function M.giveUp()
    if not M.downed then return end
    M.downed = false
    local player = Game.GetPlayer()
    if player then
        pcall(function()
            Game.GetStatPoolsSystem():RequestChangingStatPoolValue(player:GetEntityID(), gamedataStatPoolType.Health, -100.0, nil, false, true)
        end)
    end
    pcall(NightLink_SendEvent, "downed", "0")
end

return M
