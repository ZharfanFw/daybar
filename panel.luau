--!nonstrict
-- Two-column panel UI for Noctalia v5 daybar.
-- Left: Day / Week native stacked bars, streak badge, targets, and image export controls.
-- Right: "+ activity" / "+ time" / "target" inline input, session controls, reset/undo, and activity list.

local tracker = require("./lib/tracker.luau")
local exporter = require("./lib/export.luau")

local BAR_WIDTH = 282
local LEFT_COL_WIDTH = 296
local isOpen = false
local viewMode = "day" -- "day" | "week" | "streak"
local viewedDay = nil -- nil means follow Today dynamically; "YYYY-MM-DD" when browsing history
local streakFilter = nil -- nil means "All" (global tracking streak), else activity name
local streakAnchorDay = nil -- nil means rolling window ending at current week; "YYYY-MM-DD" when shifted left
local inputMode = nil -- nil | "activity" | "time" | "target"
local inputText = ""
local inputSeed = 0
local errorMessage = ""
local noticeMessage = ""
local exportStatus = ""
local exportStatusIsError = false
local exporting = false
local confirmDelete = nil
local confirmReset = false
local renamingActivity = nil
local renameText = ""
local lastManualAdd = nil -- { activity = string, seconds = number, day = string }
local lastRenderedSec = -1

local render

local function activeDay(now)
    return viewedDay or tracker.dayKey(now)
end

local function syncTick(state)
    local running = isOpen and state == "running"
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(running)
    end
    noctalia.setUpdateInterval(running and 1000 or 5000)
end

local function closeInlineInput()
    inputMode = nil
    inputText = ""
    errorMessage = ""
end

local function closeRenameInput()
    renamingActivity = nil
    renameText = ""
    errorMessage = ""
end

local function clearTransientNotices()
    confirmDelete = nil
    confirmReset = false
    renamingActivity = nil
    renameText = ""
    errorMessage = ""
    noticeMessage = ""
end

