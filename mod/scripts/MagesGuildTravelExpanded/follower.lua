-- Mages Guild Travel Expanded: attached briefly to actors near the player at a guild guide
-- (and removed again by global.lua). Reports back whether this actor would travel with the
-- player under the engine's own rules (ActionTeleport::getFollowers):
--   * following the player (AI Follow, not Escort: escorts stay behind as in vanilla),
--   * within 800 units of the player.
local self = require('openmw.self')
local core = require('openmw.core')
local types = require('openmw.types')
local I = require('openmw.interfaces')

local MAX_DISTANCE = 800

return {
    eventHandlers = {
        MGTE_QueryFollower = function(data)
            local player = data.player
            if types.Actor.isDead(self.object) then return end
            local pkg = I.AI.getActivePackage()
            if not (pkg and pkg.type == 'Follow' and pkg.target == player) then return end
            if (self.position - player.position):length() > MAX_DISTANCE then return end
            core.sendGlobalEvent('MGTE_FollowerFound', { player = player, actor = self.object })
        end,
    },
}
