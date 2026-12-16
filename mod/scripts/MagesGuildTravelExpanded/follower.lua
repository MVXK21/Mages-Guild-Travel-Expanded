-- Mages Guild Travel Expanded: attached on demand to actors near the player at a guild guide.
-- Reports back whether this actor is following/escorting the player.
local self = require('openmw.self')
local core = require('openmw.core')
local I = require('openmw.interfaces')

return {
    eventHandlers = {
        MGTE_QueryFollower = function(data)
            local pkg = I.AI.getActivePackage()
            if pkg and (pkg.type == 'Follow' or pkg.type == 'Escort') and pkg.target == data.player then
                core.sendGlobalEvent('MGTE_FollowerFound', { player = data.player, actor = self.object })
            end
        end,
    },
}
