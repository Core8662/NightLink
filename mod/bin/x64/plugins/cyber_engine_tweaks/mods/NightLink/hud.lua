-- NightLink v1.2.0 - Stylized Cyberpunk 2077 Lobby HUD, 3D Overhead Nameplates, PvP Hitmarkers & Kill Feed
-- Renders below the top-right Current Mission tracker using angular glassmorphism,
-- Netrunner Cyan & Samurai Coral-Red accents, segmented HP bars, and 3D-to-2D overhead tags.

local M = {}

M.enabled = true
M.nameplatesEnabled = true
M.yPercent = 36
M.width = 276
M.hitmarker = nil -- { timer, duration, dmg, headshot }
M.killFeed = {}   -- { { text, headshot, expiresAt }, ... }
M.lastClock = 0

function M.triggerHitmarker(dmg, isHeadshot)
    M.hitmarker = {
        timer = 0.28,
        duration = 0.28,
        dmg = tonumber(dmg) or 0,
        headshot = (isHeadshot == true),
    }
end

function M.pushKillFeed(text, isHeadshot, clock)
    if not text or text == "" then return end
    local now = clock or M.lastClock or 0
    table.insert(M.killFeed, 1, { text = text, headshot = (isHeadshot == true), expiresAt = now + 6.0 })
    while #M.killFeed > 5 do
        table.remove(M.killFeed)
    end
end

local function hasBit(flags, mask)
    return (math.floor((flags or 0) / mask) % 2) == 1
end

local function clamp01(v)
    if v < 0.0 then return 0.0 end
    if v > 1.0 then return 1.0 end
    return v
end

local function drawSegmentedHpBar(hpPct, downed, clock, barWidth, barHeight)
    local frac = clamp01((tonumber(hpPct) or 0.0) / 100.0)
    local lowHp = downed or frac <= 0.28
    local pulse = lowHp and (0.65 + 0.35 * math.sin((clock or 0) * 9.0)) or 1.0

    local r, g, b = 0.96, 0.24, 0.31 -- Cyberpunk coral-red
    if downed then
        r, g, b = 1.00, 0.16, 0.20
    elseif frac <= 0.35 then
        r, g, b = 1.00, 0.56, 0.14 -- Amber warning
    end

    local okDraw = pcall(function()
        local x0, y0 = ImGui.GetCursorScreenPos()
        local dl = ImGui.GetWindowDrawList()
        if not (dl and ImGui.ImDrawListAddRectFilled) then
            error("no drawlist")
        end

        local x1 = x0 + barWidth
        local y1 = y0 + barHeight
        local bgCol = ImGui.ColorConvertFloat4ToU32(0.08, 0.11, 0.14, 0.88)
        local fillCol = ImGui.ColorConvertFloat4ToU32(r, g, b, 0.95 * pulse)
        local borderCol = ImGui.ColorConvertFloat4ToU32(0.18, 0.88, 0.90, 0.38)
        local tickCol = ImGui.ColorConvertFloat4ToU32(0.03, 0.05, 0.07, 0.92)

        ImGui.ImDrawListAddRectFilled(dl, x0, y0, x1, y1, bgCol)
        if frac > 0.0 then
            ImGui.ImDrawListAddRectFilled(dl, x0, y0, x0 + barWidth * frac, y1, fillCol)
        end

        -- 4-segment dividers (25%, 50%, 75%)
        for i = 1, 3 do
            local sx = x0 + barWidth * (i * 0.25)
            ImGui.ImDrawListAddLine(dl, sx, y0, sx, y1, tickCol, 2.0)
        end

        -- Thin cyan border
        if ImGui.ImDrawListAddRect then
            ImGui.ImDrawListAddRect(dl, x0, y0, x1, y1, borderCol, 0.0, 0, 1.0)
        end

        ImGui.Dummy(barWidth, barHeight)
    end)

    if not okDraw then
        ImGui.PushStyleColor(ImGuiCol.PlotHistogram, r, g, b, 0.92 * pulse)
        ImGui.PushStyleColor(ImGuiCol.FrameBg, 0.08, 0.11, 0.14, 0.88)
        ImGui.ProgressBar(frac, barWidth, barHeight, "")
        ImGui.PopStyleColor(2)
    end
end

