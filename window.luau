--!strict
-- tern-projects window half: commands, toggle logic, and guarded launch routes.
-- iOS has no tern.process; skip setup on that platform.
if tern.runtime.os == "ios" then
	return
end

local fmt = require("./lib/fmt")
local resume = require("./lib/resume")
require("./lib/workspace-agents").start()
local unpct = fmt.unpct
local pct = fmt.pct
require("./lib/workspace-agents").start()
local follow = require("./lib/follow-cwd")
local lone_panel = require("./lib/lone-panel")
local git_dock = require("./lib/git-dock")
local KIND = "tern-projects.panel"
local WIDTH = 56
-- The window's width in cells, from the last side panel's reported width: it turns WIDTH into the share a new
-- panel opens at, so the panel appears at its width instead of opening at half and then shrinking.
local WINDOW_COLS_KEY = "window-cols:v1"
-- The side of its neighbor the last panel closed by its shortcut occupied; a new panel opens there.
local SIDE_KEY = "panel-side:v1"

local LAUNCH_CLAIM_LIFETIME = 10 -- seconds; must match the panel's one-shot claim lifetime
-- Per-pane state for toggle tracking.
local last_mode: { [number]: string } = {}
local prev_focus: { [number]: number } = {}

git_dock.start(KIND)
follow.start(function(cx: any, panel: number, from: any, cwd: string, reason: string)
	local from_pane = if from then from.pane else nil
	if reason == "cwd" or reason == "focus" then
		git_dock.follow(cx, panel, cwd, from_pane)
	elseif reason == "command" or reason == "agent" or reason == "refresh" then
		git_dock.recheck(cx, panel, cwd, from_pane)
	end
end)

-- Look a pane up through the window's pane list: cx.session:pane(id) can return nil for a live pane.
local function find_pane(cx: SessionContext, id: number?): PaneInfo?
	if id == nil then return nil end
	for _, p in cx.session:panes() do
		if p.pane == id then return p end
	end
	return nil
end

-- Which side of its split sibling `pane` (or its stacked {pane, paired_git} column) sits on.
local function panel_side(cx: SessionContext, tab: number, pane: number, paired_git: number?): string?
	local layout = cx.session:layout(tab)
	local function find(node: any, split: string?, index: number): string?
		local is_stack = paired_git ~= nil
			and node.split == "down"
			and node[1] ~= nil and node[2] ~= nil
			and ((node[1].pane == pane and node[2].pane == paired_git) or (node[1].pane == paired_git and node[2].pane == pane))
		if node.pane == pane or is_stack then
			if split == "right" then return if index == 1 then "left" else "right" end
			if split == "down" then return if index == 1 then "up" else "down" end
			return nil
		end
		for i = 1, 2 do
			if node[i] then
				local side = find(node[i], node.split, i)
				if side then return side end
			end
		end
		return nil
	end
	return if layout then find(layout.root, nil, 0) else nil
end

-- The share of the tab's width `pane` gets through side-by-side splits; nil when it is not in `node`.
local function width_share(node: any, pane: number): number?
	if node.pane == pane then return 1 end
	for i = 1, 2 do
		local share = if node[i] then width_share(node[i], pane) else nil
		if share then
			if node.split ~= "right" then return share end
			local r = node.ratio or 0.5
			return share * (if i == 1 then r else 1 - r)
		end
	end
	return nil
end

local open_panel: (cx: SessionContext, target: PaneInfo?, mode: string, opts: { focus: boolean?, open_git: boolean?, git_cwd: string?, git_dismissed: boolean?, return_focus: number? }) -> ()

