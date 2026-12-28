-- NightLink v1.4.0 - Debug Baseplate, Interactive Puppet Lab & 8-Player Synthetic Stress Harness
-- Provides flat open test locations, clean-world toggle (sunny noon, no police/traffic),
-- a local virtual peer (#99) driven through puppets.lua, and a 60 Hz 8-player stress mode.

local M = {}

M.PEER_ID = 99
M.savedPos = nil
M.cleanWorld = false
M.statusMsg = "Ready"

M.PRESETS = {
    { label = "Arasaka Waterfront Pier (Verified)", x = -1894.17, y = 1246.51, z = 14.0, yaw = 0.0 },
}

M.RECORDS = {
    { label = "Panam (F)", rec = "Character.Panam", gender = "F" },
    { label = "Takemura (M)", rec = "Character.Takemura", gender = "M" },
    { label = "Judy (F)", rec = "Character.Judy", gender = "F" },
    { label = "Jackie (M)", rec = "Character.Jackie", gender = "M" },
    { label = "V Cutscene (F)", rec = "Character.TPP_Player_Cutscene_Female", gender = "F" },
    { label = "V Cutscene (M)", rec = "Character.TPP_Player_Cutscene_Male", gender = "M" },
}
M.recIdx = 1

-- Virtual peer state
M.spawned = false
M.baseX, M.baseY, M.baseZ = 0, 0, 0
M.yaw = 0
M.orbit = false
M.orbitAngle = 0
M.crouch = false
M.aim = false
M.armed = false
M.jumpTimer = 0
M.reloadTimer = 0

-- M0 8-Player Synthetic Stress Harness (7 puppets + 24 NPCs + 3 vehicles @ 60 Hz)
M.stressActive = false
M.stressAccum = 0
M.stressAngle = 0
M.STRESS_PUPPET_FIRST = 91
M.STRESS_PUPPET_COUNT = 7
M.STRESS_NPC_OWNER = 90
M.STRESS_NPC_FIRST = 9001
M.STRESS_NPC_COUNT = 24
M.STRESS_VEH_FIRST = 91
M.STRESS_VEH_COUNT = 3
M.STRESS_NPC_REC = "Character.NightLinkMercF"
M.STRESS_VEH_REC = "Vehicle.v_standard2_archer_hella_player"

local function saveCurrentSpot()
    if M.savedPos then return end
    local pl = Game.GetPlayer()
    if not pl then return end
    pcall(function()
        local pos = pl:GetWorldPosition()
        local yaw = pl:GetWorldYaw()
        M.savedPos = { x = pos.x, y = pos.y, z = pos.z, yaw = yaw }
    end)
end

local function tpPlayer(x, y, z, yaw)
    local pl = Game.GetPlayer()
    if not pl then return false end
    return pcall(function()
        Game.GetTeleportationFacility():Teleport(pl, Vector4.new(x, y, z, 1), EulerAngles.new(0, 0, yaw or 0))
    end)
end

function M.setCleanWorld(on)
    M.cleanWorld = (on == true)
    if M.cleanWorld then
        pcall(function() Game.GetTimeSystem():SetGameTimeByHMS(12, 0, 0) end)
        pcall(function() Game.GetWeatherSystem():SetWeather(CName.new("24h_weather_sunny"), 0.5, 0) end)
        pcall(function() NightLinkBridge.SetPoliceHeat(0) end)
        pcall(function() GameOptions.SetBool("Traffic", "StopSpawn", true) end)
        pcall(function() GameOptions.SetBool("Crowd", "EnableVehicles", false) end)
        M.statusMsg = "Clean baseplate ON (noon, sunny, no traffic/heat)"
    else
        pcall(function() GameOptions.SetBool("Traffic", "StopSpawn", false) end)
        pcall(function() GameOptions.SetBool("Crowd", "EnableVehicles", true) end)
        M.statusMsg = "Clean baseplate OFF (world restored)"
    end
end

local function computeFrontPos(dist)
    local pl = Game.GetPlayer()
    if not pl then return 0, 0, 0, 0 end
    local pos = pl:GetWorldPosition()
    local yaw = pl:GetWorldYaw()
    local rad = yaw * math.pi / 180.0
    local fx, fy = -math.sin(rad), math.cos(rad)
    return pos.x + fx * dist, pos.y + fy * dist, pos.z, yaw + 180.0
end

function M.spawnLabPuppet(puppets)
    if not puppets then return end
    local entry = M.RECORDS[M.recIdx] or M.RECORDS[1]
    local x, y, z, yaw = computeFrontPos(2.5)
    M.baseX, M.baseY, M.baseZ, M.yaw = x, y, z, yaw
    M.orbitAngle = 0

    -- Explicitly pass overrideRecord so Debug Lab always spawns the selected NPC record
    local ok = puppets.spawn(M.PEER_ID, x, y, z, yaw, entry.gender, nil, entry.rec)

    M.spawned = ok
    M.armed = false
    M.aim = false
    M.crouch = false
    M.orbit = false
    M.jumpTimer = 0
    M.reloadTimer = 0
    M.statusMsg = ok and ("Spawned " .. entry.rec .. " (#99)") or "Spawn failed!"
end

function M.despawnLabPuppet(puppets)
    if puppets then puppets.despawn(M.PEER_ID) end
    M.spawned = false
    M.orbit = false
    M.jumpTimer = 0
    M.reloadTimer = 0
    M.statusMsg = "Lab puppet despawned"
end

function M.bringToMe(puppets)
    if not (M.spawned and puppets) then return end
    local x, y, z, yaw = computeFrontPos(2.5)
    M.baseX, M.baseY, M.baseZ, M.yaw = x, y, z, yaw
    M.orbit = false
    M.statusMsg = "Brought lab puppet 2.5m in front"
end

function M.startStress(puppets, npcs, vehicles, presetIdx)
    local pl = Game.GetPlayer()
    if not pl then
        M.statusMsg = "Load a save before starting 8P stress"
        return false
    end
    local pos = pl:GetWorldPosition()
    M.stressBaseX, M.stressBaseY, M.stressBaseZ = pos.x, pos.y, pos.z
    M.stressActive = true
    M.stressAccum = 0
    M.stressAngle = 0
    if puppets then
        local pIdx = (presetIdx and tonumber(presetIdx)) or 2
        for i = 0, M.STRESS_PUPPET_COUNT - 1 do
            local pid = M.STRESS_PUPPET_FIRST + i
            local ang = (i / M.STRESS_PUPPET_COUNT) * math.pi * 2.0
            local px = pos.x + math.cos(ang) * 5.0
            local py = pos.y + math.sin(ang) * 5.0
            local gender = (i % 2 == 0) and "F" or "M"
            puppets.spawn(pid, px, py, pos.z, 0.0, gender, pIdx)
        end
    end
    M.statusMsg = "8P stress RUNNING (7P + 24NPC + 3Veh @ 60Hz)"
    return true
end

function M.stopStress(puppets, npcs, vehicles)
    if puppets then
        for i = 0, M.STRESS_PUPPET_COUNT - 1 do
            puppets.despawn(M.STRESS_PUPPET_FIRST + i)
        end
    end
    if npcs then
        for i = 0, M.STRESS_NPC_COUNT - 1 do
            local key = tostring(M.STRESS_NPC_OWNER) .. ":" .. tostring(M.STRESS_NPC_FIRST + i)
            npcs.despawn(key)
        end
    end
    if vehicles then
        for i = 0, M.STRESS_VEH_COUNT - 1 do
            vehicles.despawn(M.STRESS_VEH_FIRST + i)
        end
    end
    M.stressActive = false
    M.stressAccum = 0
    M.statusMsg = "8P stress stopped & cleaned up"
end

function M.tick(dt, now, puppets, npcs, vehicles)
    if M.stressActive then
        M.stressAccum = M.stressAccum + (dt or 0.016)
        local step = 1.0 / 60.0
        if M.stressAccum >= step then
            local used = M.stressAccum
            M.stressAccum = 0
            M.stressAngle = M.stressAngle + used * 0.75
            local pl = Game.GetPlayer()
            local cx, cy, cz = M.stressBaseX or 0, M.stressBaseY or 0, M.stressBaseZ or 0
            if pl then
                local pos = pl:GetWorldPosition()
                cx, cy, cz = pos.x, pos.y, pos.z
            end
            if puppets then
                local r = 4.5
                for i = 0, M.STRESS_PUPPET_COUNT - 1 do
                    local pid = M.STRESS_PUPPET_FIRST + i
                    local ang = M.stressAngle + (i / M.STRESS_PUPPET_COUNT) * math.pi * 2.0
                    local px = cx + math.cos(ang) * r
                    local py = cy + math.sin(ang) * r
                    local vx = -math.sin(ang) * r * 0.75
                    local vy = math.cos(ang) * r * 0.75
                    local yaw = math.atan2(-vx, vy) * 180.0 / math.pi
                    puppets.setState(pid, px, py, cz, yaw, vx, vy, 0.0, 0, now)
                end
            end
            if npcs then
                local nr = 8.0
                local nSpeed = 0.35
                for i = 0, M.STRESS_NPC_COUNT - 1 do
                    local nid = M.STRESS_NPC_FIRST + i
                    local ang = -M.stressAngle * nSpeed + (i / M.STRESS_NPC_COUNT) * math.pi * 2.0
                    local nx = cx + math.cos(ang) * nr
                    local ny = cy + math.sin(ang) * nr
                    local nvx = math.sin(ang) * nr * 0.75 * nSpeed
                    local nvy = -math.cos(ang) * nr * 0.75 * nSpeed
                    local yaw = math.atan2(-nvx, nvy) * 180.0 / math.pi
                    npcs.handleNpcLine(M.STRESS_NPC_OWNER, nid, M.STRESS_NPC_REC, nx, ny, cz, yaw, 100, 0, now)
                end
            end
            if vehicles then
                local vr = 13.0
                for i = 0, M.STRESS_VEH_COUNT - 1 do
                    local vpid = M.STRESS_VEH_FIRST + i
                    local ang = M.stressAngle * 0.35 + (i / M.STRESS_VEH_COUNT) * math.pi * 2.0
                    local vxPos = cx + math.cos(ang) * vr
                    local vyPos = cy + math.sin(ang) * vr
                    local vtx = -math.sin(ang) * vr * 0.35
                    local vty = math.cos(ang) * vr * 0.35
                    local halfYaw = math.atan2(-vtx, vty) * 0.5
                    local qz = math.sin(halfYaw)
                    local qw = math.cos(halfYaw)
                    vehicles.handleState(vpid, M.STRESS_VEH_REC, vxPos, vyPos, cz, 0.0, 0.0, qz, qw, vtx, vty, 0.0, 1, now)
                end
            end
        end
    end

    if not (M.spawned and puppets) then return end
    local p = puppets.puppets[M.PEER_ID]
    if not p then
        M.spawned = false
        return
    end

    local x, y, z, yaw = M.baseX, M.baseY, M.baseZ, M.yaw
    local vx, vy, vz = 0.0, 0.0, 0.0
    local flags = 0

    if M.orbit then
        local pl = Game.GetPlayer()
        if pl then
            local pos = pl:GetWorldPosition()
            M.orbitAngle = M.orbitAngle + (dt or 0.016) * 0.85
            local r = 2.5
            x = pos.x + math.cos(M.orbitAngle) * r
            y = pos.y + math.sin(M.orbitAngle) * r
            z = pos.z
            vx = -math.sin(M.orbitAngle) * r * 0.85
            vy = math.cos(M.orbitAngle) * r * 0.85
            yaw = math.atan2(-vx, vy) * 180.0 / math.pi
        end
    end

    if M.jumpTimer > 0 then
        M.jumpTimer = math.max(0, M.jumpTimer - (dt or 0.016))
        local f = 1.0 - (M.jumpTimer / 1.2)
        z = z + 4.0 * f * (1.0 - f) * 1.1
        flags = flags + 256
    end
    if M.crouch then flags = flags + 1 end
    if M.armed then flags = flags + 8 end
    if M.aim then flags = flags + 4 + 16 end
    if M.reloadTimer > 0 then
        M.reloadTimer = math.max(0, M.reloadTimer - (dt or 0.016))
        flags = flags + 64
    end

    puppets.setState(M.PEER_ID, x, y, z, yaw, vx, vy, vz, flags, now)
end

function M.drawTab(puppets, state, sync, appearance, world, combat, npcs, vehicles)
    -- Multiplayer live debug tools (for player + player sessions)
    ImGui.TextColored(0.96, 0.24, 0.31, 1.0, "MULTIPLAYER DEBUG (LIVE PEERS)")
    if state then
        ImGui.TextDisabled(string.format("role=%s | peers=%d | ping=%dms | frame avg=%.2f p95=%.2f max=%.2f ms",
            tostring(state.role), state.peerCount or 0, state.pingMs or 0,
            state.avgFrameMs or 0, state.p95FrameMs or 0, state.maxFrameMs or 0))
        ImGui.TextDisabled(string.format("Lua GC: %.0f KB (%.1f KB/s)",
            state.gcKb or 0, state.gcRateKb or 0))
    end
    if type(NightLink_NetStats) == "function" then
        local okN, raw = pcall(NightLink_NetStats)
        if okN and type(raw) == "string" and raw ~= "" then
            local parts = {}
            local s = 1
            while true do
                local idx = string.find(raw, "|", s, true)
                if not idx then table.insert(parts, string.sub(raw, s)); break end
                table.insert(parts, string.sub(raw, s, idx - 1))
                s = idx + 1
            end
            ImGui.TextDisabled(string.format("Net: loss=%s%% | tx=%s kbps | rx=%s kbps | jitter=%s ms",
                parts[1] or "0.0", parts[2] or "0.0", parts[3] or "0.0", parts[4] or "0"))
            ImGui.TextDisabled(string.format("Sec: tx=%s | rx=%s | tamper=%s | replay=%s",
                parts[5] or "0", parts[6] or "0", parts[7] or "0", parts[8] or "0"))
        end
    end
    if not M.stressActive then
        if ImGui.Button("Start 8P Stress (7P+24NPC+3Veh @ 60Hz)", 310, 0) then
            M.startStress(puppets, npcs, vehicles, state and state.puppetPreset or nil)
        end
    else
        ImGui.PushStyleColor(ImGuiCol.Button, 0.72, 0.16, 0.20, 1.0)
        if ImGui.Button("Stop 8P Stress", 180, 0) then
            M.stopStress(puppets, npcs, vehicles)
        end
        ImGui.PopStyleColor(1)
    end
    if npcs then
        ImGui.TextDisabled(string.format("NPC Sync: hostActive=%d | guestMirrors=%d",
            npcs.hostActiveCount or 0, npcs.count and npcs.count() or 0))
    end
    if combat then
        local sbVal, sbCh = ImGui.Checkbox("Show PvP Scoreboard", combat.showScoreboard == true)
        if sbCh then combat.showScoreboard = sbVal end
        ImGui.SameLine()
        if ImGui.Button("Reset Stats##dbg") and combat.resetStats then combat.resetStats() end
        if combat.showScoreboard and combat.stats then
            local anyStat = false
            for _, st in pairs(combat.stats) do
                anyStat = true
                ImGui.TextDisabled(string.format("  %-14s | Downs: %d | Revives: %d | Dmg: %.0f%%",
                    tostring(st.name), st.downs or 0, st.revives or 0, st.damage or 0))
            end
            if not anyStat then ImGui.TextDisabled("  No PvP stats recorded yet.") end
        end
    end
    local connected = state and state.connected == true
    if ImGui.Button("Bring All Players to Me", 180, 0) then
        local pl = Game.GetPlayer()
        if pl and connected then
            local pos = pl:GetWorldPosition()
            local yaw = pl:GetWorldYaw()
            pcall(NightLink_SendEvent, "tp_bring", string.format("%.2f|%.2f|%.2f|%.1f", pos.x, pos.y, pos.z, yaw))
            M.statusMsg = "Sent tp_bring to all peers"
        else
            M.statusMsg = "Not connected to a lobby"
        end
    end
    ImGui.SameLine()
    if ImGui.Button("TP to Nearest Player", 155, 0) then
        local pl = Game.GetPlayer()
        if pl and sync and sync.peers then
            local mp = pl:GetWorldPosition()
            local bestId, bestD = nil, math.huge
            for pid, p in pairs(sync.peers) do
                if p.hasState then
                    local dx, dy, dz = (p.x or 0) - mp.x, (p.y or 0) - mp.y, (p.z or 0) - mp.z
                    local d = dx * dx + dy * dy + dz * dz
                    if d < bestD then bestD, bestId = d, pid end
                end
            end
            if bestId then
                sync.teleportToPeer(bestId)
                M.statusMsg = "Teleported to peer #" .. tostring(bestId)
            else
                M.statusMsg = "No remote peers with position"
            end
        end
    end

    if ImGui.Button("Heal All (100%)", 120, 0) then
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
        if connected then pcall(NightLink_SendEvent, "dbg_heal", "100") end
        M.statusMsg = "Healed local player" .. (connected and " + all peers" or "")
    end
    ImGui.SameLine()
    if ImGui.Button("Sync Sunny Noon", 125, 0) then
        pcall(function() Game.GetTimeSystem():SetGameTimeByHMS(12, 0, 0) end)
        pcall(function() Game.GetWeatherSystem():SetWeather(CName.new("24h_weather_sunny"), 0.5, 0) end)
        if connected and sync and sync.broadcastEnvironment then sync.broadcastEnvironment() end
        M.statusMsg = "Synced 12:00 Sunny Noon"
    end
    ImGui.SameLine()
    if ImGui.Button("Clear Wanted", 105, 0) then
        pcall(function() NightLinkBridge.SetPoliceHeat(0) end)
        if connected then pcall(NightLink_SendEvent, "heat", "0") end
        M.statusMsg = "Cleared police heat"
    end

    if ImGui.Button("Resync Outfit & Weapon", 180, 0) then
        if appearance and appearance.broadcastNow then appearance.broadcastNow() end
        if connected and state and state.lastWeapon then
            pcall(NightLink_SendEvent, "weapon", state.lastWeapon)
        end
        M.statusMsg = "Broadcasted outfit + weapon"
    end
    ImGui.Separator()

    ImGui.TextColored(0.18, 0.92, 0.94, 1.0, "BASEPLATE TELEPORTS")
    for _, preset in ipairs(M.PRESETS) do
        if ImGui.Button(preset.label, 220, 0) then
            saveCurrentSpot()
            if tpPlayer(preset.x, preset.y, preset.z, preset.yaw) then
                M.statusMsg = "TP -> " .. preset.label
            end
        end
    end
    if M.savedPos then
        if ImGui.Button("Return to Saved Spot", 180, 0) then
            tpPlayer(M.savedPos.x, M.savedPos.y, M.savedPos.z, M.savedPos.yaw)
            M.statusMsg = "Returned to saved spot"
        end
        ImGui.SameLine()
    end
    if ImGui.Button("Save Current Spot", 150, 0) then
        M.savedPos = nil
        saveCurrentSpot()
        if M.savedPos then
            M.statusMsg = string.format("Saved (%.1f, %.1f, %.1f)", M.savedPos.x, M.savedPos.y, M.savedPos.z)
        end
    end

    local cwVal, cwCh = ImGui.Checkbox("Clean Baseplate (Noon, Sunny, No Traffic/Heat)", M.cleanWorld)
    if cwCh then M.setCleanWorld(cwVal) end

    ImGui.Separator()
    ImGui.TextColored(0.18, 0.92, 0.94, 1.0, "PUPPET LAB (virtual peer #99)")

    -- Record selector buttons
    for i, entry in ipairs(M.RECORDS) do
        local selected = (i == M.recIdx)
        if selected then ImGui.PushStyleColor(ImGuiCol.Button, 0.16, 0.62, 0.68, 1.0) end
        if ImGui.Button(entry.label .. "##rec" .. i) then M.recIdx = i end
        if selected then ImGui.PopStyleColor(1) end
        if i ~= 3 and i ~= #M.RECORDS then ImGui.SameLine() end
    end

    if ImGui.Button("Spawn 2.5m Front", 145, 0) then M.spawnLabPuppet(puppets) end
    ImGui.SameLine()
    if ImGui.Button("Bring to Me", 100, 0) then M.bringToMe(puppets) end
    ImGui.SameLine()
    if ImGui.Button("Despawn", 85, 0) then M.despawnLabPuppet(puppets) end

    if M.spawned then
        local oVal, oCh = ImGui.Checkbox("Orbit Walk", M.orbit)
        if oCh then M.orbit = oVal end
        ImGui.SameLine()
        local cVal, cCh = ImGui.Checkbox("Crouch", M.crouch)
        if cCh then M.crouch = cVal end
        ImGui.SameLine()
        local aVal, aCh = ImGui.Checkbox("Aim/Shoot", M.aim)
        if aCh then
            M.aim = aVal
            if M.aim then M.armed = true end
        end

        if ImGui.Button("Jump", 70, 0) then M.jumpTimer = 1.2 end
        ImGui.SameLine()
        if ImGui.Button("Reload", 75, 0) then M.armed = true; M.reloadTimer = 2.0 end
        ImGui.SameLine()
        if ImGui.Button("Hit React", 85, 0) then
            if puppets.pulseHit then puppets.pulseHit(M.PEER_ID) end
        end

        if ImGui.Button("Equip Nue", 95, 0) then
            M.armed = true
            puppets.setWeapon(M.PEER_ID, "Items.Preset_Nue_Default")
            M.statusMsg = "Equipped Items.Preset_Nue_Default"
        end
        ImGui.SameLine()
        if ImGui.Button("Equip Katana", 105, 0) then
            M.armed = true
            puppets.setWeapon(M.PEER_ID, "Items.Preset_Katana_Default")
            M.statusMsg = "Equipped Items.Preset_Katana_Default"
        end
        ImGui.SameLine()
        if ImGui.Button("Holster", 80, 0) then
            M.armed = false
            M.aim = false
            puppets.setWeapon(M.PEER_ID, "none")
            M.statusMsg = "Holstered"
        end

        -- Live inspector readout
        local p = puppets.puppets[M.PEER_ID]
        if p then
            local ent = Game.FindEntityByID(p.id)
            local inHand = false
            pcall(function()
                if ent then
                    local ts = Game.GetTransactionSystem()
                    inHand = (ts and ts:GetItemInSlot(ent, TweakDBID.new("AttachmentSlots.WeaponRight")) ~= nil) or false
                end
            end)
            ImGui.Separator()
            ImGui.TextDisabled(string.format("rec=%s | ent=%s | inHand=%s | wrap=%s | flags=%d",
                tostring(p.recName), ent and "OK" or "NIL", tostring(inHand), tostring(p.wrapType), p.flags or 0))
            ImGui.TextDisabled(string.format("pos=(%.2f, %.2f, %.2f) | yaw=%.1f",
                p.x or 0, p.y or 0, p.z or 0, p.yaw or 0))
        end
    end

    ImGui.TextDisabled(M.statusMsg)
end

function M.cleanup(puppets, npcs, vehicles)
    if M.stressActive then
        M.stopStress(puppets, npcs, vehicles)
    end
    if M.spawned and puppets then
        puppets.despawn(M.PEER_ID)
        M.spawned = false
    end
    if M.cleanWorld then
        M.setCleanWorld(false)
    end
end

return M
