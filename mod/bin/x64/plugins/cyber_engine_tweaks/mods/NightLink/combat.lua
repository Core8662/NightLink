-- NightLink v1.2.0 - Weapon fire sync, headshot detection, PvP scoreboard, and Downed/Revive co-op loop.

local M = {}

M.friendlyFire = false
M.downed = false
M.showScoreboard = false
M.lastAmmo = -1
M.lastStamina = 100.0
M.lastGrenades = -1
M.lastWeaponRec = ""
M.shotTimer = 0
M.REVIVE_RANGE = 4.0
M.BASE_SHOT_DAMAGE = 12.0
M.BASE_MELEE_DAMAGE = 18.0
M.HEADSHOT_MULT = 1.6
M.lastAttackerId = -1
M.lastAttackerWeapon = ""
M.lastAttackerHeadshot = false
M.stats = {} -- [key] = { name, downs, revives, damage }

local function ensureStat(key, name)
    local k = tostring(key)
    if not M.stats[k] then
        M.stats[k] = { name = name or ("Player " .. k), downs = 0, revives = 0, damage = 0.0 }
    elseif name and name ~= "" then
        M.stats[k].name = name
    end
    return M.stats[k]
end

function M.recordDamage(key, name, dmg)
    local s = ensureStat(key, name)
    s.damage = s.damage + (tonumber(dmg) or 0)
end

function M.recordDown(key, name)
    local s = ensureStat(key, name)
    s.downs = s.downs + 1
end

function M.recordRevive(key, name)
    local s = ensureStat(key, name)
    s.revives = s.revives + 1
end

function M.resetStats()
    M.stats = {}
end

function M.shortWeaponName(rec)
    if not rec or rec == "" or rec == "none" then return "Weapon" end
    local s = tostring(rec):gsub("^Items%.", ""):gsub("^Preset_", ""):gsub("_Default$", "")
    local under = string.find(s, "_", 1, true)
    if under and under > 2 then s = string.sub(s, 1, under - 1) end
    return s
end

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

-- Crosshair hit check against remote puppets within 80 m:
-- 1) Direct TargetingSystem:GetLookAtObject match against puppet entity ID (100% accurate at any distance)
-- 2) Camera ray-to-capsule check using GetActiveCameraWorldPosition() (0.45m body / 0.24m head).
local function findAimedPeer(player, peers, puppets)
    local okCam, cam = pcall(function() return Game.GetCameraSystem():GetActiveCameraForward() end)
    local okEye, eye = pcall(function() return Game.GetCameraSystem():GetActiveCameraWorldPosition() end)
    if not (okEye and eye) then
        local okPos, pPos = pcall(function() return player:GetWorldPosition() end)
        if okPos and pPos then
            eye = Vector4.new(pPos.x, pPos.y, pPos.z + 1.6, 1.0)
        end
    end
    if not (okCam and cam and eye) then return -1, false end

    -- Tier 1: direct crosshair entity check on spawned puppets
    if puppets and puppets.puppets then
        local okLook, lookObj = pcall(function()
            return Game.GetTargetingSystem():GetLookAtObject(player, false, false)
        end)
        if okLook and lookObj then
            local okH, lookHash = pcall(function() return tostring(lookObj:GetEntityID().hash) end)
            if okH and lookHash then
                for pid, pp in pairs(puppets.puppets) do
                    if pp and pp.id and pp.id.hash and tostring(pp.id.hash) == lookHash then
                        local p = peers and peers[pid]
                        local isHs = false
                        if p and p.hasState then
                            local hx, hy, hz = p.x - eye.x, p.y - eye.y, (p.z + 1.58) - eye.z
                            local proj = hx * cam.x + hy * cam.y + hz * cam.z
                            if proj > 0.3 then
                                local px, py, pz = hx - cam.x * proj, hy - cam.y * proj, hz - cam.z * proj
                                if (px * px + py * py + pz * pz) <= (0.24 * 0.24) then isHs = true end
                            end
                        end
                        return pid, isHs
                    end
                end
            end
        end
    end

    -- Tier 2: camera ray-to-capsule fallback
    local bestPeer = -1
    local bestDist2 = 0.45 * 0.45
    local bestHeadshot = false
    for pid, p in pairs(peers) do
        if p.hasState then
            -- Head sphere at p.z + 1.58 (radius 0.24m)
            local hx, hy, hz = p.x - eye.x, p.y - eye.y, (p.z + 1.58) - eye.z
            local hproj = hx * cam.x + hy * cam.y + hz * cam.z
            if hproj > 0.4 and hproj <= 80.0 then
                local rx, ry, rz = hx - cam.x * hproj, hy - cam.y * hproj, hz - cam.z * hproj
                local d2 = rx * rx + ry * ry + rz * rz
                if d2 <= (0.24 * 0.24) and d2 < bestDist2 then
                    bestDist2 = d2
                    bestPeer = pid
                    bestHeadshot = true
                end
            end
            -- Body center at p.z + 1.05 (radius 0.45m)
            local bx, by, bz = p.x - eye.x, p.y - eye.y, (p.z + 1.05) - eye.z
            local bproj = bx * cam.x + by * cam.y + bz * cam.z
            if bproj > 0.4 and bproj <= 80.0 then
                local rx, ry, rz = bx - cam.x * bproj, by - cam.y * bproj, bz - cam.z * bproj
                local d2 = rx * rx + ry * ry + rz * rz
                if d2 <= (0.45 * 0.45) and d2 < bestDist2 then
                    bestDist2 = d2
                    bestPeer = pid
                    bestHeadshot = false
                end
            end
        end
    end
    return bestPeer, bestHeadshot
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

