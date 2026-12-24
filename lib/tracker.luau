--!nonstrict
-- Shared state, persistent storage, duration formatting, and SVG pie chart generator
-- for the Noctalia v5 pietime plugin.

local M = {}

M.MAX_ACTIVITIES = 8
M.DEFAULT_ACTIVITIES = { "anki", "reading", "listening", "passive listening" }
M.STATE_KEY = "activity_tracker_snapshot"

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function xmlEscape(s)
    local out = tostring(s or "")
    out = out:gsub("&", "&amp;")
    out = out:gsub("<", "&lt;")
    out = out:gsub(">", "&gt;")
    out = out:gsub('"', "&quot;")
    out = out:gsub("'", "&apos;")
    return out
end

local function truncateText(s, maxLen)
    local str = tostring(s or "")
    if #str <= maxLen then
        return str
    end
    return str:sub(1, math.max(1, maxLen - 1)) .. "…"
end

function M.dayKey(ts)
    return os.date("%Y-%m-%d", ts or os.time())
end

function M.nextMidnightTs(ts)
    local t = os.date("*t", ts)
    return os.time({
        year = t.year,
        month = t.month,
        day = t.day + 1,
        hour = 0,
        min = 0,
        sec = 0,
        isdst = t.isdst,
    })
end

function M.formatClock(seconds)
    local s = math.max(0, math.floor(tonumber(seconds) or 0))
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local r = s % 60
    return string.format("%02d:%02d:%02d", h, m, r)
end

function M.formatHuman(seconds)
    local s = math.max(0, math.floor(tonumber(seconds) or 0))
    if s == 0 then
        return "0s"
    end
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local r = s % 60
    if h > 0 then
        if r > 0 then
            return string.format("%dhr %dm %ds", h, m, r)
        elseif m > 0 then
            return string.format("%dhr %dm", h, m)
        else
            return string.format("%dhr", h)
        end
    elseif m > 0 then
        if r > 0 then
            return string.format("%dm %ds", m, r)
        else
            return string.format("%dm", m)
        end
    else
        return string.format("%ds", r)
    end
end

function M.defaultData()
    local activities = {}
    for _, name in ipairs(M.DEFAULT_ACTIVITIES) do
        table.insert(activities, name)
    end
    return {
        activities = activities,
        selected_activity = activities[1],
        active_session = nil,
        daily_logs = {},
    }
end

local function normalizeData(raw)
    local data = M.defaultData()
    if type(raw) ~= "table" then
        return data
    end

    if type(raw.activities) == "table" then
        local cleaned = {}
        local seen = {}
        for _, item in ipairs(raw.activities) do
            if #cleaned >= M.MAX_ACTIVITIES then
                break
            end
            local name = trim(item)
            local key = name:lower()
            if name ~= "" and not seen[key] then
                seen[key] = true
                table.insert(cleaned, name)
            end
        end
        data.activities = cleaned
    end

    if type(raw.daily_logs) == "table" then
        data.daily_logs = {}
        for day, entries in pairs(raw.daily_logs) do
            if type(day) == "string" and type(entries) == "table" then
                data.daily_logs[day] = {}
                for act, sec in pairs(entries) do
                    local n = tonumber(sec)
                    if type(act) == "string" and n and n > 0 then
                        data.daily_logs[day][act] = math.floor(n)
                    end
                end
            end
        end
    end

    if type(raw.active_session) == "table" then
        local s = raw.active_session
        local act = trim(s.activity)
        local state = s.state
        if act ~= "" and (state == "running" or state == "paused") then
            data.active_session = {
                activity = act,
                state = state,
                started_at = (state == "running") and (math.floor(tonumber(s.started_at) or os.time())) or nil,
                accumulated_sec = math.max(0, math.floor(tonumber(s.accumulated_sec) or 0)),
            }
        else
            data.active_session = nil
        end
    else
        data.active_session = nil
    end

    local selected = trim(raw.selected_activity)
    if selected ~= "" then
        data.selected_activity = selected
    elseif data.active_session then
        data.selected_activity = data.active_session.activity
    elseif #data.activities > 0 then
        data.selected_activity = data.activities[1]
    else
        data.selected_activity = ""
    end

    return data
end

function M.dataPath()
    return noctalia.pluginDataDir() .. "/data.json"
end

function M.load()
    local path = M.dataPath()
    if not noctalia.fileExists(path) then
        return M.defaultData()
    end
    local content = noctalia.readFile(path)
    if not content or content == "" then
        return M.defaultData()
    end
    local decoded = noctalia.json.decode(content)
    return normalizeData(decoded)
end

