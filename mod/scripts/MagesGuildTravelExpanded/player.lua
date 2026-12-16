-- Mages Guild Travel Expanded: settings page + replacement travel window for guild guides.
local ui = require('openmw.ui')
local util = require('openmw.util')
local core = require('openmw.core')
local types = require('openmw.types')
local self = require('openmw.self')
local storage = require('openmw.storage')
local async = require('openmw.async')
local input = require('openmw.input')
local ambient = require('openmw.ambient')
local I = require('openmw.interfaces')

local HALLS = require('scripts.MagesGuildTravelExpanded.halls')

local MOD = 'MagesGuildTravelExpanded'
local GROUP = 'Settings' .. MOD
local l10n = core.l10n(MOD)

---------------------------------------------------------------------------
-- Settings menu (ESC > Options > Scripts > Mages Guild Travel Expanded)
---------------------------------------------------------------------------
I.Settings.registerPage {
    key = MOD,
    l10n = MOD,
    name = 'pageName',
    description = 'pageDescription',
}

I.Settings.registerGroup {
    key = GROUP,
    page = MOD,
    l10n = MOD,
    name = 'groupName',
    permanentStorage = true,
    settings = {
        {
            key = 'enabled',
            renderer = 'checkbox',
            name = 'enabledName',
            description = 'enabledDescription',
            default = true,
        },
        {
            key = 'priceMode',
            renderer = 'select',
            name = 'priceModeName',
            description = 'priceModeDescription',
            default = 'vanilla',
            argument = { l10n = MOD, items = { 'vanilla', 'fixed', 'free' } },
        },
        {
            key = 'fixedPrice',
            renderer = 'number',
            name = 'fixedPriceName',
            description = 'fixedPriceDescription',
            default = 100,
            argument = { integer = true, min = 0, max = 1000000 },
        },
    },
}

local settings = storage.playerSection(GROUP)

-- Keep the dialogue plugin's MGTE_Enabled global in step with the menu toggle.
local enabledSynced = false
local validHalls = nil -- set of lowercase hall names that exist in this load order
local function syncEnabled()
    core.sendGlobalEvent('MGTE_SetEnabled', { player = self.object, enabled = settings:get('enabled') and true or false })
    if not validHalls then
        core.sendGlobalEvent('MGTE_GetValidHalls', { player = self.object })
    end
    enabledSynced = true
end
settings:subscribe(async:callback(function(_, key)
    if key == nil or key == 'enabled' then syncEnabled() end
end))

---------------------------------------------------------------------------
-- Hall lookup
---------------------------------------------------------------------------
local hallByName = {}
for _, h in ipairs(HALLS) do
    hallByName[h.name:lower()] = h
end

local function isGuildGuide(actor)
    if not actor or not types.NPC.objectIsInstance(actor) then return false end
    local rec = types.NPC.record(actor)
    return rec.class ~= nil and rec.class:lower() == 'guild guide'
end

local function currentHall()
    local cell = self.cell
    if not cell or cell.isExterior or not cell.name then return nil end
    return hallByName[cell.name:lower()]
end

---------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------
local function fatigueTerm(actor)
    local f = types.Actor.stats.dynamic.fatigue(actor)
    local max = f.base + f.modifier
    local normalised = (math.floor(max) == 0) and 1 or math.max(0, f.current / max)
    return core.getGMST('fFatigueBase') - core.getGMST('fFatigueMult') * (1 - normalised)
end

-- Same formula the engine uses for services (MechanicsManager::getBarterOffer, buying).
local function barterOffer(npc, basePrice)
    if basePrice == 0 then return 0 end
    local A, S = types.Actor.stats.attributes, types.NPC.stats.skills
    local player = self.object
    local disposition = util.clamp(types.NPC.getDisposition(npc, player), 0, 100)
    local a = math.min(S.mercantile(player).modified, 100)
    local b = math.min(0.1 * A.luck(player).modified, 10)
    local c = math.min(0.2 * A.personality(player).modified, 10)
    local d = math.min(S.mercantile(npc).modified, 100)
    local e = math.min(0.1 * A.luck(npc).modified, 10)
    local f = math.min(0.2 * A.personality(npc).modified, 10)
    local pcTerm = (disposition - 50 + a + b + c) * fatigueTerm(player)
    local npcTerm = (d + e + f) * fatigueTerm(npc)
    local buyTerm = 0.01 * (100 - 0.5 * (pcTerm - npcTerm))
    local offer = basePrice * buyTerm
    offer = offer >= 0 and math.floor(offer) or math.ceil(offer)
    return math.max(1, offer)
