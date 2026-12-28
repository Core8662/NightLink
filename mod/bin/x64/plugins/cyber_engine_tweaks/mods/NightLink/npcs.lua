-- NightLink v0.3 - Lightweight C++ batched NPC & Boss Health Sync.
-- Host scans hostile/boss NPCs at 10 Hz into a single compact NightLink_SendNpcBatch call;
-- Guests spawn/interpolate mirrored NPCs via Codeware DynamicEntitySystem and track Boss HP.

local M = {}

M.TAG = "nightlink_npc"
M.enabled = true
M.maxNpcs = 12
M.maxDist = 60.0
M.scanTimer = 0
M.SCAN_INTERVAL = 0.10 -- 10 Hz (keeps CPU overhead minimal)
M.STALE_SECONDS = 3.0

M.mirrors = {} -- [key] = { id, owner, netId, rec, x, y, z, yaw, tx, ty, tz, tyaw, hp, flags, lastAt }
M.bosses = {}  -- [key] = { rec, hp, lastAt }
M.hostActiveCount = 0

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

local function neutralizeMirrorAI(ent, m)
    if m.aiOff then return end
    local disableNames = {
        "moveComponent",
        "movePoliciesComponent",
        "AIComponent",
        "ReactionManager",
        "SenseComponent",
        "TargetTracker",
        "HitReactionComponent",
    }
    for _, name in ipairs(disableNames) do
        pcall(function()
            local comp = ent:FindComponentByName(CName.new(name))
            if comp then comp:Toggle(false) end
        end)
    end
    pcall(function()
        local ai = ent:GetAIControllerComponent()
        if ai then ai:Toggle(false) end
    end)
    m.aiOff = true
end

local function applyMirrorWalk(ent, m, speed)
    pcall(function()
        m.locoCrowd = m.locoCrowd or makeAnimFeature({ "animAnimFeature_CrowdLocomotion", "AnimFeature_CrowdLocomotion" })
        m.locoCrowdAnim = m.locoCrowdAnim or makeAnimFeature({ "animAnimFeature_Crowd", "AnimFeature_Crowd" })
        if not (m.locoCrowd and m.locoCrowdAnim) then return end
        m.locoCrowd.isCrowd = true
        m.locoCrowd.speed = speed
        AnimationControllerComponent.ApplyFeature(ent, CName.new("crowd_locomotion"), m.locoCrowd)
        local locoState, speedType = 0, 0
        if speed >= 4.5 then
            locoState, speedType = 5, 2
        elseif speed >= 2.5 then
            locoState, speedType = 4, 1
        elseif speed >= 0.25 then
            locoState, speedType = 3, 1
        end
        m.locoCrowdAnim.locomotionState = locoState
        m.locoCrowdAnim.speedType = speedType
        m.locoCrowdAnim.animScale = 1.0
        AnimationControllerComponent.ApplyFeature(ent, CName.new("crowdAnimFeature"), m.locoCrowdAnim)
    end)
end

local function hasBit(flags, mask)
    return (math.floor((flags or 0) / mask) % 2) == 1
end

local function lerpAngleDeg(a, b, t)
    local diff = ((b - a + 540.0) % 360.0) - 180.0
    return a + diff * t
end

function M.despawn(key)
    local m = M.mirrors[key]
    if not m then return end
    M.mirrors[key] = nil
    M.bosses[key] = nil
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des and m.id then des:DeleteEntity(m.id) end
    end)
end

function M.clearAll()
    for k in pairs(M.mirrors) do
        M.mirrors[k] = nil
    end
    M.bosses = {}
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des then des:DeleteTagged(CName.new(M.TAG)) end
    end)
end

function M.sendHostBatch(dt, isHost, connected)
    if not (M.enabled and isHost and connected) then
        M.hostActiveCount = 0
        return
    end
    if type(NightLink_SendNpcBatch) ~= "function" then return end

    M.scanTimer = M.scanTimer + (dt or 0)
    if M.scanTimer < M.SCAN_INTERVAL then return end
    M.scanTimer = 0

    local ok, batch = pcall(function()
        return NightLinkBridge.ScanNearbyHostileNPCs(M.maxNpcs, M.maxDist)
    end)
    if ok and type(batch) == "string" and batch ~= "" then
        local n = 1
        for _ in string.gmatch(batch, ";") do n = n + 1 end
        M.hostActiveCount = n
        pcall(NightLink_SendNpcBatch, batch)
    else
        M.hostActiveCount = 0
    end
end