-- Toggle or open the projects panel in `mode` for the current tab.
local function toggle(cx: SessionContext, mode: string)
	local f = cx.session:focused()
	local fi = find_pane(cx, f)
	local tab = fi ~= nil and fi.tab or nil
	if tab == nil then
		return
	end

	-- Find an existing panel pane on this tab.
	local panel: number? = nil
	for _, p in cx.session:panes() do
		if p.block == KIND and p.tab == tab then
			panel = p.pane
			break
		end
	end

	if panel ~= nil then
		-- After a plugin reload the mode is unknown; the Projects shortcut on a focused panel still closes it,
		-- while Search and Settings still switch it.
		if f == panel and (last_mode[panel] or "projects") == mode then
			-- Same key again while panel is focused: close the stacked sidebar together, remembering its side.
			local side = panel_side(cx, tab, panel, git_dock.git_for(cx, panel))
			if side then pcall(tern.kv.set, SIDE_KEY, side) end
			git_dock.close_for_panel(cx, panel)
			cx.layout:close(panel)
			local pf = prev_focus[panel]
			if pf ~= nil then
				-- Try to refocus the previous pane.
				for _, p in cx.session:panes() do
					if p.pane == pf then
						cx.layout:focus(pf)
						break
					end
				end
			end
			return
		end
		-- Retarget the existing panel to the new mode/cwd.
		local new_cwd = (f ~= panel and fi ~= nil) and (fi.cwd or "") or ""
		cx.session:event(panel, {
			ev = "action",
			id = "main",
			act = "open=" .. mode .. ":" .. new_cwd,
			value = mode .. ":" .. new_cwd,
		})
		cx.layout:focus(panel)
		last_mode[panel] = mode
		if f ~= panel then
			prev_focus[panel] = f :: number
			follow.track(fi)
			if new_cwd ~= "" then
				git_dock.follow(cx, panel, new_cwd, f)
			end
		end
		return
	end

	open_panel(cx, fi, mode, { focus = true, open_git = true })
end

open_panel = function(cx: SessionContext, target: PaneInfo?, mode: string, opts: { focus: boolean?, open_git: boolean?, git_cwd: string?, git_dismissed: boolean?, return_focus: number? })
	if target == nil or target.tab == nil then return end
	local tab = target.tab
	local f = target.pane
	-- Create a new panel. A side panel opens straight at WIDTH columns as its share of the pane it splits; only
	-- the first panel in a window, or one after the window changed width, needs one correcting move.
	local new_cwd = target.cwd or ""
	local ok_side, saved_side = pcall(tern.kv.get, SIDE_KEY)
	local side: string = if ok_side and (saved_side == "right" or saved_side == "up" or saved_side == "down") then saved_side else "left"
	local layout = cx.session:layout(tab)
	local target_share = if layout then width_share(layout.root, f) else nil
	local ok_cols, window_cols = pcall(tern.kv.get, WINDOW_COLS_KEY)
	local ratio: number? = nil
	if (side == "left" or side == "right") and target_share and ok_cols and type(window_cols) == "number" then
		-- Never more than half: a narrow pane keeps its own half instead of being squeezed.
		ratio = math.clamp(WIDTH / (window_cols * target_share), 0.05, 0.5)
	end
	local new_pane = cx:new_block(KIND, { mode, new_cwd }, "beside", { target = f, dir = side :: any, ratio = ratio, focus = opts.focus })
	if new_pane == nil then
		-- Tern 0.9.5 cannot resolve some live pane ids passed back as a target; open beside the focused pane instead.
		new_pane = cx:new_block(KIND, { mode, new_cwd }, "split")
	end
	if new_pane == nil then
		if opts.focus ~= false then
			cx:toast("error", "Projects block unavailable", "tern plugin list")
		end
		return
	end
	last_mode[new_pane] = mode
	prev_focus[new_pane] = f
	follow.track(target)
	if opts.open_git ~= false then
		local git_cwd = if type(opts.git_cwd) == "string" and opts.git_cwd ~= "" then opts.git_cwd else new_cwd
		git_dock.auto_open(cx, new_pane, git_cwd, f, opts.return_focus)
	elseif opts.git_dismissed then
		git_dock.set_dismissed(new_pane, true)
	elseif new_cwd ~= "" then
		git_dock.seed_cwd(new_pane, new_cwd)
	end

	-- A new panel reports its first width once (blocks/panel.luau). It teaches the window's width to the next
	-- panel and corrects this one in a single move when its share was a guess.
	local path = tern.plugin.data .. "/panel-cols-" .. tostring(new_pane)
	local tries = 0
	local function settle(cx2: SessionContext)
		local ok, data = pcall(tern.fs.read, path)
		local c = if ok then tonumber(data) else nil
		if c == nil then
			tries += 1
			if tries < 40 then tern.timer(50, settle) end
			return
		end
		pcall(tern.fs.remove, path)
		-- Only a side panel is sized, from the edge that faces its neighbor. Read where it actually
		-- landed: the fallback above cannot choose a side.
		local placed = panel_side(cx2, tab, new_pane :: number, git_dock.git_for(cx2, new_pane))
		if placed ~= "left" and placed ~= "right" then return end
		local now = cx2.session:layout(tab)
		local share = if now then width_share(now.root, new_pane :: number) else nil
		if share and share > 0 then pcall(tern.kv.set, WINDOW_COLS_KEY, c / share) end
		local grow_room = ratio ~= nil and ratio < 0.5
		if c > WIDTH + 1 or (c < WIDTH - 1 and grow_room) then
			cx2.layout:resize(new_pane :: number, if placed == "left" then "right" else "left", WIDTH - c)
		end
	end
	tern.timer(50, settle)
