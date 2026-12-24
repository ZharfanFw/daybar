--!nonstrict
-- Top bar widget for Noctalia v5 pietime.

local tracker = require("./lib/tracker.luau")

local PANEL_ID = "zharfan/pietime:panel"
local lastSignature = ""

local function stateGlyph(state)
    if state == "running" then
        return "player-play"
    elseif state == "paused" then
        return "player-pause"
    end
    return "player-stop"
end

local function refresh()
    local now = os.time()
    local data = tracker.load()
    local state = tracker.sessionState(data)
    local active = data.active_session

    -- Only poll every second while actively running; keep idle/paused lightweight.
    if state == "running" then
        noctalia.setUpdateInterval(1000)
    else
        noctalia.setUpdateInterval(15000)
    end

    local glyph = stateGlyph(state)
    local text
    if active then
        local elapsed = tracker.sessionElapsed(data, now)
        text = string.format("%s  %s", active.activity, tracker.formatClock(elapsed))
    elseif data.selected_activity and data.selected_activity ~= "" then
        text = data.selected_activity
    else
        text = "Idle"
    end

    local sig = state .. "|" .. glyph .. "|" .. text
    if sig ~= lastSignature then
        lastSignature = sig
        barWidget.setGlyph(glyph)
        barWidget.setText(text)
    end
end

local function broadcast()
    noctalia.state.set(tracker.STATE_KEY, tostring(os.time()) .. ":" .. tostring(math.random(1, 1000000)))
end

noctalia.state.watch(tracker.STATE_KEY, function()
    lastSignature = ""
    refresh()
end)

function update()
    refresh()
end

function onClick()
    noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
    local now = os.time()
    local data = tracker.load()
    local state = tracker.sessionState(data)

    if state == "running" then
        if tracker.pause(data, now) then
            tracker.save(data)
            broadcast()
        end
    elseif state == "paused" and data.active_session then
        if tracker.start(data, data.active_session.activity, now) then
            tracker.save(data)
            broadcast()
        end
    else
        noctalia.togglePanel(PANEL_ID)
        return
    end

    lastSignature = ""
    refresh()
end
