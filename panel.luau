--!nonstrict
-- Two-column panel UI for Noctalia v5 pietime.
-- Left: proportional SVG pie chart + compact legend for small/all slices.
-- Right: "+ add activities" inline input, start/pause/stop controls, and activity list.

local tracker = require("./lib/tracker.luau")

local CHART_SIZE = 258
local isOpen = false
local adding = false
local newActivityText = ""
local inputSeed = 0
local errorMessage = ""
local confirmDelete = nil
local chartSeq = 0
local lastChartPath = ""
local lastChartSig = ""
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

local function slicesSignature(slices)
    if #slices == 0 then
        return "empty"
    end
    local parts = {}
    for _, sl in ipairs(slices) do
        local pct = math.floor(sl.ratio * 100 + 0.5)
        table.insert(parts, string.format("%s:%s:%d", sl.name, sl.color, pct))
    end
    return table.concat(parts, "|")
end

local function writeChartSvg(svg, sig)
    if sig == lastChartSig and lastChartPath ~= "" and noctalia.fileExists(lastChartPath) then
        return lastChartPath
    end
    local prevPath = lastChartPath
    chartSeq = chartSeq + 1
    local path = noctalia.pluginDataDir() .. "/chart_" .. tostring(chartSeq) .. ".svg"
    noctalia.writeFile(path, svg)
    lastChartSig = sig
    lastChartPath = path
    if prevPath ~= "" and prevPath ~= path then
        noctalia.removeFile(prevPath)
    end
    return path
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
    local svg, slices, grandTotal = tracker.buildPieSvg(data, now, CHART_SIZE)
    local chartPath = writeChartSvg(svg, slicesSignature(slices))
    local _, _, surfaceVar, onSurface = tracker.palette()

    syncTick(state)

    -- Left column: live legend below chart shows exact real-time duration for every active slice.
    local legendItems = {}
    for i, sl in ipairs(slices) do
        if i <= 6 then
            local pct = math.floor(sl.ratio * 100 + 0.5)
            local label = string.format("%s · %s (%d%%)", sl.name, tracker.formatHuman(sl.seconds), pct)
            table.insert(legendItems, ui.row({ key = "legend_" .. sl.name, gap = 6, align = "center" }, {
                ui.box({
                    width = 8,
                    height = 8,
                    radius = 4,
                    fill = sl.color,
                }),
                ui.label({
                    key = "legend_lbl_" .. sl.name,
                    text = label,
                    fontSize = 11,
                    color = onSurface,
                    opacity = 0.88,
                }),
            }))
        end
    end

    local leftFooter = {}
    if #legendItems > 0 then
        table.insert(leftFooter, ui.column({ gap = 3, align = "start" }, legendItems))
    else
        table.insert(leftFooter, ui.label({
            text = "Pick an activity on the right to begin.",
            fontSize = 11,
            color = onSurface,
            opacity = 0.65,
        }))
    end

    local leftColumn = ui.column({
        width = 290,
        gap = 8,
        align = "center",
    }, {
        ui.row({ width = 264, align = "center", justify = "space_between" }, {
            ui.label({
                text = "Today",
                fontSize = 14,
                fontWeight = "bold",
                color = "primary",
            }),
            ui.label({
                key = "today_total",
                text = tracker.formatHuman(grandTotal),
                fontSize = 12,
                color = onSurface,
                opacity = 0.8,
            }),
        }),
        ui.column({
            width = CHART_SIZE + 8,
            height = CHART_SIZE + 8,
            radius = 12,
            fill = surfaceVar,
            padding = 4,
            align = "center",
            justify = "center",
        }, {
            ui.image({
                key = "pie_chart",
                path = chartPath,
                width = CHART_SIZE,
                height = CHART_SIZE,
                fit = "contain",
            }),
        }),
        ui.column({ width = 264, gap = 3, align = "start" }, leftFooter),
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