function M.handleNpcLine(ownerId, netId, rec, x, y, z, yaw, hpPct, flags, now)
    if not M.enabled then return end
    local key = tostring(ownerId) .. ":" .. tostring(netId)
    local isDead = hasBit(flags, 2)
    local isBoss = hasBit(flags, 4)

    if isBoss and not isDead then
        M.bosses[key] = { rec = rec, hp = hpPct, lastAt = now or 0 }
    else
        M.bosses[key] = nil
    end

    if isDead then
        M.despawn(key)
        return
    end

    local m = M.mirrors[key]
    if not m or m.rec ~= rec then
        M.despawn(key)
        local okDes, des = pcall(function() return Game.GetDynamicEntitySystem() end)
        if not (okDes and des and rec and rec ~= "") then return end
        local spec = DynamicEntitySpec.new()
        spec.recordID = TweakDBID.new(rec)
        spec.position = Vector4.new(x, y, z + 0.05, 1)
        spec.orientation = EulerAngles.ToQuat(EulerAngles.new(0, 0, yaw))
        spec.alwaysSpawned = true
        spec.spawnInView = true
        spec.active = true
        spec.persistState = false
        spec.persistSpawn = false
        spec.tags = { CName.new(M.TAG) }
        local ok, id = pcall(function() return des:CreateEntity(spec) end)
        if not (ok and id) then return end
        m = {
            id = id, owner = ownerId, netId = netId, rec = rec,
            x = x, y = y, z = z, yaw = yaw,
            tx = x, ty = y, tz = z, tyaw = yaw,
            hp = hpPct, lastAppliedHp = -1, flags = flags, lastAt = now or 0,
            dedupDone = false,
        }
        M.mirrors[key] = m
        return
    end

    m.tx, m.ty, m.tz, m.tyaw = x, y, z, yaw
    m.hp, m.flags, m.lastAt = hpPct, flags, now or 0
end

function M.update(dt, now)
    local tp = Game.GetTeleportationFacility()
    local alpha = math.min(1.0, (dt or 0.016) * 10.0)
    local stale = {}

    for key, m in pairs(M.mirrors) do
        if (now or 0) - m.lastAt > M.STALE_SECONDS then
            table.insert(stale, key)
        else
            local ent = Game.FindEntityByID(m.id)
            if ent then
                local attached = false
                pcall(function() attached = ent:IsAttached() == true end)
                if attached and not m.aiOff then
                    neutralizeMirrorAI(ent, m)
                end
                if not m.dedupDone then
                    m.dedupDone = true
                    pcall(function() NightLinkBridge.HideDuplicateLocalNpc(m.x, m.y, m.z, m.rec, ent) end)
                end
                local prevX, prevY = m.x, m.y
                local dx, dy, dz = m.tx - m.x, m.ty - m.y, m.tz - m.z
                if (dx * dx + dy * dy + dz * dz) > 400.0 then
                    m.x, m.y, m.z, m.yaw = m.tx, m.ty, m.tz, m.tyaw
                else
                    m.x = m.x + dx * alpha
                    m.y = m.y + dy * alpha
                    m.z = m.z + dz * alpha
                    m.yaw = lerpAngleDeg(m.yaw, m.tyaw, alpha)
                end
                local okWt = false
                if NightLinkBridge and NightLinkBridge.ApplyEntityTransform then
                    local okB, resB = pcall(function() return NightLinkBridge.ApplyEntityTransform(ent, m.x, m.y, m.z, m.yaw) end)
                    okWt = okB and resB == true
                end
                if not okWt then
                    okWt = pcall(function()
                        local wt = WorldTransform.new()
                        wt:SetPosition(Vector4.new(m.x, m.y, m.z, 1))
                        wt:SetOrientationEuler(EulerAngles.new(0, 0, m.yaw))
                        ent:SetWorldTransform(wt)
                    end)
                end
                if not okWt and tp then
                    pcall(function()
                        tp:Teleport(ent, Vector4.new(m.x, m.y, m.z, 1), EulerAngles.new(0, 0, m.yaw))
                    end)
                end
                local stepDt = math.max(0.005, dt or 0.016)
                local speed = math.sqrt((m.x - prevX) ^ 2 + (m.y - prevY) ^ 2) / stepDt
                m.smoothSpeed = (m.smoothSpeed or 0) * 0.75 + speed * 0.25
                if attached then
                    applyMirrorWalk(ent, m, m.smoothSpeed)
                end
                if m.lastAppliedHp ~= m.hp then
                    m.lastAppliedHp = m.hp
                    pcall(function()
                        NightLinkBridge.SetNpcHealthPct(ent, m.hp)
                    end)
                end
            end
        end
    end

    for _, k in ipairs(stale) do
        M.despawn(k)
    end
    for k, b in pairs(M.bosses) do
        if (now or 0) - b.lastAt > M.STALE_SECONDS then
            M.bosses[k] = nil
        end
    end
end

function M.count()
    local n = 0
    for _ in pairs(M.mirrors) do n = n + 1 end
    return n
end

return M
