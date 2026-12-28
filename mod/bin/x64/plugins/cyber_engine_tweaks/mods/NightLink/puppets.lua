-- NightLink v1.2.0 - Remote player puppet manager (Codeware DynamicEntitySystem)
-- Supports selectable non-story combat NPC presets, gender-specific puppets, clothing sync,
-- weapon swaps, directional armed strafing, 60 Hz LookAt aim tracking, and clean vehicle seating.

local M = {}

M.TAG = "nightlink_puppet"
M.CANDIDATES = {
    -- Custom V-body puppet records (nightlink_v_puppet.archive + TweakXL ReactionPresets.NoReaction)
    -- followed by NoReaction combat NPC presets and vanilla fallbacks.
    F = {
        "Character.NightLinkPuppetF",
        "Character.NightLinkMercF",
        "Character.afterlife_merc_netrunner_w_hard",
        "Character.afterlife_merc_solo_w_hard",
        "Character.mox_elite2_fmelee2_katana_wa",
        "Character.mox_grunt1_ranged1_lexington_wa",
        "Character.tyger_claws_gangster1_ranged1_lexington_wa",
        "Character.tyger_claws_gangster1_ranged1_saratoga_wa",
        "Character.militech_ranger1_ranged1_saratoga_wa",
        "Character.valentinos_grunt1_ranged1_nue_wa",
        "Character.maelstrom_grunt1_ranged1_lexington_wa",
        "Character.scavenger_grunt1_ranged1_lexington_wa",
        "Character.sixth_street_grunt1_ranged1_lexington_wa",
        "Character.kab_tyger_claws_gangster1_ranged1_copperhead_ma",
    },
    M = {
        "Character.NightLinkPuppetM",
        "Character.NightLinkMercM",
        "Character.kab_tyger_claws_gangster1_ranged1_copperhead_ma",
        "Character.afterlife_merc_solo_m_hard",
        "Character.afterlife_merc_netrunner_m_hard",
        "Character.militech_ranger1_ranged1_saratoga_ma",
        "Character.valentinos_grunt1_ranged1_nue_ma",
        "Character.mox_grunt1_ranged1_lexington_ma",
        "Character.maelstrom_grunt1_ranged1_lexington_ma",
        "Character.scavenger_grunt1_ranged1_lexington_ma",
    },
}

M.PRESETS = {
    { label = "V (Player Body)", F = "Character.NightLinkPuppetF", M = "Character.NightLinkPuppetM" },
    { label = "Afterlife Netrunner", F = "Character.NightLinkMercF", M = "Character.NightLinkMercM" },
    { label = "Militech Soldier", F = "Character.NightLinkMilitechF", M = "Character.NightLinkMilitechM" },
    { label = "Mox Guard", F = "Character.NightLinkMoxF", M = "Character.NightLinkMoxM" },
    { label = "Valentinos Solo", F = "Character.NightLinkValentinosF", M = "Character.NightLinkValentinosM" },
}

local vBodySetupDone = false
local function ensureVBodyTweakSetup()
    if vBodySetupDone then return end
    vBodySetupDone = true
    local defs = {
        { rec = "Character.NightLinkPuppetF", src = "Character.TPP_Player_Cutscene_Female", path = "nightlink\\puppet\\v_female.ent" },
        { rec = "Character.NightLinkPuppetM", src = "Character.TPP_Player_Cutscene_Male", path = "nightlink\\puppet\\v_male.ent" },
    }
    for _, d in ipairs(defs) do
        pcall(function()
            if not TweakDB:GetRecord(d.rec) then return end
            local appName = TweakDB:GetFlat(d.src .. ".appearanceName")
            if appName ~= nil then
                TweakDB:SetFlat(d.rec .. ".appearanceName", appName)
            end
            local srcGenders = TweakDB:GetFlat(d.src .. ".genders")
            if type(srcGenders) == "table" and #srcGenders > 0 then
                local ids = {}
                for i, g in ipairs(srcGenders) do
                    local gName = d.rec .. "_gender" .. tostring(i)
                    TweakDB:CloneRecord(gName, g)
                    TweakDB:SetFlat(gName .. ".entity", d.path)
                    table.insert(ids, TweakDBID.new(gName))
                end
                TweakDB:SetFlat(d.rec .. ".genders", ids)
            end
            TweakDB:Update(d.rec)
        end)
    end
end

M.pvpMode = false
M.puppets = {} -- [peerId] = { id, gender, presetIdx, lookItems, pendingLook, ... }
M.pendingMeta = {} -- [peerId] = { gender, presetIdx, lookItems, weapon } buffered before first state packet spawns puppet
M.resolvedRecord = {}

local function resolveRecord(gender, presetIdx)
    ensureVBodyTweakSetup()
    gender = (gender == "M") and "M" or "F"
    local pIdx = tonumber(presetIdx) or 1
    if pIdx < 1 or pIdx > #M.PRESETS then pIdx = 1 end
    -- Always honor explicit preset selection (1..5) first
    local preset = M.PRESETS[pIdx]
    local cand = preset and preset[gender]
    if cand then
        local okP, recP = pcall(function() return TweakDB:GetRecord(cand) end)
        if okP and recP then return cand end
    end
    if M.resolvedRecord[gender] then return M.resolvedRecord[gender] end
    for _, recName in ipairs(M.CANDIDATES[gender]) do
        local ok, rec = pcall(function() return TweakDB:GetRecord(recName) end)
        if ok and rec then
            M.resolvedRecord[gender] = recName
            return recName
        end
    end
    local fallback = M.CANDIDATES[gender][1]
    M.resolvedRecord[gender] = fallback
    return fallback
end

local function lerpAngleDeg(a, b, t)
    local diff = ((b - a + 540.0) % 360.0) - 180.0
    return a + diff * t
end

local function applyAttitude(ent)
    local player = Game.GetPlayer()
    if not (player and ent) then return end
    pcall(function()
        local pa = player:GetAttitudeAgent()
        local ea = ent:GetAttitudeAgent()
        if pa and ea then
            -- ALWAYS use AIA_Neutral: never AIA_Friendly (locks trigger) and never AIA_Hostile
            -- (makes the NPC freak out, aggro, and fire real AI bullets at the player!).
            ea:SetAttitudeTowards(pa, EAIAttitude.AIA_Neutral)
            pa:SetAttitudeTowards(ea, EAIAttitude.AIA_Neutral)
        end
    end)
end

local function makeFriendly(ent)
    applyAttitude(ent)
end