local function submitRename(oldName, rawNewName)
    local trimmed = (rawNewName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == oldName then
        closeRenameInput()
        render()
        return
    end
    local ok, err = tracker.apply(function(fresh)
        return tracker.renameActivity(fresh, oldName, rawNewName)
    end)
    if ok then
        if streakFilter == oldName then
            streakFilter = trimmed
        end
        if lastManualAdd and lastManualAdd.activity == oldName then
            lastManualAdd.activity = trimmed
        end
        noticeMessage = string.format('Renamed "%s" → "%s"', oldName, trimmed)
        closeRenameInput()
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to rename activity"
    end
    render()
end

local function submitNewActivity(rawText)
    local ok, err = tracker.apply(function(fresh)
        return tracker.addActivity(fresh, rawText)
    end)
    if ok then
        closeInlineInput()
        noticeMessage = ""
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to add activity"
    end
    render()
end

local function submitAddTime(rawDuration)
    local targetDay = activeDay(os.time())
    local addedActivity, addedSeconds, addedDay
    local ok, err = tracker.apply(function(fresh, now)
        local target = fresh.selected_activity
        local resOk, resErr, secs, day = tracker.addTime(fresh, target, rawDuration, now, targetDay)
        if resOk then
            addedActivity = target
            addedSeconds = secs
            addedDay = day
        end
        return resOk, resErr
    end)
    if ok then
        closeInlineInput()
        confirmReset = false
        noticeMessage = ""
        lastManualAdd = {
            activity = addedActivity,
            seconds = addedSeconds,
            day = addedDay,
        }
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to add time"
    end
    render()
end

local function submitSetTarget(rawDuration)
    local targetAct, targetSecs
    local ok, err = tracker.apply(function(fresh)
        targetAct = fresh.selected_activity
        local resOk, resErr, secs = tracker.setTarget(fresh, targetAct, rawDuration)
        if resOk then
            targetSecs = secs
        end
        return resOk, resErr
    end)
    if ok then
        closeInlineInput()
        if targetSecs and targetSecs > 0 then
            noticeMessage = string.format("Target %s: %s/day", targetAct, tracker.formatHuman(targetSecs))
        else
            noticeMessage = string.format("Target cleared for %s", tostring(targetAct))
        end
        inputSeed = inputSeed + 1
    else
        errorMessage = err or "Unable to set target"
    end
    render()
end

local function buildExportFooter(effectiveDay, today)
    local autoEnabled = exporter.isAutoExportEnabled()
    local exportDir = exporter.exportDir()
    local isWeek = (viewMode == "week")
    local exportLabel = exporting and "Saving..." or (isWeek and "Export week" or "Export day")

    local rows = {
        ui.separator({ key = "left_export_sep", width = BAR_WIDTH }),
        ui.row({ key = "export_controls_row", width = BAR_WIDTH, gap = 6, align = "center" }, {
            ui.button({
                key = "auto_export_btn_" .. (autoEnabled and "on" or "off"),
                text = autoEnabled and "Auto 23:59: ON" or "Auto 23:59: OFF",
                variant = autoEnabled and "primary" or "outline",
                selected = autoEnabled,
                controlSize = "sm",
                flexGrow = 1,
                tooltip = (exportDir ~= "")
                    and ("Export folder: " .. exportDir)
                    or "Set Export folder in Settings → Plugins → daybar",
                onClick = function()
                    if not autoEnabled and exporter.exportDir() == "" then
                        exportStatus = "Set Export folder in Settings → Plugins → daybar"
                        exportStatusIsError = true
                        render()
                        return
                    end
                    local ok, err = exporter.setAutoExport(not autoEnabled)
                    if ok then
                        exportStatus = (not autoEnabled)
                            and "Auto-export enabled (23:59 + catch-up)"
                            or "Auto-export turned off"
                        exportStatusIsError = false
                    else
                        exportStatus = err or "Unable to update auto-export"
                        exportStatusIsError = true
                    end
                    render()
                end,
            }),
            ui.button({
                key = "export_now_btn",
                text = exportLabel,
                variant = "outline",
                controlSize = "sm",
                enabled = not exporting,
                tooltip = isWeek
                    and "Save the displayed week's recap card"
                    or ("Save recap card for " .. effectiveDay),
                onClick = function()
                    exporting = true
                    exportStatus = ""
                    exportStatusIsError = false
                    render()
                    local now = os.time()
                    local target = (effectiveDay <= today) and effectiveDay or today
                    local onDone = function(ok, filename, err)
                        exporting = false
                        if ok then
                            exportStatus = err
                                and ("Saved " .. tostring(filename) .. " (" .. err .. ")")
                                or ("Saved " .. tostring(filename))
                            exportStatusIsError = false
                        else
                            exportStatus = err or "Export failed"
                            exportStatusIsError = true
                        end
                        if isOpen then
                            render()
                        end
                    end
                    if isWeek then
                        exporter.exportWeek(target, now, onDone)
                    else
                        exporter.exportDay(target, now, onDone)
                    end
                end,
            }),
        }),
    }

    return rows
end

local function buildDayContent(slices, grandTotal, targets, surfaceVar, onSurface, effectiveDay, today)
    local barInnerWidth = BAR_WIDTH - 6
    local barGap = 2
    local barChildren = {}

    if grandTotal <= 0 or #slices == 0 then
        table.insert(barChildren, ui.label({
            key = "bar_empty_lbl",
            text = "No time logged",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    else
        local segWidths = tracker.computeSegmentWidths(slices, barInnerWidth, barGap)
        for i, sl in ipairs(slices) do
            local pct = math.floor(sl.ratio * 100 + 0.5)
            table.insert(barChildren, ui.box({
                key = "seg_" .. sl.name,
                width = segWidths[i],
                height = 22,
                radius = 5,
                fill = sl.color,
                tooltip = string.format("%s · %s (%d%%)", sl.name, tracker.formatHuman(sl.seconds), pct),
            }))
        end
    end

    local breakdownRows = {}
    for _, sl in ipairs(slices) do
        local pct = math.floor(sl.ratio * 100 + 0.5)
        local fillWidth = math.min(BAR_WIDTH, math.max(4, math.floor(sl.ratio * BAR_WIDTH + 0.5)))
        local targetSec = tonumber(targets[sl.name]) or 0
        local durText = tracker.formatHuman(sl.seconds)
        local metTarget = false
        if targetSec > 0 then
            metTarget = (sl.seconds >= targetSec)
            durText = string.format("%s / %s%s", durText, tracker.formatHuman(targetSec), metTarget and " ✓" or "")
        end

        table.insert(breakdownRows, ui.column({
            key = "bd_" .. sl.name,
            width = BAR_WIDTH,
            gap = 4,
        }, {
            ui.row({ key = "bd_top_" .. sl.name, width = BAR_WIDTH, align = "center", justify = "space_between" }, {
                ui.row({ key = "bd_lhs_" .. sl.name, gap = 6, align = "center", flexGrow = 1 }, {
                    ui.box({ key = "bd_dot_" .. sl.name, width = 8, height = 8, radius = 4, fill = sl.color }),
                    ui.label({ key = "bd_name_" .. sl.name, text = sl.name, fontSize = 12, color = onSurface }),
                }),
                ui.row({ key = "bd_rhs_" .. sl.name, gap = 10, align = "center" }, {
                    ui.label({
                        key = "bd_dur_" .. sl.name,
                        text = durText,
                        fontSize = 11.5,
                        fontWeight = "bold",
                        color = metTarget and "#9ece6a" or onSurface,
                    }),
                    ui.label({
                        key = "bd_pct_" .. sl.name,
                        text = string.format("%d%%", pct),
                        fontSize = 11,
                        color = onSurface,
                        opacity = 0.65,
                    }),
                }),
            }),
            ui.row({ key = "bd_track_" .. sl.name, width = BAR_WIDTH, height = 5, radius = 3, fill = surfaceVar, align = "center" }, {
                ui.box({ key = "bd_fill_" .. sl.name, width = fillWidth, height = 5, radius = 3, fill = sl.color }),
            }),
        }))
    end

    if #breakdownRows == 0 then
        local msg = (effectiveDay == today)
            and "Pick an activity on the right and press start to track your day."
            or ("No time logged on " .. effectiveDay .. ". Use + time on the right to add it.")
        table.insert(breakdownRows, ui.label({
            key = "bd_empty",
            text = msg,
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    end

    return {
        ui.row({
            key = "stacked_bar",
            width = BAR_WIDTH,
            height = 28,
            radius = 8,
            fill = surfaceVar,
            padding = 3,
            gap = barGap,
            align = "center",
            justify = (grandTotal <= 0) and "center" or "start",
        }, barChildren),
        ui.separator({ key = "left_sep", width = BAR_WIDTH }),
        ui.column({ key = "breakdown_col", width = BAR_WIDTH, gap = 9, align = "start" }, breakdownRows),
    }
end

local function buildWeekContent(summary, surfaceVar, onSurface)
    local labelW = 78
    local totalW = 66
    local trackW = BAR_WIDTH - labelW - totalW - 12
    local maxDay = math.max(1, summary.maxDayTotal or 0)
    local dayRows = {}

    for _, entry in ipairs(summary.days) do
        local barChildren = {}
        if entry.total > 0 and #entry.slices > 0 then
            local fillTotalW = math.max(6, math.floor((entry.total / maxDay) * (trackW - 4) + 0.5))
            local segWidths = tracker.computeSegmentWidths(entry.slices, fillTotalW, 1)
            for j, sl in ipairs(entry.slices) do
                table.insert(barChildren, ui.box({
                    key = "wseg_" .. entry.day .. "_" .. sl.name,
                    width = segWidths[j],
                    height = 12,
                    radius = 3,
                    fill = sl.color,
                }))
            end
        end

        local totText = (entry.total > 0) and tracker.formatHuman(entry.total) or "—"
        if entry.hasTargets and entry.met then
            totText = totText .. " ✓"
        end

        local dayKey = entry.day
        table.insert(dayRows, ui.row({ key = "wrow_" .. dayKey, width = BAR_WIDTH, gap = 6, align = "center" }, {
            ui.button({
                key = "wbtn_" .. dayKey,
                text = string.format("%s %s", entry.label, entry.shortDate),
                variant = entry.isToday and "secondary" or "ghost",
                controlSize = "sm",
                width = labelW,
                contentAlign = "start",
                enabled = not entry.isFuture,
                tooltip = entry.isFuture and "Future day" or ("View " .. dayKey),
                onClick = function()
                    viewMode = "day"
                    viewedDay = entry.isToday and nil or dayKey
                    clearTransientNotices()
                    render()
                end,
            }),
            ui.row({
                key = "wtrack_" .. dayKey,
                width = trackW,
                height = 16,
                radius = 4,
                fill = surfaceVar,
                padding = 2,
                gap = 1,
                align = "center",
            }, barChildren),
            ui.label({
                key = "wtot_" .. dayKey,
                text = totText,
                fontSize = 10.5,
                width = totalW,
                fontWeight = (entry.total > 0) and "bold" or "normal",
                color = (entry.hasTargets and entry.met) and "#9ece6a" or onSurface,
                opacity = (entry.total > 0) and 0.92 or 0.42,
            }),
        }))
    end

    local summaryRows = {}
    for i, sl in ipairs(summary.slices) do
        if i <= 4 then
            local pct = math.floor(sl.ratio * 100 + 0.5)
            table.insert(summaryRows, ui.row({ key = "wsum_" .. sl.name, width = BAR_WIDTH, align = "center", justify = "space_between" }, {
                ui.row({ key = "wsum_lhs_" .. sl.name, gap = 6, align = "center", flexGrow = 1 }, {
                    ui.box({ key = "wsum_dot_" .. sl.name, width = 7, height = 7, radius = 4, fill = sl.color }),
                    ui.label({ key = "wsum_name_" .. sl.name, text = sl.name, fontSize = 11.5, color = onSurface }),
                }),
                ui.label({
                    key = "wsum_val_" .. sl.name,
                    text = string.format("%s (%d%%)", tracker.formatHuman(sl.seconds), pct),
                    fontSize = 11.5,
                    color = onSurface,
                    opacity = 0.82,
                }),
            }))
        end
    end

    if #summaryRows == 0 then
        table.insert(summaryRows, ui.label({
            key = "wsum_empty",
            text = "No time logged this week.",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    end

    return {
        ui.column({ key = "week_days_col", width = BAR_WIDTH, gap = 4, align = "start" }, dayRows),
        ui.separator({ key = "left_week_sep", width = BAR_WIDTH }),
        ui.column({ key = "week_summary_col", width = BAR_WIDTH, gap = 5, align = "start" }, summaryRows),
    }
end

local function buildStreakContent(data, now, surfaceVar, onSurface)
    local NUM_WEEKS = 18
    local CELL = 12
    local CELL_GAP = 2
    local COL_STEP = CELL + CELL_GAP
    local LABEL_W = 14
    local today = tracker.dayKey(now)
    local hm = tracker.heatmapData(data, streakFilter, NUM_WEEKS, now, streakAnchorDay)
    local baseColor = (streakFilter and streakFilter ~= "")
        and tracker.colorForActivity(data, streakFilter)
        or "#9ece6a"

    local function cellStyle(level, isFuture)
        if isFuture then
            return surfaceVar, 0.20
        end
        if level == 0 then
            return surfaceVar, 0.85
        elseif level == 1 then
            return baseColor, 0.28
        elseif level == 2 then
            return baseColor, 0.50
        elseif level == 3 then
            return baseColor, 0.75
        else
            return baseColor, 1.0
        end
    end

    -- Stats summary row: Current / Best / Active days
    local statsRow = ui.row({ key = "hm_stats_row", width = BAR_WIDTH, gap = 8, align = "center" }, {
        ui.column({ key = "hm_stat_cur", flexGrow = 1, gap = 1, padding = 6, radius = 6, fill = surfaceVar, align = "center" }, {
            ui.row({ key = "hm_stat_cur_top", gap = 3, align = "center" }, (hm.currentStreak > 0) and {
                ui.glyph({ key = "hm_stat_cur_icon", name = "flame", size = 13, color = "#e0af68" }),
                ui.label({ key = "hm_stat_cur_val", text = string.format("%dd", hm.currentStreak), fontSize = 14, fontWeight = "bold", color = "#e0af68" }),
            } or {
                ui.label({ key = "hm_stat_cur_val", text = "0d", fontSize = 14, fontWeight = "bold", color = "#e0af68" }),
            }),
            ui.label({ key = "hm_stat_cur_lbl", text = "Current", fontSize = 10, color = onSurface, opacity = 0.65 }),
        }),
        ui.column({ key = "hm_stat_best", flexGrow = 1, gap = 1, padding = 6, radius = 6, fill = surfaceVar, align = "center" }, {
            ui.label({ key = "hm_stat_best_val", text = string.format("%dd", hm.bestStreak), fontSize = 14, fontWeight = "bold", color = onSurface }),
            ui.label({ key = "hm_stat_best_lbl", text = "Best", fontSize = 10, color = onSurface, opacity = 0.65 }),
        }),
        ui.column({ key = "hm_stat_active", flexGrow = 1, gap = 1, padding = 6, radius = 6, fill = surfaceVar, align = "center" }, {
            ui.label({ key = "hm_stat_active_val", text = string.format("%dd", hm.activeDays), fontSize = 14, fontWeight = "bold", color = baseColor }),
            ui.label({ key = "hm_stat_active_lbl", text = "Active", fontSize = 10, color = onSurface, opacity = 0.65 }),
        }),
    })

    -- Wrapped activity filter pills so every activity stays visible without clipping.
    local isAll = (streakFilter == nil or streakFilter == "")
    local filterItems = {
        { label = "All", value = nil, active = isAll, key = "hm_flt_all_" .. (isAll and "on" or "off") },
    }
    for _, name in ipairs(data.activities) do
        local active = (streakFilter == name)
        table.insert(filterItems, {
            label = name,
            value = name,
            active = active,
            key = "hm_flt_" .. name .. (active and "_on" or "_off"),
        })
    end

    local filterRows = {}
    local curRow = {}
    local curWidth = 0
    local pillGap = 4
    for _, item in ipairs(filterItems) do
        local estW = math.floor(#item.label * 8.5 + 26)
        if #curRow > 0 and (curWidth + pillGap + estW) > BAR_WIDTH then
            table.insert(filterRows, ui.row({ key = "hm_flt_row_" .. tostring(#filterRows + 1), gap = pillGap, align = "center" }, curRow))
            curRow = {}
            curWidth = 0
        end
        local val = item.value
        table.insert(curRow, ui.button({
            key = item.key,
            text = item.label,
            fontSize = 11,
            variant = item.active and "primary" or "outline",
            selected = item.active,
            controlSize = "sm",
            onClick = function()
                streakFilter = val
                render()
            end,
        }))
        curWidth = curWidth + ((#curRow > 1) and pillGap or 0) + estW
    end
    if #curRow > 0 then
        table.insert(filterRows, ui.row({ key = "hm_flt_row_" .. tostring(#filterRows + 1), gap = pillGap, align = "center" }, curRow))
    end

    -- Rolling window navigation row (slide left/right through history, never stuck to 1 month).
    local navRow = ui.row({ key = "hm_nav_row", width = BAR_WIDTH, gap = 4, align = "center" }, {
        ui.button({
            key = "hm_prev_btn",
            glyph = "chevron-left",
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Shift 4 weeks earlier",
            onClick = function()
                streakAnchorDay = tracker.shiftDay(hm.endDay, -28)
                render()
            end,
        }),
        ui.label({
            key = "hm_range_lbl",
            text = hm.rangeLabel,
            fontSize = 11,
            fontWeight = "bold",
            color = onSurface,
            opacity = 0.85,
            flexGrow = 1,
        }),
        ui.button({
            key = "hm_now_btn",
            text = "Now",
            variant = "ghost",
            controlSize = "sm",
            enabled = not hm.isLatest,
            opacity = (not hm.isLatest) and 1.0 or 0.35,
            tooltip = "Jump back to current week",
            onClick = function()
                streakAnchorDay = nil
                render()
            end,
        }),
        ui.button({
            key = "hm_next_btn",
            glyph = "chevron-right",
            variant = "ghost",
            controlSize = "sm",
            enabled = not hm.isLatest,
            tooltip = "Shift 4 weeks later",
            onClick = function()
                local nextEnd = tracker.shiftDay(hm.endDay, 28)
                if nextEnd >= today then
                    streakAnchorDay = nil
                else
                    streakAnchorDay = nextEnd
                end
                render()
            end,
        }),
    })

    -- Month headers aligned directly over rolling week columns.
    -- Wrapped in fixed-width ui.row containers so ui.label never shrinks and shifts labels left.
    local monthNodes = {
        ui.box({ key = "hm_m_spacer", width = LABEL_W + 5 - CELL_GAP, height = 1 }),
    }
    local wi = 1
    while wi <= #hm.weeks do
        local label = hm.weeks[wi].monthLabel
        if label ~= "" and (wi + 2 <= #hm.weeks) then
            table.insert(monthNodes, ui.row({
                key = "hm_m_" .. tostring(wi),
                width = COL_STEP * 3 - CELL_GAP,
                align = "center",
                justify = "start",
            }, {
                ui.label({
                    key = "hm_ml_" .. tostring(wi),
                    text = label,
                    fontSize = 9.5,
                    color = onSurface,
                    opacity = 0.58,
                }),
            }))
            wi = wi + 3
        else
            table.insert(monthNodes, ui.box({
                key = "hm_ms_" .. tostring(wi),
                width = CELL,
                height = 1,
            }))
            wi = wi + 1
        end
    end

    -- GitHub-style rolling 7-row (Mon-Sun) x 18-week grid filling full width.
    local dayLabels = ui.column({ key = "hm_day_labels", width = LABEL_W, gap = CELL_GAP, align = "end" }, {
        ui.label({ key = "hm_dl_0", text = "M", fontSize = 9, height = CELL, color = onSurface, opacity = 0.55 }),
        ui.box({ key = "hm_dl_1", width = 1, height = CELL }),
        ui.label({ key = "hm_dl_2", text = "W", fontSize = 9, height = CELL, color = onSurface, opacity = 0.55 }),
        ui.box({ key = "hm_dl_3", width = 1, height = CELL }),
        ui.label({ key = "hm_dl_4", text = "F", fontSize = 9, height = CELL, color = onSurface, opacity = 0.55 }),
        ui.box({ key = "hm_dl_5", width = 1, height = CELL }),
        ui.label({ key = "hm_dl_6", text = "S", fontSize = 9, height = CELL, color = onSurface, opacity = 0.55 }),
    })

    local weekCols = {}
    for wIdx, wk in ipairs(hm.weeks) do
        local cells = {}
        for di, cell in ipairs(wk.days) do
            local fill, op = cellStyle(cell.level, cell.isFuture)
            local tip = cell.isFuture
                and cell.day
                or (cell.seconds > 0
                    and string.format("%s · %s", cell.day, tracker.formatHuman(cell.seconds))
                    or (cell.day .. " · No activity"))
            local cellDay = cell.day
            local cellIsToday = cell.isToday
            local cellIsFuture = cell.isFuture
            table.insert(cells, ui.box({
                key = string.format("hm_c_%d_%d", wIdx, di),
                width = CELL,
                height = CELL,
                radius = 2,
                fill = fill,
                opacity = op,
                border = cellIsToday and onSurface or nil,
                borderWidth = cellIsToday and 1 or 0,
                tooltip = tip,
                onClick = (not cellIsFuture) and function()
                    viewMode = "day"
                    viewedDay = cellIsToday and nil or cellDay
                    clearTransientNotices()
                    render()
                end or nil,
            }))
        end
        table.insert(weekCols, ui.column({ key = "hm_w_" .. tostring(wIdx), gap = CELL_GAP }, cells))
    end

    local gridBlock = ui.column({ key = "hm_grid_block", width = BAR_WIDTH, gap = 2, align = "start" }, {
        ui.row({ key = "hm_month_row", gap = CELL_GAP, align = "center" }, monthNodes),
        ui.row({ key = "hm_grid_row", gap = 5, align = "center" }, {
            dayLabels,
            ui.row({ key = "hm_weeks_row", gap = CELL_GAP }, weekCols),
        }),
    })

    -- Legend: scope text on left + Less [0..4] More on right
    local legendCells = {
        ui.label({ key = "hm_leg_less", text = "Less", fontSize = 9.5, color = onSurface, opacity = 0.55 }),
    }
    for lvl = 0, 4 do
        local fill, op = cellStyle(lvl, false)
        table.insert(legendCells, ui.box({
            key = "hm_leg_" .. tostring(lvl),
            width = 10,
            height = 10,
            radius = 2,
            fill = fill,
            opacity = op,
        }))
    end
    table.insert(legendCells, ui.label({ key = "hm_leg_more", text = "More", fontSize = 9.5, color = onSurface, opacity = 0.55 }))

    local scopeText = isAll
        and "Any tracked day"
        or ((data.targets and data.targets[streakFilter])
            and ("min " .. tracker.formatHuman(data.targets[streakFilter]) .. "/day")
            or "Any > 0s")

    return {
        statsRow,
        ui.column({ key = "hm_filter_col", width = BAR_WIDTH, gap = 4, align = "start" }, filterRows),
        navRow,
        gridBlock,
        ui.row({ key = "hm_legend_row", width = BAR_WIDTH, align = "center", justify = "space_between" }, {
            ui.label({ key = "hm_scope_lbl", text = scopeText, fontSize = 10, color = onSurface, opacity = 0.65 }),
            ui.row({ key = "hm_leg_boxes", gap = 3, align = "center" }, legendCells),
        }),
    }
end

local function buildLeftColumn(data, effectiveDay, today, now, surfaceVar, onSurface)
    local trackingStreak = tracker.trackingStreak(data, now)
    local targets = tracker.activeTargets(data)
    local isDay = (viewMode == "day")
    local isWeek = (viewMode == "week")
    local isStreak = (viewMode == "streak")

    local headerTotal = ""
    local navLabel = ""
    local canGoNext = false
    local bodyNodes

    if isStreak then
        headerTotal = string.format("%dd", trackingStreak)
        bodyNodes = buildStreakContent(data, now, surfaceVar, onSurface)
    elseif isWeek then
        local info = tracker.weekInfo(effectiveDay)
        local curWeek = tracker.weekInfo(today)
        local summary = tracker.weekSummary(data, info, now)
        headerTotal = tracker.formatHuman(summary.grandTotal)
        navLabel = info.rangeLabel
        canGoNext = (info.startDay < curWeek.startDay)
        bodyNodes = buildWeekContent(summary, surfaceVar, onSurface)
    else
        local slices, grandTotal = tracker.slicesForDay(data, effectiveDay, now)
        headerTotal = tracker.formatHuman(grandTotal)
        navLabel = (effectiveDay == today) and "Today" or effectiveDay
        canGoNext = (effectiveDay < today)
        bodyNodes = buildDayContent(slices, grandTotal, targets, surfaceVar, onSurface, effectiveDay, today)
    end

    local modeChildren = {
        ui.button({
            key = "mode_day_btn_" .. (isDay and "on" or "off"),
            text = "Day",
            variant = isDay and "primary" or "ghost",
            selected = isDay,
            controlSize = "sm",
            onClick = function()
                viewMode = "day"
                render()
            end,
        }),
        ui.button({
            key = "mode_week_btn_" .. (isWeek and "on" or "off"),
            text = "Week",
            variant = isWeek and "primary" or "ghost",
            selected = isWeek,
            controlSize = "sm",
            onClick = function()
                viewMode = "week"
                confirmReset = false
                render()
            end,
        }),
        ui.button({
            key = "mode_streak_btn_" .. (isStreak and "on" or "off"),
            text = "Streak",
            variant = isStreak and "primary" or "ghost",
            selected = isStreak,
            controlSize = "sm",
            onClick = function()
                viewMode = "streak"
                confirmReset = false
                render()
            end,
        }),
    }

    local rightHeaderNode
    if isStreak and trackingStreak > 0 then
        rightHeaderNode = ui.row({ key = "period_total_row", gap = 3, align = "center" }, {
            ui.glyph({ key = "period_streak_icon", name = "flame", size = 13, color = "#e0af68" }),
            ui.label({
                key = "period_total",
                text = headerTotal .. " streak",
                fontSize = 12.5,
                fontWeight = "bold",
                color = "#e0af68",
                opacity = 0.92,
            }),
        })
    else
        rightHeaderNode = ui.label({
            key = "period_total",
            text = isStreak and (headerTotal .. " streak") or headerTotal,
            fontSize = 12.5,
            fontWeight = "bold",
            color = isStreak and "#e0af68" or onSurface,
            opacity = 0.92,
        })
    end

    local leftChildren = {
        ui.row({ key = "left_mode_row", width = BAR_WIDTH, align = "center", justify = "space_between" }, {
            ui.row({ key = "mode_toggle_row", gap = 4, align = "center" }, modeChildren),
            rightHeaderNode,
        }),
    }

    if not isStreak then
        table.insert(leftChildren, ui.row({ key = "left_nav_row", width = BAR_WIDTH, gap = 4, align = "center" }, {
            ui.button({
                key = "nav_prev_btn",
                glyph = "chevron-left",
                variant = "ghost",
                controlSize = "sm",
                tooltip = isWeek and "Previous week" or "Previous day",
                onClick = function()
                    viewedDay = tracker.shiftDay(effectiveDay, isWeek and -7 or -1)
                    clearTransientNotices()
                    render()
                end,
            }),
            ui.label({
                key = "nav_label",
                text = navLabel,
                fontSize = 12,
                fontWeight = "bold",
                color = "primary",
                flexGrow = 1,
            }),
            ui.button({
                key = "nav_today_btn",
                text = "Today",
                variant = "ghost",
                controlSize = "sm",
                enabled = canGoNext,
                opacity = canGoNext and 1.0 or 0.35,
                tooltip = "Jump back to today",
                onClick = function()
                    viewedDay = nil
                    clearTransientNotices()
                    render()
                end,
            }),
            ui.button({
                key = "nav_next_btn",
                glyph = "chevron-right",
                variant = "ghost",
                controlSize = "sm",
                enabled = canGoNext,
                tooltip = isWeek and "Next week" or "Next day",
                onClick = function()
                    local nextDay = tracker.shiftDay(effectiveDay, isWeek and 7 or 1)
                    if nextDay >= today then
                        viewedDay = nil
                    else
                        viewedDay = nextDay
                    end
                    clearTransientNotices()
                    render()
                end,
            }),
        }))
    end

    for _, node in ipairs(bodyNodes) do
        table.insert(leftChildren, node)
    end
    for _, node in ipairs(buildExportFooter(effectiveDay, today)) do
        table.insert(leftChildren, node)
    end

    if exportStatus ~= "" then
        table.insert(leftChildren, ui.label({
            key = "export_status_lbl",
            text = exportStatus,
            fontSize = 11,
            color = exportStatusIsError and "error" or onSurface,
            opacity = exportStatusIsError and 1.0 or 0.72,
        }))
    end

    return ui.column({ key = "left_column", width = LEFT_COL_WIDTH, gap = 9, align = "start" }, leftChildren)
end

local function buildAddSection(data, effectiveDay, today)
    if inputMode == "activity" or inputMode == "time" or inputMode == "target" then
        local target = data.selected_activity or ""
        local placeholder, submit, submitText
        if inputMode == "time" then
            local suffix = (effectiveDay ~= today) and (" · " .. effectiveDay) or ""
            placeholder = string.format("Add to %s%s (45m, 0:55:39)", target ~= "" and target or "activity", suffix)
            submit = submitAddTime
            submitText = "Add"
        elseif inputMode == "target" then
            placeholder = string.format("Daily min for %s (30m, 0=clear)", target ~= "" and target or "activity")
            submit = submitSetTarget
            submitText = "Set"
        else
            placeholder = "New activity name..."
            submit = submitNewActivity
            submitText = "Add"
        end

        return ui.column({ key = "add_inline_col", gap = 6 }, {
            ui.row({ key = "add_inline_row", gap = 6, align = "center" }, {
                ui.input({
                    key = "inline_input_" .. inputMode .. "_" .. tostring(inputSeed),
                    value = inputText,
                    placeholder = placeholder,
                    flexGrow = 1,
                    controlSize = "sm",
                    focus = true,
                    onChange = function(val)
                        inputText = val or ""
                        errorMessage = ""
                    end,
                    onSubmit = function(val)
                        submit(val or inputText)
                    end,
                }),
                ui.button({
                    key = "inline_submit_btn",
                    text = submitText,
                    variant = "primary",
                    controlSize = "sm",
                    onClick = function()
                        submit(inputText)
                    end,
                }),
                ui.button({
                    key = "inline_cancel_btn",
                    glyph = "x",
                    variant = "ghost",
                    controlSize = "sm",
                    tooltip = "Cancel",
                    onClick = function()
                        closeInlineInput()
                        render()
                    end,
                }),
            }),
        })
    end

    local atLimit = #data.activities >= tracker.MAX_ACTIVITIES
    local hasSelected = (data.selected_activity ~= nil and data.selected_activity ~= "")
    local addLabel = atLimit
        and string.format("Max %d/%d", #data.activities, tracker.MAX_ACTIVITIES)
        or string.format("+ activity (%d/%d)", #data.activities, tracker.MAX_ACTIVITIES)

    return ui.row({ key = "add_buttons_row", gap = 6, align = "center" }, {
        ui.button({
            key = "open_add_activity_btn",
            text = addLabel,
            variant = "outline",
            controlSize = "sm",
            contentAlign = "start",
            flexGrow = 1,
            enabled = not atLimit,
            tooltip = atLimit and "Remove an activity before adding a new one" or "Add a new activity",
            onClick = function()
                inputMode = "activity"
                clearTransientNotices()
                inputText = ""
                inputSeed = inputSeed + 1
                render()
            end,
        }),
        ui.button({
            key = "open_add_time_btn",
            text = "+ time",
            variant = "outline",
            controlSize = "sm",
            enabled = hasSelected,
            tooltip = hasSelected
                and string.format("Add manual time to %s on %s", data.selected_activity, effectiveDay)
                or "Select an activity first",
            onClick = function()
                inputMode = "time"
                clearTransientNotices()
                inputText = ""
                inputSeed = inputSeed + 1
                render()
            end,
        }),
        ui.button({
            key = "open_target_btn",
            text = "target",
            variant = "outline",
            controlSize = "sm",
            enabled = hasSelected,
            tooltip = hasSelected
                and ("Set daily minimum target for " .. data.selected_activity .. " (streak)")
                or "Select an activity first",
            onClick = function()
                inputMode = "target"
                clearTransientNotices()
                inputText = ""
                inputSeed = inputSeed + 1
                render()
            end,
        }),
    })
end

local function buildControls(data, state, active, dayTotals, isPastDay, effectiveDay)
    local targetActivity = data.selected_activity
    local hasTarget = (targetActivity ~= nil and targetActivity ~= "")
    local isRunningSelected = (state == "running" and active and active.activity == targetActivity)
    local canStart = (not isPastDay) and hasTarget and not isRunningSelected
    local canPause = (not isPastDay) and (state == "running")
    local canStop = (not isPastDay) and (state == "running" or state == "paused")
    local startLabel = (state == "paused" and active and active.activity == targetActivity) and "resume" or "start"
    local hasLoggedOrActive = hasTarget and (
        (dayTotals[targetActivity] or 0) > 0
        or ((not isPastDay) and active and active.activity == targetActivity)
    )

    return ui.row({ key = "controls_row", gap = 6, align = "center" }, {
        ui.button({
            key = "ctrl_start_btn",
            text = startLabel,
            glyph = "player-play",
            variant = canStart and "primary" or "secondary",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canStart,
            onClick = function()
                local ok, err = tracker.apply(function(fresh, now)
                    return tracker.start(fresh, fresh.selected_activity, now)
                end)
                confirmReset = false
                errorMessage = ok and "" or (err or errorMessage)
                render()
            end,
        }),
        ui.button({
            key = "ctrl_pause_btn",
            text = "pause",
            glyph = "player-pause",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canPause,
            onClick = function()
                if tracker.apply(tracker.pause) then
                    errorMessage = ""
                end
                confirmReset = false
                render()
            end,
        }),
        ui.button({
            key = "ctrl_stop_btn",
            text = "stop",
            glyph = "player-stop",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canStop,
            onClick = function()
                if tracker.apply(tracker.stop) then
                    errorMessage = ""
                end
                confirmReset = false
                render()
            end,
        }),
        ui.button({
            key = "ctrl_reset_btn",
            glyph = "refresh",
            variant = confirmReset and "destructive" or "outline",
            controlSize = "sm",
            enabled = hasLoggedOrActive,
            tooltip = hasTarget
                and string.format("Reset %s on %s to 0s", targetActivity, effectiveDay)
                or "Select an activity first",
            onClick = function()
                confirmReset = not confirmReset
                confirmDelete = nil
                renamingActivity = nil
                renameText = ""
                errorMessage = ""
                render()
            end,
        }),
    })
end

local function buildStatusRow(data, state, active, now, onSurface, isPastDay, effectiveDay)
    local statusText
    local dotColor
    if isPastDay then
        statusText = "PAST DAY · Editing " .. effectiveDay
        dotColor = "tertiary"
    elseif active then
        local clock = tracker.formatClock(tracker.sessionElapsed(data, now))
        local tag = (state == "running") and "RUNNING" or "PAUSED"
        statusText = string.format("%s · %s · %s", tag, active.activity, clock)
        dotColor = (state == "running") and "primary" or "tertiary"
    else
        statusText = "IDLE · Select an activity and press start"
        dotColor = "outline"
    end

    return ui.row({ key = "status_row", gap = 6, align = "center" }, {
        ui.box({ key = "status_dot", width = 7, height = 7, radius = 4, fill = dotColor }),
        ui.label({ key = "status_label", text = statusText, fontSize = 11, color = onSurface, opacity = 0.85, flexGrow = 1 }),
    })
end

local function buildActivityList(data, state, active, dayTotals, isPastDay, effectiveDay)
    local targets = tracker.activeTargets(data)
    local rows = {}
    for _, name in ipairs(data.activities) do
        local actName = name
        local isSelected = (data.selected_activity == actName)
        local isRunningThis = (not isPastDay and active and active.state == "running" and active.activity == actName)
        local isPausedThis = (not isPastDay and active and active.state == "paused" and active.activity == actName)
        local sec = dayTotals[actName] or 0
        local tgt = targets[actName]
        local display = actName
        if sec > 0 then
            display = string.format("%s  (%s)", actName, tracker.formatHuman(sec))
        end
        if tgt and tgt > 0 then
            display = string.format("%s · %s%s", display, tracker.formatHuman(tgt), sec >= tgt and " ✓" or "")
        end
        local dotColor = tracker.colorForActivity(data, actName)

        if confirmDelete == actName then
            table.insert(rows, ui.row({ key = "act_confirm_" .. actName, gap = 6, align = "center" }, {
                ui.label({ text = string.format('Remove "%s"?', actName), fontSize = 12, flexGrow = 1 }),
                ui.button({
                    text = "Remove",
                    variant = "destructive",
                    controlSize = "sm",
                    onClick = function()
                        tracker.apply(function(fresh, now)
                            return tracker.removeActivity(fresh, actName, now)
                        end)
                        confirmDelete = nil
                        render()
                    end,
                }),
                ui.button({
                    text = "Cancel",
                    variant = "ghost",
                    controlSize = "sm",
                    onClick = function()
                        confirmDelete = nil
                        render()
                    end,
                }),
            }))
        elseif renamingActivity == actName then
            table.insert(rows, ui.row({ key = "act_edit_row_" .. actName, gap = 4, align = "center" }, {
                ui.box({ key = "act_edit_dot_" .. actName, width = 8, height = 8, radius = 4, fill = dotColor }),
                ui.input({
                    key = "act_edit_input_" .. actName .. "_" .. tostring(inputSeed),
                    value = renameText,
                    placeholder = "Rename activity...",
                    flexGrow = 1,
                    controlSize = "sm",
                    focus = true,
                    onChange = function(val)
                        renameText = val or ""
                        errorMessage = ""
                    end,
                    onSubmit = function(val)
                        submitRename(actName, val or renameText)
                    end,
                }),
                ui.button({
                    key = "act_edit_save_" .. actName,
                    glyph = "check",
                    variant = "primary",
                    controlSize = "sm",
                    tooltip = "Save name",
                    onClick = function()
                        submitRename(actName, renameText)
                    end,
                }),
                ui.button({
                    key = "act_edit_cancel_" .. actName,
                    glyph = "x",
                    variant = "ghost",
                    controlSize = "sm",
                    tooltip = "Cancel",
                    onClick = function()
                        closeRenameInput()
                        render()
                    end,
                }),
            }))
        else
            local isHighlighted = isRunningThis or isPausedThis or isSelected
            table.insert(rows, ui.row({ key = "act_row_" .. actName, gap = 6, align = "center" }, {
                ui.box({ key = "act_dot_" .. actName, width = 8, height = 8, radius = 4, fill = dotColor }),
                ui.button({
                    key = "act_btn_" .. actName .. (isHighlighted and "_on" or "_off"),
                    text = display,
                    variant = isHighlighted and "primary" or "outline",
                    selected = isHighlighted,
                    controlSize = "sm",
                    contentAlign = "start",
                    flexGrow = 1,
                    tooltip = (not isPastDay and state == "running" and not isRunningThis)
                        and ("Stop current session & select " .. actName)
                        or ("Select " .. actName .. " (" .. effectiveDay .. ")"),
                    onClick = function()
                        tracker.apply(function(fresh, now)
                            return tracker.selectOrSwitch(fresh, actName, now)
                        end)
                        clearTransientNotices()
                        render()
                    end,
                }),
                ui.row({ key = "act_actions_" .. actName, gap = 2, align = "center" }, {
                    ui.button({
                        key = "act_edit_" .. actName,
                        glyph = "pencil",
                        variant = "ghost",
                        controlSize = "sm",
                        tooltip = "Rename " .. actName,
                        onClick = function()
                            closeInlineInput()
                            confirmDelete = nil
                            confirmReset = false
                            noticeMessage = ""
                            errorMessage = ""
                            renamingActivity = actName
                            renameText = actName
                            inputSeed = inputSeed + 1
                            render()
                        end,
                    }),
                    ui.button({
                        key = "act_del_" .. actName,
                        glyph = "x",
                        variant = "ghost",
                        controlSize = "sm",
                        tooltip = "Remove " .. actName,
                        onClick = function()
                            confirmDelete = actName
                            confirmReset = false
                            renamingActivity = nil
                            renameText = ""
                            errorMessage = ""
                            render()
                        end,
                    }),
                }),
            }))
        end
    end

    if #rows == 0 then
        table.insert(rows, ui.label({
            key = "act_empty",
            text = "No activities yet. Click '+ activity' above.",
            fontSize = 12,
            opacity = 0.7,
        }))
    end

    return ui.scroll({ key = "activity_scroll", flexGrow = 1 }, {
        ui.column({ key = "activity_list_col", gap = 6 }, rows),
    })
end

render = function()
    if not isOpen then
        return
    end

    local now = os.time()
    lastRenderedSec = now
    local today = tracker.dayKey(now)
    if viewedDay and viewedDay >= today then
        viewedDay = nil
    end
    local effectiveDay = activeDay(now)
    local isPastDay = (effectiveDay < today)

    local data = tracker.load()
    local state = tracker.sessionState(data)
    local active = data.active_session
    local dayTotals = tracker.totalsForDay(data, effectiveDay, now)
    local _, _, surfaceVar, onSurface = tracker.palette()

    syncTick(state)

    local rightChildren = {
        buildAddSection(data, effectiveDay, today),
        buildControls(data, state, active, dayTotals, isPastDay, effectiveDay),
    }

    if isPastDay then
        table.insert(rightChildren, ui.row({ key = "past_day_banner", gap = 6, align = "center" }, {
            ui.box({ key = "past_day_dot", width = 7, height = 7, radius = 4, fill = "tertiary" }),
            ui.label({
                key = "past_day_lbl",
                text = "Editing " .. effectiveDay,
                fontSize = 11,
                color = "tertiary",
                flexGrow = 1,
            }),
            ui.button({
                key = "back_today_btn",
                text = "Back to Today",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    viewedDay = nil
                    clearTransientNotices()
                    render()
                end,
            }),
        }))
    end

    if confirmReset and data.selected_activity and data.selected_activity ~= "" then
        local target = data.selected_activity
        local targetSec = dayTotals[target] or 0
        local dayLabel = isPastDay and (" on " .. effectiveDay) or ""
        table.insert(rightChildren, ui.row({ key = "confirm_reset_row", gap = 6, align = "center" }, {
            ui.label({
                key = "confirm_reset_lbl",
                text = string.format('Reset "%s"%s (%s)?', target, dayLabel, tracker.formatHuman(targetSec)),
                fontSize = 11,
                color = "error",
                flexGrow = 1,
            }),
            ui.button({
                key = "confirm_reset_yes",
                text = "Reset",
                variant = "destructive",
                controlSize = "sm",
                onClick = function()
                    tracker.apply(function(fresh, ts)
                        return tracker.resetActivityToday(fresh, target, ts, effectiveDay)
                    end)
                    confirmReset = false
                    if lastManualAdd and lastManualAdd.activity == target and lastManualAdd.day == effectiveDay then
                        lastManualAdd = nil
                    end
                    errorMessage = ""
                    render()
                end,
            }),
            ui.button({
                key = "confirm_reset_no",
                text = "Cancel",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    confirmReset = false
                    render()
                end,
            }),
        }))
    end

    if lastManualAdd then
        local entry = lastManualAdd
        local dayTag = (entry.day ~= today) and (" (" .. entry.day .. ")") or ""
        table.insert(rightChildren, ui.row({ key = "undo_time_row", gap = 6, align = "center" }, {
            ui.label({
                key = "undo_time_lbl",
                text = string.format("Added %s to %s%s", tracker.formatHuman(entry.seconds), entry.activity, dayTag),
                fontSize = 11,
                color = onSurface,
                opacity = 0.85,
                flexGrow = 1,
            }),
            ui.button({
                key = "undo_time_btn",
                text = "Undo",
                variant = "outline",
                controlSize = "sm",
                onClick = function()
                    tracker.apply(function(fresh)
                        return tracker.subtractTime(fresh, entry.activity, entry.seconds, entry.day)
                    end)
                    lastManualAdd = nil
                    errorMessage = ""
                    render()
                end,
            }),
            ui.button({
                key = "undo_dismiss_btn",
                glyph = "x",
                variant = "ghost",
                controlSize = "sm",
                tooltip = "Dismiss",
                onClick = function()
                    lastManualAdd = nil
                    render()
                end,
            }),
        }))
    end

    if not isPastDay then
        table.insert(rightChildren, buildStatusRow(data, state, active, now, onSurface, isPastDay, effectiveDay))
    end

    if noticeMessage ~= "" then
        table.insert(rightChildren, ui.label({
            key = "notice_label",
            text = noticeMessage,
            fontSize = 11,
            color = "primary",
        }))
    end

    if errorMessage ~= "" then
        table.insert(rightChildren, ui.label({
            key = "error_label",
            text = errorMessage,
            fontSize = 11,
            color = "error",
        }))
    end

    table.insert(rightChildren, ui.separator({ key = "right_sep" }))
    table.insert(rightChildren, buildActivityList(data, state, active, dayTotals, isPastDay, effectiveDay))

    panel.render(
        ui.row({ key = "root_row", gap = 16, padding = 14, align = "start" }, {
            buildLeftColumn(data, effectiveDay, today, now, surfaceVar, onSurface),
            ui.column({ key = "right_column", flexGrow = 1, gap = 8 }, rightChildren),
        })
    )
end

noctalia.state.watch(tracker.STATE_KEY, function()
    if isOpen then
        render()
    end
end)

function onOpen(context)
    isOpen = true
    lastRenderedSec = -1
    exportStatus = ""
    exportStatusIsError = false
    clearTransientNotices()
    if context == "day" or context == "week" or context == "streak" then
        viewMode = context
    end
    render()
end

function onClose()
    isOpen = false
    closeInlineInput()
    closeRenameInput()
    exportStatus = ""
    exportStatusIsError = false
    confirmDelete = nil
    confirmReset = false
    noticeMessage = ""
    lastRenderedSec = -1
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(false)
    end
end

function onFrameTick(_deltaMs)
    if isOpen and os.time() ~= lastRenderedSec then
        render()
    end
end

function update()
    if isOpen and os.time() ~= lastRenderedSec then
        render()
    end
end