end

lone_panel.start({
	is_companion = git_dock.is_paired,
	on_park_close = function(cx: SessionContext, panel: number, _parked_pane: number, tab: number)
		local git_id = git_dock.git_for(cx, panel)
		local side = panel_side(cx, tab, panel, git_id)
		if side then pcall(tern.kv.set, SIDE_KEY, side) end
		local saved = {
			mode = last_mode[panel] or "projects",
			had_git = git_id ~= nil,
			git_root = git_dock.root_for(cx, panel),
			git_dismissed = git_dock.is_dismissed(panel),
		}
		git_dock.close_for_panel(cx, panel)
		return saved
	end,
	on_unpark_restore = function(cx: SessionContext, pane_info: PaneInfo, saved: any)
		if type(saved) ~= "table" then return end
		local mode = if type(saved.mode) == "string" and saved.mode ~= "" then saved.mode else "projects"
		open_panel(cx, pane_info, mode, {
			focus = false,
			open_git = saved.had_git == true,
			git_cwd = saved.git_root,
			git_dismissed = saved.git_dismissed == true,
			return_focus = pane_info.pane,
		})
	end,
})

-- User overrides take precedence over plugin defaults. Migrate only exact old actions.
local function migrate_keybinds(cx: SessionContext)
	local replacements = {
		["plugin.tern-sessions.sessions"] = "plugin.tern-projects.projects",
		["plugin.tern-sessions.search"] = "plugin.tern-projects.search",
	}
	for chord, value in cx.settings:keybinds() do
		if type(value) == "string" then
			local replacement = replacements[value]
			if replacement ~= nil then cx.settings:bind(chord, replacement) end
		else
			local changed = false
			local actions: { string } = {}
			for _, action in value do
				local replacement = replacements[action]
				table.insert(actions, replacement or action)
				if replacement ~= nil then changed = true end
			end
			if changed then cx.settings:bind(chord, actions) end
		end
	end
end

