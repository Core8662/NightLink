-- NightLink Co-op v1.4.0 (Patch 2.51)
-- Zero-Steam Direct-IP, Room-Code Relay (NLK1 v6 AEAD) & Wideband Opus Spatial UDP Voice multiplayer for Cyberpunk 2077 2.51.

local config = require("config")
local puppets = require("puppets")
local vehicles = require("vehicles")
local npcs = require("npcs")
local quests = require("quests")
local world = require("world")
local scenes = require("scenes")
local savefold = require("savefold")
local appearance = require("appearance")
local cyberware = require("cyberware")
local combat = require("combat")
local hud = require("hud")
local debuglab = require("debuglab")
local sync = require("sync")

local ui = {
    open = false,
    name = "Choom",
    ip = "127.0.0.1",
    port = 27077,
    useRelay = false,
    relayIp = "127.0.0.1",
    relayPort = 27078,
    roomCode = "NC77",
    roomPassword = "",
    puppetPreset = 1,
    chatInput = "",
    votePrompt = "Push forward or go stealth?",
    voteOpts = "Push;Stealth",
    statusMsg = "Ready (idle)",
    weatherPreset = 1,
    voiceEnabled = false,
    voiceVolume = 1.0,
    pttActive = false,
    pvp60Hz = false,
    interpDelayMs = 60,
    customFact = "",
    snapshotMsg = "",
}

local WEATHER_PRESETS = {
    "24h_weather_sunny",
    "24h_weather_cloudy",
    "24h_weather_rain",
    "24h_weather_toxic_rain",
    "24h_weather_sandstorm",
    "24h_weather_fog",
}

local state = {
    ready = false,
    clock = 0,
    sendTimer = 0,
    weaponTimer = 0,
    voiceTimer = 0,
    lastWeapon = "none",
    lastLeftWeapon = "none",
    lastPos = nil,
    role = "idle",
    connected = false,
    localId = 0,
    peerCount = 0,
    pingMs = 0,
    lastError = "",
    inPreGame = true,
    avgFrameMs = 0.0,
    p95FrameMs = 0.0,
    maxFrameMs = 0.0,
    frameSamples = {},
    frameIdx = 0,
    gcKb = 0.0,
    gcRateKb = 0.0,
    gcTimer = 0.0,
    lastGcKb = 0.0,
    localHp = 100.0,
    localInVehicle = false,
}

local SEND_INTERVAL = 1.0 / 30.0
local WEAPON_CHECK_INTERVAL = 0.5
local VOICE_DIST_INTERVAL = 0.2

local function nativeAvailable()
    return type(NightLink_Status) == "function"
end

local function savePrefs()
    config.save({
        name = ui.name,
        ip = ui.ip,
        port = ui.port,
        useRelay = ui.useRelay,
        relayIp = ui.relayIp,
        relayPort = ui.relayPort,
        roomCode = ui.roomCode,
        roomPassword = ui.roomPassword,
        puppetPreset = ui.puppetPreset,
        friendlyFire = combat.friendlyFire,
        npcSync = npcs.enabled,
        maxNpcs = npcs.maxNpcs,
        questSync = quests.enabled,
        heatSync = world.heatSyncEnabled,
        propSync = world.propSyncEnabled,
        deviceSync = world.deviceSyncEnabled,
        pvp60Hz = ui.pvp60Hz,
        interpDelayMs = ui.interpDelayMs,
        voiceEnabled = ui.voiceEnabled,
        voiceVolume = ui.voiceVolume,
        hudEnabled = hud.enabled,
        hudYPercent = hud.yPercent,
        nameplates = hud.nameplatesEnabled,
    })
end

local function loadPrefs()
    local cfg = config.load()
    ui.name = cfg.name
    ui.ip = cfg.ip
    ui.port = cfg.port
    ui.useRelay = cfg.useRelay
    ui.relayIp = cfg.relayIp
    ui.relayPort = cfg.relayPort
    ui.roomCode = cfg.roomCode
    ui.roomPassword = cfg.roomPassword or ""
    ui.puppetPreset = tonumber(cfg.puppetPreset) or 1
    state.puppetPreset = ui.puppetPreset
    appearance.presetIdx = ui.puppetPreset
    combat.friendlyFire = cfg.friendlyFire
    npcs.enabled = cfg.npcSync
    npcs.maxNpcs = cfg.maxNpcs
    quests.enabled = cfg.questSync
    world.heatSyncEnabled = cfg.heatSync
    world.propSyncEnabled = (cfg.propSync ~= false)
    world.deviceSyncEnabled = (cfg.deviceSync ~= false)
    ui.pvp60Hz = cfg.pvp60Hz
    ui.interpDelayMs = cfg.interpDelayMs
    ui.voiceEnabled = cfg.voiceEnabled
    ui.voiceVolume = cfg.voiceVolume
    hud.enabled = (cfg.hudEnabled ~= false)
    hud.yPercent = tonumber(cfg.hudYPercent) or 36
    hud.nameplatesEnabled = (cfg.nameplates ~= false)