function M.tick(dt, connected, currentWeapon, peers, onDownedChanged, npcMirrors, hud, localId, localName, puppets)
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
        local downPayload = string.format("1|%d|%s|%d", M.lastAttackerId or -1, M.lastAttackerWeapon or "", M.lastAttackerHeadshot and 1 or 0)
        pcall(NightLink_SendEvent, "downed", downPayload)
        if onDownedChanged then onDownedChanged(true) end
    elseif M.downed and hp > 10.0 then
        M.downed = false
        if onDownedChanged then onDownedChanged(false) end
    elseif M.downed and hp < 2.0 then
        pcall(function() NightLinkBridge.HealToPct(2.0) end)
    end

    -- 2. M3 Engine-native hit claim drain (DamagePipelineFinalized hook -> NightLinkHitQueue)
    local drainedEngineHit = false
    if NightLinkBridge and NightLinkBridge.PopHitEvent then
        for _ = 1, 8 do
            local okH, raw = pcall(function() return NightLinkBridge.PopHitEvent() end)
            if not (okH and type(raw) == "string" and raw ~= "") then break end
            drainedEngineHit = true
            local parts = {}
            local s = 1
            while true do
                local idx = string.find(raw, "|", s, true)
                if not idx then table.insert(parts, string.sub(raw, s)); break end
                table.insert(parts, string.sub(raw, s, idx - 1))
                s = idx + 1
            end
            local tHash = tonumber(parts[1]) or 0
            local dmg = tonumber(parts[2]) or M.BASE_SHOT_DAMAGE
            local isHead = (parts[3] == "1")
            local hx = tonumber(parts[4]) or 0.0
            local hy = tonumber(parts[5]) or 0.0
            local hz = tonumber(parts[6]) or 0.0
            local wRec = parts[7] or currentWeapon or "none"
            local tsMs = 0
            if type(NightLink_GetClockMs) == "function" then
                local okT, tv = pcall(NightLink_GetClockMs)
                if okT and tonumber(tv) then tsMs = math.floor(tonumber(tv)) end
            end

            local matched = false
            -- Check remote player puppets first
            if puppets and puppets.puppets and tHash > 0 then
                for pid, pp in pairs(puppets.puppets) do
                    if pp and pp.id then
                        local okPH, ph = pcall(function() return NightLinkBridge.ShortHash(pp.id) end)
                        if okPH and ph == tHash then
                            matched = true
                            local claim = string.format("%d|%.1f|%d|%d|%.2f|%.2f|%.2f|%s",
                                pid, dmg, isHead and 1 or 0, tsMs, hx, hy, hz, wRec)
                            pcall(NightLink_SendEvent, "hit", claim)
                            if M.friendlyFire then
                                if hud and hud.triggerHitmarker then hud.triggerHitmarker(dmg, isHead) end
                                M.recordDamage(localId or 0, localName or "You", dmg)
                            end
                            break
                        end
                    end
                end
            end
            -- Check mirrored NPCs
            if not matched and npcMirrors and tHash > 0 then
                for _, m in pairs(npcMirrors) do
                    if m.id then
                        local okNH, nh = pcall(function() return NightLinkBridge.ShortHash(m.id) end)
                        if okNH and nh == tHash then
                            pcall(NightLink_SendEvent, "npc_hit", string.format("%d|%d|%.1f", m.owner, m.netId, dmg))
                            if hud and hud.triggerHitmarker then hud.triggerHitmarker(dmg, isHead) end
                            break
                        end
                    end
                end
            end
        end
    end

    -- 3. Detect shots fired by magazine ammo drop (visual muzzle flash / recoil; fallback hit if DamageSystem quiet)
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
        -- Emit visual shot cue (hitPeer = -1 when engine DamagePipelineFinalized already claimed exact hit)
        local payload = string.format("%s|-1|0.0|0", currentWeapon ~= "" and currentWeapon or "none")
        pcall(NightLink_SendEvent, "shot", payload)
        if not drainedEngineHit and npcMirrors then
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
            local hitPeer, isHeadshot = findAimedPeer(player, peers, puppets)
            local mdmg = isHeadshot and (M.BASE_MELEE_DAMAGE * M.HEADSHOT_MULT) or M.BASE_MELEE_DAMAGE
            pcall(NightLink_SendEvent, "melee", string.format("%s|%d|%.1f|%d", currentWeapon, hitPeer, mdmg, isHeadshot and 1 or 0))
            if hitPeer >= 0 and M.friendlyFire then
                if hud and hud.triggerHitmarker then hud.triggerHitmarker(mdmg, isHeadshot) end
                M.recordDamage(localId or 0, localName or "You", mdmg)
            elseif hitPeer < 0 and npcMirrors then
                local npcOwner, npcNetId = findAimedNpc(player, npcMirrors)
                if npcOwner ~= nil and npcNetId ~= nil then
                    pcall(NightLink_SendEvent, "npc_hit", string.format("%d|%d|%.1f", npcOwner, npcNetId, M.BASE_MELEE_DAMAGE))
                    if hud and hud.triggerHitmarker then hud.triggerHitmarker(M.BASE_MELEE_DAMAGE, false) end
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