-- The installer reloads the plugin and can close its panel. Deliver from the
-- window instead, acknowledging separately so updater preferences stay host-owned.
local function update_toast(cx: SessionContext, remaining: number)
	local ok, record = pcall(tern.kv.get, "plugin-updates:v1")
	if not ok or type(record) ~= "table" then return end
	if record.pending then
		if remaining > 0 then
			tern.timer(2000, function(next_cx: SessionContext)
				update_toast(next_cx, remaining - 1)
			end)
		end
		return
	end
	if record.failure then return end
	local version = record.completed_version
	if type(version) ~= "string" then return end
	local read, acknowledged = pcall(tern.kv.get, "plugin-update-toast:v1")
	if not read or acknowledged == version then return end
	-- Record delivery before showing to avoid replay on subsequent reloads.
	local saved, err = pcall(tern.kv.set, "plugin-update-toast:v1", version)
	if not saved then
		tern.log.error("Cannot acknowledge plugin update toast: " .. tostring(err))
		return
	end
	cx:toast("success", "Updated!", "Projects " .. version)
end

tern.on("window_start", function(cx: SessionContext)
	migrate_keybinds(cx)
end)

-- Module load also runs on plugin reload; window_start may already have fired.
-- Poll only while an installation is pending, for at most 130 seconds.
tern.timer(500, function(cx: SessionContext)
	update_toast(cx, 65)
end)

tern.command({
	id = "projects",
	title = "Projects",
	icon = "folder",
	keys = { if tern.runtime.os == "macos" then "cmd+alt+s" else "ctrl+alt+s" },
	run = function(cx)
		migrate_keybinds(cx)
		toggle(cx, "projects")
	end,
})

tern.command({
	id = "search",
	title = "Projects: Search",
	icon = "search",
	keys = { if tern.runtime.os == "macos" then "ctrl+alt+cmd+s" else "ctrl+alt+shift+s" },
	run = function(cx)
		migrate_keybinds(cx)
		toggle(cx, "search")
	end,
})

tern.command({
	id = "settings",
	title = "Projects: Settings",
	icon = "settings",
	run = function(cx) toggle(cx, "settings") end,
})

tern.command({
	id = "git",
	title = "Projects: Git",
	icon = "branch",
	run = function(cx)
		local f = cx.session:focused()
		local fi = find_pane(cx, f)
		local tab = fi ~= nil and fi.tab or nil
		if tab == nil then return end
		local panel: number? = nil
		for _, p in cx.session:panes() do
			if p.block == KIND and p.tab == tab then
				panel = p.pane
				break
			end
		end
		if panel ~= nil and f == panel then
			cx.session:event(panel, { ev = "action", id = "main", act = "open-git" })
			return
		end
		local cwd = if fi ~= nil and type(fi.cwd) == "string" then fi.cwd else ""
		git_dock.toggle(cx, panel, cwd, if panel ~= nil then follow.followed(cx, panel) else f)
	end,
})

-- Clean up tracking state when a pane closes.
tern.on("pane_closed", function(ev: any, _cx: any)
	last_mode[ev.pane] = nil
	prev_focus[ev.pane] = nil
	-- A panel closed before its first width was read leaves the report behind.
	pcall(tern.fs.remove, tern.plugin.data .. "/panel-cols-" .. tostring(ev.pane))
end)

local function publish_shortcuts(cx: SessionContext, pane: number)
	local ok, keymap = pcall(function() return cx.actions:keys() end)
	local bindings: {[string]: {string}} = {projects = {}, git = {}, search = {}, settings = {}}
	if ok then
		for chord, actions in keymap do
			for _, id in actions do
				local name = string.match(id, "^plugin%.tern%-projects%.([a-z]+)$")
				if name and bindings[name] then table.insert(bindings[name], chord) end
			end
		end
		for _, chords in bindings do table.sort(chords) end
	end
	cx.session:event(pane, {
		ev = "action", id = "main", act = "shortcut-state",
		value = tern.json.encode(if ok then {bindings = bindings} else {error = tostring(keymap)}),
	})
end

