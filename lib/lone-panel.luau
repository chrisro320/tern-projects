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
-- Tab id -> non-panel, non-companion pane ids last seen in that tab.
local tab_company: {[number]: {number}} = {}
-- Parked pane id -> saved sidebar state to restore once that pane is unparked into a tab.
local parked_restore: {[number]: any} = {}
local is_companion: ((number) -> boolean)? = nil
local on_park_close: ((cx: any, panel: number, parked_pane: number, tab: number) -> any)? = nil
local on_unpark_restore: ((cx: any, pane: any, saved: any) -> ())? = nil
local loaded, polling = false, false
local POLL_MS = 2000

local function is_parked(p: any): boolean
	return p ~= nil and (p.parked == true or p.tab == nil)
end

-- Closes panels whose tab just lost its last other block, and restores panels for unparked panes;
-- true while the window has any Projects panel or any parked pane awaiting restore.
local function sweep(cx: any): boolean
	if not cx then return false end
	local panes = cx.session:panes()
	local by_id: {[number]: any} = {}
	local tabs_with_panel: {[number]: boolean} = {}
	-- Parked panes have no tab; another Projects panel or its paired GitGraph is no company either.
	local company: {[number]: {number}} = {}
	for _, p in panes do
		by_id[p.pane] = p
		if p.tab ~= nil then
			if p.block == KIND then
				tabs_with_panel[p.tab] = true
			elseif not (is_companion and is_companion(p.pane)) then
				local list = company[p.tab]
				if not list then list = {}; company[p.tab] = list end
				table.insert(list, p.pane)
			end
		end
	end

	local to_restore: {{pane: any, saved: any}} = {}
	for pane_id, saved in parked_restore do
		local p = by_id[pane_id]
		if p == nil then
			parked_restore[pane_id] = nil
		elseif p.tab ~= nil and not p.parked then
			parked_restore[pane_id] = nil
			if not tabs_with_panel[p.tab] and on_unpark_restore then
				table.insert(to_restore, {pane = p, saved = saved})
			end
		end
	end

	local lone: {{pane: number, tab: number}} = {}
	local any = false
	for _, p in panes do
		if p.block == KIND then
			any = true
			-- A parked panel has no tab and is left alone until dealt into one again.
			if p.tab ~= nil and company[p.tab] then
				shared[p.pane] = p.tab
			elseif p.tab ~= nil and shared[p.pane] == p.tab then
				shared[p.pane] = nil
				table.insert(lone, {pane = p.pane, tab = p.tab})
			end
		end
	end

	for _, item in lone do
		-- If the tab lost its last block because that block was parked (still alive with no tab),
		-- snapshot the sidebar so we can restore Projects (+ paired GitGraph) when it unparks.
		local prev = tab_company[item.tab]
		if prev and on_park_close then
			for _, cid in prev do
				local cp = by_id[cid]
				if cp ~= nil and is_parked(cp) and parked_restore[cid] == nil then
					local saved = on_park_close(cx, item.pane, cid, item.tab)
					if saved ~= nil then
						parked_restore[cid] = saved
					end
					break
				end
			end
		end
		tab_company[item.tab] = nil
		cx.layout:close(item.pane)
	end

	for tab, ids in company do
		tab_company[tab] = ids
	end

	for _, item in to_restore do
		if on_unpark_restore then
			on_unpark_restore(cx, item.pane, item.saved)
		end
		any = true
	end

	if not any then
		for _ in parked_restore do any = true; break end
	end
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

export type StartOpts = {
	is_companion: ((number) -> boolean)?,
	on_park_close: ((cx: any, panel: number, parked_pane: number, tab: number) -> any)?,
	on_unpark_restore: ((cx: any, pane: any, saved: any) -> ())?,
}

function M.start(opts: (((number) -> boolean) | StartOpts)?)
	if type(opts) == "function" then
		is_companion = opts
		on_park_close = nil
		on_unpark_restore = nil
	elseif type(opts) == "table" then
		is_companion = opts.is_companion
		on_park_close = opts.on_park_close
		on_unpark_restore = opts.on_unpark_restore
	else
		is_companion = nil
		on_park_close = nil
		on_unpark_restore = nil
	end
	if loaded then return end
	loaded = true
	for _, name in {"focus", "pane_created", "tab_created", "tab_closed", "float_moved"} do
		tern.on(name, function(_ev: any, cx: any) watch(cx) end)
	end
	tern.on("pane_closed", function(ev: any, cx: any)
		shared[ev.pane] = nil
		parked_restore[ev.pane] = nil
		watch(cx)
	end)
	tern.timer(0, poll)
end

return M
