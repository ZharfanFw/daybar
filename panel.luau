--!nonstrict
-- Two-column panel UI for Noctalia v5 pietime.
-- Left: 100% native stacked bar chart + live breakdown list (zero SVG, zero flicker).
-- Right: "+ add activities" inline input, start/pause/stop controls, and activity list.

local tracker = require("./lib/tracker.luau")

local BAR_WIDTH = 264
local isOpen = false
local adding = false
local newActivityText = ""
local inputSeed = 0
local errorMessage = ""
local confirmDelete = nil
local stateSeq = 0
local lastRenderedSec = -1

local function broadcast()
    stateSeq = stateSeq + 1
    noctalia.state.set(tracker.STATE_KEY, tostring(os.time()) .. ":" .. tostring(stateSeq))
end

local function syncTick(state)
    local running = isOpen and state == "running"
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(running)
    end
    if running then
        noctalia.setUpdateInterval(1000)
    else
        noctalia.setUpdateInterval(5000)
    end
end

local function computeSegmentWidths(slices, totalWidth, gap)
    local count = #slices
    if count == 0 then
        return {}
    end
    local usable = math.max(count * 4, totalWidth - gap * (count - 1))
    local widths = {}
    local used = 0

    for i, sl in ipairs(slices) do
        local raw = math.floor(sl.ratio * usable + 0.5)
        local w = math.max(4, raw)
        widths[i] = w
        used = used + w
    end

    -- Adjust the largest slice so total width fits exactly inside the container.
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

