--!nonstrict
-- Background singleton service for daybar nightly (23:59) and catch-up image exports.

local tracker = require("./lib/tracker.luau")
local exporter = require("./lib/export.luau")

local inFlight = false

local function tick()
    if inFlight then
        return
    end
    inFlight = true
    exporter.runScheduled(os.time(), function(_count, _err)
        inFlight = false
    end)
end

noctalia.state.watch(tracker.STATE_KEY, function()
    tick()
end)

function update()
    noctalia.setUpdateInterval(30000)
    tick()
end

function onConfigChanged()
    tick()
end
