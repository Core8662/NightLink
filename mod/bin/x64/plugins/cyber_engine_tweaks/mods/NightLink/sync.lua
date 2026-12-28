-- NightLink v1.4.0 - Peer state registry, vehicles, combat, appearance, scene tiers, save fingerprints, and reliable event handler.

local M = {}

M.peers = {}   -- [peerId] = { id, name, x, y, z, yaw, pitch, vx, vy, vz, flags, hp, weapon, inVehicle, downed, hasState }
M.chat = {}
M.MAX_CHAT = 40

local function pushChat(line)
    table.insert(M.chat, line)
    while #M.chat > M.MAX_CHAT do
        table.remove(M.chat, 1)
    end
end

function M.addChatLocal(senderName, msg)
    if not msg or msg == "" then return end
    pushChat(string.format("[%s] %s", senderName or "You", msg))
end

function M.reset()
    M.peers = {}
end

function M.clearChat()
    M.chat = {}
end

local function splitPipe(line)
    local out = {}
    local start = 1
    while true do
        local idx = string.find(line, "|", start, true)
        if not idx then
            table.insert(out, string.sub(line, start))
            break
        end
        table.insert(out, string.sub(line, start, idx - 1))
        start = idx + 1
    end
    return out
end

local function hasBit(flags, mask)
    return (math.floor((flags or 0) / mask) % 2) == 1
end

