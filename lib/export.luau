--!nonstrict
-- Daily recap card generator (SVG -> PNG via rsvg-convert with SVG fallback),
-- export state persistence, and 23:59 + catch-up scheduler for daybar.

local tracker = require("./tracker.luau")

local M = {}

local CARD_WIDTH = 640
local CARD_PAD = 32
local BAR_HEIGHT = 36
local BAR_PAD = 4
local BAR_GAP = 3
local ROW_HEIGHT = 50
local HEADER_Y = 48
local BAR_Y = 76
local DIV_Y = 134
local LIST_START_Y = 160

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

local function expandPath(raw)
    local p = trim(raw)
    if p == "" then
        return ""
    end
    if type(noctalia) == "table" and type(noctalia.expandPath) == "function" then
        p = noctalia.expandPath(p)
    elseif p:sub(1, 1) == "~" and type(os.getenv) == "function" then
        local home = os.getenv("HOME")
        if home and home ~= "" then
            p = home .. p:sub(2)
        end
    end
    return (p:gsub("/+$", ""))
end

local function writeAtomic(path, content)
    local tmp = path .. ".tmp"
    local ok, werr = noctalia.writeFile(tmp, content)
    if not ok then
        return false, werr or "write failed"
    end
    local rok = noctalia.renameFile(tmp, path)
    if not rok then
        local okDirect, derr = noctalia.writeFile(path, content)
        noctalia.removeFile(tmp)
        if not okDirect then
            return false, derr or "write failed"
        end
    end
    return true
end

function M.statePath()
    return noctalia.pluginDataDir() .. "/export_state.json"
end

function M.defaultState()
    return {
        auto_export = false,
        exported = {},
    }
end

function M.loadState()
    local path = M.statePath()
    if not noctalia.fileExists(path) then
        return M.defaultState()
    end
    local content = noctalia.readFile(path)
    if not content or content == "" then
        return M.defaultState()
    end
    local decoded = noctalia.json.decode(content)
    if type(decoded) ~= "table" then
        return M.defaultState()
    end
    local exported = {}
    if type(decoded.exported) == "table" then
        for day, entry in pairs(decoded.exported) do
            if type(day) == "string" and type(entry) == "table" and type(entry.sig) == "string" then
                exported[day] = {
                    sig = entry.sig,
                    file = (type(entry.file) == "string") and entry.file or (day .. ".png"),
                }
            end
        end
    end
    return {
        auto_export = (decoded.auto_export == true),
        exported = exported,
    }
end

function M.saveState(state)
    local encoded, err = noctalia.json.encode(state, true)
    if not encoded then
        return false, err or "encode failed"
    end
    return writeAtomic(M.statePath(), encoded)
end

function M.isAutoExportEnabled()
    return M.loadState().auto_export == true
end

function M.setAutoExport(enabled)
    local state = M.loadState()
    state.auto_export = (enabled == true)
    local ok, err = M.saveState(state)
    if not ok then
        return false, err
    end
    tracker.broadcast()
    return true
end

function M.exportDir()
    if type(noctalia) ~= "table" or type(noctalia.getConfig) ~= "function" then
        return ""
    end
    local val = noctalia.getConfig("export_dir")
    return expandPath(val)
end

function M.daySignature(slices, grandTotal)
    local parts = { tostring(math.floor(grandTotal or 0)) }
    for _, sl in ipairs(slices) do
        table.insert(parts, string.format("%s:%d:%s", sl.name, math.floor(sl.seconds or 0), sl.color))
    end
    return table.concat(parts, "|")
end

