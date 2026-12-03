--!strict
-- Window-only: pairs a tab's Projects panel (top) with Tern's native GitGraph (directly below)
-- inside the same sidebar column. Zero parking; closing Projects closes its paired GitGraph too.
local M = {}

local KV_KEY = "git-dock:v1"

export type DockEntry = {
	panel: number,
	git: number,
	tab: number,
	root: string,
}

-- Projects panel id -> { panel, git, tab, root }.
local by_panel: { [number]: DockEntry } = {}
local by_git: { [number]: DockEntry } = {}
local pending_panel: { [number]: number } = {}
local last_cwd: { [number]: string } = {}
local dismissed: { [number]: boolean } = {}
local open_seq = 0
local loaded = false
local kv_loaded = false
local win_key = ""
local panel_kind = "tern-projects.panel"

local function find_pane(cx: any, id: number?): any
	if id == nil or not cx or not cx.session then return nil end
	for _, p in cx.session:panes() do
		if p.pane == id then return p end
	end
	return nil
end

local function current_window_key(cx: any): string
	if cx and cx.window_key then
		local ok, key = pcall(function() return cx:window_key() end)
		if ok and type(key) == "string" then
			win_key = key
		end
	end
	return win_key
end

local function set_pair(entry: DockEntry)
	local old_p = by_panel[entry.panel]
	if old_p then by_git[old_p.git] = nil end
	local old_g = by_git[entry.git]
	if old_g then by_panel[old_g.panel] = nil end
	by_panel[entry.panel] = entry
	by_git[entry.git] = entry
end

local function remove_pair(entry: DockEntry?)
	if entry == nil then return end
	if by_panel[entry.panel] == entry then by_panel[entry.panel] = nil end
	if by_git[entry.git] == entry then by_git[entry.git] = nil end
end

local function save_kv(cx: any)
	if not tern.kv or not tern.kv.set then return end
	local wk = current_window_key(cx)
	local ok, all = pcall(tern.kv.get, KV_KEY)
	local map: { [string]: any } = if ok and type(all) == "table" and all[1] == nil then all else {}
	local list = {}
	for _, entry in by_panel do
		table.insert(list, { panel = entry.panel, git = entry.git, tab = entry.tab, root = entry.root })
	end
	if #list == 0 then
		map[wk] = nil
	else
		map[wk] = list
	end
	local any = false
	for _ in map do any = true; break end
	pcall(tern.kv.set, KV_KEY, if any then map else nil)
end

local function load_kv(cx: any)
	if kv_loaded then return end
	kv_loaded = true
	by_panel = {}
	by_git = {}
	if not tern.kv or not tern.kv.get then return end
	local wk = current_window_key(cx)
	local ok, saved = pcall(tern.kv.get, KV_KEY)
	if not ok or type(saved) ~= "table" then return end
	local bucket = saved[wk]
	if type(bucket) ~= "table" then return end
	for _, item in bucket do
		if type(item) == "table" and type(item.panel) == "number" and type(item.git) == "number" and type(item.tab) == "number" then
			set_pair({
				panel = item.panel,
				git = item.git,
				tab = item.tab,
				root = if type(item.root) == "string" then item.root else "",
			})
		end
	end
end

local function prune(cx: any): boolean
	if not cx or not cx.session then return false end
	load_kv(cx)
	local live: { [number]: any } = {}
	for _, p in cx.session:panes() do
		live[p.pane] = p
	end
	local stale: { DockEntry } = {}
	local changed = false
	for _, entry in by_panel do
		local p = live[entry.panel]
		local g = live[entry.git]
		if p == nil or p.block ~= panel_kind or p.tab == nil or g == nil or g.kind ~= "git" or g.tab ~= p.tab then
			table.insert(stale, entry)
			changed = true
		elseif entry.tab ~= p.tab then
			entry.tab = p.tab
			changed = true
		end
	end
	for _, entry in stale do
		remove_pair(entry)
	end
	if changed then
		save_kv(cx)
	end
	return changed
