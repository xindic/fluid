-- strict checks catch yields inside reactive scopes, at a cost per update.
-- on in studio, off in live servers/clients; outside roblox (lute, lune) on
local function in_studio(): boolean
	if not game then
		return true
	end

	return game:GetService("RunService"):IsStudio()
end

local flags = {
	strict = in_studio(),
}

return flags