local function drawPlayerRow(name, hpPct, isYou, isHost, inVehicle, downed, stars, distMeters, clock, barWidth)
    -- Name + status badges
    if isYou then
        ImGui.TextColored(0.22, 0.95, 0.96, 1.0, string.format("%s", tostring(name or "V")))
        ImGui.SameLine(0, 6)
        ImGui.TextColored(0.55, 0.72, 0.78, 0.95, isHost and "[YOU·HOST]" or "[YOU]")
    else
        ImGui.TextColored(0.93, 0.97, 0.99, 1.0, tostring(name or "Choom"))
    end

    if downed then
        ImGui.SameLine(0, 6)
        ImGui.TextColored(1.0, 0.22, 0.26, 1.0, "[DOWNED]")
    elseif inVehicle then
        ImGui.SameLine(0, 6)
        ImGui.TextColored(0.35, 0.82, 1.0, 0.95, "[CAR]")
    end

    if stars and stars > 0 then
        ImGui.SameLine(0, 6)
        ImGui.TextColored(0.98, 0.88, 0.12, 1.0, string.format("[*%d]", stars))
    end

    -- Right-aligned HP% and distance
    local rightText = ""
    if distMeters and distMeters >= 1.0 then
        rightText = string.format("%dm  %d%%", math.floor(distMeters + 0.5), math.floor((tonumber(hpPct) or 0) + 0.5))
    else
        rightText = string.format("%d%%", math.floor((tonumber(hpPct) or 0) + 0.5))
    end
    local rw = barWidth - (#rightText * 6.8)
    if rw > 120 then
        ImGui.SameLine(rw + 10)
    else
        ImGui.SameLine(0, 8)
    end
    ImGui.TextColored(downed and 1.0 or 0.78, downed and 0.30 or 0.88, downed and 0.30 or 0.92, 0.95, rightText)

    drawSegmentedHpBar(hpPct, downed, clock, barWidth, 8)
    ImGui.Dummy(0, 4)
end

local function projectWorldToScreen(wx, wy, wz, sw, sh)
    -- Primary: native CameraSystem:ProjectPoint (normalized [-1..1] or screen coords)
    local okP, sx, sy, visible = pcall(function()
        local cs = Game.GetCameraSystem()
        if not cs then return nil end
        local wp = Vector4.new(wx, wy, wz, 1.0)
        local cp = cs:GetActiveCameraWorldPosition()
        local cf = cs:GetActiveCameraForward()
        if cp and cf then
            local dx, dy, dz = wx - cp.x, wy - cp.y, wz - cp.z
            local fwdDot = dx * cf.x + dy * cf.y + dz * cf.z
            if fwdDot <= 0.1 then return nil, nil, false end
            -- Try ProjectPoint if exposed in CET
            local okProj, pt = pcall(function() return cs:ProjectPoint(wp) end)
            if okProj and pt and pt.X ~= nil and pt.Y ~= nil then
                local px = (pt.X >= -1.5 and pt.X <= 1.5) and ((pt.X * 0.5 + 0.5) * sw) or pt.X
                local py = (pt.Y >= -1.5 and pt.Y <= 1.5) and ((0.5 - pt.Y * 0.5) * sh) or pt.Y
                return px, py, true
            end
            -- Safe manual perspective fallback using camera basis (68 deg vFOV)
            local cr = cs:GetActiveCameraRight()
            local cu = cs:GetActiveCameraUp()
            if cr and cu then
                local rightDot = dx * cr.x + dy * cr.y + dz * cr.z
                local upDot = dx * cu.x + dy * cu.y + dz * cu.z
                local tanHalfFov = 0.6745 -- tan(34 deg)
                local aspect = sw / math.max(1, sh)
                local ndcX = rightDot / (fwdDot * tanHalfFov * aspect)
                local ndcY = upDot / (fwdDot * tanHalfFov)
                return (ndcX * 0.5 + 0.5) * sw, (0.5 - ndcY * 0.5) * sh, true
            end
        end
        return nil, nil, false
    end)
    if okP and visible and sx and sy and sx >= -40 and sx <= sw + 40 and sy >= -40 and sy <= sh + 40 then
        return sx, sy
    end
    return nil, nil
end

local function drawOverlayExtras(sw, sh, peers, clock, dt)
    local hasHit = (M.hitmarker ~= nil)
    local hasFeed = (#M.killFeed > 0)
    local hasNames = (M.nameplatesEnabled == true and peers ~= nil)
    if not (hasHit or hasFeed or hasNames) then return end

    -- Prune expired kill feed
    for i = #M.killFeed, 1, -1 do
        if (clock or 0) >= (M.killFeed[i].expiresAt or 0) then
            table.remove(M.killFeed, i)
        end
    end

    if M.hitmarker then
        M.hitmarker.timer = M.hitmarker.timer - (dt or 0.016)
        if M.hitmarker.timer <= 0 then M.hitmarker = nil end
    end

    ImGui.SetNextWindowPos(0, 0, ImGuiCond.Always)
    ImGui.SetNextWindowSize(sw, sh, ImGuiCond.Always)
    local flags = ImGuiWindowFlags.NoTitleBar + ImGuiWindowFlags.NoResize + ImGuiWindowFlags.NoMove
        + ImGuiWindowFlags.NoScrollbar + ImGuiWindowFlags.NoInputs + ImGuiWindowFlags.NoBackground
        + ImGuiWindowFlags.NoFocusOnAppearing + ImGuiWindowFlags.NoNav + ImGuiWindowFlags.NoDecoration
    if ImGui.Begin("##nightlink_overlay_canvas", flags) then
        local dl = ImGui.GetWindowDrawList()
        -- 1. 3D Overhead Nameplates (within 60m & in front of camera)
        if M.nameplatesEnabled and peers and dl and ImGui.ImDrawListAddRectFilled then
            local myPos = nil
            pcall(function()
                local pl = Game.GetPlayer()
                if pl then myPos = pl:GetWorldPosition() end
            end)
            if myPos then
                for pid, p in pairs(peers) do
                    if p.hasState then
                        local dx = (p.x or 0) - myPos.x
                        local dy = (p.y or 0) - myPos.y
                        local dz = (p.z or 0) - myPos.z
                        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                        if dist >= 1.0 and dist <= 60.0 then
                            local sx, sy = projectWorldToScreen(p.x, p.y, (p.z or 0) + 2.05, sw, sh)
                            if sx and sy then
                                local badge = p.downed and " [DOWNED]" or (p.inVehicle and " [CAR]" or "")
                                local label = string.format("%s  %dm%s", tostring(p.name or ("P" .. tostring(pid))), math.floor(dist + 0.5), badge)
                                local boxW = math.max(92, #label * 6.8 + 14)
                                local bx = sx - boxW * 0.5
                                local by = sy - 26
                                local bgCol = ImGui.ColorConvertFloat4ToU32(0.03, 0.05, 0.08, 0.72)
                                local borderCol = p.downed and ImGui.ColorConvertFloat4ToU32(1.0, 0.22, 0.26, 0.90) or ImGui.ColorConvertFloat4ToU32(0.18, 0.88, 0.90, 0.65)
                                ImGui.ImDrawListAddRectFilled(dl, bx, by, bx + boxW, by + 24, bgCol)
                                if ImGui.ImDrawListAddRect then
                                    ImGui.ImDrawListAddRect(dl, bx, by, bx + boxW, by + 24, borderCol, 0.0, 0, 1.0)
                                end
                                ImGui.SetCursorScreenPos(bx + 6, by + 2)
                                if p.downed then
                                    ImGui.TextColored(1.0, 0.25, 0.28, 1.0, label)
                                else
                                    ImGui.TextColored(0.92, 0.98, 1.0, 0.96, label)
                                end
                                -- Tiny HP bar below name
                                local frac = clamp01((tonumber(p.hp) or 100.0) / 100.0)
                                local barBg = ImGui.ColorConvertFloat4ToU32(0.08, 0.11, 0.14, 0.90)
                                local barFill = p.downed and ImGui.ColorConvertFloat4ToU32(1.0, 0.18, 0.22, 0.95) or ImGui.ColorConvertFloat4ToU32(0.96, 0.24, 0.31, 0.95)
                                ImGui.ImDrawListAddRectFilled(dl, bx + 5, by + 18, bx + boxW - 5, by + 21, barBg)
                                if frac > 0 then
                                    ImGui.ImDrawListAddRectFilled(dl, bx + 5, by + 18, bx + 5 + (boxW - 10) * frac, by + 21, barFill)
                                end
                            end
                        end
                    end
                end
            end
        end

        -- 2. Crisp PvP Hitmarker + Floating Damage at screen center
        if M.hitmarker and dl and ImGui.ImDrawListAddLine then
            local hm = M.hitmarker
            local alpha = clamp01(hm.timer / math.max(0.01, hm.duration))
            local cx, cy = sw * 0.5, sh * 0.5
            local col = hm.headshot
                and ImGui.ColorConvertFloat4ToU32(1.0, 0.22, 0.26, alpha)
                or ImGui.ColorConvertFloat4ToU32(0.18, 0.95, 0.96, alpha)
            local g1, g2 = 6, 14
            local thick = hm.headshot and 2.5 or 2.0
            ImGui.ImDrawListAddLine(dl, cx - g2, cy - g2, cx - g1, cy - g1, col, thick)
            ImGui.ImDrawListAddLine(dl, cx + g1, cy - g1, cx + g2, cy - g2, col, thick)
            ImGui.ImDrawListAddLine(dl, cx - g2, cy + g2, cx - g1, cy + g1, col, thick)
            ImGui.ImDrawListAddLine(dl, cx + g1, cy + g1, cx + g2, cy + g2, col, thick)
            local lift = (1.0 - alpha) * 18.0
            ImGui.SetCursorScreenPos(cx + 16, cy - 12 - lift)
            local dmgTxt = hm.headshot and string.format("HS -%.0f%%", hm.dmg) or string.format("-%.0f%%", hm.dmg)
            ImGui.TextColored(hm.headshot and 1.0 or 0.18, hm.headshot and 0.25 or 0.95, hm.headshot and 0.28 or 0.96, alpha, dmgTxt)
        end

        -- 3. PvP Kill / Downed Feed (top-left)
        if #M.killFeed > 0 then
            local fx, fy = 24, 96
            for i, item in ipairs(M.killFeed) do
                local rem = math.max(0, (item.expiresAt or 0) - (clock or 0))
                local alpha = clamp01(rem / 1.2)
                local rowY = fy + (i - 1) * 24
                local boxW = math.max(160, #item.text * 7.0 + 18)
                if dl and ImGui.ImDrawListAddRectFilled then
                    ImGui.ImDrawListAddRectFilled(dl, fx, rowY, fx + boxW, rowY + 20, ImGui.ColorConvertFloat4ToU32(0.03, 0.05, 0.08, 0.72 * alpha))
                    ImGui.ImDrawListAddRectFilled(dl, fx, rowY, fx + 3, rowY + 20, ImGui.ColorConvertFloat4ToU32(0.96, 0.24, 0.31, 0.95 * alpha))
                end
                ImGui.SetCursorScreenPos(fx + 8, rowY + 2)
                if item.headshot then
                    ImGui.TextColored(1.0, 0.35, 0.32, alpha, item.text)
                else
                    ImGui.TextColored(0.92, 0.97, 0.99, alpha, item.text)
                end
            end
        end
    end
    ImGui.End()
end

function M.draw(state, uiName, peers, clock, localHp, localStars, localInVehicle, localDowned, incomingHack, dt, saveMismatch)
    M.lastClock = clock or M.lastClock
    if not (state and state.connected) then return end
    if state.inPreGame then return end

    local sw, sh = 1920, 1080
    local okR, rw, rh = pcall(GetDisplayResolution)
    if okR and tonumber(rw) and tonumber(rh) and rw > 0 and rh > 0 then
        sw, sh = rw, rh
    end

    drawOverlayExtras(sw, sh, peers, clock, dt)

    if not M.enabled then return end

    local winW = M.width
    local winX = sw - winW - 24
    local winY = math.floor(sh * ((tonumber(M.yPercent) or 36) / 100.0))
    local barW = winW - 22

    ImGui.SetNextWindowPos(winX, winY, ImGuiCond.Always)
    ImGui.SetNextWindowSize(winW, 0, ImGuiCond.Always)

    local flags = ImGuiWindowFlags.NoTitleBar
        + ImGuiWindowFlags.NoResize
        + ImGuiWindowFlags.NoMove
        + ImGuiWindowFlags.NoScrollbar
        + ImGuiWindowFlags.NoScrollWithMouse
        + ImGuiWindowFlags.NoInputs
        + ImGuiWindowFlags.AlwaysAutoResize
        + ImGuiWindowFlags.NoFocusOnAppearing
        + ImGuiWindowFlags.NoNav

    ImGui.PushStyleVar(ImGuiStyleVar.WindowRounding, 0.0)
    ImGui.PushStyleVar(ImGuiStyleVar.FrameRounding, 0.0)
    ImGui.PushStyleVar(ImGuiStyleVar.WindowBorderSize, 1.0)
    ImGui.PushStyleVar(ImGuiStyleVar.WindowPadding, 10.0, 8.0)

    ImGui.PushStyleColor(ImGuiCol.WindowBg, 0.03, 0.05, 0.08, 0.72)
    ImGui.PushStyleColor(ImGuiCol.Border, 0.18, 0.88, 0.90, 0.58)
    ImGui.PushStyleColor(ImGuiCol.Separator, 0.96, 0.24, 0.31, 0.65)

    local visible = ImGui.Begin("##nightlink_party_hud", flags)
    if visible then
        -- Left vertical Samurai Coral accent bar
        pcall(function()
            local dl = ImGui.GetWindowDrawList()
            local wx, wy = ImGui.GetWindowPos()
            local ww, wh = ImGui.GetWindowSize()
            if dl and ImGui.ImDrawListAddRectFilled then
                local accentCol = ImGui.ColorConvertFloat4ToU32(0.96, 0.24, 0.31, 0.95)
                local cyanCol = ImGui.ColorConvertFloat4ToU32(0.18, 0.92, 0.94, 0.90)
                ImGui.ImDrawListAddRectFilled(dl, wx, wy, wx + 3, wy + wh, accentCol)
                -- Small top-right corner bracket tick
                ImGui.ImDrawListAddRectFilled(dl, wx + ww - 18, wy, wx + ww, wy + 2, cyanCol)
            end
        end)

        -- Gather sorted peer list
        local sorted = {}
        for pid, p in pairs(peers or {}) do
            table.insert(sorted, { id = pid, data = p })
        end
        table.sort(sorted, function(a, b) return (a.id or 0) < (b.id or 0) end)
        local lobbyCount = 1 + #sorted

        -- Header row
        ImGui.TextColored(0.18, 0.92, 0.94, 1.0, "// NIGHTLINK")
        local sub = string.format("%d IN LOBBY", lobbyCount)
        if state.role == "client" and (state.pingMs or 0) > 0 then
            sub = string.format("%d IN LOBBY · %dms", lobbyCount, state.pingMs)
        end
        local sx = math.max(115, barW - (#sub * 6.5) + 10)
        ImGui.SameLine(sx)
        ImGui.TextColored(0.96, 0.24, 0.31, 0.95, sub)

        ImGui.Separator()
        ImGui.Dummy(0, 2)

        -- Local player row
        drawPlayerRow(
            uiName,
            localHp or 100.0,
            true,
            state.role == "host",
            localInVehicle == true,
            localDowned == true,
            localStars or 0,
            nil,
            clock,
            barW
        )

        -- Remote peers
        local myPos = nil
        if #sorted > 0 then
            pcall(function()
                local pl = Game.GetPlayer()
                if pl then myPos = pl:GetWorldPosition() end
            end)
        end
        for _, entry in ipairs(sorted) do
            local p = entry.data
            local dist = nil
            if myPos and p.hasState then
                local dx = (p.x or 0) - myPos.x
                local dy = (p.y or 0) - myPos.y
                local dz = (p.z or 0) - myPos.z
                dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            end
            drawPlayerRow(
                p.name or ("Player " .. tostring(entry.id)),
                p.hp or 100.0,
                false,
                entry.id == 0,
                p.inVehicle == true,
                p.downed == true or hasBit(p.flags, 32),
                p.stars or 0,
                dist,
                clock,
                barW
            )
        end

        -- Incoming PvP quickhack upload progress bar
        if incomingHack and incomingHack.duration and incomingHack.duration > 0 then
            local frac = clamp01((incomingHack.elapsed or 0) / incomingHack.duration)
            ImGui.Separator()
            ImGui.TextColored(1.0, 0.30, 0.22, 1.0, string.format("// UPLOADING: %s", string.upper(tostring(incomingHack.program or "HACK"))))
            ImGui.PushStyleColor(ImGuiCol.PlotHistogram, 1.0, 0.42, 0.12, 0.95)
            ImGui.PushStyleColor(ImGuiCol.FrameBg, 0.10, 0.06, 0.06, 0.90)
            ImGui.ProgressBar(frac, barW, 8, "")
            ImGui.PopStyleColor(2)
        end

        -- Read-only join-time save divergence warning banner (M4 Goal 2 prep)
        if saveMismatch then
            ImGui.Separator()
            ImGui.TextColored(1.0, 0.78, 0.18, 1.0, "// SAVE DIVERGENCE")
            ImGui.TextColored(0.95, 0.85, 0.55, 0.90, string.format("Quest state differs from %s", tostring(saveMismatch.peerName or "peer")))
        end
    end
    ImGui.End()

    ImGui.PopStyleColor(3)
    ImGui.PopStyleVar(4)
end

return M