end

-- True when `pane_id` is a GitGraph paired beneath a Projects panel (so lone-panel treats the
-- stacked sidebar as one unit rather than keeping Projects alive for its own GitGraph).
function M.is_paired(pane_id: number): boolean
	return by_git[pane_id] ~= nil
end

-- Returns the paired GitGraph's repo root for `panel_id`, if live in the same tab.
function M.root_for(cx: any, panel_id: number?): string?
	if panel_id == nil then return nil end
	prune(cx)
	local entry = by_panel[panel_id]
	return if entry and entry.root ~= "" then entry.root else nil
end

-- Returns the paired GitGraph pane id for `panel_id`, if live in the same tab.
function M.git_for(cx: any, panel_id: number?): number?
	if panel_id == nil then return nil end
	prune(cx)
	local entry = by_panel[panel_id]
	return if entry then entry.git else nil
end

-- Closes `entry`'s GitGraph pane and clears its pairing without touching `pending_panel`.
local function close_entry(cx: any, entry: DockEntry)
	remove_pair(entry)
	save_kv(cx)
	if find_pane(cx, entry.git) ~= nil then
		cx.layout:close(entry.git)
	end
end

-- True when the user manually closed/toggled off GitGraph for `panel_id`.
function M.is_dismissed(panel_id: number?): boolean
	return panel_id ~= nil and dismissed[panel_id] == true
end

function M.set_dismissed(panel_id: number?, flag: boolean)
	if panel_id == nil then return end
	dismissed[panel_id] = if flag then true else nil
end

function M.seed_cwd(panel_id: number?, cwd: string?)
	if panel_id == nil or type(cwd) ~= "string" or cwd == "" then return end
	last_cwd[panel_id] = cwd
end

-- Closes the GitGraph paired with `panel_id`, if any, and cancels any in-flight open.
function M.close_for_panel(cx: any, panel_id: number?): boolean
	if panel_id == nil then return false end
	pending_panel[panel_id] = nil
	if not cx or not cx.session then return false end
	prune(cx)
	local entry = by_panel[panel_id]
	if entry == nil then return false end
	close_entry(cx, entry)
	return true
end

local function is_directly_below(cx: any, tab: number, top_pane: number, bottom_pane: number): boolean
	if not cx.session or not cx.session.layout then return false end
	local layout = cx.session:layout(tab)
	if not layout or not layout.root then return false end
	local function walk(node: any): boolean
		if node.split == "down" and node[1] and node[2] and node[1].pane == top_pane and node[2].pane == bottom_pane then
			return true
		end
		if node[1] and walk(node[1]) then return true end
		if node[2] and walk(node[2]) then return true end
		return false
	end
	return walk(layout.root)
end

local function resolve_target(cx: any, target_cwd: string?, fallback_pane: number?, panel_pane: number?): (any, string?)
	if type(target_cwd) == "string" and target_cwd ~= "" then
		return target_cwd, target_cwd
	end
	if fallback_pane ~= nil then
		local fp = find_pane(cx, fallback_pane)
		if fp ~= nil then
			if type(fp.cwd) == "string" and fp.cwd ~= "" then return fp.cwd, fp.cwd end
			return fp.pane, fp.title
		end
	end
	local focused = find_pane(cx, cx.session:focused())
	if focused ~= nil and type(focused.cwd) == "string" and focused.cwd ~= "" then
		return focused.cwd, focused.cwd
	end
	if panel_pane ~= nil then
		local pp = find_pane(cx, panel_pane)
		if pp ~= nil and type(pp.cwd) == "string" and pp.cwd ~= "" then
			return pp.cwd, pp.cwd
		end
	end
	return nil, nil
end

type OpenOpts = {
	silent: boolean?,
	focus_git: boolean?,
	toggle_if_same: boolean?,
	close_on_non_git: boolean?,
	preserve_focus: boolean?,
	return_focus: number?,
}