end

local function parseStatus()
    if not nativeAvailable() then
        state.role = "missing_dll"
        state.connected = false
        state.lastError = "NightLink.dll not loaded (check RED4ext & redscript)"
        return
    end
    local ok, raw = pcall(NightLink_Status)
    if not ok or type(raw) ~= "string" then return end
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(raw, "|", start, true)
        if not idx then table.insert(parts, string.sub(raw, start)); break end
        table.insert(parts, string.sub(raw, start, idx - 1))
        start = idx + 1
    end
    state.role = parts[1] or "idle"
    local wasConn = state.connected
    state.connected = (parts[2] == "1")
    state.localId = tonumber(parts[3]) or 0
    state.peerCount = tonumber(parts[4]) or 0
    state.pingMs = tonumber(parts[5]) or 0
    state.lastError = parts[6] or ""
    if state.connected and not wasConn then
        ui.statusMsg = (state.role == "host")
            and string.format("Hosting (ID %d)", state.localId)
            or string.format("Connected (ID %d, %d ms)", state.localId, state.pingMs)
    elseif state.connected and string.find(ui.statusMsg, "Connecting", 1, true) then
        ui.statusMsg = string.format("Connected (ID %d, %d ms)", state.localId, state.pingMs)
    end
end

local function isPreGame()
    local ok, pre = pcall(function() return Game.GetSystemRequestsHandler():IsPreGame() end)
    return ok and pre == true
end

local function getEquippedWeaponRecord(player)
    local ok, rec = pcall(function()
        local ts = Game.GetTransactionSystem()
        if not ts then return "none" end
        local obj = ts:GetItemInSlot(player, TweakDBID.new("AttachmentSlots.WeaponRight"))
        if not obj then return "none" end
        local name = TDBID.ToStringDEBUG(ItemID.GetTDBID(obj:GetItemID()))
        if name and name ~= "" and not string.match(name, "^<") then return name end
        return "none"
    end)
    return (ok and rec) or "none"
end

local function normalizeWeaponRec(name)
    if not name or name == "" or string.match(name, "^<") then return "none" end
    return name
end

local function getEquippedDualWeapons(player)
    if NightLinkBridge and NightLinkBridge.ReadDualWeapons then
        local ok, raw = pcall(function() return NightLinkBridge.ReadDualWeapons() end)
        if ok and type(raw) == "string" then
            local bar = string.find(raw, "|", 1, true)
            if bar then
                return normalizeWeaponRec(string.sub(raw, 1, bar - 1)),
                       normalizeWeaponRec(string.sub(raw, bar + 1))
            end
            return normalizeWeaponRec(raw), "none"
        end
    end
    return getEquippedWeaponRecord(player), "none"
end

local function getLocalFlags(player)
    local flags = 0
    local loco, locoDetailed, ub, wp, melee = 0, 0, 0, 0, 0
    pcall(function()
        local psm = Game.GetAllBlackboardDefs().PlayerStateMachine
        local bb = player:GetPlayerStateMachineBlackboard()
        if bb and psm then
            pcall(function() loco = bb:GetInt(psm.Locomotion) or 0 end)
            pcall(function() locoDetailed = bb:GetInt(psm.LocomotionDetailed) or 0 end)
            pcall(function() ub = bb:GetInt(psm.UpperBody) or 0 end)
            local okW, wv = pcall(function() return bb:GetInt(psm.Weapon) end)
            if okW and wv ~= nil then
                wp = wv
            else
                pcall(function() wp = bb:GetInt(psm.RightWeapon) or 0 end)
            end
            pcall(function() melee = bb:GetInt(psm.MeleeWeapon) or 0 end)
        end
    end)

    local crouching = (loco == 1)
    pcall(function() if player:IsCrouching() then crouching = true end end)
    if crouching then flags = flags + 1 end -- crouch
    pcall(function() if Game.GetMountedVehicle(player) or vehicles.ridePeerId then flags = flags + 2 end end) -- inVehicle
    if ub == 6 or wp == 1 then flags = flags + 4 end -- aiming / charging
    if state.lastWeapon ~= "none" then flags = flags + 8 end -- weaponDrawn
    if wp == 8 then flags = flags + 16 end -- shooting
    if combat.downed then flags = flags + 32 end -- downed
    if ub == 3 or wp == 2 then flags = flags + 64 end -- reloading
    if locoDetailed == 13 or locoDetailed == 14 then flags = flags + 128 end -- sliding
    if (locoDetailed >= 1 and locoDetailed <= 7) or (locoDetailed >= 15 and locoDetailed <= 17) then
        flags = flags + 256 -- jumping / airborne
    end
    if loco == 2 or locoDetailed == 11 then flags = flags + 512 end -- sprinting
    if melee == 4 or melee == 5 or melee == 6 then flags = flags + 1024 end -- meleeAttack
    return flags