function M.setPvpMode(on)
    M.pvpMode = (on == true)
    for _, p in pairs(M.puppets) do
        if p and p.id then
            local ent = Game.FindEntityByID(p.id)
            if ent then applyAttitude(ent) end
        end
    end
end

local function neutralizePuppetAI(ent, p)
    if p.moveOff then return end
    local disableNames = {
        "moveComponent",
        "movePoliciesComponent",
        "AIComponent",
        "ReactionManager",
        "SenseComponent",
        "TargetTracker",
        "HitReactionComponent",
        "StimBroadcasterComponent",
    }
    local disabledCount = 0
    for _, name in ipairs(disableNames) do
        local ok, comp = pcall(function() return ent:FindComponentByName(CName.new(name)) end)
        if ok and comp then
            pcall(function() comp:Toggle(false) end)
            disabledCount = disabledCount + 1
        end
    end
    for _, tname in ipairs({ "moveComponent", "movePoliciesComponent" }) do
        pcall(function()
            local comp = ent:FindComponentByType(tname)
            if comp then comp:Toggle(false) end
        end)
    end
    pcall(function()
        local ai = ent:GetAIControllerComponent()
        if ai then ai:Toggle(false) end
    end)
    pcall(function()
        Game.GetGodModeSystem():AddGodMode(ent:GetEntityID(), gameGodModeType.Immortal, CName.new("nightlink"))
    end)
    p.moveOff = true
end

local function setPuppetTransform(ent, x, y, z, yaw)
    if NightLinkBridge and NightLinkBridge.ApplyEntityTransform then
        local okB, resB = pcall(function() return NightLinkBridge.ApplyEntityTransform(ent, x, y, z, yaw) end)
        if okB and resB then return true end
    end
    return pcall(function()
        local wt = WorldTransform.new()
        wt:SetPosition(Vector4.new(x, y, z, 1))
        wt:SetOrientationEuler(EulerAngles.new(0, 0, yaw))
        ent:SetWorldTransform(wt)
    end)
end

local function makeAnimFeature(names)
    for _, name in ipairs(names) do
        local ok, obj = pcall(function() return NewObject(name) end)
        if ok and obj then return obj end
        local cls = _G[name]
        if cls and cls.new then
            local ok2, obj2 = pcall(cls.new)
            if ok2 and obj2 then return obj2 end
        end
    end
    return nil
end

local function animDbg(msg)
    -- Silenced for release; re-enable file append only when diagnosing live animations.
end

local function setAnimWrapper(ent, name, weight)
    local ok, err = pcall(function()
        AnimationControllerComponent.SetAnimWrapperWeightOnOwnerAndItems(ent, CName.new(name), weight)
    end)
    if not ok then
        local ok2, err2 = pcall(function()
            AnimationControllerComponent.SetAnimWrapperWeight(ent, CName.new(name), weight)
        end)
        if not ok2 then
            animDbg("wrapper FAIL " .. tostring(name) .. "=" .. tostring(weight) .. " err=" .. tostring(err) .. " / " .. tostring(err2))
        end
    end
end

local function setNpcStateEnum(p, ent, key, enumVal, force)
    local okE, val = pcall(EnumInt, enumVal)
    if not okE or val == nil then
        animDbg("EnumInt FAIL " .. tostring(key) .. " err=" .. tostring(val))
        return
    end
    p.npcStates = p.npcStates or {}
    if not force and p.npcStates[key] == val then return end
    p.npcStates[key] = val
    local ok, err = pcall(function()
        local f = makeAnimFeature({ "animAnimFeature_NPCState", "AnimFeature_NPCState" })
        if not f then error("no AnimFeature_NPCState") end
        f.state = val
        AnimationControllerComponent.ApplyFeature(ent, CName.new(key), f)
    end)
    if not ok then
        animDbg("npcState FAIL " .. tostring(key) .. "=" .. tostring(val) .. " err=" .. tostring(err))
    end
end

local function setEnumField(obj, field, enumName, intVal)
    local ok = pcall(function() obj[field] = Enum.new(enumName, intVal) end)
    if not ok then
        local ok2, err2 = pcall(function() obj[field] = intVal end)
        if not ok2 then
            animDbg("setEnum FAIL " .. tostring(enumName) .. "." .. tostring(field) .. "=" .. tostring(intVal) .. " err=" .. tostring(err2))
        end
    end
end