local function open_below(cx: any, panel_pane: number, target_cwd: string?, fallback_pane: number?, opts: OpenOpts)
	if not cx or not cx.session then return end
	prune(cx)
	local panel = find_pane(cx, panel_pane)
	if panel == nil or panel.tab == nil then return end
	local tab = panel.tab

	if cx.hosts and cx.hosts:current().kind ~= "local" then
		if not opts.silent then
			cx:toast("error", "GitGraph requires a local folder", "Switch to the local host first.")
		end
		return
	end
	if not cx.git then
		if not opts.silent then
			cx:toast("error", "GitGraph is unavailable", "This Tern build does not expose cx.git.")
		end
		return
	end

	local target, label = resolve_target(cx, target_cwd, fallback_pane, panel_pane)
	if target == nil then
		if not opts.silent then
			cx:toast("info", "No folder for GitGraph", "Focus a terminal or select a project first.")
		end
		return
	end

	open_seq += 1
	local seq = open_seq
	pending_panel[panel_pane] = seq

	cx.git:repo(target):next(function(repo: any, err: any, cx2: any)
		if pending_panel[panel_pane] ~= seq then return end
		if err ~= nil or repo == nil then
			pending_panel[panel_pane] = nil
			if opts.close_on_non_git then
				M.close_for_panel(cx2, panel_pane)
			elseif not opts.silent then
				cx2:toast("info", "Not a Git repository", label)
			end
			return
		end

		local live_panel = find_pane(cx2, panel_pane)
		if live_panel == nil or live_panel.tab ~= tab then
			pending_panel[panel_pane] = nil
			return
		end

		local repo_root = if type(repo.root) == "string" then repo.root else ""
		local existing = by_panel[panel_pane]
		if existing ~= nil then
			local existing_git = find_pane(cx2, existing.git)
			if existing_git ~= nil and existing_git.tab == tab then
				if opts.toggle_if_same and (existing.root == repo_root or repo_root == "") then
					pending_panel[panel_pane] = nil
					dismissed[panel_pane] = true
					close_entry(cx2, existing)
					pcall(function() cx2.layout:focus(panel_pane) end)
					return
				end
				if existing.root == repo_root then
					pending_panel[panel_pane] = nil
					-- Already docked below Projects for this repo; just ensure stacking & focus.
					if not is_directly_below(cx2, tab, panel_pane, existing.git) then
						pcall(function() cx2.layout:move(existing.git, panel_pane, "down", { focus = opts.focus_git == true }) end)
					end
					if opts.focus_git then
						pcall(function() cx2.layout:focus(existing.git) end)
					end
					return
				end
				-- Retargeting to a different repo: close the old paired GitGraph first, keeping `seq` active.
				close_entry(cx2, existing)
			else
				remove_pair(existing)
				save_kv(cx2)
			end
		end

		-- Capture focus right before focusing panel_pane so follow/unpark restores where the user actually is.
		local target_focus: number? = opts.return_focus
		if target_focus == nil and opts.preserve_focus then
			target_focus = cx2.session:focused()
		end

		local function restore_focus(cx_now: any)
			if opts.focus_git then return end
			if target_focus ~= nil and find_pane(cx_now, target_focus) ~= nil then
				pcall(function() cx_now.layout:focus(target_focus) end)
			elseif find_pane(cx_now, panel_pane) ~= nil then
				pcall(function() cx_now.layout:focus(panel_pane) end)
			end
		end

		-- Snapshot pre-existing panes so we only pair/move a brand-new GitGraph pane.
		local preexisting: { [number]: boolean } = {}
		for _, p in cx2.session:panes() do
			preexisting[p.pane] = true
		end

		cx2.layout:focus(panel_pane)
		cx2.git:open(repo, { how = "below" }):next(function(git_pane: any, err2: any, cx3: any)
			if pending_panel[panel_pane] ~= seq then
				-- Superseded or cancelled while git:open was in flight: close any newly spawned pane.
				if err2 == nil and type(git_pane) == "number" and not preexisting[git_pane] and git_pane ~= panel_pane and find_pane(cx3, git_pane) ~= nil then
					pcall(function() cx3.layout:close(git_pane) end)
				end
				if pending_panel[panel_pane] == nil and not opts.focus_git and target_focus ~= nil and target_focus ~= panel_pane and find_pane(cx3, target_focus) ~= nil then
					if cx3.session:focused() == panel_pane then
						pcall(function() cx3.layout:focus(target_focus) end)
					end
				end
				return
			end
			pending_panel[panel_pane] = nil

			if err2 ~= nil or type(git_pane) ~= "number" then
				if not opts.silent then
					cx3:toast("error", "Could not open GitGraph", if err2 ~= nil then tostring(err2) else "Tern did not open GitGraph.")
				end
				if target_focus ~= nil then
					restore_focus(cx3)
				end
				return
			end
			local p_after = find_pane(cx3, panel_pane)
			local g_after = find_pane(cx3, git_pane)
			if p_after == nil or p_after.tab ~= tab or g_after == nil or g_after.tab ~= tab or git_pane == panel_pane then
				return
			end
			if preexisting[git_pane] then
				-- Tern focused an already-open independent GitGraph; do not hijack or move it.
				if not opts.focus_git and target_focus ~= nil then
					restore_focus(cx3)
				end
				return
			end

			-- Guarantee GitGraph sits directly BELOW Projects inside the same sidebar column.
			if not is_directly_below(cx3, tab, panel_pane, git_pane) then
				pcall(function() cx3.layout:move(git_pane, panel_pane, "down", { focus = opts.focus_git == true }) end)
			end

			set_pair({ panel = panel_pane, git = git_pane, tab = tab, root = repo_root })
			save_kv(cx3)

			if opts.focus_git then
				pcall(function() cx3.layout:focus(git_pane) end)
			else
				restore_focus(cx3)
			end
		end)
	end)
