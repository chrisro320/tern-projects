--!strict
-- Window-only: a Projects panel closes once its tab loses its last other block (closed, parked or moved to
-- another tab), so no tab is left holding only the panel. Tern has no park/move event: pane, tab, focus and
-- float events sweep at once, and a slow sweep while any panel exists catches moves that keep focus and seeds
-- panels left from before a plugin reload. A panel the user moved into a tab of its own never shared that tab,
-- so it stays.
local M = {}
local KIND = "tern-projects.panel"
-- Panel id -> the tab it was last seen sharing with a block other than a Projects panel.
local shared: {[number]: number} = {}
local loaded, polling = false, false
local POLL_MS = 2000

-- Closes panels whose tab just lost its last other block; true while the window has a Projects panel.
local function sweep(cx: any): boolean
	if not cx then return false end
	local panes = cx.session:panes()
	-- Parked panes have no tab; another Projects panel is no company either.
	local company: {[number]: boolean} = {}
	for _, p in panes do
		if p.tab ~= nil and p.block ~= KIND then company[p.tab] = true end
	end
	local lone: {number} = {}
	local any = false
	for _, p in panes do
		if p.block == KIND then
			any = true
			-- A parked panel has no tab and is left alone until dealt into one again.
			if p.tab ~= nil and company[p.tab] then
				shared[p.pane] = p.tab
			elseif p.tab ~= nil and shared[p.pane] == p.tab then
				shared[p.pane] = nil
				table.insert(lone, p.pane)
			end
		end
	end
	for _, pane in lone do cx.layout:close(pane) end
	return any
end

local function poll(cx: any)
	if sweep(cx) then tern.timer(POLL_MS, poll) else polling = false end
end
local function watch(cx: any)
	if sweep(cx) and not polling then
		polling = true
		tern.timer(POLL_MS, poll)
	end
end

function M.start()
	if loaded then return end
	loaded = true
	for _, name in {"focus", "pane_created", "tab_created", "tab_closed", "float_moved"} do
		tern.on(name, function(_ev: any, cx: any) watch(cx) end)
	end
	tern.on("pane_closed", function(ev: any, cx: any)
		shared[ev.pane] = nil
		watch(cx)
	end)
	polling = true
	tern.timer(0, poll)
end

return M