end

local function getLocalHealthPct(player)
    local ok, pct = pcall(function()
        return Game.GetStatPoolsSystem():GetStatPoolValue(player:GetEntityID(), gamedataStatPoolType.Health, true)
    end)
    return (ok and tonumber(pct)) or 100.0
end

local function sendLocalState(dt)
    if not (state.connected and nativeAvailable()) then return end
    local player = Game.GetPlayer()
    if not player then return end
    local pos = player:GetWorldPosition()
    local yaw = player:GetWorldYaw()
    local pitch = 0.0
    pcall(function()
        local cf = Game.GetCameraSystem():GetActiveCameraForward()
        if cf then
            local zc = math.max(-1.0, math.min(1.0, cf.z))
            pitch = math.asin(zc) * 180.0 / math.pi
        end
    end)
    local vx, vy, vz = 0.0, 0.0, 0.0
    if state.lastPos and dt > 0.001 then
        vx = (pos.x - state.lastPos.x) / dt
        vy = (pos.y - state.lastPos.y) / dt
        vz = (pos.z - state.lastPos.z) / dt
    end
    state.lastPos = { x = pos.x, y = pos.y, z = pos.z }
    local flags = getLocalFlags(player)
    local hp = getLocalHealthPct(player)
    state.localHp = hp
    state.localInVehicle = (math.floor(flags / 2) % 2) == 1
    pcall(NightLink_SendState, pos.x, pos.y, pos.z, yaw, pitch, vx, vy, vz, flags, hp)
    if not vehicles.ridePeerId then vehicles.sendLocal() end
end

local function updateVoiceDistances()
    if not (ui.voiceEnabled and state.connected and type(NightLink_VoiceSetPeerDist) == "function") then return end
    local player = Game.GetPlayer()
    if not player then return end
    local okP, pos = pcall(function() return player:GetWorldPosition() end)
    if not (okP and pos) then return end
    for pid, p in pairs(sync.peers) do
        if p.hasState then
            local dx, dy, dz = p.x - pos.x, p.y - pos.y, p.z - pos.z
            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            pcall(NightLink_VoiceSetPeerDist, pid, dist)
        end
    end
end

local function resetWorld()
    sync.reset()
    puppets.clearAll()
    vehicles.clearAll()
    npcs.clearAll()
    quests.reset()
    world.reset()
    scenes.reset()
    appearance.reset()
    cyberware.reset()
    combat.downed = false
    state.lastPos = nil
end

local function doHost()
    if not nativeAvailable() then ui.statusMsg = "NightLink.dll not loaded!" return end
    resetWorld()
    savePrefs()
    if type(NightLink_SetPassword) == "function" then pcall(NightLink_SetPassword, ui.roomPassword or "") end
    local ok, res
    if ui.useRelay then
        ok, res = pcall(NightLink_HostRelay, ui.relayIp, tonumber(ui.relayPort) or 27078, ui.roomCode, ui.name)
        ui.statusMsg = (ok and res == "ok") and string.format("Hosting room %s via relay", ui.roomCode) or tostring(res)
    else
        local port = tonumber(ui.port) or 27077
        ok, res = pcall(NightLink_Host, port, ui.name)
        ui.statusMsg = (ok and res == "ok") and string.format("Hosting on UDP port %d", port) or tostring(res)
    end
    if ok and res == "ok" then sync.addChatLocal("NightLink", ui.statusMsg) end
    parseStatus()
end