local function tickActionFeature(p, ent, key, active, dt, startup, recovery)
    p.act = p.act or {}
    local a = p.act[key] or { state = 0, clock = 0 }
    p.act[key] = a
    a.clock = a.clock + (dt or 0)
    local want = a.state
    if active then
        if a.state == 0 or a.state == 3 then
            want = 1
        elseif a.state == 1 and a.clock >= (startup or 0.08) then
            want = 2
        end
    else
        if a.state == 1 or a.state == 2 then
            want = 3
        elseif a.state == 3 and a.clock >= (recovery or 0.25) then
            want = 0
        end
    end
    if want == a.state then return end
    a.state, a.clock = want, 0
    local ok, err = pcall(function()
        a.f = a.f or makeAnimFeature({ "animAnimFeature_AIAction", "AnimFeature_AIAction" })
        if not a.f then error("no AnimFeature_AIAction") end
        a.f.state = want
        pcall(function() a.f.stateDuration = (want == 1 and (startup or 0.08)) or (recovery or 0.25) end)
        AnimationControllerComponent.ApplyFeature(ent, CName.new(key), a.f)
    end)
    animDbg(tostring(key) .. "->" .. tostring(want) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

local function tickReloadAction(p, ent, active, dt)
    p.act = p.act or {}
    local a = p.act.ReloadAction or { state = 0, clock = 0 }
    p.act.ReloadAction = a
    a.clock = a.clock + (dt or 0)
    local want = a.state
    if a.state == 0 then
        if active then want = 1 end
    elseif a.state == 1 then
        if a.clock >= 0.33 then want = 2 end
    elseif a.state == 2 then
        if a.clock >= 0.54 and not active then want = 3 end
    elseif a.state == 3 then
        if a.clock >= 1.00 then want = 0 end
    end
    if want == a.state then return end
    a.state, a.clock = want, 0
    local ok, err = pcall(function()
        a.f = a.f or makeAnimFeature({ "animAnimFeature_AIAction", "AnimFeature_AIAction" })
        if not a.f then error("no AnimFeature_AIAction") end
        a.f.state = want
        local dur = (want == 1 and 0.33) or (want == 2 and 0.54) or 1.00
        pcall(function() a.f.stateDuration = dur end)
        AnimationControllerComponent.ApplyFeature(ent, CName.new("ReloadAction"), a.f)

        local wpn = p.weaponObj or (ts and ts:GetItemInSlot(ent, TweakDBID.new("AttachmentSlots.WeaponRight")))
        if wpn then
            if want == 2 then
                p.ownerF = p.ownerF or makeAnimFeature({ "AnimFeature_OwnerType" })
                if p.ownerF then
                    p.ownerF.ownerEnum = 1
                    AnimationControllerComponent.ApplyFeature(wpn, CName.new("OwnerType"), p.ownerF)
                    AnimationControllerComponent.ApplyFeature(wpn, CName.new("Owner"), p.ownerF)
                end
            end
            AnimationControllerComponent.ApplyFeature(wpn, CName.new("ReloadAction"), a.f)
            if want == 1 then
                pcall(function() AnimationControllerComponent.PushEventToObjAndItems(ent, CName.new("Reload")) end)
                pcall(function() WeaponObject.TriggerWeaponEffects(wpn, gamedataFxAction.EnterReload) end)
            elseif want == 3 then
                pcall(function() WeaponObject.TriggerWeaponEffects(wpn, gamedataFxAction.ExitReload) end)
            end
        end
    end)
    animDbg("ReloadAction->" .. tostring(want) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

local function updateStanceAndExplore(p, ent, crouch, sliding, jumping, sprinting, dt)
    local wantCrouch = crouch or sliding
    if p.lastCrouch ~= wantCrouch then
        p.lastCrouch = wantCrouch
        local stanceEnum = wantCrouch and gamedataNPCStanceState.Crouch or gamedataNPCStanceState.Stand
        pcall(NPCPuppet.ChangeStanceState, ent, stanceEnum)
        setNpcStateEnum(p, ent, "stanceState", stanceEnum)
        setAnimWrapper(ent, "stealthLocomotion", wantCrouch and 1.0 or 0.0)
        setAnimWrapper(ent, "inCrouch", wantCrouch and 1.0 or 0.0)
    end

    -- Jump / land exploration feature (use moveExplorationType.Jump enum, not hardcoded 1)
    if jumping then
        p.landTimer = 0.25
        if p.lastJumpState ~= 1 then
            p.lastJumpState = 1
            pcall(function()
                p.explo = p.explo or makeAnimFeature({ "animAnimFeature_NPCExploration", "AnimFeature_NPCExploration" })
                if p.explo then
                    local okE = pcall(function() p.explo.explorationType = moveExplorationType.Jump end)
                    if not okE then
                        setEnumField(p.explo, "explorationType", "moveExplorationType", EnumInt(moveExplorationType.Jump))
                    end
                    p.explo.state = 1
                    p.explo.movementType = sprinting and 2 or 0
                    AnimationControllerComponent.ApplyFeature(ent, CName.new("exploration"), p.explo)
                end
            end)
        end
    elseif (p.landTimer or 0) > 0 then
        p.landTimer = p.landTimer - (dt or 0)
        local targetState = (p.landTimer > 0) and 2 or 0
        if p.lastJumpState ~= targetState then
            p.lastJumpState = targetState
            pcall(function()
                p.explo = p.explo or makeAnimFeature({ "animAnimFeature_NPCExploration", "AnimFeature_NPCExploration" })
                if p.explo then
                    local et = (targetState > 0) and moveExplorationType.Jump or moveExplorationType.None
                    local okE = pcall(function() p.explo.explorationType = et end)
                    if not okE then
                        setEnumField(p.explo, "explorationType", "moveExplorationType", EnumInt(et))
                    end
                    p.explo.state = targetState
                    p.explo.movementType = 0
                    AnimationControllerComponent.ApplyFeature(ent, CName.new("exploration"), p.explo)
                end
            end)
        end
    end
end

local function resolveWeaponType(recName)
    if not recName or recName == "" or recName == "none" then return nil end
    local ok, wt = pcall(function()
        local rec = TweakDBInterface.GetWeaponItemRecord(TweakDBID.new(recName))
        if rec then
            local it = rec:ItemType()
            if it then
                local n = NameToString(it:Name())
                if n and n ~= "" then return n end
            end
        end
        return nil
    end)
    if ok and wt and wt ~= "" then return wt end
    local lw = string.lower(recName)
    if string.find(lw, "revolver", 1, true) then return "Wea_Revolver" end
    if string.find(lw, "shotgun", 1, true) then return "Wea_Shotgun" end
    if string.find(lw, "sniper", 1, true) then return "Wea_SniperRifle" end
    if string.find(lw, "smg", 1, true) or string.find(lw, "pulsar", 1, true) or string.find(lw, "shingen", 1, true) then return "Wea_SubmachineGun" end
    if string.find(lw, "rifle", 1, true) or string.find(lw, "copperhead", 1, true) or string.find(lw, "ajax", 1, true) then return "Wea_Rifle" end
    if string.find(lw, "katana", 1, true) then return "Wea_Katana" end
    if string.find(lw, "knife", 1, true) then return "Wea_Knife" end
    return "Wea_Handgun"
end

local function updateCombatUpperBody(p, ent, weaponDrawn, aiming, shooting, reloading, melee, dt)
    local activeShotPulse = (p.shotPulseTimer or 0) > 0
    if activeShotPulse then
        p.shotPulseTimer = math.max(0, p.shotPulseTimer - (dt or 0))
    end
    local isShooting = shooting or activeShotPulse
    local isAiming = aiming or isShooting

    if isAiming then
        p.raiseHoldTimer = 1.2
    elseif reloading then
        p.raiseHoldTimer = 0
    elseif (p.raiseHoldTimer or 0) > 0 then
        p.raiseHoldTimer = math.max(0, p.raiseHoldTimer - (dt or 0))
    end
    local gunRaised = isAiming or ((p.raiseHoldTimer or 0) > 0)

    local inCombat = weaponDrawn or gunRaised or reloading or melee
    if inCombat and not p.wrapType then
        local wt = resolveWeaponType(p.weapon) or "Wea_Handgun"
        setAnimWrapper(ent, wt, 1.0)
        p.wrapType = wt
    elseif not inCombat and p.wrapType then
        setAnimWrapper(ent, p.wrapType, 0.0)
        p.wrapType = nil
    end
    p.lastInCombat = inCombat
    if p.lastCombat ~= inCombat then
        p.lastCombat = inCombat
        local hlEnum = inCombat and gamedataNPCHighLevelState.Combat or gamedataNPCHighLevelState.Relaxed
        pcall(NPCPuppet.ChangeHighLevelState, ent, hlEnum)
        setNpcStateEnum(p, ent, "highLevelState", hlEnum)
        setAnimWrapper(ent, "combatLocomotion", inCombat and 1.0 or 0.0)
        animDbg("combat=" .. tostring(inCombat) .. " hl=" .. tostring(EnumInt(hlEnum)) .. " wt=" .. tostring(p.wrapType))
    end

    local ubEnum = gamedataNPCUpperBodyState.Normal
    local ubLabel = "Normal"
    if reloading then
        ubEnum = gamedataNPCUpperBodyState.Reload
        ubLabel = "Reload"
    elseif isShooting then
        ubEnum = gamedataNPCUpperBodyState.Shoot
        ubLabel = "Shoot"
    elseif gunRaised then
        ubEnum = gamedataNPCUpperBodyState.Aim
        ubLabel = "Aim"
    end
    p.lastUpperEnum = ubEnum
    if p.lastUpperLabel ~= ubLabel then
        p.lastUpperLabel = ubLabel
        pcall(NPCPuppet.ChangeUpperBodyState, ent, ubEnum)
        animDbg("upperBody->" .. ubLabel .. "(" .. tostring(EnumInt(ubEnum)) .. ")")
    end
    setNpcStateEnum(p, ent, "upperBodyState", ubEnum)

    local activeQh = (p.qhAnimTimer or 0) > 0
    if activeQh then
        p.qhAnimTimer = math.max(0, p.qhAnimTimer - (dt or 0))
    end
    tickActionFeature(p, ent, "QuickhackAction", activeQh and not reloading, dt, 0.12, 0.30)

    -- Keep Aim distinct from Shoot: only activate ShootAction when actually firing
    tickActionFeature(p, ent, "ShootAction", isShooting and not reloading, dt, 0.08, 0.25)
    tickReloadAction(p, ent, reloading, dt)

    if melee and not p.lastMelee then
        pcall(function()
            local ts = Game.GetTransactionSystem()
            local wpn = ts and ts:GetItemInSlot(ent, TweakDBID.new("AttachmentSlots.WeaponRight")) or ent
            AnimationControllerComponent.PushEvent(wpn, CName.new("Attack"))
        end)
    end
    p.lastMelee = melee
end

local function applyLocomotion(ent, p, speed, useNormalTree, dt)
    pcall(function()
        p.locoCrowd = p.locoCrowd or makeAnimFeature({ "animAnimFeature_CrowdLocomotion", "AnimFeature_CrowdLocomotion" })
        if useNormalTree then
            if p.locoCrowd then
                p.locoCrowd.isCrowd = false
                p.locoCrowd.speed = 0
                AnimationControllerComponent.ApplyFeature(ent, CName.new("crowd_locomotion"), p.locoCrowd)
            end
            p.lastMoving = (speed > 0.15)
            local locoT = gamedataNPCLocomotionMode or gamedataLocomotionMode
            local locoEnum = locoT and (p.lastMoving and locoT.Moving or locoT.Static) or nil
            if locoEnum then setNpcStateEnum(p, ent, "locomotionMode", locoEnum) end
            p.locoNorm = p.locoNorm or makeAnimFeature({ "animAnimFeature_Locomotion", "AnimFeature_Locomotion" })
            if p.locoNorm then
                local moving = speed >= 0.25
                local style = 0
                if speed >= 4.2 then style = 4      -- run
                elseif speed >= 2.2 then style = 3  -- jog
                elseif moving then style = 2        -- walk
                end
                local actionCode = 0
                if moving then
                    local rad = (p.yaw or 0) * math.pi / 180.0
                    local fx, fy = -math.sin(rad), math.cos(rad)
                    local rx, ry = math.cos(rad), math.sin(rad)
                    local fwd = (p.vx or 0) * fx + (p.vy or 0) * fy
                    local right = (p.vx or 0) * rx + (p.vy or 0) * ry
                    if math.abs(fwd) >= math.abs(right) then
                        actionCode = (fwd >= 0.0) and 3 or 6 -- Forward (3) / Backward (6)
                    else
                        actionCode = (right >= 0.0) and 9 or 8 -- StrafeRight (9) / StrafeLeft (8)
                    end
                end
                p.locoTime = moving and ((p.locoTime or 0) + (dt or 0)) or 0
                setEnumField(p.locoNorm, "action", "animMotionTableAction", actionCode)
                setEnumField(p.locoNorm, "style", "animLocomotion_Style", style)
                p.locoNorm.animationPlaybackTime = p.locoTime
                p.locoNorm.speedProgress = math.min(speed / 7.0, 1.0)
                AnimationControllerComponent.ApplyFeature(ent, CName.new("locomotion"), p.locoNorm)
            end
        else
            p.locoCrowdAnim = p.locoCrowdAnim or makeAnimFeature({ "animAnimFeature_Crowd", "AnimFeature_Crowd" })
            if not (p.locoCrowd and p.locoCrowdAnim) then return end

            p.locoCrowd.isCrowd = true
            p.locoCrowd.speed = speed
            AnimationControllerComponent.ApplyFeature(ent, CName.new("crowd_locomotion"), p.locoCrowd)

            local locoState, speedType = 0, 0
            if speed >= 4.8 then
                locoState, speedType = 5, 2 -- run
            elseif speed >= 2.8 then
                locoState, speedType = 4, 1 -- jog
            elseif speed >= 0.25 then
                locoState, speedType = 3, 1 -- walk
            end
            p.locoCrowdAnim.locomotionState = locoState
            p.locoCrowdAnim.speedType = speedType
            p.locoCrowdAnim.animScale = 1.0
            AnimationControllerComponent.ApplyFeature(ent, CName.new("crowdAnimFeature"), p.locoCrowdAnim)
        end
    end)
end

local function clearAimLookAt(p, ent)
    if not p.lookAtActive then return end
    p.lookAtActive = false
    if ent then
        if p.lookAtRefs then
            for _, ref in ipairs(p.lookAtRefs) do
                pcall(function()
                    local rm = LookAtRemoveEvent.new()
                    rm.lookAtRef = ref
                    rm.hasOutTransition = false
                    ent:QueueEvent(rm)
                end)
            end
        else
            pcall(function()
                ent:QueueEvent(LookAtRemoveAllEvent.new())
            end)
        end
    end
    p.lookAtRefs = nil
    p.lastLookTx, p.lastLookTy, p.lastLookTz = nil, nil, nil
    p.lastLookYaw, p.lastLookPitch = nil, nil
end

-- Delta-gated LookAt aim updates: only replaces LookAtAddEvent when target moved > 0.35m or angle > 2.5 deg.
local function updateAimLookAt(p, ent, active, dt)
    if not active then
        clearAimLookAt(p, ent)
        return
    end
    p.lookAtTimer = (p.lookAtTimer or 0) + (dt or 0)
    if p.lookAtActive and p.lookAtTimer < 0.05 then return end

    local yaw = p.yaw or 0
    local pitch = p.pitch or 0
    local yawRad = yaw * math.pi / 180.0
    local pitchRad = math.max(-1.2, math.min(1.2, pitch * math.pi / 180.0))
    local cp = math.cos(pitchRad)
    local fx = -math.sin(yawRad) * cp
    local fy = math.cos(yawRad) * cp
    local fz = math.sin(pitchRad)
    local tx = (p.x or 0) + fx * 25.0
    local ty = (p.y or 0) + fy * 25.0
    local tz = (p.z or 0) + 1.5 + fz * 25.0

    if p.lookAtActive and p.lastLookTx then
        local dx, dy, dz = tx - p.lastLookTx, ty - p.lastLookTy, tz - p.lastLookTz
        local dyaw = math.abs(((yaw - (p.lastLookYaw or yaw) + 540.0) % 360.0) - 180.0)
        local dpitch = math.abs(pitch - (p.lastLookPitch or pitch))
        if (dx * dx + dy * dy + dz * dz) < (0.35 * 0.35) and dyaw < 2.5 and dpitch < 2.5 then
            return
        end
    end

    p.lookAtTimer = 0
    p.lastLookTx, p.lastLookTy, p.lastLookTz = tx, ty, tz
    p.lastLookYaw, p.lastLookPitch = yaw, pitch
    local target = Vector4.new(tx, ty, tz, 1.0)
    pcall(function()
        if p.lookAtRefs then
            for _, ref in ipairs(p.lookAtRefs) do
                local rm = LookAtRemoveEvent.new()
                rm.lookAtRef = ref
                rm.hasOutTransition = false
                ent:QueueEvent(rm)
            end
        end
        local newRefs = {}
        for _, partName in ipairs({ "RightHand", "Eyes" }) do
            local ev = LookAtAddEvent.new()
            ev.bodyPart = CName.new(partName)
            ev:SetStaticTarget(target)
            ev.request.transitionSpeed = 120.0
            ev.request.hasOutTransition = false
            ev.request.limits.softLimitDegrees = 180.0
            ev.request.limits.hardLimitDegrees = 180.0
            ev.request.limits.hardLimitDistance = 1000.0
            ev.request.limits.backLimitDegrees = 180.0
            ev.request.calculatePositionInParentSpace = false
            ent:QueueEvent(ev)
            if ev.outLookAtRef then
                table.insert(newRefs, ev.outLookAtRef)
            end
        end
        p.lookAtRefs = newRefs
        p.lookAtActive = true
    end)
end

function M.pulseShot(peerId)
    local p = M.puppets[peerId]
    if not p then return end
    p.shotPulseTimer = 0.25
    p.raiseHoldTimer = 1.2
    local ent = p.id and Game.FindEntityByID(p.id)
    if not ent then return end
    pcall(function() AnimationControllerComponent.PushEventToObjAndItems(ent, CName.new("Shoot")) end)
    local wpn = p.weaponObj
    if not wpn then
        pcall(function()
            local ts = Game.GetTransactionSystem()
            if ts then wpn = ts:GetItemInSlot(ent, TweakDBID.new("AttachmentSlots.WeaponRight")) end
        end)
    end
    if wpn then
        pcall(function() WeaponObject.TriggerWeaponEffects(wpn, gamedataFxAction.Shoot) end)
    end
end

function M.pulseQuickhack(peerId)
    local p = M.puppets[peerId]
    if not p then return end
    p.qhAnimTimer = 1.6
    p.raiseHoldTimer = 1.6
    local ent = p.id and Game.FindEntityByID(p.id)
    if not ent then return end
    pcall(function() AnimationControllerComponent.PushEvent(ent, CName.new("QuickHack")) end)
    local okVfx = pcall(function()
        GameObjectEffectHelper.StartEffectEvent(ent, CName.new("fx_netrunner_hack"))
    end)
    if not okVfx then
        pcall(function()
            GameObjectEffectHelper.StartEffectEvent(ent, CName.new("hacking_loop"))
        end)
    end
end

function M.pulseHit(peerId)
    local p = M.puppets[peerId]
    if not (p and p.id) then return end
    local ent = Game.FindEntityByID(p.id)
    if not ent then return end
    pcall(function() NightLinkBridge.PlayHitReaction(ent) end)
    pcall(function() AnimationControllerComponent.PushEvent(ent, CName.new("hit")) end)
end

local function beginEquipWeapon(ent, p, recName)
    if not (ent and recName and recName ~= "") then return true end
    local attached = false
    pcall(function() attached = ent:IsAttached() == true end)
    if not attached then
        -- Retry next frame once entity is attached
        return false
    end

    local ts = Game.GetTransactionSystem()
    if not ts then return false end
    local slot = TweakDBID.new("AttachmentSlots.WeaponRight")

    if recName == "none" then
        if p and p.wrapType then
            setAnimWrapper(ent, p.wrapType, 0.0)
            p.wrapType = nil
        end
        p.weaponObj = nil
        p.waitingForWeapon = false
        pcall(function() ts:RemoveItemFromSlot(ent, slot, true, false, false) end)
        animDbg("holstered WeaponRight")
        return true
    end

    local tdbid = TweakDBID.new(recName)
    local okGive, errGive = pcall(function()
        local queryID = ItemID.CreateQuery(tdbid)
        if not ts:HasItem(ent, queryID) then
            local okBy = pcall(function() ts:GiveItemByTDBID(ent, tdbid, 1) end)
            if not okBy then
                ts:GiveItem(ent, ItemID.FromTDBID(tdbid), 1)
            end
        end
    end)
    if not okGive then
        animDbg("give FAIL " .. recName .. " err=" .. tostring(errGive))
    end

    local itemData = nil
    pcall(function() itemData = ts:GetItemDataByTDBID(ent, tdbid) end)
    if not itemData then
        -- Inventory commit can take 1 tick; retry next frame
        return false
    end

    local realItemID = itemData:GetID()
    pcall(function()
        if not ts:IsSlotEmpty(ent, slot) then
            ts:RemoveItemFromSlot(ent, slot, true, false, false)
        end
    end)

    local okAdd, errAdd = pcall(function() return ts:AddItemToSlot(ent, slot, realItemID) end)
    p.waitingForWeapon = okAdd and true or false
    p.weaponWaitFrames = 0
    p.pendingWeaponType = resolveWeaponType(recName)
    animDbg("beginEquip " .. recName .. " ok=" .. tostring(okAdd) .. " wt=" .. tostring(p.pendingWeaponType) .. (okAdd and "" or (" err=" .. tostring(errAdd))))
    return okAdd
end

local function pollWeaponAttached(ent, p)
    if not p.waitingForWeapon then return end
    p.weaponWaitFrames = (p.weaponWaitFrames or 0) + 1
    local ts = Game.GetTransactionSystem()
    if not ts then return end
    local slot = TweakDBID.new("AttachmentSlots.WeaponRight")
    local weaponObj = nil
    pcall(function() weaponObj = ts:GetItemInSlot(ent, slot) end)
    if weaponObj then
        p.waitingForWeapon = false
        p.weaponObj = weaponObj
        if p.wrapType and p.wrapType ~= p.pendingWeaponType then
            setAnimWrapper(ent, p.wrapType, 0.0)
        end
        local wt = p.pendingWeaponType or "Wea_Handgun"
        setAnimWrapper(ent, wt, 1.0)
        setAnimWrapper(ent, "combatLocomotion", 1.0)
        p.wrapType = wt
        pcall(function()
            p.ownerF = p.ownerF or makeAnimFeature({ "AnimFeature_OwnerType" })
            if p.ownerF then
                p.ownerF.ownerEnum = 1
                AnimationControllerComponent.ApplyFeature(weaponObj, CName.new("OwnerType"), p.ownerF)
                AnimationControllerComponent.ApplyFeature(weaponObj, CName.new("Owner"), p.ownerF)
            end
        end)
        -- Re-apply combat pose now that the weapon entity actually exists in WeaponRight
        local hlEnum = gamedataNPCHighLevelState.Combat
        local stanceEnum = p.lastCrouch and gamedataNPCStanceState.Crouch or gamedataNPCStanceState.Stand
        local locoT = gamedataNPCLocomotionMode or gamedataLocomotionMode
        local locoEnum = locoT and (p.lastMoving and locoT.Moving or locoT.Static) or nil
        local ubEnum = p.lastUpperEnum or gamedataNPCUpperBodyState.Aim
        pcall(NPCPuppet.ChangeHighLevelState, ent, hlEnum)
        pcall(NPCPuppet.ChangeStanceState, ent, stanceEnum)
        pcall(NPCPuppet.ChangeUpperBodyState, ent, ubEnum)
        setNpcStateEnum(p, ent, "highLevelState", hlEnum, true)
        setNpcStateEnum(p, ent, "stanceState", stanceEnum, true)
        if locoEnum then setNpcStateEnum(p, ent, "locomotionMode", locoEnum, true) end
        setNpcStateEnum(p, ent, "upperBodyState", ubEnum, true)
        animDbg("weapon ATTACHED inHand=true frames=" .. tostring(p.weaponWaitFrames) .. " wt=" .. wt .. " (pose re-applied)")
    elseif p.weaponWaitFrames >= 60 then
        p.waitingForWeapon = false
        animDbg("weapon ATTACH TIMEOUT after 60 frames (inHand=false)")
    end
end

local function applyClothingOnPuppet(ent, items)
    if not (ent and type(items) == "table") then return end
    for _, recName in ipairs(items) do
        pcall(function()
            NightLinkBridge.EquipVisualOnPuppet(ent, recName)
        end)
    end
end

function M.cleanupOrphans()
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if not (des and des:IsReady()) then return end
        local ids = des:GetTaggedIDs(CName.new(M.TAG))
        if not ids then return end
        local tracked = {}
        for _, p in pairs(M.puppets) do
            if p and p.id and p.id.hash then
                tracked[tostring(p.id.hash)] = true
            end
        end
        for _, eid in ipairs(ids) do
            if eid and eid.hash and not tracked[tostring(eid.hash)] then
                des:DeleteEntity(eid)
            end
        end
    end)
end

function M.spawn(peerId, x, y, z, yaw, gender, presetIdx)
    M.cleanupOrphans()
    local meta = M.pendingMeta[peerId]
    local prev = M.puppets[peerId]
    gender = (gender == "M" or gender == "F") and gender or (meta and meta.gender) or "F"
    if not (prev and prev.gender) and meta and meta.gender then
        gender = meta.gender
    end
    local pIdx = tonumber(presetIdx) or (prev and prev.presetIdx) or (meta and meta.presetIdx) or 1
    local keepWeapon = (prev and prev.weapon) or (meta and meta.weapon) or nil
    local keepItems = (prev and prev.lookItems) or (meta and meta.lookItems) or nil
    if prev then
        M.puppets[peerId] = nil
        pcall(function()
            local desPrev = Game.GetDynamicEntitySystem()
            if desPrev and prev.id then desPrev:DeleteEntity(prev.id) end
        end)
    end

    local okDes, des = pcall(function() return Game.GetDynamicEntitySystem() end)
    if not (okDes and des) then
        return false
    end

    local recName = resolveRecord(gender, pIdx)
    local spec = DynamicEntitySpec.new()
    local okRec = pcall(function() spec.recordID = TweakDBID.new(recName) end)
    if not okRec then
        spec.recordID = recName
    end
    spec.position = Vector4.new(x or 0, y or 0, (z or 0) + 0.05, 1)
    spec.orientation = EulerAngles.ToQuat(EulerAngles.new(0, 0, yaw or 0))
    spec.alwaysSpawned = true
    spec.spawnInView = true
    spec.active = true
    spec.persistState = false
    spec.persistSpawn = false
    spec.tags = { CName.new(M.TAG) }

    local ok, id = pcall(function() return des:CreateEntity(spec) end)
    if not (ok and id) then
        print("[NightLink] Puppet spawn failed: " .. tostring(id))
        return false
    end

    M.puppets[peerId] = {
        id = id,
        gender = gender,
        presetIdx = pIdx,
        lookItems = keepItems,
        pendingLook = (keepItems ~= nil),
        x = x or 0, y = y or 0, z = z or 0, yaw = yaw or 0, pitch = 0,
        tx = x or 0, ty = y or 0, tz = z or 0, tyaw = yaw or 0, tpitch = 0,
        vx = 0, vy = 0, vz = 0,
        flags = 0,
        weapon = keepWeapon,
        pendingWeapon = keepWeapon,
        lastStateAt = 0,
        animTimer = 0,
        threatTimer = 0,
        setupDone = false,
        loggedEnt = false,
        moveOff = false,
        loggedLoco = false,
        wasInVehicle = false,
        lookAtActive = false,
        peerId = peerId,
    }
    return true
end

function M.setState(peerId, x, y, z, yaw, vx, vy, vz, flags, now, pitch)
    local p = M.puppets[peerId]
    if not p then
        if not M.spawn(peerId, x, y, z, yaw, "F") then return end
        p = M.puppets[peerId]
    end
    p.tx, p.ty, p.tz, p.tyaw = x, y, z, yaw
    if pitch ~= nil then p.tpitch = pitch end
    p.vx, p.vy, p.vz = vx or 0, vy or 0, vz or 0
    p.flags = flags or 0
    p.lastStateAt = now or 0
end

function M.setLook(peerId, gender, items, presetIdx)
    peerId = tonumber(peerId)
    if not peerId then return end
    gender = (gender == "M") and "M" or "F"
    local pIdx = tonumber(presetIdx) or 1
    M.pendingMeta[peerId] = M.pendingMeta[peerId] or {}
    M.pendingMeta[peerId].gender = gender
    M.pendingMeta[peerId].presetIdx = pIdx
    M.pendingMeta[peerId].lookItems = items
    local p = M.puppets[peerId]
    if not p then return end
    if p.gender ~= gender or (p.presetIdx or 1) ~= pIdx then
        -- Defer respawn by 0.1s so DeleteEntity commits before CreateEntity
        if p.id then
            local ent = Game.FindEntityByID(p.id)
            if ent then clearAimLookAt(p, ent) end
            pcall(function()
                local des = Game.GetDynamicEntitySystem()
                if des then des:DeleteEntity(p.id) end
            end)
            p.id = nil
        end
        p.gender = gender
        p.presetIdx = pIdx
        p.cooldown = 0.1
        p.missingTimer = 0
        p.setupDone = false
        return
    end
    p.lookItems = items
    p.pendingLook = true
end

function M.setWeapon(peerId, recName)
    M.pendingMeta[peerId] = M.pendingMeta[peerId] or {}
    M.pendingMeta[peerId].weapon = recName
    local p = M.puppets[peerId]
    if not p then return end
    if p.weapon == recName then return end
    p.weapon = recName
    p.pendingWeapon = recName
end

function M.setWeapons(peerId, rightRec, leftRec)
    M.setWeapon(peerId, rightRec)
    local p = M.puppets[peerId]
    if not p then
        M.pendingMeta[peerId] = M.pendingMeta[peerId] or {}
        M.pendingMeta[peerId].leftWeapon = leftRec
        return
    end
    if p.leftWeapon == leftRec then return end
    p.leftWeapon = leftRec
    local ent = p.id and Game.FindEntityByID(p.id)
    if not ent then return end
    if not leftRec or leftRec == "" or leftRec == "none" then
        pcall(function()
            local ts = Game.GetTransactionSystem()
            local slot = TweakDBID.new("AttachmentSlots.WeaponLeft")
            if ts and not ts:IsSlotEmpty(ent, slot) then
                ts:RemoveItemFromSlot(ent, slot, true, false, false)
            end
        end)
        return
    end
    pcall(function()
        local ts = Game.GetTransactionSystem()
        local tdbid = TweakDBID.new(leftRec)
        local qid = ItemID.CreateQuery(tdbid)
        if not ts:HasItem(ent, qid) then ts:GiveItemByTDBID(ent, tdbid, 1) end
        local data = ts:GetItemDataByTDBID(ent, tdbid)
        if data then
            local slot = TweakDBID.new("AttachmentSlots.WeaponLeft")
            if not ts:IsSlotEmpty(ent, slot) then ts:RemoveItemFromSlot(ent, slot, true, false, false) end
            ts:AddItemToSlot(ent, slot, data:GetID())
        end
    end)
end

function M.despawn(peerId)
    M.pendingMeta[peerId] = nil
    local p = M.puppets[peerId]
    if not p then return end
    if p.id then
        local ent = Game.FindEntityByID(p.id)
        if ent then clearAimLookAt(p, ent) end
    end
    M.puppets[peerId] = nil
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des and p.id then des:DeleteEntity(p.id) end
    end)