end

-- Silently opens native GitGraph below a newly opened Projects panel when the folder is a Git repo.
-- Keeps focus on `return_focus` (if provided) or on Projects so opening/restoring feels seamless.
function M.auto_open(cx: any, panel_pane: number, target_cwd: string?, fallback_pane: number?, return_focus: number?)
	dismissed[panel_pane] = nil
	if type(target_cwd) == "string" and target_cwd ~= "" then
		last_cwd[panel_pane] = target_cwd
	end
	open_below(cx, panel_pane, target_cwd, fallback_pane, { silent = true, focus_git = false, toggle_if_same = false, return_focus = return_focus })
end

-- Re-checks an unpaired, non-dismissed Projects panel to detect in-place repo initialization
-- (e.g. `task init` / `git init` in the same folder without changing cwd). No-op when already paired.
function M.recheck(cx: any, panel_pane: number?, target_cwd: string?, fallback_pane: number?)
	if panel_pane == nil or not cx or not cx.session then return end
	if dismissed[panel_pane] or pending_panel[panel_pane] ~= nil then return end
	prune(cx)
	if by_panel[panel_pane] ~= nil then return end
	if type(target_cwd) ~= "string" or target_cwd == "" then return end
	last_cwd[panel_pane] = target_cwd
	open_below(cx, panel_pane, target_cwd, fallback_pane, {
		silent = true,
		focus_git = false,
		toggle_if_same = false,
		close_on_non_git = false,
		preserve_focus = true,
	})
end

-- Follows the tab's terminal/agent cwd: switches GitGraph on repo change, silently closes it when
-- entering a non-Git folder, preserves focus on the user's terminal, and respects manual dismissal.
function M.follow(cx: any, panel_pane: number?, target_cwd: string?, fallback_pane: number?)
	if panel_pane == nil or type(target_cwd) ~= "string" or target_cwd == "" then return end
	if dismissed[panel_pane] then return end
	if last_cwd[panel_pane] == target_cwd then
		-- Same folder with no GitGraph yet: recheck in case the folder was upgraded into a repo.
		M.recheck(cx, panel_pane, target_cwd, fallback_pane)
		return
	end
	last_cwd[panel_pane] = target_cwd
	open_below(cx, panel_pane, target_cwd, fallback_pane, {
		silent = true,
		focus_git = false,
		toggle_if_same = false,
		close_on_non_git = true,
		preserve_focus = true,
	})
