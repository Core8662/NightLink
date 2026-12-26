-- NightLink v1.2.0 - Shared Police Heat, Door, Lift/Hackable Device & Destructible Prop sync.

local M = {}

M.heatSyncEnabled = false -- independent wanted levels per player by default
M.doorSyncEnabled = true
M.deviceSyncEnabled = true
M.propSyncEnabled = true
M.lastHeat = -1
M.lastOwnStars = -1
M.heatTimer = 0
M.HEAT_INTERVAL = 1.0
M.suppressHeatUntil = 0
M.suppressDoors = {}   -- [doorHashStr] = expiryClock
M.suppressDevices = {} -- [devHashStr] = expiryClock
M.recentProps = {}     -- [key] = expiryClock
M.PROP_TTL = 5.0

local function propKey(kind, hash, x, y, z)
    if hash and hash ~= "0" then return tostring(kind) .. ":" .. tostring(hash) end
    return string.format("%d:%.0f:%.0f:%.0f", kind, (x or 0) * 2, (y or 0) * 2, (z or 0) * 2)
end

local function isDuplicateProp(key)
    local now = os.clock()
    if M.recentProps[key] and M.recentProps[key] > now then return true end
    M.recentProps[key] = now + M.PROP_TTL
    for k, exp in pairs(M.recentProps) do
        if exp <= now then M.recentProps[k] = nil end
    end
    return false
end

function M.tick(dt, now, isHost, connected)
    if not connected then return end

    -- Drain local door open/close events captured by @wrapMethod(DoorControllerPS)
    if M.doorSyncEnabled then
        for _ = 1, 8 do
            local okD, ev = pcall(function() return NightLinkBridge.PopDoorEvent() end)
            if not (okD and type(ev) == "string" and ev ~= "") then break end
            local bar = string.find(ev, "|", 1, true)
            if bar then
                local hash = string.sub(ev, 1, bar - 1)
                local exp = M.suppressDoors[hash]
                if not (exp and (now or 0) < exp) then
                    pcall(NightLink_SendEvent, "device", ev)
                end
            end
        end
    end

    -- Drain local lift & hackable device state events captured by @wrapMethod(ScriptableDeviceComponentPS)
    if M.deviceSyncEnabled then
        for _ = 1, 8 do
            local okDev, ev = pcall(function() return NightLinkBridge.PopDeviceEvent() end)
            if not (okDev and type(ev) == "string" and ev ~= "") then break end
            -- Format: "dev|hash|stateInt" or "lift|hash|floor"
            local p1 = string.find(ev, "|", 1, true)
            local p2 = p1 and string.find(ev, "|", p1 + 1, true)
            if p1 and p2 then
                local hash = string.sub(ev, p1 + 1, p2 - 1)
                local exp = M.suppressDevices[hash]
                if not (exp and (now or 0) < exp) then
                    pcall(NightLink_SendEvent, "device", ev)
                end
            end
        end
    end

    -- Drain local destructible/exploding prop events captured by @wrapMethod
    if M.propSyncEnabled then
        for _ = 1, 12 do
            local okP, ev = pcall(function() return NightLinkPropBridge.PopPropEvent() end)
            if not (okP and type(ev) == "string" and ev ~= "") then break end
            local parts = {}
            local start = 1
            while true do
                local idx = string.find(ev, "|", start, true)
                if not idx then table.insert(parts, string.sub(ev, start)); break end
                table.insert(parts, string.sub(ev, start, idx - 1))
                start = idx + 1
            end
            if #parts >= 6 then
                local kind = tonumber(parts[1]) or 1
                local hash = parts[2] or "0"
                local x, y, z = tonumber(parts[3]) or 0, tonumber(parts[4]) or 0, tonumber(parts[5]) or 0
                local key = propKey(kind, hash, x, y, z)
                if not isDuplicateProp(key) then
                    pcall(NightLink_SendEvent, "prop_break", ev)
                end
            end
        end
    end

    M.heatTimer = M.heatTimer + (dt or 0)
    if M.heatTimer < M.HEAT_INTERVAL then return end
    M.heatTimer = 0

    local ok, stage = pcall(function() return NightLinkBridge.GetPoliceHeat() end)
    stage = ok and tonumber(stage) or -1
    if stage < 0 then return end

    -- Always broadcast our own wanted stars as a display-only Party badge (independent wanted!)
    if stage ~= M.lastOwnStars then
        M.lastOwnStars = stage
        pcall(NightLink_SendEvent, "stars", tostring(stage))
    end

    -- Optional: only force-sync heat onto teammates if the Host explicitly enables it
    if M.heatSyncEnabled and isHost and (now or 0) >= M.suppressHeatUntil and stage ~= M.lastHeat then
        M.lastHeat = stage
        pcall(NightLink_SendEvent, "heat", tostring(stage))
    end