end

function M.clearAll()
    M.pendingMeta = {}
    for peerId in pairs(M.puppets) do
        M.puppets[peerId] = nil
    end
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des then des:DeleteTagged(CName.new(M.TAG)) end
    end)
end

local function hasBit(flags, mask)
    return (math.floor((flags or 0) / mask) % 2) == 1
end

function M.update(dt, now, interpDelayMs, vehicles)
    local tp = Game.GetTeleportationFacility()
    if not tp then return end
    local alpha = math.min(1.0, (dt or 0.016) * 14.0)
    local delay = tonumber(interpDelayMs) or 60
    local useNativeInterp = (type(NightLink_GetInterpState) == "function")

    for peerId, p in pairs(M.puppets) do
        if p.cooldown and p.cooldown > 0 then
            p.cooldown = p.cooldown - (dt or 0)
            if p.cooldown <= 0 then
                p.cooldown = nil
                M.spawn(peerId, p.x, p.y, p.z, p.yaw, p.gender, p.presetIdx)
            end
        elseif p.id then
        local ent = Game.FindEntityByID(p.id)
        if not ent then
            local okD, des = pcall(function() return Game.GetDynamicEntitySystem() end)
            if okD and des then
                local okE, e = pcall(function() return des:GetEntity(p.id) end)
                if okE and e then ent = e end
            end
        end
        if ent then
            p.missingTimer = 0
            local attached = false
            pcall(function() attached = ent:IsAttached() == true end)
            if attached and not p.setupDone then
                makeFriendly(ent)
                neutralizePuppetAI(ent, p)
                p.setupDone = true
            end
            if attached and p.pendingLook then
                applyClothingOnPuppet(ent, p.lookItems)
                p.pendingLook = false
            end
            if attached and p.pendingWeapon then
                if beginEquipWeapon(ent, p, p.pendingWeapon) then
                    p.pendingWeapon = nil
                end
            end
            if attached and p.waitingForWeapon then
                pollWeaponAttached(ent, p)
            end

            -- Prefer C++ timestamped snapshot interpolation buffer when available
            local gotInterp = false
            if useNativeInterp then
                local okI, raw = pcall(NightLink_GetInterpState, peerId, delay)
                if okI and type(raw) == "string" and raw ~= "" then
                    local parts = {}
                    local start = 1
                    while true do
                        local idx = string.find(raw, "|", start, true)
                        if not idx then table.insert(parts, string.sub(raw, start)); break end
                        table.insert(parts, string.sub(raw, start, idx - 1))
                        start = idx + 1
                    end
                    if #parts >= 9 then
                        p.tx, p.ty, p.tz = tonumber(parts[1]) or p.tx, tonumber(parts[2]) or p.ty, tonumber(parts[3]) or p.tz
                        p.tyaw = tonumber(parts[4]) or p.tyaw
                        p.tpitch = tonumber(parts[5]) or p.tpitch or 0
                        p.vx, p.vy, p.vz = tonumber(parts[6]) or p.vx, tonumber(parts[7]) or p.vy, tonumber(parts[8]) or p.vz
                        p.flags = tonumber(parts[9]) or p.flags
                        p.x, p.y, p.z, p.yaw, p.pitch = p.tx, p.ty, p.tz, p.tyaw, p.tpitch
                        gotInterp = true
                    end
                end
            end

            local inVehicle = hasBit(p.flags, 2)
            if inVehicle then
                clearAimLookAt(p, ent)
                local v = vehicles and vehicles.vehicles and vehicles.vehicles[peerId]
                local vehEnt = v and v.id and Game.FindEntityByID(v.id)
                if v and vehEnt then
                    if not p.wasInVehicle then
                        p.wasInVehicle = true
                        setAnimWrapper(ent, "inVehicle", 1.0)
                        setAnimWrapper(ent, "seat_front_left", 1.0)
                        setNpcStateEnum(p, ent, "stanceState", gamedataNPCStanceState.Stand, true)
                    end
                    local vyaw = v.yaw or p.tyaw or 0
                    local rad = vyaw * math.pi / 180.0
                    local lx, ly = -math.cos(rad), -math.sin(rad)
                    local sx = (v.x or p.tx) + lx * 0.42
                    local sy = (v.y or p.ty) + ly * 0.42
                    local sz = (v.z or p.tz) + 0.48
                    local okV = setPuppetTransform(ent, sx, sy, sz, vyaw)
                    if not okV then
                        pcall(function()
                            tp:Teleport(ent, Vector4.new(sx, sy, sz, 1), EulerAngles.new(0, 0, vyaw))
                        end)
                    end
                else
                    -- Vehicle not streamed yet: keep puppet cleanly hidden below ground
                    local okV = setPuppetTransform(ent, p.tx, p.ty, p.tz - 6.0, p.tyaw)
                    if not okV then
                        pcall(function()
                            tp:Teleport(ent, Vector4.new(p.tx, p.ty, p.tz - 6.0, 1), EulerAngles.new(0, 0, p.tyaw))
                        end)
                    end
                end
            else
                if p.wasInVehicle then
                    p.wasInVehicle = false
                    setAnimWrapper(ent, "inVehicle", 0.0)
                    setAnimWrapper(ent, "seat_front_left", 0.0)
                    p.lastCrouch = nil
                    setNpcStateEnum(p, ent, "stanceState", gamedataNPCStanceState.Stand, true)
                end

                if not gotInterp then
                    local age = math.max(0.0, math.min(0.15, (now or 0) - p.lastStateAt))
                    local gx = p.tx + p.vx * age
                    local gy = p.ty + p.vy * age
                    local gz = p.tz + p.vz * age
                    local dx, dy, dz = gx - p.x, gy - p.y, gz - p.z
                    if (dx * dx + dy * dy + dz * dz) > 400.0 then
                        p.x, p.y, p.z, p.yaw, p.pitch = gx, gy, gz, p.tyaw, (p.tpitch or 0)
                    else
                        p.x = p.x + dx * alpha
                        p.y = p.y + dy * alpha
                        p.z = p.z + dz * alpha
                        p.yaw = lerpAngleDeg(p.yaw, p.tyaw, alpha)
                        p.pitch = (p.pitch or 0) + ((p.tpitch or 0) - (p.pitch or 0)) * alpha
                    end
                end

                local crouch = hasBit(p.flags, 1)
                local aiming = hasBit(p.flags, 4)
                local weaponDrawn = hasBit(p.flags, 8)
                local shooting = hasBit(p.flags, 16)
                local downed = hasBit(p.flags, 32)
                local reloading = hasBit(p.flags, 64)
                local sliding = hasBit(p.flags, 128)
                local jumping = hasBit(p.flags, 256)
                local sprinting = hasBit(p.flags, 512)
                local melee = hasBit(p.flags, 1024)

                local renderZ = p.z
                local okTp, errTp = setPuppetTransform(ent, p.x, p.y, renderZ, p.yaw)
                if not okTp then
                    okTp, errTp = pcall(function()
                        tp:Teleport(ent, Vector4.new(p.x, p.y, renderZ, 1), EulerAngles.new(0, 0, p.yaw))
                    end)
                end

                local speed = math.sqrt((p.vx or 0) * (p.vx or 0) + (p.vy or 0) * (p.vy or 0))
                local useNormalTree = crouch or sliding or jumping or weaponDrawn or aiming or shooting or reloading or melee or downed
                updateStanceAndExplore(p, ent, crouch, sliding, jumping, sprinting, dt)
                updateCombatUpperBody(p, ent, weaponDrawn, aiming, shooting, reloading, melee, dt)
                applyLocomotion(ent, p, downed and 0.0 or speed, useNormalTree, dt)
                updateAimLookAt(p, ent, (aiming or shooting or ((p.shotPulseTimer or 0) > 0)) and not downed and not reloading, dt)

                p.threatTimer = (p.threatTimer or 0) + (dt or 0)
                if p.threatTimer >= 2.0 then
                    p.threatTimer = 0
                    pcall(function() NightLinkBridge.FeedPuppetThreat(ent, 35.0) end)
                end
            end
        else
            -- Watchdog: if the entity never resolved or was culled by the engine for >3s, respawn on next state packet
            p.missingTimer = (p.missingTimer or 0) + (dt or 0)
            if p.missingTimer > 3.0 then
                M.puppets[peerId] = nil
                pcall(function()
                    local des = Game.GetDynamicEntitySystem()
                    if des and p.id then des:DeleteEntity(p.id) end
                end)
            end
        end
        end
    end
end

return M