end

-- Explicit toggle/retarget from the `Projects: Git` command:
-- - If Projects is open in this tab: opens GitGraph below it (or retargets to a new repo, or closes
--   the paired GitGraph when invoked again on the same repo).
-- - If no Projects panel is open: opens GitGraph with native `"default"` placement.
function M.toggle(cx: any, panel_pane: number?, target_cwd: string?, fallback_pane: number?)
	if panel_pane ~= nil then
		dismissed[panel_pane] = nil
		if type(target_cwd) == "string" and target_cwd ~= "" then
			last_cwd[panel_pane] = target_cwd
		else
			last_cwd[panel_pane] = nil
		end
		open_below(cx, panel_pane, target_cwd, fallback_pane, { silent = false, focus_git = true, toggle_if_same = true })
		return
	end
	if not cx or not cx.session then return end
	if cx.hosts and cx.hosts:current().kind ~= "local" then
		cx:toast("error", "GitGraph requires a local folder", "Switch to the local host first.")
		return
	end
	if not cx.git then
		cx:toast("error", "GitGraph is unavailable", "This Tern build does not expose cx.git.")
		return
	end
	local target, label = resolve_target(cx, target_cwd, fallback_pane, nil)
	if target == nil then
		cx:toast("info", "No folder for GitGraph", "Focus a terminal or select a project first.")
		return
	end
	cx.git:repo(target):next(function(repo: any, err: any, cx2: any)
		if err ~= nil or repo == nil then
			cx2:toast("info", "Not a Git repository", label)
			return
		end
		cx2.git:open(repo, { how = "default" }):next(function(_gid: any, err2: any, cx3: any)
			if err2 ~= nil then
				cx3:toast("error", "Could not open GitGraph", tostring(err2))
			end
		end)
	end)
end

function M.start(kind: string?)
	if kind and kind ~= "" then
		panel_kind = kind
	end
	if loaded then return end
	loaded = true

	tern.on("pane_closed", function(ev: any, cx: any)
		load_kv(cx)
		local id = ev and ev.pane
		if type(id) ~= "number" then return end
		pending_panel[id] = nil
		last_cwd[id] = nil
		dismissed[id] = nil
		local as_panel = by_panel[id]
		if as_panel ~= nil then
			-- Projects closed (manually, via shortcut, or by lone-panel): close its paired GitGraph too.
			remove_pair(as_panel)
			save_kv(cx)
			if cx and find_pane(cx, as_panel.git) ~= nil then
				cx.layout:close(as_panel.git)
			end
			return
		end
		local as_git = by_git[id]
		if as_git ~= nil then
			-- User closed the paired GitGraph directly: don't auto-reopen it on later terminal cd/focus.
			dismissed[as_git.panel] = true
			remove_pair(as_git)
			save_kv(cx)
		end
	end)

	tern.on("tab_closed", function(ev: any, cx: any)
		load_kv(cx)
		local tab = ev and ev.tab
		if type(tab) ~= "number" then return end
		local gone: { DockEntry } = {}
		for _, entry in by_panel do
			if entry.tab == tab then table.insert(gone, entry) end
		end
		if #gone > 0 then
			for _, entry in gone do
				pending_panel[entry.panel] = nil
				last_cwd[entry.panel] = nil
				dismissed[entry.panel] = nil
				remove_pair(entry)
			end
			save_kv(cx)
		end
	end)

	tern.on("focus", function(_ev: any, cx: any)
		prune(cx)
	end)

	if tern.timer then
		tern.timer(0, function(cx: any)
			prune(cx)
		end)
	end
end

return M