function M.handleLine(line, ctx, now)
    if not line or line == "" then return end
    local parts = splitPipe(line)
    local kind = parts[1]
    local puppets = ctx and ctx.puppets or nil
    local vehicles = ctx and ctx.vehicles or nil
    local npcs = ctx and ctx.npcs or nil
    local quests = ctx and ctx.quests or nil
    local world = ctx and ctx.world or nil
    local scenes = ctx and ctx.scenes or nil
    local appearance = ctx and ctx.appearance or nil
    local cyberware = ctx and ctx.cyberware or nil
    local combat = ctx and ctx.combat or nil
    local hud = ctx and ctx.hud or nil
    local localId = ctx and ctx.localId or 0
    local localName = ctx and ctx.localName or "You"
    local peerCount = ctx and ctx.peerCount or 0
    local pingMs = ctx and ctx.pingMs or 0

    if kind == "J" then
        local pid = tonumber(parts[2])
        local name = parts[3] or ("Player " .. tostring(pid))
        if pid then
            M.peers[pid] = {
                id = pid, name = name,
                x = 0, y = 0, z = 0, yaw = 0, pitch = 0,
                vx = 0, vy = 0, vz = 0, flags = 0, hp = 100,
                weapon = "none", inVehicle = false, downed = false, hasState = false,
            }
            pushChat(string.format("* %s joined (id %d)", name, pid))
            if appearance then appearance.broadcastNow() end
            if quests and quests.broadcastFingerprint then quests.broadcastFingerprint() end
        end
    elseif kind == "L" then
        local pid = tonumber(parts[2])
        local reason = parts[3] or "left"
        if pid then
            local name = (M.peers[pid] and M.peers[pid].name) or ("Player " .. tostring(pid))
            M.peers[pid] = nil
            if puppets then puppets.despawn(pid) end
            if vehicles then vehicles.despawn(pid) end
            pushChat(string.format("* %s disconnected (%s)", name, reason))
        end
    elseif kind == "S" then
        local pid = tonumber(parts[2])
        if not pid then return end
        local p = M.peers[pid]
        if not p then
            p = { id = pid, name = "Player " .. pid, weapon = "none" }
            M.peers[pid] = p
        end
        p.x = tonumber(parts[3]) or p.x or 0
        p.y = tonumber(parts[4]) or p.y or 0
        p.z = tonumber(parts[5]) or p.z or 0
        p.yaw = tonumber(parts[6]) or p.yaw or 0
        p.pitch = tonumber(parts[7]) or p.pitch or 0
        p.vx = tonumber(parts[8]) or 0
        p.vy = tonumber(parts[9]) or 0
        p.vz = tonumber(parts[10]) or 0
        p.flags = tonumber(parts[11]) or 0
        p.hp = tonumber(parts[12]) or 100
        p.inVehicle = hasBit(p.flags, 2)
        p.downed = hasBit(p.flags, 32)
        p.hasState = true
        if puppets then
            puppets.setState(pid, p.x, p.y, p.z, p.yaw, p.vx, p.vy, p.vz, p.flags, now, p.pitch)
        end
    elseif kind == "V" then
        local pid = tonumber(parts[2])
        if not (pid and vehicles) then return end
        local rec = parts[3] or ""
        local x, y, z = tonumber(parts[4]) or 0, tonumber(parts[5]) or 0, tonumber(parts[6]) or 0
        local rx, ry, rz, rw = tonumber(parts[7]) or 0, tonumber(parts[8]) or 0, tonumber(parts[9]) or 0, tonumber(parts[10]) or 1
        local vx, vy, vz = tonumber(parts[11]) or 0, tonumber(parts[12]) or 0, tonumber(parts[13]) or 0
        local flags = tonumber(parts[14]) or 0
        vehicles.handleState(pid, rec, x, y, z, rx, ry, rz, rw, vx, vy, vz, flags, now)
        if M.peers[pid] then
            M.peers[pid].inVehicle = (math.floor(flags) % 2) == 1
        end
    elseif kind == "N" then
        if not npcs then return end
        local ownerId = tonumber(parts[2]) or 0
        local netId = tonumber(parts[3]) or 0
        local rec = parts[4] or ""
        local x = tonumber(parts[5]) or 0
        local y = tonumber(parts[6]) or 0
        local z = tonumber(parts[7]) or 0
        local yaw = tonumber(parts[8]) or 0
        local hpPct = tonumber(parts[9]) or 100
        local flags = tonumber(parts[10]) or 0
        npcs.handleNpcLine(ownerId, netId, rec, x, y, z, yaw, hpPct, flags, now)
    elseif kind == "E" then
        local pid = tonumber(parts[2])
        local evKind = parts[3]
        local payload = (#parts >= 4) and table.concat(parts, "|", 4) or ""
        local name = (pid and M.peers[pid] and M.peers[pid].name) or ("Player " .. tostring(pid))

        if evKind == "chat" then
            pushChat(string.format("[%s] %s", name, payload))
        elseif evKind == "weapon" then
            local bar = string.find(payload, "|", 1, true)
            local rightRec = bar and string.sub(payload, 1, bar - 1) or payload
            local leftRec = bar and string.sub(payload, bar + 1) or "none"
            if rightRec == "" then rightRec = "none" end
            if leftRec == "" then leftRec = "none" end
            if pid and M.peers[pid] then
                M.peers[pid].weapon = rightRec
            end
            if puppets and pid then
                if puppets.setWeapons then
                    puppets.setWeapons(pid, rightRec, leftRec)
                else
                    puppets.setWeapon(pid, rightRec)
                end
            end
        elseif evKind == "hit" then
            if combat and combat.handleHit then
                combat.handleHit(pid, payload, localId, puppets, name, pingMs)
            end
        elseif evKind == "scene_tier" then
            if scenes and scenes.handleSceneTier then
                scenes.handleSceneTier(pid, payload)
            end
        elseif evKind == "save_fp" then
            if quests and quests.handleFingerprint then
                quests.handleFingerprint(pid, payload, name)
            end
        elseif evKind == "look" then
            if appearance and puppets and pid then
                local gender, items, presetIdx = appearance.parse(payload)
                puppets.setLook(pid, gender, items, presetIdx)
            end
        elseif evKind == "shot" then
            if combat then
                combat.handleShot(pid, payload, localId, puppets, name)
            end
        elseif evKind == "downed" then
            local dp = splitPipe(payload)
            local isDown = (dp[1] == "1")
            if pid and M.peers[pid] then
                M.peers[pid].downed = isDown
            end
            if isDown then
                pushChat(string.format("! %s is DOWNED — get within 4m to revive!", name))
                local attackerId = tonumber(dp[2]) or -1
                local weaponRec = dp[3] or ""
                local isHs = (dp[4] == "1")
                local attackerName = nil
                if attackerId == localId then
                    attackerName = localName
                elseif attackerId >= 0 and M.peers[attackerId] then
                    attackerName = M.peers[attackerId].name
                end
                if attackerName and combat and combat.recordDown then
                    combat.recordDown(attackerId, attackerName)
                end
                if hud and hud.pushKillFeed then
                    local wTag = (weaponRec ~= "" and combat and combat.shortWeaponName) and (" [" .. combat.shortWeaponName(weaponRec) .. "]") or ""
                    local hsTag = isHs and " [HS]" or ""
                    local feed = attackerName
                        and string.format("%s DOWNED %s%s%s", attackerName, name, wTag, hsTag)
                        or string.format("%s is DOWNED", name)
                    hud.pushKillFeed(feed, isHs, now)
                end
            end
        elseif evKind == "revive" then
            local targetId = tonumber(payload) or -1
            if combat and combat.recordRevive and pid ~= nil then
                combat.recordRevive(pid, name)
            end
            if combat and combat.handleRevive(targetId, localId) then
                pushChat(string.format("* %s revived you!", name))
                if hud and hud.pushKillFeed then hud.pushKillFeed(string.format("%s REVIVED %s", name, localName), false, now) end
            elseif targetId >= 0 and M.peers[targetId] then
                M.peers[targetId].downed = false
                pushChat(string.format("* %s revived %s", name, M.peers[targetId].name))
                if hud and hud.pushKillFeed then hud.pushKillFeed(string.format("%s REVIVED %s", name, M.peers[targetId].name), false, now) end
            end
        elseif evKind == "weather" then
            if payload ~= "" then
                pcall(function()
                    Game.GetWeatherSystem():SetWeather(CName.new(payload), 1.0, 0)
                end)
                pushChat(string.format("* %s synced weather: %s", name, payload))
            end
        elseif evKind == "time" then
            local sec = tonumber(payload)
            if sec then
                pcall(function()
                    Game.GetTimeSystem():SetGameTimeBySeconds(math.floor(sec))
                end)
            end
        elseif evKind == "tp_req" then
            pushChat(string.format("* %s requested your location", name))
        elseif evKind == "qfact" then
            if quests then quests.handleFact(payload, now) end
        elseif evKind == "vote_start" then
            if quests then
                quests.handleVoteStart(payload)
                pushChat(string.format("* %s started a party vote!", name))
            end
        elseif evKind == "vote_cast" then
            if quests then quests.handleVoteCast(pid, payload) end
        elseif evKind == "npc_hit" then
            if combat then combat.handleNpcHit(payload, localId) end
        elseif evKind == "heat" then
            if world then world.handleHeat(payload, now) end
        elseif evKind == "device" then
            if world then world.handleDevice(payload, pushChat, name, now) end
        elseif evKind == "prop_break" then
            if world and world.handlePropBreak then world.handlePropBreak(payload) end
        elseif evKind == "bd" then
            if scenes then scenes.handleBd(payload, now) end
        elseif evKind == "skip_vote" then
            if scenes then
                local skipped = scenes.handleSkipVote(pid, payload, peerCount)
                pushChat(skipped
                    and "* Majority reached — fast-forwarding cutscene!"
                    or string.format("* %s voted to skip cutscene", name))
            end
        elseif evKind == "cw" then
            if cyberware then cyberware.handleCyberware(pid, payload, puppets) end
        elseif evKind == "qh" then
            if puppets and pid and puppets.pulseQuickhack then puppets.pulseQuickhack(pid) end
            if cyberware then cyberware.handleQuickhack(payload, localId, combat and combat.friendlyFire, pushChat, name, pid) end
        elseif evKind == "tp_bring" then
            local tp = splitPipe(payload)
            local bx, by, bz, byaw = tonumber(tp[1]), tonumber(tp[2]), tonumber(tp[3]), tonumber(tp[4]) or 0
            local pl = Game.GetPlayer()
            if pl and bx and by and bz then
                local rad = byaw * math.pi / 180.0
                local fx, fy = -math.sin(rad), math.cos(rad)
                pcall(function()
                    Game.GetTeleportationFacility():Teleport(
                        pl,
                        Vector4.new(bx + fx * 2.0, by + fy * 2.0, bz + 0.1, 1),
                        EulerAngles.new(0, 0, byaw + 180.0)
                    )
                end)
                pushChat(string.format("* %s brought you to their location", name))
            end
        elseif evKind == "dbg_heal" then
            local pl = Game.GetPlayer()
            if pl then
                pcall(function()
                    Game.GetStatPoolsSystem():RequestSettingStatPoolValue(pl:GetEntityID(), gamedataStatPoolType.Health, 100.0, nil, true)
                end)
                pcall(function()
                    StatusEffectHelper.RemoveStatusEffect(pl, TweakDBID.new("BaseStatusEffect.Overheat"))
                end)
            end
            if combat then combat.downed = false end
            pushChat(string.format("* %s healed everyone to 100%%", name))
        elseif evKind == "melee" then
            if combat then combat.handleMelee(pid, payload, localId, puppets, name) end
        elseif evKind == "grenade" then
            if combat then combat.handleGrenade(payload, pushChat, name) end
        elseif evKind == "pvp" then
            local on = (payload == "1")
            if combat then combat.friendlyFire = on end
            if puppets and puppets.setPvpMode then puppets.setPvpMode(on) end
            pushChat(string.format("* %s turned PvP / Friendly Fire %s", name, on and "ON" or "OFF"))
        elseif evKind == "stars" then
            if pid and M.peers[pid] then
                M.peers[pid].stars = tonumber(payload) or 0
            end
        end
    end
end

function M.teleportToPeer(peerId, vehicles)
    local p = M.peers[peerId]
    if p and p.inVehicle and vehicles and vehicles.teleportToVehicle(peerId) then
        return true
    end
    local player = Game.GetPlayer()
    if not (p and p.hasState and player) then return false end
    local ok = pcall(function()
        Game.GetTeleportationFacility():Teleport(
            player,
            Vector4.new(p.x + 1.5, p.y, p.z + 0.1, 1),
            EulerAngles.new(0, 0, p.yaw)
        )
    end)
    return ok
end

function M.broadcastEnvironment()
    pcall(function()
        local ts = Game.GetTimeSystem()
        if ts then
            local gt = ts:GetGameTime()
            local secs = GameTime.GetSeconds(gt)
                + GameTime.Minutes(gt) * 60
                + GameTime.Hours(gt) * 3600
                + GameTime.Days(gt) * 86400
            NightLink_SendEvent("time", tostring(math.floor(secs)))
        end
    end)
    pcall(function()
        local ws = Game.GetWeatherSystem()
        if ws then
            local st = ws:GetWeatherState()
            if st and st.name then
                local wname = NameToString(st.name)
                if wname and wname ~= "" then
                    NightLink_SendEvent("weather", wname)
                end
            end
        end
    end)
end

return M
