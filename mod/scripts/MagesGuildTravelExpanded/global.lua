-- Mages Guild Travel Expanded: charges gold and performs the teleport (player + companions).
local world = require('openmw.world')
local types = require('openmw.types')
local util = require('openmw.util')

local FOLLOWER_SCRIPT = 'scripts/MagesGuildTravelExpanded/follower.lua'

-- player object id -> { [actorId] = actor }
local followers = {}
-- travels waiting for follower answers before teleporting
local pending = {}
-- actors carrying the follower script: [actorId] = { actor = ..., frames = ... }.
-- The script is removed once its answer is in, so it doesn't stay in the save.
local attached = {}
local CLEANUP_FRAMES = 10 -- longer than the 3-frame wait before teleporting

local function findFollowers(data)
    local player = data.player
    followers[player.id] = {}
    local any = false
    for _, actor in ipairs(world.activeActors) do
        if actor ~= player and actor.cell.id == player.cell.id and not types.Actor.isDead(actor) then
            if not actor:hasScript(FOLLOWER_SCRIPT) then
                actor:addScript(FOLLOWER_SCRIPT)
            end
            -- Tracked even if already attached (e.g. by version 1.0.0) so it gets removed too.
            attached[actor.id] = { actor = actor, frames = CLEANUP_FRAMES }
            actor:sendEvent('MGTE_QueryFollower', { player = player })
            any = true
        end
    end
    if not any then
        player:sendEvent('MGTE_Followers', { count = 0 })
    end
end

local function followerFound(data)
    local list = followers[data.player.id]
    if not list then return end
    list[data.actor.id] = data.actor
    local count = 0
    for _ in pairs(list) do count = count + 1 end
    data.player:sendEvent('MGTE_Followers', { count = count })
end

local function travel(data)
    local player, hall, price = data.player, data.hall, data.price or 0
    if price > 0 then
        local inv = types.Actor.inventory(player)
        local gold = inv:find('gold_001')
        if not gold or gold.count < price then
            player:sendEvent('MGTE_TravelFailed', {})
            return
        end
        gold:remove(price)
        -- Like vanilla, the guide pockets the fee.
        if data.guide and data.guide:isValid() then
            types.Actor.setBarterGold(data.guide, types.Actor.getBarterGold(data.guide) + price)
        end
    end

    -- Ask again for companions now that the game is unpaused, then teleport a few
    -- frames later so their answers (MGTE_FollowerFound) have arrived.
    findFollowers({ player = player })
    pending[#pending + 1] = { player = player, hall = hall, origin = player.cell.id, frames = 3 }
end

local function doTeleport(p)
    local hall = p.hall
    local pos = util.vector3(hall.x, hall.y, hall.z)
    local rot = util.transform.rotateZ(hall.rotZ or 0)
    -- Companions standing with the player go along, as with vanilla travel.
    for _, actor in pairs(followers[p.player.id] or {}) do
        if actor:isValid() and actor.cell and actor.cell.id == p.origin and not types.Actor.isDead(actor) then
            actor:teleport(hall.name, pos, { rotation = rot })
        end
    end
    followers[p.player.id] = nil
    p.player:teleport(hall.name, pos, { rotation = rot })
end

local function removeFollowerScripts()
    for id, entry in pairs(attached) do
        entry.frames = entry.frames - 1
        if entry.frames <= 0 then
            attached[id] = nil
            local actor = entry.actor
            pcall(function()
                if actor:isValid() and actor:hasScript(FOLLOWER_SCRIPT) then
                    actor:removeScript(FOLLOWER_SCRIPT)
                end
            end)
        end
    end
end

local function onUpdate()
    if #pending > 0 then
        local remaining = {}
        for _, p in ipairs(pending) do
            p.frames = p.frames - 1
            if p.frames <= 0 then
                doTeleport(p)
            else
                remaining[#remaining + 1] = p
            end
        end
        pending = remaining
    end
    if next(attached) then
        removeFollowerScripts()
    end
end

-- Report which halls actually exist in this load order (e.g. a hall from a mod the
-- player doesn't have is left out of the travel window instead of breaking travel).
local HALLS = require('scripts.MagesGuildTravelExpanded.halls')
local validHalls = nil

local function getValidHalls(data)
    if not validHalls then
        validHalls = {}
        for _, h in ipairs(HALLS) do
            local ok, cell = pcall(world.getCellByName, h.name)
            if ok and cell then
                validHalls[h.name:lower()] = true
            else
                print('[Mages Guild Travel Expanded] hall not in this load order, hidden: ' .. h.name)
            end
        end
        if next(validHalls) == nil then
            -- Nothing found at all means the check itself failed: show every hall instead.
            print('[Mages Guild Travel Expanded] hall check found nothing; showing all halls')
            validHalls = nil
        end
    end
    if not validHalls then
        data.player:sendEvent('MGTE_ValidHalls', { halls = nil })
        return
    end
    data.player:sendEvent('MGTE_ValidHalls', { halls = validHalls })
end

-- Mirror the menu's on/off switch into the MWScript global that the guides'
-- "destination" dialogue (MagesGuildTravelExpanded.omwaddon) checks.
local function setEnabled(data)
    local value = data.enabled and 1 or 0
    local globals = world.mwscript.getGlobalVariables(data.player)
    local ok = pcall(function() globals.mgte_enabled = value end)
    if not ok then
        ok = pcall(function() globals.MGTE_Enabled = value end)
    end
    if not ok then
        print('[Mages Guild Travel Expanded] MGTE_Enabled global not found; is MagesGuildTravelExpanded.omwaddon enabled?')
    end
end

return {
    engineHandlers = {
        onUpdate = onUpdate,
    },
    eventHandlers = {
        MGTE_SetEnabled = setEnabled,
        MGTE_GetValidHalls = getValidHalls,
        MGTE_FindFollowers = findFollowers,
        MGTE_FollowerFound = followerFound,
        MGTE_Travel = travel,
    },
}
