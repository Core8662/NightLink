-- NightLink v1.1.0 - Stylized Cyberpunk 2077 Lobby & HP HUD
-- Renders right below the top-right Current Mission tracker using angular glassmorphism,
-- Netrunner Cyan & Samurai Coral-Red accents, and segmented HP bars.

local M = {}

M.enabled = true
M.yPercent = 36
M.width = 276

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

function M.draw(state, uiName, peers, clock, localHp, localStars, localInVehicle, localDowned, incomingHack)
    if not M.enabled then return end
    if not (state and state.connected) then return end
    if state.inPreGame then return end

    local sw, sh = 1920, 1080
    local okR, rw, rh = pcall(GetDisplayResolution)
    if okR and tonumber(rw) and tonumber(rh) and rw > 0 and rh > 0 then
        sw, sh = rw, rh
    end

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
    end
    ImGui.End()

    ImGui.PopStyleColor(3)
    ImGui.PopStyleVar(4)
end

return M