function M.save(data)
    local path = M.dataPath()
    local tmp = path .. ".tmp"
    local encoded, err = noctalia.json.encode(data, true)
    if not encoded then
        return false, err or "encode failed"
    end
    local ok, werr = noctalia.writeFile(tmp, encoded)
    if not ok then
        return false, werr or "write failed"
    end
    local rok, rerr = noctalia.renameFile(tmp, path)
    if not rok then
        noctalia.writeFile(path, encoded)
        noctalia.removeFile(tmp)
        return true, rerr
    end
    return true
end

-- Splits [startTs, endTs) across local midnight boundaries and adds seconds to daily_logs.
function M.commitInterval(data, activity, startTs, endTs)
    if not activity or activity == "" or not startTs or not endTs then
        return 0
    end
    local cur = math.floor(startTs)
    local finish = math.floor(endTs)
    if finish <= cur then
        return 0
    end

    local totalAdded = 0
    while cur < finish do
        local day = M.dayKey(cur)
        local boundary = M.nextMidnightTs(cur)
        if boundary <= cur then
            boundary = cur + 86400
        end
        local segEnd = math.min(finish, boundary)
        local delta = segEnd - cur
        if delta > 0 then
            if type(data.daily_logs[day]) ~= "table" then
                data.daily_logs[day] = {}
            end
            data.daily_logs[day][activity] = (data.daily_logs[day][activity] or 0) + delta
            totalAdded = totalAdded + delta
        end
        cur = segEnd
    end
    return totalAdded
end

-- Returns a new table of activity -> total seconds for `now`'s local day,
-- including any live uncommitted segment of the currently running session.
function M.todayTotals(data, now)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local totals = {}

    local log = data.daily_logs[today]
    if type(log) == "table" then
        for act, sec in pairs(log) do
            if sec and sec > 0 then
                totals[act] = sec
            end
        end
    end

    local s = data.active_session
    if s and s.state == "running" and s.started_at and ts > s.started_at then
        local cur = math.floor(s.started_at)
        while cur < ts do
            local day = M.dayKey(cur)
            local boundary = M.nextMidnightTs(cur)
            if boundary <= cur then
                boundary = cur + 86400
            end
            local segEnd = math.min(ts, boundary)
            if day == today then
                totals[s.activity] = (totals[s.activity] or 0) + (segEnd - cur)
            end
            cur = segEnd
        end
    end

    return totals
end

function M.sessionElapsed(data, now)
    local s = data.active_session
    if not s then
        return 0
    end
    local base = math.max(0, math.floor(s.accumulated_sec or 0))
    if s.state == "running" and s.started_at then
        local ts = math.floor(now or os.time())
        return base + math.max(0, ts - math.floor(s.started_at))
    end
    return base
end

function M.sessionState(data)
    if data.active_session then
        return data.active_session.state
    end
    return "idle"
end

function M.stop(data, now)
    local ts = math.floor(now or os.time())
    local s = data.active_session
    if not s then
        return false
    end
    if s.state == "running" and s.started_at then
        M.commitInterval(data, s.activity, s.started_at, ts)
    end
    data.selected_activity = s.activity
    data.active_session = nil
    return true
end

function M.pause(data, now)
    local ts = math.floor(now or os.time())
    local s = data.active_session
    if not s or s.state ~= "running" then
        return false
    end
    local delta = 0
    if s.started_at then
        delta = M.commitInterval(data, s.activity, s.started_at, ts)
    end
    s.accumulated_sec = math.max(0, (s.accumulated_sec or 0) + delta)
    s.started_at = nil
    s.state = "paused"
    return true
end

function M.start(data, activityName, now)
    local ts = math.floor(now or os.time())
    local target = trim(activityName or data.selected_activity)
    if target == "" and #data.activities > 0 then
        target = data.activities[1]
    end
    if target == "" then
        return false, "Select or add an activity first"
    end

    local s = data.active_session
    if s and s.activity == target then
        if s.state == "running" then
            return false
        end
        if s.state == "paused" then
            s.state = "running"
            s.started_at = ts
            data.selected_activity = target
            return true
        end
    end

    -- Switching from an active session (A) to a different activity (B):
    -- deterministically commit A, then immediately start B.
    if s then
        M.stop(data, ts)
    end

    data.selected_activity = target
    data.active_session = {
        activity = target,
        state = "running",
        started_at = ts,
        accumulated_sec = 0,
    }
    return true
end

function M.selectOrSwitch(data, activityName, now)
    local ts = math.floor(now or os.time())
    local target = trim(activityName)
    if target == "" then
        return false
    end
    local s = data.active_session
    if s and s.activity ~= target then
        -- Deterministically stop & commit the previous session when switching.
        M.stop(data, ts)
        data.selected_activity = target
        return true
    end
    if data.selected_activity == target then
        return false
    end
    data.selected_activity = target
    return true
end