end

local followerCount = 0

local function travelPrice(npc)
    local mode = settings:get('priceMode')
    if mode == 'free' then
        return 0
    elseif mode == 'fixed' then
        return math.max(0, math.floor(settings:get('fixedPrice') or 0))
    end
    -- vanilla: guild travel GMST, haggled like the engine does, paid per traveller
    local base = math.floor(core.getGMST('fMagesGuildTravel') or 0)
    return barterOffer(npc, base) * (1 + followerCount)
end

local function playerGold()
    return types.Actor.inventory(self.object):countOf('gold_001')
end

---------------------------------------------------------------------------
-- Travel window
---------------------------------------------------------------------------
local function color(gmst, fallback)
    local ok, c = pcall(function() return util.color.commaString(core.getGMST(gmst)) end)
    return ok and c or fallback
end
local COLOR_NORMAL = color('FontColor_color_normal', util.color.rgb(0.79, 0.65, 0.38))
local COLOR_OVER = color('FontColor_color_normal_over', util.color.rgb(0.87, 0.78, 0.6))
local COLOR_DISABLED = color('FontColor_color_disabled', util.color.rgb(0.5, 0.5, 0.5))

local window = nil
local guide = nil
local awaitingInterface = false

local windowDirty, pendingAction -- defined with button() below

local function closeWindow()
    if window then
        window:destroy()
        window = nil
    end
    windowDirty = false
    pendingAction = nil
end

local function text(str, props)
    props = props or {}
    props.text = str
    return { type = ui.TYPE.Text, template = I.MWUI.templates.textNormal, props = props }
end

-- UI callbacks run in a restricted context: they may not update elements or toggle
-- controls. So they only record what happened; onFrame does the actual work.
windowDirty = false   -- rebuild the window next frame (selection changed)
pendingAction = nil   -- function to run next frame (button clicks)

-- Selection, shared by mouse hover, D-pad and arrow keys. `entries` is rebuilt with
-- the window; `selected` is an index into it and survives rebuilds.
local entries = {}
local selected = 1

local function button(label, enabled, onClick)
    local index = #entries + 1
    entries[index] = { enabled = enabled, onClick = onClick }
    local color = COLOR_DISABLED
    if enabled then
        color = (index == selected) and COLOR_OVER or COLOR_NORMAL
    end
    local layout = text(label, { textColor = color })
    if enabled then
        layout.events = {
            mouseClick = async:callback(function()
                selected = index
                pendingAction = onClick
            end),
            focusGain = async:callback(function()
                if selected ~= index then
                    selected = index
                    windowDirty = true
                end
            end),
        }
    end
    return layout
end

-- Move the highlight by `step`, wrapping around and skipping unaffordable rows.
local function moveSelection(step)
    local n = #entries
    if n == 0 then return end
    for k = 1, n do
        local i = ((selected - 1 + step * k) % n) + 1
        if entries[i].enabled then
            if i ~= selected then
                selected = i
                windowDirty = true
            end
            return
        end
    end
end

local function activateSelection()
    local e = entries[selected]
    if e and e.enabled then
        pendingAction = e.onClick
    end
end

