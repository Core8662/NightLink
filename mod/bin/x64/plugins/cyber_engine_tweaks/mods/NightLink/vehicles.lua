-- NightLink v0.2 - Vehicle sync (Codeware DynamicEntitySystem).

local M = {}

M.TAG = "nightlink_vehicle"
M.vehicles = {} -- [peerId] = { id, rec, x, y, z, rx, ry, rz, rw, tx, ty, tz, trx, try, trz, trw, vx, vy, vz, flags, lastAt }
M.wasMounted = false
M.lastRec = ""
M.ridePeerId = nil -- when riding as a passenger inside a peer's synced vehicle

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

local function quatToYawDeg(x, y, z, w)
    local siny = 2.0 * (w * z + x * y)
    local cosy = 1.0 - 2.0 * (y * y + z * z)
    return math.deg(math.atan2(siny, cosy))
end

local function lerpAngleDeg(a, b, t)
    local diff = ((b - a + 540.0) % 360.0) - 180.0
    return a + diff * t
end

function M.despawn(peerId)
    if M.ridePeerId == peerId then M.ridePeerId = nil end
    local v = M.vehicles[peerId]
    if not v then return end
    M.vehicles[peerId] = nil
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des and v.id then des:DeleteEntity(v.id) end
    end)
end

function M.clearAll()
    M.ridePeerId = nil
    for peerId in pairs(M.vehicles) do
        M.vehicles[peerId] = nil
    end
    pcall(function()
        local des = Game.GetDynamicEntitySystem()
        if des then des:DeleteTagged(CName.new(M.TAG)) end
    end)
end

function M.spawn(peerId, rec, x, y, z, rx, ry, rz, rw)
    M.despawn(peerId)
    local okDes, des = pcall(function() return Game.GetDynamicEntitySystem() end)
    if not (okDes and des and rec and rec ~= "") then return false end

    local spec = DynamicEntitySpec.new()
    spec.recordID = TweakDBID.new(rec)
    spec.position = Vector4.new(x or 0, y or 0, (z or 0) + 0.1, 1)
    spec.orientation = Quaternion.new(rx or 0, ry or 0, rz or 0, rw or 1)
    spec.alwaysSpawned = true
    spec.spawnInView = true
    spec.active = true
    spec.persistState = false
    spec.persistSpawn = false
    spec.tags = { CName.new(M.TAG) }

    local ok, id = pcall(function() return des:CreateEntity(spec) end)
    if not (ok and id) then return false end

    M.vehicles[peerId] = {
        id = id, rec = rec,
        x = x or 0, y = y or 0, z = z or 0,
        rx = rx or 0, ry = ry or 0, rz = rz or 0, rw = rw or 1,
        tx = x or 0, ty = y or 0, tz = z or 0,
        trx = rx or 0, try = ry or 0, trz = rz or 0, trw = rw or 1,
        vx = 0, vy = 0, vz = 0,
        flags = 1, lastAt = 0,
    }
    return true
end

function M.handleState(peerId, rec, x, y, z, rx, ry, rz, rw, vx, vy, vz, flags, now)
    local active = (math.floor(flags or 0) % 2) == 1
    if not active then
        M.despawn(peerId)
        return
    end
    local v = M.vehicles[peerId]
    if not v or v.rec ~= rec then
        if not M.spawn(peerId, rec, x, y, z, rx, ry, rz, rw) then return end
        v = M.vehicles[peerId]
    end
    v.tx, v.ty, v.tz = x, y, z
    v.trx, v.try, v.trz, v.trw = rx, ry, rz, rw
    v.vx, v.vy, v.vz = vx or 0, vy or 0, vz or 0
    v.flags = flags or 1
    v.lastAt = now or 0
end

function M.sendLocal()
    if type(NightLink_SendVehicle) ~= "function" then return end
    local ok, raw = pcall(function() return NightLinkBridge.GetVehicleState() end)
    if not (ok and type(raw) == "string") then return end

    if raw == "" then
        if M.wasMounted then
            M.wasMounted = false
            pcall(NightLink_SendVehicle, M.lastRec ~= "" and M.lastRec or "none",
                0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0)
        end
        return
    end

    local p = splitPipe(raw)
    if #p < 12 then return end
    M.wasMounted = true
    M.lastRec = p[1]
    pcall(NightLink_SendVehicle,
        p[1],
        tonumber(p[2]) or 0, tonumber(p[3]) or 0, tonumber(p[4]) or 0,
        tonumber(p[5]) or 0, tonumber(p[6]) or 0, tonumber(p[7]) or 0, tonumber(p[8]) or 1,
        tonumber(p[9]) or 0, tonumber(p[10]) or 0, tonumber(p[11]) or 0,
        tonumber(p[12]) or 1)
end

function M.enterPassenger(peerId)
    local v = M.vehicles[peerId]
    if not v then return false end
    local mounted = false
    local ent = Game.FindEntityByID(v.id)
    if ent then
        local ok, res = pcall(function() return NightLinkBridge.MountVehiclePassenger(ent) end)
        mounted = ok and res == true
    end
    M.ridePeerId = peerId
    M.rideMounted = mounted
    return true
end

function M.exitPassenger()
    M.ridePeerId = nil
    M.rideMounted = false
end

function M.update(dt, now)
    local tp = Game.GetTeleportationFacility()
    if not tp then return end
    local alpha = math.min(1.0, (dt or 0.016) * 14.0)

    for pid, v in pairs(M.vehicles) do
        local ent = Game.FindEntityByID(v.id)
        if ent then
            local age = math.max(0.0, math.min(0.15, (now or 0) - v.lastAt))
            local gx = v.tx + v.vx * age
            local gy = v.ty + v.vy * age
            local gz = v.tz + v.vz * age
            local dx, dy, dz = gx - v.x, gy - v.y, gz - v.z
            if (dx * dx + dy * dy + dz * dz) > 900.0 then
                v.x, v.y, v.z = gx, gy, gz
            else
                v.x = v.x + dx * alpha
                v.y = v.y + dy * alpha
                v.z = v.z + dz * alpha
            end
            local curYaw = quatToYawDeg(v.rx, v.ry, v.rz, v.rw)
            local tgtYaw = quatToYawDeg(v.trx, v.try, v.trz, v.trw)
            local yaw = lerpAngleDeg(curYaw, tgtYaw, alpha)
            v.rx, v.ry, v.rz, v.rw = v.trx, v.try, v.trz, v.trw
            pcall(function()
                tp:Teleport(ent, Vector4.new(v.x, v.y, v.z, 1), EulerAngles.new(0, 0, yaw))
            end)

            -- Fallback follow offset only when real cabin mounting wasn't available
            if M.ridePeerId == pid and not M.rideMounted then
                local player = Game.GetPlayer()
                if player then
                    local rad = math.rad(yaw + 90.0)
                    local px = v.x + math.cos(rad) * 0.65
                    local py = v.y + math.sin(rad) * 0.65
                    local pz = v.z + 0.55
                    pcall(function()
                        tp:Teleport(player, Vector4.new(px, py, pz, 1), EulerAngles.new(0, 0, yaw))
                    end)
                end
            end
        end
    end
end

function M.teleportToVehicle(peerId)
    local v = M.vehicles[peerId]
    local player = Game.GetPlayer()
    if not (v and player) then return false end
    local ok = pcall(function()
        Game.GetTeleportationFacility():Teleport(
            player,
            Vector4.new(v.x + 2.5, v.y, v.z + 0.2, 1),
            EulerAngles.new(0, 0, quatToYawDeg(v.rx, v.ry, v.rz, v.rw))
        )
    end)
    return ok
end

return M