function M.addActivity(data, rawName)
    local name = trim(rawName)
    if name == "" then
        return false, "Activity name cannot be empty"
    end
    if #data.activities >= M.MAX_ACTIVITIES then
        return false, "Maximum of " .. tostring(M.MAX_ACTIVITIES) .. " activities reached"
    end
    local lower = name:lower()
    for _, existing in ipairs(data.activities) do
        if existing:lower() == lower then
            return false, "Activity already exists"
        end
    end
    table.insert(data.activities, name)
    if not data.selected_activity or data.selected_activity == "" then
        data.selected_activity = name
    end
    return true
end

function M.removeActivity(data, rawName, now)
    local target = trim(rawName)
    local idx = nil
    for i, existing in ipairs(data.activities) do
        if existing == target then
            idx = i
            break
        end
    end
    if not idx then
        return false, "Activity not found"
    end
    if data.active_session and data.active_session.activity == target then
        M.stop(data, now)
    end
    table.remove(data.activities, idx)
    if data.selected_activity == target then
        data.selected_activity = data.activities[1] or ""
    end
    return true
end

-- Color utilities for theme-harmonized slice palette and readable labels.
local function parseHex(hex)
    if type(hex) ~= "string" then
        return 122, 162, 247
    end
    local h = hex:gsub("^#", "")
    if #h ~= 6 then
        return 122, 162, 247
    end
    local r = tonumber(h:sub(1, 2), 16) or 122
    local g = tonumber(h:sub(3, 4), 16) or 162
    local b = tonumber(h:sub(5, 6), 16) or 247
    return r, g, b
end

local function rgbToHex(r, g, b)
    return string.format("#%02x%02x%02x",
        math.max(0, math.min(255, math.floor(r + 0.5))),
        math.max(0, math.min(255, math.floor(g + 0.5))),
        math.max(0, math.min(255, math.floor(b + 0.5))))
end

local function mixHex(hexA, hexB, t)
    local r1, g1, b1 = parseHex(hexA)
    local r2, g2, b2 = parseHex(hexB)
    return rgbToHex(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t)
end

local function contrastText(hex)
    local r, g, b = parseHex(hex)
    local function channel(c)
        local v = c / 255
        if v <= 0.03928 then
            return v / 12.92
        end
        return ((v + 0.055) / 1.055) ^ 2.4
    end
    local lum = 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    if lum > 0.42 then
        return "#14161c"
    end
    return "#f5f7fb"
end

local function safeColor(role, fallback)
    if type(noctalia) == "table" and type(noctalia.getColor) == "function" then
        local c = noctalia.getColor(role)
        if type(c) == "string" and c:match("^#%x%x%x%x%x%x$") then
            return c
        end
    end
    return fallback
end

function M.palette()
    local primary = safeColor("primary", "#7aa2f7")
    local surface = safeColor("surface", "#1e1e2e")
    local surfaceVar = safeColor("surface_variant", "#313244")
    local onSurface = safeColor("on_surface", "#cdd6f4")
    local isDark = true
    if type(noctalia) == "table" and type(noctalia.isDarkMode) == "function" then
        isDark = noctalia.isDarkMode()
    end

    -- Distinct, harmonious 8-color categorical palette adapted to dark/light mode.
    -- First slice uses the active Noctalia primary color.
    local colors
    if isDark then
        colors = {
            primary,
            "#73daca", -- teal
            "#e0af68", -- amber
            "#f7768e", -- rose
            "#9ece6a", -- green
            "#bb9af7", -- lavender
            "#7dcfff", -- sky
            "#ff9e64", -- peach
        }
    else
        colors = {
            primary,
            "#179299", -- teal
            "#df8e1d", -- amber
            "#d20f39", -- rose
            "#40a02b", -- green
            "#8839ef", -- violet
            "#04a5e5", -- sky
            "#fe640b", -- orange
        }
    end

    return colors, surface, surfaceVar, onSurface
end