---------------------------------------------------------------------------
-- Screen fade (black overlay on the engine's own FadeToBlack layer, under the HUD)
---------------------------------------------------------------------------
local FADE_OUT_TIME = 1.0  -- seconds to fade to black
local FADE_IN_TIME = 1.0   -- seconds to fade back in after arriving
local ARRIVAL_TIMEOUT = 10 -- give up waiting for arrival after this long

local CONTROLS = types.Player.CONTROL_SWITCH.Controls
local fader = nil
local fade = nil           -- { phase = 'out'|'wait'|'in', start = realtime, hall = ..., travel = {...} }
local controlsLocked = false

local function setFadeAlpha(alpha)
    if not fader then
        fader = ui.create {
            layer = 'FadeToBlack',
            type = ui.TYPE.Image,
            props = {
                relativeSize = util.vector2(1, 1),
                resource = ui.texture { path = 'white' },
                color = util.color.rgb(0, 0, 0),
                alpha = alpha,
            },
        }
    else
        fader.layout.props.alpha = alpha
        fader:update()
    end
end

-- Only re-enables movement if we were the ones who disabled it (quests may lock it too).
-- Control switches must be given `self` (not self.object) in player scripts.
-- Wrapped in pcall: a failure here must never stop the travel itself.
local function lockControls(lock)
    local ok, err = pcall(function()
        if lock then
            if not controlsLocked and types.Player.getControlSwitch(self, CONTROLS) then
                types.Player.setControlSwitch(self, CONTROLS, false)
                controlsLocked = true
            end
        elseif controlsLocked then
            types.Player.setControlSwitch(self, CONTROLS, true)
            controlsLocked = false
        end
    end)
    if not ok then
        print('[Mages Guild Travel Expanded] could not change controls: ' .. tostring(err))
        if not lock then controlsLocked = false end
    end
end

local function endFade()
    if fader then
        fader:destroy()
        fader = nil
    end
    fade = nil
    lockControls(false)
end

local function startFadeIn()
    if fade then
        fade.phase = 'in'
        fade.start = core.getRealTime()
    end
end

local function updateFade()
    if not fade then return end
    local elapsed = core.getRealTime() - fade.start
    if fade.phase == 'out' then
        local a = math.min(1, elapsed / FADE_OUT_TIME)
        setFadeAlpha(a)
        if a >= 1 then
            -- Fully black: now actually travel.
            core.sendGlobalEvent('MGTE_Travel', fade.travel)
            fade.phase = 'wait'
            fade.start = core.getRealTime()
        end
    elseif fade.phase == 'wait' then
        setFadeAlpha(1)
        local cell = self.cell
        local arrived = cell and cell.name and cell.name:lower() == fade.hall.name:lower()
        if arrived or elapsed > ARRIVAL_TIMEOUT then
            startFadeIn()
        end
    elseif fade.phase == 'in' then
        local a = 1 - elapsed / FADE_IN_TIME
        if a <= 0 then
            endFade()
        else
            setFadeAlpha(a)
        end
    end
end

local function travelTo(hall, price)
    if fade then return end -- a trip is already under way (e.g. A pressed twice)
    if playerGold() < price then return end
    closeWindow()
    I.UI.setMode() -- leave dialogue entirely, like vanilla travel
    pcall(ambient.playSound, 'mysticism cast') -- the engine's guild-travel sound
    local travel = { player = self.object, guide = guide, price = price, hall = hall }
    lockControls(true)
    local ok, err = pcall(function()
        fade = { phase = 'out', start = core.getRealTime(), hall = hall, travel = travel }
        setFadeAlpha(0)
    end)
    if not ok then
        -- Fade unavailable: travel anyway, just without the fade.
        print('[Mages Guild Travel Expanded] fade failed, travelling without it: ' .. tostring(err))
        endFade()
        core.sendGlobalEvent('MGTE_Travel', travel)
    end
end

local buildWindow

local function refreshWindow()
    if window and guide then
        local layout = buildWindow()
        window.layout = layout
        window:update()
    end
end

local function cancelWindow()
    I.UI.removeMode('Interface')
end

buildWindow = function()
    entries = {}
    local home = currentHall()
    local price = travelPrice(guide)
    local gold = playerGold()
    local rows = {}
    for _, h in ipairs(HALLS) do
        local exists = (validHalls == nil) or validHalls[h.name:lower()]
        if exists and h.province == home.province and h.name:lower() ~= home.name:lower() then
            local label = string.format('%s  -  %s', h.name, price == 0 and l10n('free') or (price .. ' ' .. l10n('gold')))
            rows[#rows + 1] = button(label, gold >= price, function() travelTo(h, price) end)
        end
    end
    if #rows == 0 then
        rows[1] = text(l10n('noDestinations'), { textColor = COLOR_DISABLED })
    end

    local content = {
        { type = ui.TYPE.Text, template = I.MWUI.templates.textHeader, props = { text = l10n('windowTitle') } },
        { template = I.MWUI.templates.interval },
        { type = ui.TYPE.Flex, props = { arrange = ui.ALIGNMENT.Start }, content = ui.content(rows) },
        { template = I.MWUI.templates.interval },
        text(string.format('%s: %d', l10n('yourGold'), gold)),
        { template = I.MWUI.templates.interval },
        button(l10n('cancel'), true, cancelWindow),
    }

    return {
        layer = 'Windows',
        template = I.MWUI.templates.boxSolidThick,
        props = {
            relativePosition = util.vector2(0.5, 0.5),
            anchor = util.vector2(0.5, 0.5),
        },
        content = ui.content {
            {
                template = I.MWUI.templates.padding,
                content = ui.content {
                    { type = ui.TYPE.Flex, props = { arrange = ui.ALIGNMENT.Center }, content = ui.content(content) },
                },
            },
        },
    }
end

local function openWindow(npc)
    guide = npc
    followerCount = 0
    closeWindow()
    selected = 1
    window = ui.create(buildWindow())
    if not (entries[1] and entries[1].enabled) then
        moveSelection(1) -- first row unaffordable: start on the next usable one
    end
    -- Count companions for vanilla pricing; global script answers with MGTE_Followers.
    core.sendGlobalEvent('MGTE_FindFollowers', { player = self.object })
end

local function onUiModeChanged(data)
    if data.newMode == 'Travel' then
        if not settings:get('enabled') then return end
        if not isGuildGuide(data.arg) or not currentHall() then return end
        -- Swap the engine travel window for ours: Interface mode with no engine windows.
        awaitingInterface = true
        I.UI.removeMode('Travel')
        I.UI.addMode('Interface', { windows = {} })
        openWindow(data.arg)
        return
    end
    if awaitingInterface then
        if data.newMode == 'Interface' then awaitingInterface = false end
        return
    end
    if window and data.newMode ~= 'Interface' then
        closeWindow()
        guide = nil
    end
end

return {
    engineHandlers = {
        onFrame = function(dt)
            if not enabledSynced then syncEnabled() end
            if pendingAction then
                local action = pendingAction
                pendingAction = nil
                windowDirty = false
                action()
            end
            if windowDirty then
                windowDirty = false
                refreshWindow()
            end
            if fade then
                local f = fade
                local ok, err = pcall(updateFade)
                if not ok then
                    print('[Mages Guild Travel Expanded] fade error: ' .. tostring(err))
                    if f.phase == 'out' then
                        core.sendGlobalEvent('MGTE_Travel', f.travel) -- never strand the trip
                    end
                    pcall(endFade)
                end
            end
        end,
        -- Controller: D-pad up/down moves, A travels, B cancels.
        onControllerButtonPress = function(id)
            if not window then return end
            local B = input.CONTROLLER_BUTTON
            if id == B.DPadUp then
                moveSelection(-1)
            elseif id == B.DPadDown then
                moveSelection(1)
            elseif id == B.A then
                activateSelection()
            elseif id == B.B then
                pendingAction = cancelWindow
            end
        end,
        -- Keyboard: arrow keys move, Enter travels (Escape is handled by the game).
        onKeyPress = function(key)
            if not window then return end
            local K = input.KEY
            if key.code == K.UpArrow then
                moveSelection(-1)
            elseif key.code == K.DownArrow then
                moveSelection(1)
            elseif key.code == K.Enter or key.code == K.NP_Enter then
                activateSelection()
            end
        end,
        -- If the game is saved mid-fade, make sure controls come back on load.
        onSave = function()
            return { controlsLocked = controlsLocked }
        end,
        onLoad = function(data)
            enabledSynced = false
            if data and data.controlsLocked then
                pcall(types.Player.setControlSwitch, self, CONTROLS, true)
            end
        end,
    },
    eventHandlers = {
        UiModeChanged = onUiModeChanged,
        MGTE_ValidHalls = function(data)
            validHalls = data.halls
            refreshWindow()
        end,
        MGTE_Followers = function(data)
            followerCount = data.count or 0
            refreshWindow()
        end,
        MGTE_TravelFailed = function(data)
            startFadeIn()
            ui.showMessage(l10n('notEnoughGold'))
        end,
    },
}