-- Host-generated commands must execute only on the originating local window.
tern.route.link(function(link: any, cx: SessionContext)
	local route, q = string.match(link.url, "^tern%-projects://([a-z]+)%?(.*)$")
	if route ~= "resume" and route ~= "launch" and route ~= "shortcuts" and route ~= "keyboard" and route ~= "keyconfig" and route ~= "paste" and route ~= "git" then return nil end
	if link.pane == nil then return { handled = true } end
	local origin = find_pane(cx, link.pane)
	if route == "shortcuts" or route == "keyboard" or route == "keyconfig" or route == "paste" or route == "git" then
		if origin == nil or origin.block ~= KIND or cx.session:focused() ~= link.pane then
			return { handled = true }
		end
		if route == "git" then
			local cwd = unpct(string.match(q, "cwd=([^&]*)") or "")
			if string.find(cwd, "[%z\r\n]") then cwd = "" end
			git_dock.toggle(cx, link.pane, cwd, follow.followed(cx, link.pane))
		elseif route == "shortcuts" then
			publish_shortcuts(cx, link.pane)
		elseif route == "keyconfig" then
			cx:command("open_config")
		elseif route == "paste" then
			-- Tern pastes into the focused panel as a `paste` key, which its text field takes.
			cx:action("paste")
		else
			cx:command("preferences")
			cx:toast("info", "Customize Projects shortcuts", "Choose Keyboard and search for Projects.")
		end
		return { handled = true }
	end
	local key = ""
	local pending: any = nil
	if route == "launch" then
		local nonce = unpct(string.match(q, "n=([^&]*)") or "")
		if nonce == "" then return { handled = true } end
		key = "launch:" .. nonce
		local ok, claim = pcall(tern.kv.get, key)
		if not ok or type(claim) ~= "table" then return { handled = true } end
		pending = claim
	end
	-- A claim never substitutes for a live Projects panel in this window. In particular,
	-- a link credited to a newly focused pane cannot authorize a different pane's launch.
	if origin == nil or origin.block ~= KIND or (pending and pending.pane ~= link.pane) then
		if pending then cx:toast("error", "Chat not started", "Focus the Projects panel and try again.") end
		return { handled = true }
	end
	if cx.session:focused() ~= link.pane then
		if pending then cx:toast("error", "Chat not started", "Focus the Projects panel and try again.") end
		return { handled = true }
	end
	if cx.hosts:current().kind ~= "local" then
		cx:toast("error", "Cannot launch a local chat on a remote host", "Switch to the local host first.")
		return { handled = true }
	end
	local cwd = unpct(string.match(q, "cwd=([^&]*)") or "")
	local cmd = unpct(string.match(q, "cmd=([^&]*)") or "")
	if cmd == "" or cwd == "" or string.find(cwd, "[%z\r\n]") or string.find(cmd, "[%z\r\n]") then
		cx:toast("error", "Invalid chat launch", "The working directory or command is missing or invalid.")
		return { handled = true }
	end
	if pending then
		local created = pending.created
		local age = if type(created) == "number" then os.time() - created else LAUNCH_CLAIM_LIFETIME
		if age < 0 or age >= LAUNCH_CLAIM_LIFETIME or pending.cwd ~= cwd or pending.command ~= cmd then
			return { handled = true }
		end
		-- Only the matching, authorized window consumes this nonce. Reject replay even
		-- when tab creation fails, and fail closed if removing the claim fails.
		local consumed = pcall(tern.kv.set, key, nil)
		if not consumed then
			cx:toast("error", "Chat not started", "Cannot consume the chat launch authorization. Try again.")
			return { handled = true }
		end
	end
	if route == "resume" then
		cmd = resume.command(cmd, cx.settings:get("agents"))
	end
	-- As in lib/chat-launch: right of the shell the panel follows, else right of the panel.
	local ok, pane = pcall(function()
		return cx.layout:split(follow.followed(cx, link.pane) or link.pane, "right", { cwd = cwd, command = cmd })
	end)
	if not ok or pane == nil then
		cx:toast("error", "Could not open chat", if ok then "Tern did not open the chat." else tostring(pane))
	end
	return { handled = true }
end)

-- Suppress unused warning for pct (used by blocks/panel.luau via lib/fmt.luau).
local _ = pct