local function applyNonLethalPvpDamage(dmg, shooterId, weaponRec, isHeadshot)
    local player = Game.GetPlayer()
    if not player or not dmg or dmg <= 0 then return end
    M.lastAttackerId = shooterId or -1
    M.lastAttackerWeapon = weaponRec or ""
    M.lastAttackerHeadshot = (isHeadshot == true)
    local pools = Game.GetStatPoolsSystem()
    local eid = player:GetEntityID()
    local okHp, hp = pcall(function()
        return pools:GetStatPoolValue(eid, gamedataStatPoolType.Health, true)
    end)
    local cur = (okHp and tonumber(hp)) or 100.0
    local targetHp = math.max(2.0, cur - dmg)
    if targetHp < cur then
        pcall(function()
            pools:RequestSettingStatPoolValue(eid, gamedataStatPoolType.Health, targetHp, nil, true)
        end)
        pcall(function()
            GameObjectEffectHelper.StartEffectEvent(player, CName.new("fx_damage_high"))
        end)
    end
    if targetHp <= 2.05 and not M.downed then
        M.downed = true
        pcall(function()
            pools:RequestSettingStatPoolValue(eid, gamedataStatPoolType.Health, 2.0, nil, true)
        end)
        local downPayload = string.format("1|%d|%s|%d", M.lastAttackerId or -1, M.lastAttackerWeapon or "", M.lastAttackerHeadshot and 1 or 0)
        pcall(NightLink_SendEvent, "downed", downPayload)
    end
end

function M.handleMelee(shooterId, payload, localId, puppets, shooterName)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local weaponRec = parts[1] or ""
    local hitPeer = tonumber(parts[2]) or -1
    local dmg = tonumber(parts[3]) or M.BASE_MELEE_DAMAGE
    local isHeadshot = (parts[4] == "1")
    if hitPeer >= 0 and shooterId ~= nil and dmg > 0 then
        M.recordDamage(shooterId, shooterName, dmg)
    end
    if puppets and hitPeer >= 0 and hitPeer ~= localId then
        local hp = puppets.puppets[hitPeer]
        if hp and hp.id then
            local ent = Game.FindEntityByID(hp.id)
            if ent then pcall(function() NightLinkBridge.PlayHitReaction(ent) end) end
        end
    end
    if M.friendlyFire and hitPeer == localId and dmg > 0 then
        applyNonLethalPvpDamage(dmg, shooterId, weaponRec, isHeadshot)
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

function M.handleShot(shooterId, payload, localId, puppets, shooterName)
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
    local weaponRec = parts[1] or ""
    local hitPeer = tonumber(parts[2]) or -1
    local dmg = tonumber(parts[3]) or M.BASE_SHOT_DAMAGE
    local isHeadshot = (parts[4] == "1")
    if hitPeer >= 0 and shooterId ~= nil and dmg > 0 then
        M.recordDamage(shooterId, shooterName, dmg)
    end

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
        applyNonLethalPvpDamage(dmg, shooterId, weaponRec, isHeadshot)
    end
end

-- M3 Engine-native timestamped hit claim handler with 200 ms capsule rewind validation
function M.handleHit(shooterId, payload, localId, puppets, shooterName, pingMs)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local targetPeer = tonumber(parts[1]) or -1
    local dmg = tonumber(parts[2]) or M.BASE_SHOT_DAMAGE
    local isHeadshot = (parts[3] == "1")
    local hx = tonumber(parts[5]) or 0.0
    local hy = tonumber(parts[6]) or 0.0
    local hz = tonumber(parts[7]) or 0.0
    local weaponRec = parts[8] or "none"

    if targetPeer < 0 or dmg <= 0 then return end

    -- Validate claim against 200 ms capsule rewind buffer when host has position history
    if targetPeer ~= localId and type(NightLink_ValidateHit) == "function" then
        local rewindMs = math.min(200, math.max(0, math.floor((tonumber(pingMs) or 60) * 0.5 + 30)))
        local okV, valid = pcall(NightLink_ValidateHit, targetPeer, rewindMs, hx, hy, hz, 1.15)
        if okV and valid == false then
            return -- rejected stale/impossible hit claim
        end
    end

    if shooterId ~= nil then
        M.recordDamage(shooterId, shooterName, dmg)
    end
    if puppets and targetPeer ~= localId then
        if puppets.pulseHit then puppets.pulseHit(targetPeer) end
    end
    if M.friendlyFire and targetPeer == localId then
        applyNonLethalPvpDamage(dmg, shooterId, weaponRec, isHeadshot)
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