end

function M.handleHeat(payload, now)
    if not M.heatSyncEnabled then return end
    local stage = tonumber(payload)
    if not stage or stage < 0 or stage > 5 then return end
    M.lastHeat = stage
    M.suppressHeatUntil = (now or 0) + 2.0
    pcall(function() NightLinkBridge.SetPoliceHeat(math.floor(stage)) end)
end

function M.broadcastDevice(deviceId, action)
    if not deviceId or deviceId == "" then return end
    pcall(NightLink_SendEvent, "device", tostring(deviceId) .. "|" .. tostring(action or "toggle"))
end

function M.handleDevice(payload, pushChat, senderName, now)
    local bar = string.find(payload, "|", 1, true)
    local dev = bar and string.sub(payload, 1, bar - 1) or payload
    local act = bar and string.sub(payload, bar + 1) or "1"
    if (dev == "dev" or dev == "lift") and M.deviceSyncEnabled then
        local bar2 = string.find(act, "|", 1, true)
        if bar2 then
            local hashStr = string.sub(act, 1, bar2 - 1)
            local valNum = tonumber(string.sub(act, bar2 + 1)) or 0
            local devHash = tonumber(hashStr)
            if devHash and devHash > 0 then
                M.suppressDevices[hashStr] = (now or 0) + 1.5
                if dev == "dev" then
                    pcall(function() NightLinkBridge.ApplyDeviceState(math.floor(devHash), math.floor(valNum)) end)
                elseif pushChat then
                    pushChat(string.format("* %s moved elevator to floor %d", senderName or "Player", math.floor(valNum)))
                end
                return
            end
        end
    end
    local doorHash = tonumber(dev)
    if M.doorSyncEnabled and doorHash and doorHash > 0 then
        M.suppressDoors[dev] = (now or 0) + 1.5
        local opened = (act == "1" or act == "open" or act == "true")
        pcall(function() NightLinkBridge.ApplyDoorEvent(math.floor(doorHash), opened) end)
    elseif pushChat then
        pushChat(string.format("* %s triggered %s (%s)", senderName or "Player", dev, act))
    end
end

function M.handlePropBreak(payload)
    if not M.propSyncEnabled or not payload or payload == "" then return end
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    if #parts < 6 then return end
    local kind = tonumber(parts[1]) or 1
    local hashStr = parts[2] or "0"
    local x, y, z = tonumber(parts[3]) or 0, tonumber(parts[4]) or 0, tonumber(parts[5]) or 0
    local level = tonumber(parts[6]) or 0
    local key = propKey(kind, hashStr, x, y, z)
    if isDuplicateProp(key) then return end

    -- Tier 1: O(1) EntityID hash lookup in CET Lua
    local hashNum = tonumber(hashStr) or 0
    if hashNum > 0 then
        local okH = pcall(function()
            local eid = entEntityID.new({ hash = hashNum })
            local obj = Game.FindEntityByID(eid)
            if not obj then error("not found") end
            local p = obj:GetWorldPosition()
            local dx, dy, dz = p.x - x, p.y - y, p.z - z
            if (dx * dx + dy * dy + dz * dz) > 9.0 then error("too far") end
            NightLinkPropBridge.SetSuppress(true)
            if kind == 1 and obj:IsA("ExplosiveDevice") then
                obj:StartExplosionPipeline(Game.GetPlayer())
            else
                local evt = PhysicalDestructionEvent.new()
                evt.levelOfDestruction = level > 0 and level or 1
                obj:QueueEvent(evt)
            end
            NightLinkPropBridge.SetSuppress(false)
        end)
        if okH then return end
        pcall(function() NightLinkPropBridge.SetSuppress(false) end)
    end

    -- Tier 2: 2.5m spatial fallback via Redscript bridge
    pcall(function() NightLinkPropBridge.TriggerNearestProp(kind, x, y, z, level > 0 and level or 1) end)
end

function M.reset()
    M.lastHeat = -1
    M.heatTimer = 0
    M.suppressHeatUntil = 0
    M.suppressDoors = {}
    M.suppressDevices = {}
    M.recentProps = {}
end

return M