local function render()
    if not isOpen then
        return
    end

    local now = os.time()
    lastRenderedSec = now
    local data = tracker.load()
    local state = tracker.sessionState(data)
    local active = data.active_session
    local totals = tracker.todayTotals(data, now)
    local slices, grandTotal = tracker.buildSlices(data, now)
    local _, _, surfaceVar, onSurface = tracker.palette()

    syncTick(state)

    -- Left column: 100% native stacked bar chart (no SVG, no disk I/O, zero flicker).
    local barInnerWidth = BAR_WIDTH - 6
    local barGap = 2
    local barChildren = {}

    if grandTotal <= 0 or #slices == 0 then
        table.insert(barChildren, ui.label({
            key = "bar_empty_lbl",
            text = "No time logged yet",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    else
        local segWidths = computeSegmentWidths(slices, barInnerWidth, barGap)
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
        local trackWidth = BAR_WIDTH
        local fillWidth = math.max(4, math.floor(sl.ratio * trackWidth + 0.5))
        if fillWidth > trackWidth then
            fillWidth = trackWidth
        end

        table.insert(breakdownRows, ui.column({
            key = "bd_" .. sl.name,
            width = trackWidth,
            gap = 4,
        }, {
            ui.row({ width = trackWidth, align = "center", justify = "space_between" }, {
                ui.row({ gap = 6, align = "center", flexGrow = 1 }, {
                    ui.box({
                        width = 8,
                        height = 8,
                        radius = 4,
                        fill = sl.color,
                    }),
                    ui.label({
                        key = "bd_name_" .. sl.name,
                        text = sl.name,
                        fontSize = 12,
                        color = onSurface,
                    }),
                }),
                ui.row({ gap = 8, align = "center" }, {
                    ui.label({
                        key = "bd_dur_" .. sl.name,
                        text = tracker.formatHuman(sl.seconds),
                        fontSize = 12,
                        fontWeight = "bold",
                        color = onSurface,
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
            ui.row({
                width = trackWidth,
                height = 5,
                radius = 3,
                fill = surfaceVar,
                align = "center",
            }, {
                ui.box({
                    key = "bd_fill_" .. sl.name,
                    width = fillWidth,
                    height = 5,
                    radius = 3,
                    fill = sl.color,
                }),
            }),
        }))
    end

    if #breakdownRows == 0 then
        table.insert(breakdownRows, ui.label({
            key = "bd_empty",
            text = "Pick an activity on the right and press start to track your day.",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    end

    local leftColumn = ui.column({
        width = 282,
        gap = 12,
        align = "start",
    }, {
        ui.row({ width = BAR_WIDTH, align = "center", justify = "space_between" }, {
            ui.label({
                text = "Today",
                fontSize = 14,
                fontWeight = "bold",
                color = "primary",
            }),
            ui.label({
                key = "today_total",
                text = tracker.formatHuman(grandTotal),
                fontSize = 13,
                fontWeight = "bold",
                color = onSurface,
                opacity = 0.9,
            }),
        }),
        ui.row({
            width = BAR_WIDTH,
            height = 28,
            radius = 8,
            fill = surfaceVar,
            padding = 3,
            gap = barGap,
            align = "center",
            justify = (grandTotal <= 0) and "center" or "start",
        }, barChildren),
        ui.separator({ width = BAR_WIDTH }),
        ui.column({
            width = BAR_WIDTH,
            gap = 10,
            align = "start",
        }, breakdownRows),
    })

    -- Right column top: "+ add activities" button or inline input.
    local atLimit = #data.activities >= tracker.MAX_ACTIVITIES
    local addSection
    if adding then
        addSection = ui.column({ gap = 6 }, {
            ui.row({ gap = 6, align = "center" }, {
                ui.input({
                    key = "add_activity_input_" .. tostring(inputSeed),
                    value = newActivityText,
                    placeholder = "New activity name...",
                    flexGrow = 1,
                    controlSize = "sm",
                    focus = true,
                    onChange = function(val)
                        newActivityText = val or ""
                        if errorMessage ~= "" then
                            errorMessage = ""
                        end
                    end,
                    onSubmit = function(val)
                        local fresh = tracker.load()
                        local ok, err = tracker.addActivity(fresh, val or newActivityText)
                        if ok then
                            tracker.save(fresh)
                            adding = false
                            newActivityText = ""
                            errorMessage = ""
                            inputSeed = inputSeed + 1
                            broadcast()
                        else
                            errorMessage = err or "Unable to add activity"
                        end
                        render()
                    end,
                }),
                ui.button({
                    text = "Add",
                    variant = "primary",
                    controlSize = "sm",
                    onClick = function()
                        local fresh = tracker.load()
                        local ok, err = tracker.addActivity(fresh, newActivityText)
                        if ok then
                            tracker.save(fresh)
                            adding = false
                            newActivityText = ""
                            errorMessage = ""
                            inputSeed = inputSeed + 1
                            broadcast()
                        else
                            errorMessage = err or "Unable to add activity"
                        end
                        render()
                    end,
                }),
                ui.button({
                    glyph = "x",
                    variant = "ghost",
                    controlSize = "sm",
                    tooltip = "Cancel",
                    onClick = function()
                        adding = false
                        newActivityText = ""
                        errorMessage = ""
                        render()
                    end,
                }),
            }),
        })
    else
        local addLabel = atLimit
            and string.format("Max %d/%d activities", #data.activities, tracker.MAX_ACTIVITIES)
            or string.format("+ add activities (%d/%d)", #data.activities, tracker.MAX_ACTIVITIES)
        addSection = ui.button({
            text = addLabel,
            variant = "outline",
            controlSize = "sm",
            contentAlign = "start",
            enabled = not atLimit,
            tooltip = atLimit and "Remove an activity before adding a new one" or "Add a new activity",
            onClick = function()
                adding = true
                confirmDelete = nil
                newActivityText = ""
                errorMessage = ""
                inputSeed = inputSeed + 1
                render()
            end,
        })
    end

    -- Control row: start / pause / stop.
    local targetActivity = data.selected_activity
    local isRunningSelected = (state == "running" and active and active.activity == targetActivity)
    local canStart = (targetActivity ~= nil and targetActivity ~= "") and not isRunningSelected
    local canPause = (state == "running")
    local canStop = (state == "running" or state == "paused")
    local startLabel = (state == "paused" and active and active.activity == targetActivity) and "resume" or "start"

    local controlsRow = ui.row({ gap = 6, align = "center" }, {
        ui.button({
            text = startLabel,
            glyph = "player-play",
            variant = canStart and "primary" or "secondary",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canStart,
            onClick = function()
                local fresh = tracker.load()
                local ok, err = tracker.start(fresh, fresh.selected_activity, os.time())
                if ok then
                    tracker.save(fresh)
                    errorMessage = ""
                    broadcast()
                elseif err then
                    errorMessage = err
                end
                render()
            end,
        }),
        ui.button({
            text = "pause",
            glyph = "player-pause",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canPause,
            onClick = function()
                local fresh = tracker.load()
                if tracker.pause(fresh, os.time()) then
                    tracker.save(fresh)
                    errorMessage = ""
                    broadcast()
                end
                render()
            end,
        }),
        ui.button({
            text = "stop",
            glyph = "player-stop",
            variant = "outline",
            controlSize = "sm",
            flexGrow = 1,
            enabled = canStop,
            onClick = function()
                local fresh = tracker.load()
                if tracker.stop(fresh, os.time()) then
                    tracker.save(fresh)
                    errorMessage = ""
                    broadcast()
                end
                render()
            end,
        }),
    })

    -- Live status banner showing running/paused session clock.
    local statusText
    if active then
        local clock = tracker.formatClock(tracker.sessionElapsed(data, now))
        local tag = (state == "running") and "RUNNING" or "PAUSED"
        statusText = string.format("%s · %s · %s", tag, active.activity, clock)
    else
        statusText = "IDLE · Select an activity and press start"
    end

    local statusRow = ui.row({ gap = 6, align = "center" }, {
        ui.box({
            width = 7,
            height = 7,
            radius = 4,
            fill = (state == "running") and "primary" or ((state == "paused") and "tertiary" or "outline"),
        }),
        ui.label({
            key = "status_label",
            text = statusText,
            fontSize = 11,
            color = onSurface,
            opacity = 0.85,
        }),
    })

    -- Activity list (up to 8 selectable items with remove confirmation).
    local activityRows = {}
    for _, name in ipairs(data.activities) do
        local actName = name
        local isSelected = (data.selected_activity == actName)
        local isRunningThis = (active and active.state == "running" and active.activity == actName)
        local isPausedThis = (active and active.state == "paused" and active.activity == actName)
        local sec = totals[actName] or 0
        local display = (sec > 0)
            and string.format("%s  (%s)", actName, tracker.formatHuman(sec))
            or actName
        local dotColor = tracker.colorForActivity(data, actName)

        if confirmDelete == actName then
            table.insert(activityRows, ui.row({ gap = 6, align = "center" }, {
                ui.label({
                    text = string.format('Remove "%s"?', actName),
                    fontSize = 12,
                    flexGrow = 1,
                }),
                ui.button({
                    text = "Remove",
                    variant = "destructive",
                    controlSize = "sm",
                    onClick = function()
                        local fresh = tracker.load()
                        tracker.removeActivity(fresh, actName, os.time())
                        tracker.save(fresh)
                        confirmDelete = nil
                        broadcast()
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
        else
            local isHighlighted = isRunningThis or isPausedThis or isSelected
            table.insert(activityRows, ui.row({ key = "act_row_" .. actName, gap = 6, align = "center" }, {
                ui.box({
                    width = 8,
                    height = 8,
                    radius = 4,
                    fill = dotColor,
                }),
                ui.button({
                    key = "act_btn_" .. actName .. (isHighlighted and "_on" or "_off"),
                    text = display,
                    variant = isHighlighted and "primary" or "outline",
                    selected = isHighlighted,
                    controlSize = "sm",
                    contentAlign = "start",
                    flexGrow = 1,
                    tooltip = (state == "running" and not isRunningThis)
                        and ("Stop current session & select " .. actName)
                        or ("Select " .. actName),
                    onClick = function()
                        local fresh = tracker.load()
                        if tracker.selectOrSwitch(fresh, actName, os.time()) then
                            tracker.save(fresh)
                            broadcast()
                        end
                        confirmDelete = nil
                        errorMessage = ""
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
                        render()
                    end,
                }),
            }))
        end
    end

    if #activityRows == 0 then
        table.insert(activityRows, ui.label({
            text = "No activities yet. Click '+ add activities' above.",
            fontSize = 12,
            opacity = 0.7,
        }))
    end

    local rightChildren = {
        addSection,
        controlsRow,
        statusRow,
        ui.separator({}),
        ui.scroll({ flexGrow = 1 }, {
            ui.column({ gap = 6 }, activityRows),
        }),
    }

    if errorMessage ~= "" then
        table.insert(rightChildren, 4, ui.label({
            text = errorMessage,
            fontSize = 11,
            color = "error",
        }))
    end

    local rightColumn = ui.column({
        flexGrow = 1,
        gap = 8,
    }, rightChildren)

    panel.render(
        ui.row({
            gap = 18,
            padding = 14,
            align = "start",
        }, {
            leftColumn,
            rightColumn,
        })
    )
end

noctalia.state.watch(tracker.STATE_KEY, function()
    if isOpen then
        render()
    end
end)

function onOpen(_context)
    isOpen = true
    lastRenderedSec = -1
    errorMessage = ""
    confirmDelete = nil
    render()
end

function onClose()
    isOpen = false
    adding = false
    confirmDelete = nil
    errorMessage = ""
    lastRenderedSec = -1
    if type(panel) == "table" and type(panel.setNeedsFrameTick) == "function" then
        panel.setNeedsFrameTick(false)
    end
end

function onFrameTick(_deltaMs)
    if not isOpen then
        return
    end
    local now = os.time()
    if now ~= lastRenderedSec then
        render()
    end
end

function update()
    if not isOpen then
        return
    end
    local now = os.time()
    if now ~= lastRenderedSec then
        render()
    end
end
