--!nonstrict
-- Shared state, atomic JSON persistence, midnight splitting, and duration formatters
-- for the Noctalia v5 daybar plugin.

local M = {}

M.MAX_ACTIVITIES = 8
M.DEFAULT_ACTIVITIES = { "anki", "reading", "listening", "passive listening" }
M.STATE_KEY = "daybar_snapshot"

local broadcastSeq = 0

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.dayKey(ts)
    return os.date("%Y-%m-%d", ts or os.time())
end

local function parseDayKey(dayStr)
    if type(dayStr) ~= "string" then
        return nil
    end
    local y, m, d = dayStr:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then
        return nil
    end
    -- Use local noon to avoid DST midnight ambiguity when stepping calendar days.
    return os.time({
        year = tonumber(y),
        month = tonumber(m),
        day = tonumber(d),
        hour = 12,
        min = 0,
        sec = 0,
    })
end

function M.shiftDay(dayStr, deltaDays)
    local base = parseDayKey(dayStr) or os.time()
    local t = os.date("*t", base)
    local shifted = os.time({
        year = t.year,
        month = t.month,
        day = t.day + (deltaDays or 0),
        hour = 12,
        min = 0,
        sec = 0,
    })
    return os.date("%Y-%m-%d", shifted)
end

-- Returns Monday-Sunday week info for the calendar day `dayStr`.
function M.weekInfo(dayStr)
    local targetDay = parseDayKey(dayStr) and dayStr or M.dayKey(os.time())
    local t = os.date("*t", parseDayKey(targetDay))
    -- Lua wday: 1=Sun, 2=Mon, ..., 7=Sat -> offset from Monday (0..6).
    local offsetFromMon = (t.wday + 5) % 7
    local mondayDay = M.shiftDay(targetDay, -offsetFromMon)
    local sundayDay = M.shiftDay(mondayDay, 6)
    local monTs = parseDayKey(mondayDay)
    local sunTs = parseDayKey(sundayDay)
    -- Pure ISO-8601 week calculation (Luau's os.date does not support %G / %V).
    local thuDay = M.shiftDay(mondayDay, 3)
    local thuT = os.date("*t", parseDayKey(thuDay))
    local isoWeekNum = math.floor((thuT.yday - 1) / 7) + 1
    local isoWeek = string.format("%04d-W%02d", thuT.year, isoWeekNum)

    local dayNames = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
    local days = {}
    for i = 0, 6 do
        local dKey = M.shiftDay(mondayDay, i)
        local dt = os.date("*t", parseDayKey(dKey))
        table.insert(days, {
            day = dKey,
            label = dayNames[i + 1],
            shortDate = string.format("%02d", dt.day),
        })
    end

    local monLabel = os.date("%b %d", monTs)
    local sunLabel = os.date("%b %d", sunTs)
    return {
        weekKey = isoWeek,
        rangeLabel = string.format("%s – %s", monLabel, sunLabel),
        startDay = mondayDay,
        endDay = sundayDay,
        days = days,
    }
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

-- Iterates [startTs, endTs) split at local midnight boundaries.
local function forEachDaySegment(startTs, endTs, fn)
    local cur = math.floor(startTs)
    local finish = math.floor(endTs)
    while cur < finish do
        local day = M.dayKey(cur)
        local boundary = M.nextMidnightTs(cur)
        if boundary <= cur then
            boundary = cur + 86400
        end
        local segEnd = math.min(finish, boundary)
        local delta = segEnd - cur
        if delta > 0 then
            fn(day, delta)
        end
        cur = segEnd
    end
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
        targets = {},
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

    if type(raw.targets) == "table" then
        data.targets = {}
        for act, sec in pairs(raw.targets) do
            local n = tonumber(sec)
            if type(act) == "string" and n and n > 0 then
                data.targets[act] = math.floor(n)
            end
        end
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

function M.broadcast()
    broadcastSeq = broadcastSeq + 1
    if type(noctalia) == "table" and type(noctalia.state) == "table" and type(noctalia.state.set) == "function" then
        noctalia.state.set(M.STATE_KEY, tostring(os.time()) .. ":" .. tostring(broadcastSeq))
    end
end

-- Single mutation seam: loads fresh data, runs mutator(data, now), atomically saves,
-- and broadcasts state changes to all plugin entries (widget + panel).
function M.apply(mutator, now)
    local ts = math.floor(now or os.time())
    local data = M.load()
    local ok, err = mutator(data, ts)
    if not ok then
        return false, err, data
    end
    local saved, saveErr = M.save(data)
    if not saved then
        return false, saveErr or "save failed", data
    end
    M.broadcast()
    return true, nil, data
end

-- Splits [startTs, endTs) across local midnight boundaries and adds seconds to daily_logs.
function M.commitInterval(data, activity, startTs, endTs)
    if not activity or activity == "" or not startTs or not endTs then
        return 0
    end
    local totalAdded = 0
    forEachDaySegment(startTs, endTs, function(day, delta)
        if type(data.daily_logs[day]) ~= "table" then
            data.daily_logs[day] = {}
        end
        data.daily_logs[day][activity] = (data.daily_logs[day][activity] or 0) + delta
        totalAdded = totalAdded + delta
    end)
    return totalAdded
end

-- Returns activity -> total seconds for `now`'s local day,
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
        forEachDaySegment(s.started_at, ts, function(day, delta)
            if day == today then
                totals[s.activity] = (totals[s.activity] or 0) + delta
            end
        end)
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

-- Parses manual duration input into seconds.
-- Supports: "45" (minutes), "45m", "55m 39s", "2h", "2hr", "1h 30m", "1:30" (H:MM), "0:55:39" (H:MM:SS), "90s".
function M.parseDuration(raw)
    local s = trim(raw):lower()
    if s == "" then
        return nil, "Enter a duration (e.g. 45m, 1h 30m, 55m 39s, 0:55:39)"
    end
    if s:sub(1, 1) == "-" then
        return nil, "Duration must be positive"
    end

    -- Plain number defaults to minutes.
    local plainNum = s:match("^(%d+)$")
    if plainNum then
        local secs = tonumber(plainNum) * 60
        if secs <= 0 then
            return nil, "Duration must be greater than 0"
        end
        return secs
    end

    -- H:MM:SS format (e.g. "0:55:39" -> 55m 39s, "1:15:30" -> 1h 15m 30s).
    local h3, m3, s3 = s:match("^(%d+):(%d+):(%d+)$")
    if h3 and m3 and s3 then
        local secs = tonumber(h3) * 3600 + tonumber(m3) * 60 + tonumber(s3)
        if secs <= 0 then
            return nil, "Duration must be greater than 0"
        end
        return secs
    end

    -- H:MM format (e.g. "1:30" -> 1h 30m).
    local hh, mm = s:match("^(%d+):(%d+)$")
    if hh and mm then
        local secs = tonumber(hh) * 3600 + tonumber(mm) * 60
        if secs <= 0 then
            return nil, "Duration must be greater than 0"
        end
        return secs
    end

    -- Unit tokens: h/hr/hrs/hour/hours, m/min/mins/minute/minutes, s/sec/secs/second/seconds.
    local total = 0
    local matchedAny = false
    local pos = 1
    while pos <= #s do
        local wsEnd = s:match("^%s*()", pos)
        pos = wsEnd
        if pos > #s then
            break
        end
        local numStr, unit, nextPos = s:match("^(%d+)%s*([a-z]+)()", pos)
        if not numStr then
            return nil, "Invalid format (e.g. 45m, 1h 30m, 55m 39s, 0:55:39)"
        end
        local n = tonumber(numStr)
        if unit == "h" or unit == "hr" or unit == "hrs" or unit == "hour" or unit == "hours" then
            total = total + n * 3600
        elseif unit == "m" or unit == "min" or unit == "mins" or unit == "minute" or unit == "minutes" then
            total = total + n * 60
        elseif unit == "s" or unit == "sec" or unit == "secs" or unit == "second" or unit == "seconds" then
            total = total + n
        else
            return nil, "Unknown unit '" .. unit .. "' (use h, m, or s)"
        end
        matchedAny = true
        pos = nextPos
    end

    if not matchedAny or total <= 0 then
        return nil, "Duration must be greater than 0"
    end
    return total
end

function M.addTime(data, activityName, rawDuration, now, targetDay)
    local target = trim(activityName or data.selected_activity)
    if target == "" then
        return false, "Select an activity first"
    end
    local secs, err = M.parseDuration(rawDuration)
    if not secs then
        return false, err
    end
    local ts = math.floor(now or os.time())
    local day = (type(targetDay) == "string" and parseDayKey(targetDay)) and targetDay or M.dayKey(ts)
    if type(data.daily_logs[day]) ~= "table" then
        data.daily_logs[day] = {}
    end
    data.daily_logs[day][target] = (data.daily_logs[day][target] or 0) + secs
    return true, nil, secs, day
end

function M.setTarget(data, activityName, rawDuration)
    local target = trim(activityName or data.selected_activity)
    if target == "" then
        return false, "Select an activity first"
    end
    if type(data.targets) ~= "table" then
        data.targets = {}
    end
    local s = trim(rawDuration):lower()
    if s == "" or s == "0" or s == "off" or s == "clear" or s == "none" then
        if data.targets[target] == nil then
            return false, "No target set for " .. target
        end
        data.targets[target] = nil
        return true, nil, 0
    end
    local secs, err = M.parseDuration(s)
    if not secs then
        return false, err
    end
    data.targets[target] = secs
    return true, nil, secs
end

function M.activeTargets(data)
    local out = {}
    if type(data.targets) ~= "table" then
        return out
    end
    for _, act in ipairs(data.activities) do
        local t = tonumber(data.targets[act])
        if t and t > 0 then
            out[act] = math.floor(t)
        end
    end
    return out
end

-- Returns (metAllTargets, hasAnyTarget) for `dayStr`.
function M.dayMeetsTargets(data, dayStr, now)
    local targets = M.activeTargets(data)
    local hasAny = false
    for _ in pairs(targets) do
        hasAny = true
        break
    end
    if not hasAny then
        return false, false
    end
    local totals = M.totalsForDay(data, dayStr, now)
    for act, minSec in pairs(targets) do
        if (totals[act] or 0) < minSec then
            return false, true
        end
    end
    return true, true
end

-- Global daily streak: consecutive days meeting ALL active targets.
-- Today being still incomplete does not break the streak earned through yesterday.
function M.globalStreak(data, now)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local todayMet, hasAny = M.dayMeetsTargets(data, today, ts)
    if not hasAny then
        return 0, false, false
    end
    local streak = todayMet and 1 or 0
    local cursor = M.shiftDay(today, -1)
    for _ = 1, 3650 do
        local met = M.dayMeetsTargets(data, cursor, ts)
        if not met then
            break
        end
        streak = streak + 1
        cursor = M.shiftDay(cursor, -1)
    end
    return streak, todayMet, true
end

local function computeStreakFromPredicate(data, now, qualifiesFn)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local todayActive = qualifiesFn(today)

    local current = todayActive and 1 or 0
    local cursor = M.shiftDay(today, -1)
    for _ = 1, 3650 do
        if not qualifiesFn(cursor) then
            break
        end
        current = current + 1
        cursor = M.shiftDay(cursor, -1)
    end

    local allDays = {}
    local seen = {}
    for day in pairs(data.daily_logs) do
        if type(day) == "string" and day <= today and not seen[day] then
            seen[day] = true
            table.insert(allDays, day)
        end
    end
    if not seen[today] then
        table.insert(allDays, today)
    end
    table.sort(allDays)

    local best = current
    local run = 0
    local prevDay = nil
    for _, day in ipairs(allDays) do
        if qualifiesFn(day) then
            if prevDay and M.shiftDay(prevDay, 1) == day then
                run = run + 1
            else
                run = 1
            end
            if run > best then
                best = run
            end
            prevDay = day
        else
            run = 0
            prevDay = nil
        end
    end

    return current, best, todayActive
end

-- Per-activity streak: uses target when configured, otherwise any duration > 0 counts.
function M.activityStreak(data, activityName, now)
    local target = trim(activityName)
    if target == "" then
        return 0, 0, false
    end
    local minSec = (type(data.targets) == "table" and tonumber(data.targets[target])) or 0
    local threshold = (minSec > 0) and math.floor(minSec) or 1
    return computeStreakFromPredicate(data, now, function(day)
        local totals = M.totalsForDay(data, day, now)
        return (totals[target] or 0) >= threshold
    end)
end

-- Global tracking streak: any day with total tracked time > 0 counts.
function M.trackingStreak(data, now)
    return computeStreakFromPredicate(data, now, function(day)
        local totals = M.totalsForDay(data, day, now)
        for _, sec in pairs(totals) do
            if sec and sec > 0 then
                return true
            end
        end
        return false
    end)
end

-- Builds GitHub-style rolling Mon-Sun x numWeeks heatmap grid data (never locked to a calendar month).
-- activityName == nil or "" means global tracking across all activities.
-- endDayOverride shifts the rightmost week left into history when browsing older windows.
function M.heatmapData(data, activityName, numWeeks, now, endDayOverride)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local filter = trim(activityName or "")
    local isAll = (filter == "")
    local weeksCount = math.max(4, math.floor(numWeeks or 18))

    local anchorDay = (type(endDayOverride) == "string" and parseDayKey(endDayOverride) and endDayOverride < today)
        and endDayOverride
        or today
    local curWeek = M.weekInfo(anchorDay)
    local startMonday = M.shiftDay(curWeek.startDay, -(weeksCount - 1) * 7)
    local targetSec = (not isAll and type(data.targets) == "table" and tonumber(data.targets[filter])) or 0

    local weeks = {}
    local maxSeconds = 0
    local activeDays = 0
    local lastMonth = nil

    for w = 0, weeksCount - 1 do
        local wStart = M.shiftDay(startMonday, w * 7)
        local days = {}
        local monthLabel = ""
        for d = 0, 6 do
            local dayKey = M.shiftDay(wStart, d)
            local isFuture = (dayKey > today)
            local sec = 0
            if not isFuture then
                local totals = M.totalsForDay(data, dayKey, ts)
                if isAll then
                    for _, v in pairs(totals) do
                        if v and v > 0 then
                            sec = sec + v
                        end
                    end
                else
                    sec = totals[filter] or 0
                end
            end
            if sec > maxSeconds then
                maxSeconds = sec
            end
            if sec > 0 then
                activeDays = activeDays + 1
            end
            local dayMonth = dayKey:sub(1, 7)
            if d == 0 then
                if lastMonth ~= nil and dayMonth ~= lastMonth then
                    monthLabel = os.date("%b", parseDayKey(dayKey))
                elseif lastMonth == nil then
                    monthLabel = os.date("%b", parseDayKey(dayKey))
                end
                lastMonth = dayMonth
            elseif dayKey:sub(9, 10) == "01" and dayMonth ~= lastMonth then
                monthLabel = os.date("%b", parseDayKey(dayKey))
                lastMonth = dayMonth
            end
            table.insert(days, {
                day = dayKey,
                seconds = sec,
                level = 0,
                isToday = (dayKey == today),
                isFuture = isFuture,
            })
        end
        table.insert(weeks, { startDay = wStart, days = days, monthLabel = monthLabel })
    end

    for _, wk in ipairs(weeks) do
        for _, cell in ipairs(wk.days) do
            if cell.seconds > 0 then
                if targetSec > 0 then
                    local ratio = cell.seconds / targetSec
                    if ratio >= 1.5 then
                        cell.level = 4
                    elseif ratio >= 1.0 then
                        cell.level = 3
                    elseif ratio >= 0.5 then
                        cell.level = 2
                    else
                        cell.level = 1
                    end
                else
                    local ratio = (maxSeconds > 0) and (cell.seconds / maxSeconds) or 0
                    if ratio > 0.75 then
                        cell.level = 4
                    elseif ratio > 0.5 then
                        cell.level = 3
                    elseif ratio > 0.25 then
                        cell.level = 2
                    else
                        cell.level = 1
                    end
                end
            end
        end
    end

    local currentStreak, bestStreak
    if isAll then
        currentStreak, bestStreak = M.trackingStreak(data, ts)
    else
        currentStreak, bestStreak = M.activityStreak(data, filter, ts)
    end

    local firstTs = parseDayKey(startMonday)
    local lastTs = parseDayKey(curWeek.endDay)
    local rangeLabel = string.format("%s – %s", os.date("%b %d", firstTs), os.date("%b %d", lastTs))

    return {
        weeks = weeks,
        startDay = startMonday,
        endDay = curWeek.endDay,
        rangeLabel = rangeLabel,
        isLatest = (curWeek.startDay >= M.weekInfo(today).startDay),
        maxSeconds = maxSeconds,
        activeDays = activeDays,
        currentStreak = currentStreak,
        bestStreak = bestStreak,
        filter = isAll and "All" or filter,
    }
end

function M.subtractTime(data, activityName, seconds, day)
    local target = trim(activityName)
    local secs = math.floor(tonumber(seconds) or 0)
    if target == "" or secs <= 0 or type(day) ~= "string" or day == "" then
        return false
    end
    local log = data.daily_logs[day]
    if type(log) ~= "table" or not log[target] then
        return false
    end
    local remaining = log[target] - secs
    if remaining <= 0 then
        log[target] = nil
    else
        log[target] = remaining
    end
    return true
end

function M.resetActivityToday(data, activityName, now, targetDay)
    local target = trim(activityName or data.selected_activity)
    if target == "" then
        return false, "Select an activity first"
    end
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local day = (type(targetDay) == "string" and parseDayKey(targetDay)) and targetDay or today
    local changed = false

    if day == today and data.active_session and data.active_session.activity == target then
        data.active_session = nil
        data.selected_activity = target
        changed = true
    end

    local log = data.daily_logs[day]
    if type(log) == "table" and log[target] ~= nil then
        log[target] = nil
        changed = true
    end

    if not changed then
        return false, "Nothing logged for this activity on " .. day
    end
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

function M.renameActivity(data, oldRawName, newRawName)
    local oldName = trim(oldRawName)
    local newName = trim(newRawName)
    if oldName == "" then
        return false, "Activity not found"
    end
    if newName == "" then
        return false, "Activity name cannot be empty"
    end
    local idx = nil
    for i, existing in ipairs(data.activities) do
        if existing == oldName then
            idx = i
            break
        end
    end
    if not idx then
        return false, "Activity not found"
    end
    if newName == oldName then
        return false, "Activity name is unchanged"
    end
    local lower = newName:lower()
    for i, existing in ipairs(data.activities) do
        if i ~= idx and existing:lower() == lower then
            return false, "Activity already exists"
        end
    end

    data.activities[idx] = newName

    if data.selected_activity == oldName then
        data.selected_activity = newName
    end

    if data.active_session and data.active_session.activity == oldName then
        data.active_session.activity = newName
    end

    if type(data.targets) == "table" and data.targets[oldName] ~= nil then
        data.targets[newName] = data.targets[oldName]
        data.targets[oldName] = nil
    end

    if type(data.daily_logs) == "table" then
        for _, entries in pairs(data.daily_logs) do
            if type(entries) == "table" and entries[oldName] ~= nil then
                local oldSec = tonumber(entries[oldName]) or 0
                if oldSec > 0 then
                    entries[newName] = (tonumber(entries[newName]) or 0) + oldSec
                end
                entries[oldName] = nil
            end
        end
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
    if type(data.targets) == "table" then
        data.targets[target] = nil
    end
    return true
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
    local surfaceVar = safeColor("surface_container", "#313244")
    local onSurface = safeColor("on_surface", "#cdd6f4")
    local isDark = true
    if type(noctalia) == "table" and type(noctalia.isDarkMode) == "function" then
        isDark = noctalia.isDarkMode()
    end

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

-- Returns ordered slice records for an arbitrary totals map (activities order first, then logged-only).
function M.buildSlicesForTotals(data, totals)
    local colors = M.palette()
    local slices = {}
    local seen = {}
    local grandTotal = 0
    local safeTotals = (type(totals) == "table") and totals or {}

    for idx, act in ipairs(data.activities) do
        local sec = safeTotals[act] or 0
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
    for act, sec in pairs(safeTotals) do
        if not seen[act] and sec > 0 then
            table.insert(extras, act)
        end
    end
    table.sort(extras)

    for j, act in ipairs(extras) do
        local sec = safeTotals[act] or 0
        grandTotal = grandTotal + sec
        table.insert(slices, {
            name = act,
            seconds = sec,
            color = colors[((#data.activities + j - 1) % #colors) + 1],
        })
    end

    for _, slice in ipairs(slices) do
        slice.ratio = (grandTotal > 0) and (slice.seconds / grandTotal) or 0
    end

    return slices, grandTotal
end

-- Returns totals map for any day; includes live running seconds when `dayStr` is today.
function M.totalsForDay(data, dayStr, now)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    if not dayStr or dayStr == today then
        return M.todayTotals(data, ts)
    end
    local out = {}
    local log = data.daily_logs[dayStr]
    if type(log) == "table" then
        for act, sec in pairs(log) do
            if sec and sec > 0 then
                out[act] = sec
            end
        end
    end
    return out
end

-- Returns ordered slice records for any day.
function M.slicesForDay(data, dayStr, now)
    return M.buildSlicesForTotals(data, M.totalsForDay(data, dayStr, now))
end

-- Returns ordered slice records for today (including any live uncommitted running segment).
function M.buildSlices(data, now)
    return M.buildSlicesForTotals(data, M.todayTotals(data, now))
end

-- Aggregates a Monday-Sunday week summary for the 7 horizontal bars & breakdown.
function M.weekSummary(data, weekInfo, now)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local weekTotals = {}
    local dayEntries = {}
    local maxDayTotal = 0

    for _, d in ipairs(weekInfo.days) do
        local dayTotals = M.totalsForDay(data, d.day, ts)
        local slices, total = M.buildSlicesForTotals(data, dayTotals)
        local met, hasTargets = false, false
        if d.day <= today then
            met, hasTargets = M.dayMeetsTargets(data, d.day, ts)
        end
        if total > maxDayTotal then
            maxDayTotal = total
        end
        for act, sec in pairs(dayTotals) do
            weekTotals[act] = (weekTotals[act] or 0) + sec
        end
        table.insert(dayEntries, {
            day = d.day,
            label = d.label,
            shortDate = d.shortDate,
            slices = slices,
            total = total,
            met = met,
            hasTargets = hasTargets,
            isToday = (d.day == today),
            isFuture = (d.day > today),
        })
    end

    local weekSlices, grandTotal = M.buildSlicesForTotals(data, weekTotals)
    return {
        days = dayEntries,
        slices = weekSlices,
        grandTotal = grandTotal,
        maxDayTotal = maxDayTotal,
    }
end

-- Computes integer segment widths summing exactly to the usable stacked-bar width.
function M.computeSegmentWidths(slices, totalWidth, gap)
    local count = #slices
    if count == 0 then
        return {}
    end
    local usable = math.max(count * 4, totalWidth - gap * (count - 1))
    local widths = {}
    local used = 0

    for i, sl in ipairs(slices) do
        local w = math.max(4, math.floor(sl.ratio * usable + 0.5))
        widths[i] = w
        used = used + w
    end

    local diff = usable - used
    if diff ~= 0 then
        local largestIdx = 1
        for i = 2, count do
            if widths[i] > widths[largestIdx] then
                largestIdx = i
            end
        end
        widths[largestIdx] = math.max(4, widths[largestIdx] + diff)
    end

    return widths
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

return M