-- Renders a crisp, theme-matched recap card SVG for a single day.
function M.buildCardSvg(day, slices, grandTotal)
    local colors, surface, surfaceContainer, onSurface = tracker.palette()
    local primary = colors[1] or "#7aa2f7"
    local innerW = CARD_WIDTH - CARD_PAD * 2
    local contentRows = math.max(1, #slices)
    local cardHeight = LIST_START_Y + (contentRows * ROW_HEIGHT) + 28
    local totalText = tracker.formatHuman(grandTotal)
    local badgeX = CARD_PAD + 142

    local parts = {
        string.format(
            '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">',
            CARD_WIDTH, cardHeight, CARD_WIDTH, cardHeight
        ),
        string.format(
            '<rect x="0.5" y="0.5" width="%d" height="%d" rx="18" fill="%s" stroke="%s" stroke-opacity="0.14"/>',
            CARD_WIDTH - 1, cardHeight - 1, surface, onSurface
        ),
        string.format(
            '<text x="%d" y="%d" font-family="sans-serif" font-size="22" font-weight="700" fill="%s">%s</text>',
            CARD_PAD, HEADER_Y, primary, xmlEscape(day)
        ),
        string.format(
            '<rect x="%d" y="%d" width="66" height="22" rx="11" fill="%s" fill-opacity="0.16"/>',
            badgeX, HEADER_Y - 17, primary
        ),
        string.format(
            '<text x="%d" y="%d" text-anchor="middle" font-family="sans-serif" font-size="11.5" font-weight="600" fill="%s">daybar</text>',
            badgeX + 33, HEADER_Y - 2, primary
        ),
        string.format(
            '<text x="%d" y="%d" text-anchor="end" font-family="sans-serif" font-size="22" font-weight="700" fill="%s">%s</text>',
            CARD_WIDTH - CARD_PAD, HEADER_Y, onSurface, xmlEscape(totalText)
        ),
        string.format(
            '<rect x="%d" y="%d" width="%d" height="%d" rx="10" fill="%s"/>',
            CARD_PAD, BAR_Y, innerW, BAR_HEIGHT, surfaceContainer
        ),
    }

    if grandTotal <= 0 or #slices == 0 then
        table.insert(parts, string.format(
            '<text x="%.1f" y="%.1f" text-anchor="middle" dominant-baseline="middle" font-family="sans-serif" font-size="13" fill="%s" fill-opacity="0.65">No time logged</text>',
            CARD_WIDTH / 2, BAR_Y + BAR_HEIGHT / 2, onSurface
        ))
    else
        local segWidths = tracker.computeSegmentWidths(slices, innerW - BAR_PAD * 2, BAR_GAP)
        local x = CARD_PAD + BAR_PAD
        for i, sl in ipairs(slices) do
            local w = segWidths[i]
            table.insert(parts, string.format(
                '<rect x="%d" y="%d" width="%d" height="%d" rx="6" fill="%s"/>',
                x, BAR_Y + BAR_PAD, w, BAR_HEIGHT - BAR_PAD * 2, sl.color
            ))
            x = x + w + BAR_GAP
        end
    end

    table.insert(parts, string.format(
        '<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="%s" stroke-opacity="0.12" stroke-width="1"/>',
        CARD_PAD, DIV_Y, CARD_WIDTH - CARD_PAD, DIV_Y, onSurface
    ))

    if #slices == 0 then
        table.insert(parts, string.format(
            '<text x="%d" y="%d" font-family="sans-serif" font-size="13" fill="%s" fill-opacity="0.65">No activities were tracked on this day.</text>',
            CARD_PAD, LIST_START_Y + 22, onSurface
        ))
    else
        for i, sl in ipairs(slices) do
            local rowY = LIST_START_Y + (i - 1) * ROW_HEIGHT
            local textY = rowY + 14
            local barTrackY = rowY + 27
            local pct = math.floor(sl.ratio * 100 + 0.5)
            local fillW = math.min(innerW, math.max(6, math.floor(sl.ratio * innerW + 0.5)))

            table.insert(parts, string.format(
                '<circle cx="%d" cy="%d" r="5" fill="%s"/>',
                CARD_PAD + 6, textY - 5, sl.color
            ))
            table.insert(parts, string.format(
                '<text x="%d" y="%d" font-family="sans-serif" font-size="15" fill="%s">%s</text>',
                CARD_PAD + 20, textY, onSurface, xmlEscape(truncateText(sl.name, 34))
            ))
            table.insert(parts, string.format(
                '<text x="%d" y="%d" text-anchor="end" font-family="sans-serif" font-size="15" font-weight="600" fill="%s">%s</text>',
                CARD_WIDTH - CARD_PAD - 46, textY, onSurface, xmlEscape(tracker.formatHuman(sl.seconds))
            ))
            table.insert(parts, string.format(
                '<text x="%d" y="%d" text-anchor="end" font-family="sans-serif" font-size="13" fill="%s" fill-opacity="0.62">%d%%</text>',
                CARD_WIDTH - CARD_PAD, textY, onSurface, pct
            ))
            table.insert(parts, string.format(
                '<rect x="%d" y="%d" width="%d" height="7" rx="3.5" fill="%s"/>',
                CARD_PAD, barTrackY, innerW, surfaceContainer
            ))
            table.insert(parts, string.format(
                '<rect x="%d" y="%d" width="%d" height="7" rx="3.5" fill="%s"/>',
                CARD_PAD, barTrackY, fillW, sl.color
            ))
        end
    end

    table.insert(parts, "</svg>")
    return table.concat(parts, "\n")
end

-- Returns (slices, grandTotal) for `day`. Uses live uncommitted seconds when `day` is today.
function M.daySlices(data, day, now)
    local ts = math.floor(now or os.time())
    local today = tracker.dayKey(ts)
    if day == today then
        return tracker.buildSlices(data, ts)
    end
    return tracker.buildSlicesForTotals(data, data.daily_logs[day] or {})
end

-- Returns sorted list of { day, slices, total, sig } needing export under auto-export rules.
function M.pendingAutoExports(data, state, now)
    local ts = math.floor(now or os.time())
    local today = tracker.dayKey(ts)
    local localTime = os.date("*t", ts)
    local isNightlyWindow = (localTime.hour == 23 and localTime.min == 59)
    local exported = (type(state) == "table" and type(state.exported) == "table") and state.exported or {}
    local pending = {}

    local pastDays = {}
    for day in pairs(data.daily_logs) do
        if type(day) == "string" and day < today then
            table.insert(pastDays, day)
        end
    end
    table.sort(pastDays)

    for _, day in ipairs(pastDays) do
        local slices, total = M.daySlices(data, day, ts)
        if total > 0 then
            local sig = M.daySignature(slices, total)
            local prev = exported[day]
            if not prev or prev.sig ~= sig then
                table.insert(pending, { day = day, slices = slices, total = total, sig = sig })
            end
        end
    end

    if isNightlyWindow then
        local slices, total = M.daySlices(data, today, ts)
        if total > 0 then
            local sig = M.daySignature(slices, total)
            local prev = exported[today]
            if not prev or prev.sig ~= sig then
                table.insert(pending, { day = today, slices = slices, total = total, sig = sig })
            end
        end
    end

    return pending
end

local function recordExport(day, sig, filename)
    local state = M.loadState()
    state.exported[day] = { sig = sig, file = filename }
    M.saveState(state)
end

local function exportJob(job, dir, callback)
    local done = (type(callback) == "function") and callback or function() end
    local okDir, dirErr = noctalia.mkdirAll(dir)
    if not okDir then
        done(false, nil, dirErr or "Unable to create export directory")
        return
    end

    local svg = M.buildCardSvg(job.day, job.slices, job.total)
    local tmpSvg = noctalia.pluginDataDir() .. "/export_" .. job.day .. ".svg"
    local okSvg, svgErr = noctalia.writeFile(tmpSvg, svg)
    if not okSvg then
        done(false, nil, svgErr or "Unable to write temporary SVG")
        return
    end

    local pngName = job.day .. ".png"
    local finalPng = dir .. "/" .. pngName
    local tmpPng = finalPng .. ".tmp"

    local function fallbackToSvg(reason)
        noctalia.removeFile(tmpPng)
        noctalia.removeFile(tmpSvg)
        local svgName = job.day .. ".svg"
        local finalSvg = dir .. "/" .. svgName
        local okFallback, ferr = writeAtomic(finalSvg, svg)
        if not okFallback then
            done(false, nil, ferr or reason or "Export failed")
            return
        end
        recordExport(job.day, job.sig, svgName)
        done(true, svgName, "Saved SVG (rsvg-convert unavailable)")
    end

    if type(noctalia.runAsync) ~= "function" then
        fallbackToSvg("runAsync unavailable")
        return
    end

    noctalia.runAsync({ "rsvg-convert", "-f", "png", "-z", "2", "-o", tmpPng, tmpSvg }, function(res)
        if res and res.exitCode == 0 then
            local rok = noctalia.renameFile(tmpPng, finalPng)
            noctalia.removeFile(tmpSvg)
            if rok then
                recordExport(job.day, job.sig, pngName)
                done(true, pngName, nil)
                return
            end
            fallbackToSvg("Unable to finalize PNG")
            return
        end
        fallbackToSvg(res and res.stderr or "rsvg-convert failed")
    end)
end

-- Exports a single day (manual "Export now" seam). Allows exporting empty days when requested.
function M.exportDay(day, now, callback)
    local done = (type(callback) == "function") and callback or function() end
    local dir = M.exportDir()
    if dir == "" then
        done(false, nil, "Set Export folder in Settings → Plugins → daybar")
        return
    end
    local ts = math.floor(now or os.time())
    local data = tracker.load()
    local targetDay = day or tracker.dayKey(ts)
    local slices, total = M.daySlices(data, targetDay, ts)
    local sig = M.daySignature(slices, total)
    exportJob({ day = targetDay, slices = slices, total = total, sig = sig }, dir, done)
end

-- Exports all pending past days (catch-up) and today at 23:59 when auto-export is enabled.
function M.runScheduled(now, onComplete)
    local done = (type(onComplete) == "function") and onComplete or function() end
    local state = M.loadState()
    if not state.auto_export then
        done(0, nil)
        return
    end
    local dir = M.exportDir()
    if dir == "" then
        done(0, nil)
        return
    end

    local data = tracker.load()
    local jobs = M.pendingAutoExports(data, state, now)
    if #jobs == 0 then
        done(0, nil)
        return
    end

    local idx = 1
    local count = 0
    local lastErr = nil
    local function nextJob()
        if idx > #jobs then
            done(count, lastErr)
            return
        end
        local job = jobs[idx]
        idx = idx + 1
        exportJob(job, dir, function(ok, filename, err)
            if ok then
                count = count + 1
                if type(noctalia.log) == "function" then
                    noctalia.log("daybar exported " .. tostring(filename))
                end
            else
                lastErr = err
                if type(noctalia.log) == "function" then
                    noctalia.log("daybar export failed for " .. job.day .. ": " .. tostring(err))
                end
            end
            nextJob()
        end)
    end
    nextJob()
end

return M