-- Returns ordered slice records for today (activities list order first, then any logged-only activity).
function M.buildSlices(data, now)
    local totals = M.todayTotals(data, now)
    local colors = M.palette()
    local slices = {}
    local seen = {}
    local grandTotal = 0

    for idx, act in ipairs(data.activities) do
        local sec = totals[act] or 0
        seen[act] = true
        if sec > 0 then
            grandTotal = grandTotal + sec
            table.insert(slices, {
                name = act,
                seconds = sec,
                color = colors[((idx - 1) % #colors) + 1],
            })
        end
    end

    local extras = {}
    for act, sec in pairs(totals) do
        if not seen[act] and sec > 0 then
            table.insert(extras, act)
        end
    end
    table.sort(extras)

    for j, act in ipairs(extras) do
        local sec = totals[act] or 0
        grandTotal = grandTotal + sec
        table.insert(slices, {
            name = act,
            seconds = sec,
            color = colors[((#data.activities + j - 1) % #colors) + 1],
        })
    end

    for _, slice in ipairs(slices) do
        if grandTotal > 0 then
            slice.ratio = slice.seconds / grandTotal
            slice.angle = slice.ratio * 360
        else
            slice.ratio = 0
            slice.angle = 0
        end
    end

    return slices, grandTotal
end

function M.colorForActivity(data, name)
    local colors = M.palette()
    for idx, act in ipairs(data.activities) do
        if act == name then
            return colors[((idx - 1) % #colors) + 1]
        end
    end
    return colors[1]
end

local function polar(cx, cy, r, angleDeg)
    local rad = math.rad(angleDeg)
    return cx + r * math.cos(rad), cy + r * math.sin(rad)
end

-- Builds a crisp proportional SVG pie chart string.
function M.buildPieSvg(data, now, size)
    local sz = size or 268
    local cx = sz / 2
    local cy = sz / 2
    local r = (sz / 2) - 10
    local slices, total = M.buildSlices(data, now)
    local _, surface, surfaceVar, onSurface = M.palette()

    local parts = {
        string.format(
            '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">',
            sz, sz, sz, sz
        ),
    }

    if total <= 0 or #slices == 0 then
        table.insert(parts, string.format(
            '<circle cx="%.2f" cy="%.2f" r="%.2f" fill="%s" stroke="%s" stroke-width="2"/>',
            cx, cy, r, surfaceVar, mixHex(surfaceVar, onSurface, 0.2)
        ))
        table.insert(parts, string.format(
            '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="13" fill="%s">No time logged</text>',
            cx, cy - 8, mixHex(surfaceVar, onSurface, 0.7)
        ))
        table.insert(parts, string.format(
            '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="11" fill="%s">Select an activity &amp; start</text>',
            cx, cy + 12, mixHex(surfaceVar, onSurface, 0.52)
        ))
        table.insert(parts, "</svg>")
        return table.concat(parts, "\n"), slices, total
    end

    if #slices == 1 then
        local sl = slices[1]
        local fg = contrastText(sl.color)
        table.insert(parts, string.format(
            '<circle cx="%.2f" cy="%.2f" r="%.2f" fill="%s" stroke="%s" stroke-width="2"/>',
            cx, cy, r, sl.color, surface
        ))
        table.insert(parts, string.format(
            '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="14" font-weight="600" fill="%s">%s</text>',
            cx, cy - 9, fg, xmlEscape(truncateText(sl.name, 16))
        ))
        table.insert(parts, string.format(
            '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="12" fill="%s">100%%</text>',
            cx, cy + 11, fg
        ))
        table.insert(parts, "</svg>")
        return table.concat(parts, "\n"), slices, total
    end

    local startDeg = -90
    for _, sl in ipairs(slices) do
        local sweep = sl.angle
        local endDeg = startDeg + sweep
        local x1, y1 = polar(cx, cy, r, startDeg)
        local x2, y2 = polar(cx, cy, r, endDeg)
        local largeArc = (sweep > 180) and 1 or 0
        local d = string.format(
            "M %.2f %.2f L %.2f %.2f A %.2f %.2f 0 %d 1 %.2f %.2f Z",
            cx, cy, x1, y1, r, r, largeArc, x2, y2
        )
        table.insert(parts, string.format(
            '<path d="%s" fill="%s" stroke="%s" stroke-width="2" stroke-linejoin="round"/>',
            d, sl.color, surface
        ))
        startDeg = endDeg
    end

    -- Draw labels in a second pass so they always render cleanly above slice strokes.
    -- Uses name + rounded % so the SVG only needs redrawing when proportions change (no 1s flicker).
    startDeg = -90
    for _, sl in ipairs(slices) do
        local sweep = sl.angle
        local midDeg = startDeg + sweep / 2
        if sl.ratio >= 0.05 and sweep >= 24 then
            local lr = (sl.ratio >= 0.5) and (r * 0.42) or (r * 0.6)
            local lx, ly = polar(cx, cy, lr, midDeg)
            local fg = contrastText(sl.color)
            local maxChars = (sweep >= 70) and 14 or (sweep >= 40 and 10 or 7)
            local fontSize = (sweep >= 55) and 11.5 or 10
            local pct = math.floor(sl.ratio * 100 + 0.5)
            table.insert(parts, string.format(
                '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="%.1f" font-weight="600" fill="%s">%s</text>',
                lx, ly - 7, fontSize, fg, xmlEscape(truncateText(sl.name, maxChars))
            ))
            table.insert(parts, string.format(
                '<text x="%.2f" y="%.2f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="%.1f" fill="%s">%d%%</text>',
                lx, ly + 7, fontSize - 0.5, fg, pct
            ))
        end
        startDeg = startDeg + sweep
    end

    table.insert(parts, "</svg>")
    return table.concat(parts, "\n"), slices, total
end

return M