local function doJoin()
    if not nativeAvailable() then ui.statusMsg = "NightLink.dll not loaded!" return end
    resetWorld()
    savePrefs()
    if type(NightLink_SetPassword) == "function" then pcall(NightLink_SetPassword, ui.roomPassword or "") end
    local ok, res
    if ui.useRelay then
        ok, res = pcall(NightLink_JoinRelay, ui.relayIp, tonumber(ui.relayPort) or 27078, ui.roomCode, ui.name)
        ui.statusMsg = (ok and res == "ok") and string.format("Joining room %s via relay...", ui.roomCode) or tostring(res)
    else
        local port = tonumber(ui.port) or 27077
        ok, res = pcall(NightLink_Join, ui.ip, port, ui.name)
        ui.statusMsg = (ok and res == "ok") and string.format("Connecting to %s:%d...", ui.ip, port) or tostring(res)
    end
    if ok and res == "ok" then sync.addChatLocal("NightLink", ui.statusMsg) end
    parseStatus()
end

local function doDisconnect()
    if nativeAvailable() then pcall(NightLink_Disconnect) end
    resetWorld()
    ui.statusMsg = "Disconnected"
    parseStatus()
end

local function drawUI()
    if not ui.open then return end
    ImGui.SetNextWindowSize(500, 640, ImGuiCond.FirstUseEver)
    if not ImGui.Begin("NightLink Co-op v1.4.0") then ImGui.End() return end

    parseStatus()
    if not nativeAvailable() then
        ImGui.TextColored(1.0, 0.35, 0.35, 1.0, "NightLink.dll / NightLink.reds not loaded!")
        ImGui.TextWrapped("Run NightLink_Installer.exe to install Patch 2.51 dependencies and NightLink v1.4.0.")
        ImGui.End()
        return
    end

    local statusColor = state.connected and { 0.3, 1.0, 0.4 } or { 1.0, 0.85, 0.3 }
    ImGui.TextColored(statusColor[1], statusColor[2], statusColor[3], 1.0,
        string.format("%s | ID %d | %d peers | %d ms | %.2f ms/frame",
            state.role:upper(), state.localId, state.peerCount, state.pingMs, state.avgFrameMs))
    if state.lastError ~= "" then
        ImGui.TextColored(1.0, 0.4, 0.4, 1.0, "Error: " .. state.lastError)
    else
        ImGui.TextDisabled(ui.statusMsg)
    end

    if combat.downed then
        ImGui.TextColored(1.0, 0.25, 0.25, 1.0, "DOWNED! Wait for teammate within 4m.")
        ImGui.SameLine()
        if ImGui.Button("Give Up") then combat.giveUp() end
    end
    local nearDownId, nearDownPeer = combat.findNearestDowned(sync.peers)
    if nearDownId and nearDownPeer then
        ImGui.TextColored(1.0, 0.85, 0.2, 1.0, string.format("%s is downed nearby!", nearDownPeer.name))
        ImGui.SameLine()
        if ImGui.Button("Revive " .. nearDownPeer.name) then
            pcall(NightLink_SendEvent, "revive", tostring(nearDownId))
            nearDownPeer.downed = false
        end
    end

    ImGui.Separator()

    if ImGui.BeginTabBar("nl_tabs") then
        if ImGui.BeginTabItem("Connect") then
            ui.name = ImGui.InputText("Player Name", ui.name, 32)
            local rVal, rCh = ImGui.Checkbox("Room-Code Relay (no port forward)", ui.useRelay)
            if rCh then ui.useRelay = rVal end
            if ui.useRelay then
                ui.relayIp = ImGui.InputText("Relay Host/IP", ui.relayIp, 64)
                ui.relayPort = ImGui.InputInt("Relay Port", ui.relayPort)
                ui.roomCode = ImGui.InputText("Room Code", ui.roomCode, 16)
            else
                ui.ip = ImGui.InputText("Host IP", ui.ip, 64)
                ui.port = ImGui.InputInt("UDP Port", ui.port)
            end
            ui.roomPassword = ImGui.InputText("Room Password / PIN (opt)", ui.roomPassword or "", 32)
            if puppets.PRESETS and #puppets.PRESETS > 0 then
                local curPreset = puppets.PRESETS[ui.puppetPreset] or puppets.PRESETS[1]
                ImGui.TextDisabled("Puppet Preset: " .. tostring(curPreset.label))
                for i, pr in ipairs(puppets.PRESETS) do
                    local sel = (i == ui.puppetPreset)
                    if sel then ImGui.PushStyleColor(ImGuiCol.Button, 0.16, 0.62, 0.68, 1.0) end
                    if ImGui.Button(pr.label .. "##pp" .. i) then
                        ui.puppetPreset = i
                        state.puppetPreset = i
                        appearance.presetIdx = i
                        savePrefs()
                        if state.connected then appearance.broadcastNow() end
                    end
                    if sel then ImGui.PopStyleColor(1) end
                    if i ~= 3 and i ~= #puppets.PRESETS then ImGui.SameLine() end
                end
            end
            if state.role == "idle" then
                if ImGui.Button("Host Game", 130, 0) then doHost() end
                ImGui.SameLine()
                if ImGui.Button("Join Game", 130, 0) then doJoin() end
            else
                if ImGui.Button("Disconnect", 130, 0) then doDisconnect() end
                ImGui.SameLine()
                if ImGui.Button("Sync Appearance", 140, 0) then appearance.broadcastNow() end
            end
            ImGui.Separator()
            if ImGui.Button("Save Co-op Snapshot") then
                local _, msg = savefold.saveSnapshot()
                ui.snapshotMsg = msg
            end
            ImGui.SameLine()
            if ImGui.Button("Restore Eddies") then
                local _, msg = savefold.restoreEddies()
                ui.snapshotMsg = msg
            end
            if ui.snapshotMsg ~= "" then ImGui.TextDisabled(ui.snapshotMsg) end
            ImGui.EndTabItem()
        end

        if ImGui.BeginTabItem("Party") then
            if vehicles.ridePeerId then
                ImGui.TextColored(0.4, 0.85, 1.0, 1.0, "Riding as passenger (peer #" .. tostring(vehicles.ridePeerId) .. ")")
                if ImGui.Button("Exit Passenger Seat") then vehicles.exitPassenger() end
                ImGui.Separator()
            end
            local anyPeer = false
            ImGui.TextDisabled("Local Scene: " .. tostring(scenes.tierLabel(scenes.localTier)))
            if quests.saveMismatch then
                ImGui.TextColored(1.0, 0.78, 0.18, 1.0,
                    string.format("Save mismatch with %s (read-only check)", tostring(quests.saveMismatch.peerName or "peer")))
            end
            for pid, p in pairs(sync.peers) do
                anyPeer = true
                local stars = (p.stars and p.stars > 0) and string.format(" [*:%d]", p.stars) or ""
                local tier = scenes.peerTiers and scenes.peerTiers[pid] or 1
                local tierBadge = (tier > 1) and string.format(" [T%d]", tier) or ""
                local badges = (p.inVehicle and " [CAR]" or "") .. (p.downed and " [DOWNED]" or "") .. stars .. tierBadge
                ImGui.Text(string.format("#%d %s (HP %.0f%%)%s", pid, p.name, p.hp or 100, badges))
                if p.hasState then
                    ImGui.SameLine()
                    if ImGui.Button("TP##" .. pid) then sync.teleportToPeer(pid, vehicles) end
                end
                if p.inVehicle and vehicles.vehicles[pid] then
                    ImGui.SameLine()
                    if ImGui.Button("Ride##" .. pid) then vehicles.enterPassenger(pid) end
                end
            end
            if not anyPeer then ImGui.TextDisabled("No other players connected.") end

            ImGui.Separator()
            local hVal, hCh = ImGui.Checkbox("Show Lobby HUD (below mission)", hud.enabled)
            if hCh then hud.enabled = hVal; savePrefs() end
            local npVal, npCh = ImGui.Checkbox("3D Overhead Nameplates (60m)", hud.nameplatesEnabled)
            if npCh then hud.nameplatesEnabled = npVal; savePrefs() end
            if hud.enabled then
                local hyVal, hyCh = ImGui.SliderInt("HUD Vertical Pos (%)", hud.yPercent, 15, 75)
                if hyCh then hud.yPercent = hyVal; savePrefs() end
            end
            local sbVal, sbCh = ImGui.Checkbox("PvP Scoreboard", combat.showScoreboard == true)
            if sbCh then combat.showScoreboard = sbVal end
            if combat.showScoreboard then
                ImGui.SameLine()
                if ImGui.Button("Reset Stats##party") and combat.resetStats then combat.resetStats() end
                local anyStat = false
                for _, st in pairs(combat.stats or {}) do
                    anyStat = true
                    ImGui.TextDisabled(string.format("  %-14s | Downs: %d | Revives: %d | Dmg: %.0f%%",
                        tostring(st.name), st.downs or 0, st.revives or 0, st.damage or 0))
                end
                if not anyStat then ImGui.TextDisabled("  No PvP stats recorded yet.") end
            end

            local anyBoss = false
            for _, b in pairs(npcs.bosses) do
                if not anyBoss then ImGui.Separator(); ImGui.TextColored(1.0, 0.4, 0.4, 1.0, "Active Bosses"); anyBoss = true end
                ImGui.ProgressBar((b.hp or 100) / 100.0, -1, 18, string.format("%s (%d%%)", (b.rec or "Boss"):gsub("^Character%.", ""), b.hp or 0))
            end
            ImGui.EndTabItem()
        end

        if ImGui.BeginTabItem("World") then
            local ffVal, ffCh = ImGui.Checkbox("Friendly Fire / PvP", combat.friendlyFire)
            if ffCh then
                combat.friendlyFire = ffVal
                if puppets.setPvpMode then puppets.setPvpMode(ffVal) end
                if state.connected then
                    pcall(NightLink_SendEvent, "pvp", ffVal and "1" or "0")
                end
                savePrefs()
            end
            ImGui.SameLine()
            local p60Val, p60Ch = ImGui.Checkbox("60 Hz PvP Tick", ui.pvp60Hz)
            if p60Ch then ui.pvp60Hz = p60Val; savePrefs() end
            local idVal, idCh = ImGui.SliderInt("Interp Buffer (ms)", ui.interpDelayMs, 20, 150)
            if idCh then ui.interpDelayMs = idVal; savePrefs() end
            local nVal, nCh = ImGui.Checkbox("NPC Sync (" .. npcs.count() .. " mirrors)", npcs.enabled)
            if nCh then npcs.enabled = nVal; if not nVal then npcs.clearAll() end; savePrefs() end
            if npcs.enabled and state.role == "host" then
                npcs.maxNpcs = ImGui.SliderInt("Max Synced NPCs", npcs.maxNpcs, 4, 24)
            end
            local qVal, qCh = ImGui.Checkbox("Quest Fact Sync (allow-listed)", quests.enabled)
            if qCh then quests.enabled = qVal; savePrefs() end
            if quests.enabled then
                ui.customFact = ImGui.InputText("##nl_fact", ui.customFact, 64)
                ImGui.SameLine()
                if ImGui.Button("Watch Fact") and ui.customFact ~= "" then
                    quests.addWatchedFact(ui.customFact)
                    sync.addChatLocal("NightLink", "Watching quest fact: " .. ui.customFact)
                    ui.customFact = ""
                end
            end
            local hVal, hCh = ImGui.Checkbox("Force Shared Police Heat (OFF = Independent)", world.heatSyncEnabled)
            if hCh then world.heatSyncEnabled = hVal; savePrefs() end
            local psVal, psCh = ImGui.Checkbox("Destructible Prop Sync", world.propSyncEnabled)
            if psCh then world.propSyncEnabled = psVal; savePrefs() end
            ImGui.SameLine()
            local dsVal, dsCh = ImGui.Checkbox("Lift / Device Sync", world.deviceSyncEnabled)
            if dsCh then world.deviceSyncEnabled = dsVal; savePrefs() end

            if state.role == "host" and state.connected then
                ImGui.Separator()
                if ImGui.Button("Sync Time & Weather") then sync.broadcastEnvironment() end
                ImGui.SameLine()
                if ImGui.Button("Next Weather") then
                    ui.weatherPreset = (ui.weatherPreset % #WEATHER_PRESETS) + 1
                    local w = WEATHER_PRESETS[ui.weatherPreset]
                    pcall(function() Game.GetWeatherSystem():SetWeather(CName.new(w), 1.0, 0) end)
                    pcall(NightLink_SendEvent, "weather", w)
                end
            end

            ImGui.Separator()
            if scenes.remoteBd and scenes.remoteBd.active then
                ImGui.TextColored(0.4, 0.85, 1.0, 1.0, string.format("Host Braindance: %.1f s", scenes.remoteBd.time))
            end
            if ImGui.Button(string.format("Vote Skip Cutscene (%d)", scenes.skipCount())) then
                if scenes.voteSkip(state.localId, state.peerCount) then
                    sync.addChatLocal("NightLink", "Majority reached — fast-forwarding cutscene!")
                end
            end
            ImGui.SameLine()
            if ImGui.Button("Clear Skip Votes") then scenes.clearSkipVotes() end

            ImGui.Separator()
            if quests.vote then
                ImGui.TextColored(0.4, 0.85, 1.0, 1.0, "Vote: " .. quests.vote.prompt)
                for i, opt in ipairs(quests.vote.options) do
                    if ImGui.Button(string.format("%s (%d)##v%d", opt, quests.voteCount(i), i)) then
                        quests.castVote(i, state.localId)
                    end
                    if i < #quests.vote.options then ImGui.SameLine() end
                end
                ImGui.SameLine()
                if ImGui.Button("Close") then quests.clearVote() end
            elseif state.connected then
                if ImGui.Button("Start Quick Vote") then
                    local opts = {}
                    for o in string.gmatch(ui.voteOpts, "[^;]+") do if o ~= "" then table.insert(opts, o) end end
                    quests.startVote(ui.votePrompt, opts, state.localId)
                end
            end
            ImGui.EndTabItem()
        end

        if ImGui.BeginTabItem("Voice") then
            ImGui.TextWrapped("Spatial UDP Voice (16 kHz wideband Opus, 20 kbps, FEC/PLC via Windows winmm — zero Steam/Epic).")
            local vVal, vCh = ImGui.Checkbox("Enable Voice Chat", ui.voiceEnabled)
            if vCh then
                ui.voiceEnabled = vVal
                pcall(NightLink_VoiceEnable, vVal)
                savePrefs()
            end
            local vol, volCh = ImGui.SliderFloat("Voice Volume", ui.voiceVolume, 0.0, 2.0)
            if volCh then
                ui.voiceVolume = vol
                pcall(NightLink_VoiceSetVolume, vol)
                savePrefs()
            end
            if ui.voiceEnabled then
                local pVal, pCh = ImGui.Checkbox("Mic Live (PTT Toggle)", ui.pttActive)
                if pCh then
                    ui.pttActive = pVal
                    pcall(NightLink_VoiceSetPTT, pVal)
                end
            end
            ImGui.EndTabItem()
        end

        if ImGui.BeginTabItem("Chat") then
            if ImGui.BeginChild("nl_chat", 0, 240, true) then
                for _, line in ipairs(sync.chat) do ImGui.TextWrapped(line) end
                ImGui.EndChild()
            end
            local enterPressed
            ui.chatInput, enterPressed = ImGui.InputText("##nl_chat_in", ui.chatInput, 200, ImGuiInputTextFlags.EnterReturnsTrue)
            ImGui.SameLine()
            if (ImGui.Button("Send") or enterPressed) and ui.chatInput ~= "" then
                local msg = ui.chatInput
                ui.chatInput = ""
                sync.addChatLocal(ui.name, msg)
                if state.connected then pcall(NightLink_SendEvent, "chat", msg) end
            end
            ImGui.EndTabItem()
        end

        if ImGui.BeginTabItem("Debug") then
            debuglab.drawTab(puppets, state, sync, appearance, world, combat, npcs, vehicles)
            ImGui.EndTabItem()
        end

        ImGui.EndTabBar()
    end

    ImGui.End()
end

registerForEvent("onInit", function()
    loadPrefs()
    if puppets.setPvpMode then puppets.setPvpMode(combat.friendlyFire) end
    if nativeAvailable() then
        pcall(NightLink_VoiceSetVolume, ui.voiceVolume)
        if ui.voiceEnabled then
            pcall(NightLink_VoiceEnable, true)
        end
    end
    state.lastGcKb = collectgarbage("count")
    state.gcKb = state.lastGcKb
    state.ready = true
    print("[NightLink] v1.4.0 initialized (native plugin available: " .. tostring(nativeAvailable()) .. ")")
end)

registerForEvent("onOverlayOpen", function() ui.open = true end)
registerForEvent("onOverlayClose", function() ui.open = false end)
registerForEvent("onDraw", function()
    drawUI()
    hud.draw(state, ui.name, sync.peers, state.clock, state.localHp or 100.0, world.lastOwnStars or 0, state.localInVehicle == true, combat.downed, cyberware.incomingHack, state.lastDt or 0.016, quests.saveMismatch)
end)

registerForEvent("onUpdate", function(dt)
    if not state.ready then return end
    local t0 = os.clock()
    state.lastDt = dt or 0.016
    state.clock = state.clock + (dt or 0)

    local pre = isPreGame()
    if pre ~= state.inPreGame then
        state.inPreGame = pre
        if pre then
            puppets.clearAll()
            vehicles.clearAll()
            npcs.clearAll()
            state.lastPos = nil
        end
    end

    if not nativeAvailable() then return end

    local pollCtx = {
        puppets = pre and nil or puppets,
        vehicles = pre and nil or vehicles,
        npcs = pre and nil or npcs,
        quests = quests,
        world = world,
        scenes = scenes,
        appearance = appearance,
        cyberware = cyberware,
        combat = combat,
        hud = hud,
        localId = state.localId,
        localName = ui.name,
        peerCount = state.peerCount,
        pingMs = state.pingMs,
    }
    local okP, batch = pcall(NightLink_Poll)
    if okP and type(batch) == "string" and batch ~= "" then
        local start = 1
        while true do
            local nl = string.find(batch, "\n", start, true)
            if not nl then
                local okH, errH = pcall(sync.handleLine, string.sub(batch, start), pollCtx, state.clock)
                if not okH then print("[NightLink] handleLine err: " .. tostring(errH)) end
                break
            end
            local okH, errH = pcall(sync.handleLine, string.sub(batch, start, nl - 1), pollCtx, state.clock)
            if not okH then print("[NightLink] handleLine err: " .. tostring(errH)) end
            start = nl + 1
        end
    end

    if not pre then
        local sendEvery = ui.pvp60Hz and (1.0 / 60.0) or SEND_INTERVAL
        state.sendTimer = state.sendTimer + (dt or 0)
        if state.sendTimer >= sendEvery then
            local step = state.sendTimer
            state.sendTimer = 0
            sendLocalState(step)
        end

        state.weaponTimer = state.weaponTimer + (dt or 0)
        if state.weaponTimer >= WEAPON_CHECK_INTERVAL then
            state.weaponTimer = 0
            local player = Game.GetPlayer()
            if player and state.connected then
                local rightRec, leftRec = getEquippedDualWeapons(player)
                if rightRec ~= state.lastWeapon or leftRec ~= state.lastLeftWeapon then
                    state.lastWeapon = rightRec
                    state.lastLeftWeapon = leftRec
                    pcall(NightLink_SendEvent, "weapon", rightRec .. "|" .. leftRec)
                end
            end
        end

        state.voiceTimer = state.voiceTimer + (dt or 0)
        if state.voiceTimer >= VOICE_DIST_INTERVAL then
            state.voiceTimer = 0
            updateVoiceDistances()
        end

        local isHost = (state.role == "host")
        npcs.sendHostBatch(dt, isHost, state.connected)
        quests.tick(dt, state.clock, isHost, state.connected)
        world.tick(dt, state.clock, isHost, state.connected)
        scenes.tick(dt, state.clock, isHost, state.connected)
        appearance.tick(dt, state.connected)
        cyberware.tick(dt, state.connected, sync.peers, puppets, npcs, combat.friendlyFire)
        combat.tick(dt, state.connected, state.lastWeapon, sync.peers, nil, npcs.mirrors, hud, state.localId, ui.name, puppets)
        debuglab.tick(dt, state.clock, puppets, npcs, vehicles)
        puppets.update(dt, state.clock, ui.interpDelayMs, vehicles)
        vehicles.update(dt, state.clock)
        npcs.update(dt, state.clock)
    end

    local ms = (os.clock() - t0) * 1000.0
    state.avgFrameMs = state.avgFrameMs * 0.92 + ms * 0.08
    state.frameIdx = (state.frameIdx % 120) + 1
    state.frameSamples[state.frameIdx] = ms
    state.gcTimer = state.gcTimer + (dt or 0.016)
    if state.gcTimer >= 1.0 then
        local elapsed = state.gcTimer
        state.gcTimer = 0.0
        local curKb = collectgarbage("count")
        state.gcRateKb = (curKb - (state.lastGcKb or curKb)) / math.max(0.1, elapsed)
        state.gcKb = curKb
        state.lastGcKb = curKb
        local n = #state.frameSamples
        if n > 0 then
            local tmp = {}
            local mx = 0.0
            for i = 1, n do
                local v = state.frameSamples[i] or 0.0
                tmp[i] = v
                if v > mx then mx = v end
            end
            table.sort(tmp)
            local p95Idx = math.max(1, math.min(n, math.ceil(n * 0.95)))
            state.p95FrameMs = tmp[p95Idx] or 0.0
            state.maxFrameMs = mx
        end
    end
end)

registerForEvent("onShutdown", function()
    debuglab.cleanup(puppets, npcs, vehicles)
    savePrefs()
    if nativeAvailable() then pcall(NightLink_VoiceEnable, false) end
    doDisconnect()
end)
