--!strict
-- Host-only management facade and tab view. All OVNFS/Git argv live in the Rust adapter.
local cli = require("./cli")
local fmt = require("./fmt")
local i18n = require("./i18n")
local tf = require("./textfield")
local input = require("./input")
local c = require("./ui")
local ui = tern.ui
local M = {}
local AVAILABILITY_KEY = "workspace-availability:v1"
local FOLDS_KEY = "workspace-folds:v1"
local function is_open(w: any, key: string): boolean
	local choice = w.folds[key]
	if type(choice) == "boolean" then return choice end
	return string.sub(key, 1, 7) ~= "source:"
end
local function set_open(w: any, key: string, open: boolean)
	local ok, stored = pcall(tern.kv.get, FOLDS_KEY)
	local folds = if ok and type(stored) == "table" then stored else w.folds
	folds[key] = open
	w.folds = folds
	if ok then pcall(tern.kv.set, FOLDS_KEY, folds) end
end
local function touched_ms(checkout: any): number
	local y, mo, d, h, mi, sec, fraction = string.match(checkout.touched or "", "^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)%.?(%d*)Z$")
	if not y then return 0 end
	local year, month = tonumber(y) :: number, tonumber(mo) :: number
	if month <= 2 then year -= 1 end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * (if month > 2 then month - 3 else month + 9) + 2) // 5 + (tonumber(d) :: number) - 1
	local days = era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
	return ((days * 24 + (tonumber(h) :: number)) * 60 + (tonumber(mi) :: number)) * 60000 + (tonumber(sec) :: number) * 1000 + (tonumber("0." .. fraction) or 0) * 1000
end
local function search_environment(): string
	local values = {}
	for _, key in {"PATH", "PATHEXT", "HOME", "USERPROFILE", "LOCALAPPDATA"} do
		table.insert(values, tern.getenv(key) or "")
	end
	return table.concat(values, "\n")
end
local running = 0
local queue: {any} = {}
local pump: () -> ()
pump = function()
	while running < 3 and #queue > 0 do
		local job = table.remove(queue, 1)
		if job.current() then
			running += 1
			local function finish(data: any, err: string?)
				running -= 1
				if job.current() then job.cb(data, err) end
				pump()
			end
			local function start(err: string?)
				if err then finish(nil, err) else cli.request({op = "workspaces", request = job.payload}, finish) end
			end
			if job.prepare then job.prepare(start) else start(nil) end
		end
	end
end
local function request(payload: any, cb: (any, string?) -> (), current: () -> boolean, prepare: any?)
	table.insert(queue, {payload = payload, cb = cb, current = current, prepare = prepare})
	pump()
end
local function act(verb: string, key: string?): string return "ws=" .. verb .. ":" .. fmt.pct(key or "") end
local function under(path: string, root: string): boolean
	if tern.runtime.os == "windows" then path = path:gsub("\\", "/"); root = root:gsub("\\", "/") end
	return path == root or string.sub(path, 1, #root + 1) == root .. "/"
end
local function target(w: any, key: string): any
	for _, checkout in w.checkouts do if checkout.name == key then return checkout end end
	return nil
end
local function agent_inside(agent: any, location: any, checkout: any): boolean
	if type(location) == "string" then return type(checkout.location) == "string" and under(location, checkout.location) end
	local cwd = agent.cwd
	return type(cwd) == "string" and ((type(checkout.path) == "string" and under(cwd, checkout.path)) or (type(checkout.location) == "string" and under(cwd, checkout.location)))
end
local function grouped_agents(w: any): any
	local out = {}
	for _, agent in w.agents do
		local best, length = nil, -1
		local location = w.locations[agent.cwd or ""]
		for _, checkout in w.checkouts do
			local size = #(if type(checkout.location) == "string" then checkout.location else checkout.path)
			if agent_inside(agent, location, checkout) and size > length then best = checkout; length = size end
		end
		if best then
			out[best.name] = out[best.name] or {}
			table.insert(out[best.name], agent)
		end
	end
	return out
end
local function blocked(w: any, checkout: any, removing: boolean): string?
	for _, agent in grouped_agents(w)[checkout.name] or {} do
		if (removing and agent.live) or agent.state == "working" or agent.state == "waiting_input" then
			return if removing then i18n.t("workspaces.blocked_remove", "An agent is still live here. Close its tab before removing this workspace.") else i18n.t("workspaces.blocked_apply", "An agent is working or waiting for you here. Finish or stop it before applying.")
		end
	end
	return nil
end
local function payload(checkout: any, verb: string): any return {action = verb, name = checkout.name, identity = checkout.identity} end
local function note_paths(title: string, paths: {any}): {any}
	local kids: {any} = {c.label(title, tostring(#paths))}
	if #paths == 0 then table.insert(kids, c.note(i18n.t("common.none", "None"))) end
	for i, item in paths do
		local text = if type(item) == "string" then item else tostring(item.path) .. (if item.reason then " · " .. item.reason else "")
		table.insert(kids, ui.node("text", {key = title .. ":" .. tostring(i), text = text, lines = 2, role = "tern-projects.workspace-path"}))
	end
	return kids
end
local function append(out: {any}, nodes: {any}) for _, node in nodes do table.insert(out, node) end end
local function counts(w: any, checkout: any): (any, number, number, number, boolean)
	local cached = w.cache[checkout.name]
	local info = cached and cached.info
	if not info then return nil, 0, 0, 0, cached ~= nil and cached.error ~= nil end
	local git = if type(info.commits) == "table" then info.commits else nil
	local total = if git and type(git.count) == "number" then git.count else 0
	local head = if git and type(git.head_count) == "number" then git.head_count else total
	local failed = cached.error ~= nil or type(info.error) == "string" or type(info.changes) ~= "table"
		or type(info.token) ~= "string" or info.token == "" or (checkout.git == true and not git)
		or (git ~= nil and type(git.count) ~= "number")
	return info, if type(info.changes) == "table" then #info.changes else 0, head, total, failed
end
local function other_refs_warning(commits: any): any?
	if type(commits) ~= "table" or type(commits.head) ~= "string" or type(commits.head_count) ~= "number" then return nil end
	local extra = commits.count - commits.head_count
	if extra <= 0 then return nil end
	return c.note(i18n.plural("workspaces.other_refs_warning", extra,
		"{count} commit is only on other branches or refs. Saving HEAD won’t preserve it. Bring it back to the source before removing this workspace.",
		"{count} commits are only on other branches or refs. Saving HEAD won’t preserve them. Bring them back to the source before removing this workspace."), "warning")
end
local function result_body(data: any): {any}
	local merged, conflicts, untouched = {}, {}, {}
	for _, item in data.applied or {} do table.insert(merged, item.path) end
	for _, path in data.merged or {} do table.insert(merged, i18n.t("workspaces.three_way_merge", "{path} · three-way merge", { path = path })) end
	for _, item in data.conflicts or {} do table.insert(if item.markers then conflicts else untouched, item) end
	local body = {c.note(i18n.t("workspaces.target", "Target: {source}", { source = tostring(data.source or "") })), c.note(i18n.t("workspaces.result_note", "Source-only edits are retained. Conflicts with markers need resolving in the target folder."))}
	append(body, note_paths(i18n.t("workspaces.applied_merged", "Applied + merged"), merged))
	append(body, note_paths(i18n.t("workspaces.conflict_markers", "Conflict markers"), conflicts))
	append(body, note_paths(i18n.t("workspaces.left_untouched", "Left untouched"), untouched))
	return body
end
local function info_body(info: any): {any}
	local body = {}
	append(body, note_paths(i18n.t("workspaces.source_changes", "Source changes"), info.changes or {}))
	if info.commits and type(info.commits) == "table" then
		append(body, note_paths(i18n.plural("workspaces.commits_not_back", info.commits.count, "{count} commit not brought back", "{count} commits not brought back"), info.commits.titles or {}))
		if info.commits.count > 25 then table.insert(body, c.note(i18n.t("workspaces.newest_25_commits", "Showing the newest 25 commit titles."))) end
		if info.commits.count > 0 and type(info.commits.head) ~= "string" then
			local refs = info.commits.refs or {}
			table.insert(body, c.note(i18n.t("workspaces.unborn_head_warning", "These commits are on retained branches or refs{refs}, not the checked-out branch, which has no commits yet. Switch this workspace to a branch containing these commits (or create a branch at a retained ref), then use Save branch. Save branch, then remove cannot save an unborn HEAD.", { refs = if #refs > 0 then ": " .. table.concat(refs, ", ") else "" }), "warning"))
		end
	end
	local warning = other_refs_warning(info.commits)
	if warning then table.insert(body, warning) end
	if type(info.error) == "string" then table.insert(body, c.banner("git-error", "error", "warn", info.error)) end
	return body
end
local function dialog(w: any, kind: string, title: string, body: {any}, buttons: {any}, extra: any?): any
	local d = extra or {}
	d.kind = kind; d.title = title; d.body = body; d.buttons = buttons; d.focus = 1
	w.dialog = d
	return d
end
local function close(w: any)
	local cancel = w.authorization
	w.dialog = nil; w.nonce = nil; w.authorization = nil; w.flow += 1
	if cancel then cancel(nil, i18n.t("workspaces.auth_cancelled", "Workspace authorization cancelled; retry from Workspaces.")) end
end
local function failure(s: any, err: string)
	local w = s.workspaces
	if w.dialog and w.dialog.kind == "menu" then close(w) end
	w.error = fmt.error(err)
	if w.dialog then w.dialog.error = w.error end
	s.cx:toast("error", i18n.t("workspaces.op_blocked", "Workspace operation blocked"), w.error)
	s.cx:render()
end
function M.init(s: any, live: (any) -> boolean, launch: (any, string, boolean?) -> (), add_project: (any, string) -> (), on_missing: (any) -> ())
	local ok, cached = pcall(tern.kv.get, AVAILABILITY_KEY)
	local available = false
	if ok and type(cached) == "table" and cached.available == true and cached.environment == search_environment() and type(cached.path) == "string" then
		local exists, present = pcall(tern.fs.exists, cached.path)
		available = exists and present == true
	end
	s.workspaces = {available = available, on_missing = on_missing, detection = 0, state = "loading", membership = "loading", library_seq = 0, projects = {}, roots = {}, checkouts = {}, cache = {}, agents = {}, locations = {}, order = {}, rows = {}, seq = 0, flow = 0, live = live, launch = launch, add_project = add_project, active = false, busy = false}
	s.workspaces.cached_available = ok and type(cached) == "table" and cached.available == true
	local folds_ok, folds = pcall(tern.kv.get, FOLDS_KEY)
	s.workspaces.folds = if folds_ok and type(folds) == "table" then folds else {}
	s.workspaces.groups = {}
end
local function alive(s: any): boolean return s.workspaces.live(s) end
local function availability(s: any, available: boolean, path: string?)
	local w = s.workspaces
	local was_available = w.available or w.cached_available
	w.cached_available = nil
	w.available = available
	-- This is a host capability cache, not pane view state or an OVNFS checkout list.
	pcall(tern.kv.set, AVAILABILITY_KEY, {available = available, path = path, environment = search_environment()})
	if not available then
		if w.active then M.leave(s) end
		if was_available then s.cx:open("tern-projects://workspace?disable=1") end
		if s.mode == "workspaces" then w.on_missing(s) end
	end
end
function M.detect(s: any, done: ((boolean) -> ())?)
	local w = s.workspaces
	w.detection += 1
	local detection = w.detection
	local current = function() return alive(s) and w.detection == detection end
	cli.request({op = "workspaces", request = {action = "detect"}}, function(data, err)
		if not current() or err or not data then return end
		availability(s, data.available == true, data.path)
		if done then done(w.available) end
		s.cx:render()
	end, current)
end
local function agent_request(s: any)
	if alive(s) then s.cx:open("tern-projects://workspace?nonce=" .. fmt.pct(s.workspaces.nonce or "")) end
end
local function details(s: any, checkout: any, cb: (any) -> (), verb: string?)
	local w, flow = s.workspaces, s.workspaces.flow
	request(payload(checkout, verb or "details"), function(data, err)
		if err then failure(s, err) else cb(data); s.cx:render() end
	end, function() return alive(s) and w.active and w.flow == flow end)
end
local function load_roots(s: any, folders: {string}, initial: boolean)
	local w = s.workspaces
	local seq, library_seq = w.seq, w.library_seq
	w.root_polling = true
	request({action = "roots", paths = (tern.json :: any).array(folders)}, function(roots, err)
		w.root_polling = false
		if initial then
			w.membership, w.membership_error = if err then "error" else "ready", err
			if not err then w.roots = roots end
		else
			for _, folder in folders do w.roots[folder] = if err then {error = err} else roots[folder] end
		end
		s.cx:render()
	end, function() return alive(s) and w.active and w.seq == seq and w.library_seq == library_seq end)
end
local function load_library(s: any)
	local w = s.workspaces
	w.library_seq += 1; w.membership = "loading"; w.membership_error = nil; w.root_polling = false
	local seq, library_seq = w.seq, w.library_seq
	cli.request({op = "snapshot", view = "mine", per = 0, recent = 0}, function(data: any, err: string?)
		if not alive(s) or not w.active or w.seq ~= seq or w.library_seq ~= library_seq then return end
		if err then w.membership = "error"; w.membership_error = err; s.cx:render(); return end
		s.settings = data.settings or s.settings
		w.projects = data.projects or {}
		local folders = {}
		for _, project in w.projects do for _, folder in project.folders or {} do table.insert(folders, folder) end end
		load_roots(s, folders, true)
		s.cx:render()
	end)
end
function M.refresh(s: any)
	local w = s.workspaces
	if not alive(s) or not w.available or not w.active or w.polling then return end
	if not w.visible then return end
	agent_request(s)
	if w.membership == "ready" and not w.root_polling then
		local retry = {}
		for _, project in w.projects do for _, folder in project.folders or {} do
			if w.roots[folder] and w.roots[folder].error then table.insert(retry, folder) end
		end end
		if #retry > 0 then load_roots(s, retry, false) end
	end
	w.polling = true
	local seq = w.seq
	local current = function() return alive(s) and w.active and w.seq == seq end
	request({action = "poll"}, function(data, err)
		w.polling = false
		if err then w.state = "error"; w.status_error = err; s.cx:render(); return end
		w.state, w.status_error, w.external_busy = data.state, data.error, data.busy
		if data.state == "missing" then availability(s, false, nil); s.cx:render(); return end
		local old_pid = w.pid
		w.pid = data.pid
		w.checkouts = if data.state == "running" then data.checkouts or {} else {}
		for _, checkout in w.checkouts do
			local key = checkout.identity .. ":" .. checkout.touched .. ":" .. tostring(w.pid)
			local cached = w.cache[checkout.name]
			if not cached or cached.key ~= key or old_pid ~= w.pid then
				w.cache[checkout.name] = {key = key, loading = true}
				request(payload(checkout, "details"), function(info, detail_error)
					if w.cache[checkout.name] and w.cache[checkout.name].key == key then
						w.cache[checkout.name] = {key = key, info = info, error = detail_error}
						s.cx:render()
					end
				end, current)
			end
		end
		s.cx:render()
	end, current)
end
function M.enter(s: any)
	local w = s.workspaces
	if not w.available or w.active then return end
	w.active = true; w.seq += 1; w.polling = false
	w.visible = nil; w.agents_unknown = nil; w.agents_ready = false
	local seq = w.seq
	load_library(s)
	agent_request(s) -- One visibility handshake, not a periodic request while hidden.
	tern.timer(3000, function()
		if not alive(s) or not w.active or w.seq ~= seq or w.visible ~= nil then return end
		-- Non-local hosts cannot supply window agents. Listing is still useful;
		-- mutations continue to require a fresh, successful native authorization.
		w.visible = true; w.agents_unknown = true; w.agents = {}; w.locations = {}
		M.refresh(s)
	end)
	M.refresh(s)
	local function tick()
		tern.timer(2000, function()
			if not alive(s) or not w.active or w.seq ~= seq then return end
			M.refresh(s); tick()
		end)
	end
	tick()
end
function M.leave(s: any)
	local w = s.workspaces
	w.active = false; w.seq += 1; w.polling = false; close(w)
	-- Cancelled callbacks cannot leave a permanent "loading" entry behind.
	for name, cached in w.cache do if cached.loading then w.cache[name] = nil end end
end
function M.library_changed(s: any)
	local w = s.workspaces
	if not w.active then M.enter(s); return end
	-- Library reloads (including the panel's timer) are not view-leave transitions.
	load_library(s)
	M.refresh(s)
end
local function authorize(s: any, req: any, checkout: any, done: (string?) -> ())
	local w = s.workspaces
	if not alive(s) then done(i18n.t("workspaces.panel_closed_before_auth", "Projects panel closed before workspace authorization")); return end
	local flow = w.flow
	local function snapshot(cb: (any, string?) -> ())
		w.snapshot_seq = (w.snapshot_seq or 0) + 1
		w.nonce = tostring(tern.now()) .. ":" .. tostring(s.cx.pane) .. ":" .. tostring(w.snapshot_seq)
		local nonce = w.nonce
		w.authorization = function(agents: any, err: string?)
			w.authorization = nil; w.nonce = nil
			cb(agents, err)
		end
		agent_request(s)
		tern.timer(2000, function()
			if w.nonce == nonce and w.authorization then w.authorization(nil, i18n.t("workspaces.cannot_read_agents", "Cannot read live Tern agents. Focus this local Projects panel and retry.")) end
		end)
	end
	local function bind(agents: any): any
		local rows = (tern.json :: any).array({})
		for _, agent in agents do table.insert(rows, {cwd = agent.cwd, state = agent.state, live = agent.live}) end
		return rows
	end
	snapshot(function(agents, err)
		if err then done(err); return end
		local auth = payload(checkout, "authorize")
		auth.removing = req.action == "remove" or req.action == "save-before-remove"
		auth.agents = bind(agents)
		-- Resolve paths and re-list OVNFS before the final native snapshot, not after it.
		cli.request({op = "workspaces", request = auth}, function(prepared: any, auth_error: string?)
			if auth_error then done(auth_error); return end
			if not alive(s) or not w.active or w.flow ~= flow then done(i18n.t("workspaces.panel_left_before_auth", "Projects panel left or cancelled before workspace authorization")); return end
			snapshot(function(fresh, snapshot_error)
				if snapshot_error then done(snapshot_error); return end
				local locations = prepared.agent_locations
				for _, agent in fresh do
					local location = locations[agent.cwd or ""]
					local inside = agent_inside(agent, location, prepared)
					if inside and ((auth.removing and agent.live) or agent.state == "working" or agent.state == "waiting_input") then
						done(if auth.removing then i18n.t("workspaces.blocked_remove", "An agent is still live here. Close its tab before removing this workspace.") else i18n.t("workspaces.blocked_apply", "An agent is working or waiting for you here. Finish or stop it before applying.")); return
					end
					-- A new cwd could be a symlink into this checkout. Never resolve it
					-- slowly after this final snapshot or assume it is unrelated.
					if type(agent.cwd) == "string" and locations[agent.cwd] == nil then done(i18n.t("workspaces.agent_locations_changed", "Agent locations changed during authorization; review and retry.")); return end
				end
				req.agents = bind(fresh)
				done(nil) -- Synchronously sends the mutation in the already reserved slot.
			end)
		end)
	end)
end
local function operate(s: any, req: any, checkout: any?, cb: (any) -> ())
	local w = s.workspaces
	if w.busy or w.external_busy then failure(s, i18n.t("workspaces.op_still_running", "A workspace operation is still running. Refresh before trying again.")); return end
	w.busy = true; w.error = nil
	local enqueue: (any) -> ()
	enqueue = function(stage: any)
		-- Mutations outlive their view. Keep their callback even when the dialog/tab closes.
		request(stage, function(data, err)
			if not err and stage.action == "save-before-remove" then
				local removal = payload(checkout, "remove")
				removal.expected = data.token
				enqueue(removal) -- A separate queue admission and fresh agent/listing authorization.
				return
			end
			w.busy = false; w.cache = {}
			if not alive(s) then return end
			if err then failure(s, err) else w.error = nil; cb(data) end
			M.refresh(s); s.cx:render()
		end, function() return true end, if checkout then function(done) authorize(s, stage, checkout, done) end else nil)
	end
	enqueue(req)
end
local function buttons(): {any} return {{id = "cancel", label = i18n.t("common.cancel", "Cancel")}} end
local function menu_choices(checkout: any): {any}
	local choices = {}
	for _, item in {{"open", i18n.t("workspaces.menu_new_chat", "New chat"), "play"}, {"changes", i18n.t("workspaces.menu_changes", "Show source changes / commits"), "search"}, {"fork", i18n.t("workspaces.menu_fork", "Fork workspace"), "branch"}, {"preview", i18n.t("workspaces.menu_preview", "Preview apply to source"), "arrow-up"}, {"branch", i18n.t("workspaces.menu_branch", "Save commits as branch"), "branch"}, {"remove", i18n.t("workspaces.menu_remove", "Remove workspace"), "trash"}} do
		if item[1] ~= "branch" or checkout.git then table.insert(choices, {id = item[1], label = item[2], icon = item[3]}) end
	end
	return choices
end
local function form_spec(kind: string, checkout: any?, source: string?, project_folder: string?): (string, {any}, {any})
	local titles = {new = i18n.t("workspaces.form_new_title", "New workspace"), fork = i18n.t("workspaces.form_fork_title", "Fork workspace"), branch = i18n.t("workspaces.form_branch_title", "Save commits as a new branch"), ["save-remove"] = i18n.t("workspaces.form_save_remove_title", "Save commits as branch, then remove")}
	local body: {any} = {}
	if project_folder then table.insert(body, c.note(i18n.t("workspaces.project_folder", "Project folder: {folder}", { folder = project_folder }))) end
	table.insert(body, c.note(if source then i18n.t("workspaces.form_source_target", "Capture / apply target: {source}", { source = source }) else i18n.t("workspaces.form_workspace", "Workspace: {name}", { name = checkout.name })))
	if kind == "branch" or kind == "save-remove" then table.insert(body, c.note(i18n.t("workspaces.branch_note", "Commits only; working-tree source changes are not applied. Choose a branch that does not exist in the source repository.")))
	else table.insert(body, c.note(i18n.t("workspaces.name_note", "1–64 lowercase letters, numbers, dots, underscores or hyphens; begin with a letter or number. Names are unique across OVNFS."))) end
	local btns = {{id = "cancel", label = i18n.t("common.cancel", "Cancel")}, {id = "submit", label = if kind == "save-remove" then i18n.t("workspaces.save_branch_remove_btn", "Save branch & remove") else i18n.t("workspaces.create_btn", "Create"), variant = if kind == "save-remove" then "danger" else "primary"}}
	return titles[kind], body, btns
end
local function apply_spec(checkout: any, data: any): (string, {any}, {any})
	local body = result_body(data)
	table.insert(body, c.note(i18n.t("workspaces.preview_note", "This preview does not write files. Applying writes clean changes and conflict markers into the target folder.")))
	if data.details.commits and type(data.details.commits) == "table" and data.details.commits.count > 0 then table.insert(body, c.note(i18n.plural("workspaces.preview_commits_warning", data.details.commits.count, "{count} commit is not carried by Apply. Save it as a new branch separately.", "{count} commits are not carried by Apply. Save them as a new branch separately."), "warning")) end
	local warning = other_refs_warning(data.details.commits)
	if warning then table.insert(body, warning) end
	if type(data.error) == "string" then table.insert(body, c.banner("git-error", "error", "warn", data.error)) end
	return i18n.t("workspaces.preview_title", "Preview apply: {name}", { name = checkout.name }), body, {{id = "cancel", label = i18n.t("common.cancel", "Cancel")}, {id = "apply", label = i18n.t("workspaces.apply_to_source", "Apply to source"), variant = "primary", disabled = type(data.error) == "string"}}
end
local function remove_spec(checkout: any, data: any): (string, {any}, {any})
	local body = {c.note(i18n.t("workspaces.remove_note", "Remove {path}? The source folder is not deleted.", { path = checkout.path })), c.note(i18n.t("workspaces.remove_warning", "Ignored files, caches (including node_modules), and files over 100 MB are NOT counted in source changes. They are deleted too. Unreturned commits are lost unless saved as a branch."), "warning")}
	append(body, info_body(data))
	local choices = {{id = "cancel", label = i18n.t("common.cancel", "Cancel")}}
	if data.commits and type(data.commits) == "table" and data.commits.count > 0 then table.insert(choices, {id = "save-remove", label = i18n.t("workspaces.save_branch_then_remove", "Save branch, then remove"), variant = "primary"}) end
	table.insert(choices, {id = "remove", label = i18n.t("common.remove", "Remove"), variant = "danger", disabled = type(data.error) == "string"})
	return i18n.t("workspaces.remove_title", "Remove workspace: {name}", { name = checkout.name }), body, choices
end
local function cleanup_spec(label: string, items: {any}): (string, {any}, {any})
	local names = {}
	for _, it in items do table.insert(names, it.checkout.name) end
	local body = {c.note(i18n.t("workspaces.cleanup_note", "Remove these workspaces from {group}? Each has no source changes, no commits to save and no live agent. Source folders are not deleted.", {group = label}))}
	append(body, note_paths(i18n.t("workspaces.cleanup_workspaces", "Workspaces"), names))
	table.insert(body, c.note(i18n.t("workspaces.cleanup_warning", "Ignored files, caches (including node_modules), and files over 100 MB are NOT counted in source changes. They are deleted too."), "warning"))
	local choices = buttons()
	table.insert(choices, {id = "cleanup", label = i18n.t("workspaces.cleanup_remove", "Remove {count}", {count = #items}), variant = "danger"})
	return i18n.t("workspaces.cleanup_title", "Clean up {group}", {group = label}), body, choices
end
local function cleanup_result(removed: {string}, skipped: {any}): (string, {any}, {any})
	local body = {}
	append(body, note_paths(i18n.t("workspaces.cleanup_removed", "Removed"), removed))
	append(body, note_paths(i18n.t("workspaces.cleanup_skipped", "Skipped"), skipped))
	return i18n.t("workspaces.cleanup_result", "Clean up result"), body, {{id = "cancel", label = i18n.t("common.close", "Close")}}
end
local function run_cleanup(s: any, confirm: any)
	local w = s.workspaces
	if w.busy or w.external_busy then failure(s, i18n.t("workspaces.op_still_running", "A workspace operation is still running. Refresh before trying again.")); return end
	w.busy = true; w.error = nil
	local seq, flow, items = w.seq, w.flow, confirm.items
	local removed, skipped, index = {}, {}, 0
	local function current(): boolean
		return alive(s) and w.active and w.visible and w.seq == seq and w.flow == flow and w.dialog == confirm
	end
	local function step()
		index += 1
		local it = items[index]
		if it and not current() then
			for i = index, #items do
				table.insert(skipped, {path = items[i].checkout.name, reason = i18n.t("workspaces.cleanup_stopped", "Clean up stopped")})
			end
			it = nil
		end
		if not it then
			w.busy = false; w.cache = {}
			if not alive(s) then return end
			if #skipped == 0 then
				if w.dialog == confirm then close(w) end
				s.cx:toast("success", i18n.plural("workspaces.cleanup_success", #removed, "Workspace removed", "{count} workspaces removed"), table.concat(removed, ", "))
			elseif current() then
				local title, body, choices = cleanup_result(removed, skipped)
				dialog(w, "result", title, body, choices, {removed = removed, skipped = skipped})
			else
				local names = {}
				for _, entry in skipped do table.insert(names, entry.path) end
				s.cx:toast("info", i18n.t("workspaces.cleanup_summary", "Clean up: {removed} removed, {skipped} skipped", {removed = #removed, skipped = #skipped}), table.concat(names, ", "))
			end
			M.refresh(s); s.cx:render()
			return
		end
		local req = payload(it.checkout, "remove")
		req.expected = it.token
		request(req, function(_data, err)
			if err then table.insert(skipped, {path = it.checkout.name, reason = fmt.error(err)})
			else table.insert(removed, it.checkout.name) end
			step()
		end, function() return true end, function(done)
			if not current() then done(i18n.t("workspaces.cleanup_stopped", "Clean up stopped")); return end
			authorize(s, req, it.checkout, function(err)
				if err or current() then done(err) else done(i18n.t("workspaces.cleanup_stopped", "Clean up stopped")) end
			end)
		end)
	end
	step()
end
local function form(s: any, kind: string, checkout: any?, source: string?)
	local w = s.workspaces
	close(w)
	local title, body, btns = form_spec(kind, checkout, source, nil)
	local d = dialog(w, kind, title, body, btns, {checkout = checkout, source = source, field = tf.new(""), all = false})
	d.focus = 0 -- The text field precedes the buttons in the tab order.
	s.cx:frame({{"focus", "layer.workspace.form.name"}})
end
local function show(s: any, checkout: any, kind: string)
	local w = s.workspaces
	close(w)
	local d = dialog(w, "loading", i18n.t("workspaces.checking_title", "Checking {name}…", { name = checkout.name }), {c.note(i18n.t("workspaces.reading_ovnfs_git", "Reading OVNFS and Git…"))}, buttons(), {loading_kind = "checkout", checkout = checkout})
	details(s, checkout, function(data)
		if w.dialog ~= d then return end
		if kind == "preview" then
			local title, body, btns = apply_spec(checkout, data)
			dialog(w, "apply", title, body, btns, {checkout = checkout, info = data})
		elseif kind == "remove" then
			local title, body, choices = remove_spec(checkout, data)
			dialog(w, "remove", title, body, choices, {checkout = checkout, info = data})
		else dialog(w, "changes", i18n.t("workspaces.changes_title", "Changes: {name}", { name = checkout.name }), info_body(data), {{id = "cancel", label = i18n.t("common.close", "Close")}}, {checkout = checkout, info = data}) end
	end, if kind == "preview" then "preview" else "details")
end
local function submit(s: any, id: string)
	local w, d = s.workspaces, s.workspaces.dialog
	if not d then return end
	if id == "cancel" then if not w.busy or d.kind == "cleanup" then close(w) else w.dialog = nil end; return end
	if w.busy then return end
	if id == "cleanup" and d.kind == "cleanup" then run_cleanup(s, d); return end
	if id == "save-remove" then
		local checkout, info = d.checkout, d.info
		form(s, "save-remove", checkout, nil); w.dialog.info = info
		return
	end
	local checkout, req = d.checkout, nil
	if id == "submit" then
		local text = d.field.text
		if d.kind == "new" then req = {action = "new", source = d.source, name = text}
		elseif d.kind == "fork" then req = payload(checkout, "fork"); req.branch = text
		else req = payload(checkout, if d.kind == "save-remove" then "save-before-remove" else d.kind); req.branch = text; if d.info then req.expected = d.info.token end end
	elseif id == "apply" or id == "remove" then req = payload(checkout, id); req.expected = d.info.token end
	if not req then return end
	operate(s, req, checkout, function(data)
		if req.action == "apply" then dialog(w, "result", i18n.t("workspaces.apply_result_title", "Apply result: {name}", { name = checkout.name }), result_body(data), {{id = "cancel", label = i18n.t("common.close", "Close")}}, {checkout = checkout, info = data})
		else close(w); s.cx:toast("success", if req.action == "remove" or req.action == "save-before-remove" then i18n.t("workspaces.toast_removed", "Workspace removed") elseif req.action == "branch" then i18n.t("workspaces.toast_branch_saved", "Commits saved as branch") else i18n.t("workspaces.toast_created", "Workspace created"), if req.action == "fork" then req.branch else req.name) end
	end)
end
function M.refresh_locale(s: any)
	local d = s.workspaces and s.workspaces.dialog
	if not d then return end
	local disabled: {[string]: any} = {}
	for _, b in d.buttons or {} do disabled[b.id] = b.disabled end
	local function apply_btns(fresh: {any})
		for _, b in fresh do if disabled[b.id] ~= nil then b.disabled = disabled[b.id] end end
		d.buttons = fresh
	end
	if d.kind == "menu" and d.checkout then
		apply_btns(menu_choices(d.checkout))
	elseif d.kind == "new" or d.kind == "fork" or d.kind == "branch" or d.kind == "save-remove" then
		local title, body, btns = form_spec(d.kind, d.checkout, d.source, d.project_folder)
		d.title = title; d.body = body; apply_btns(btns)
	elseif d.kind == "loading" then
		if d.loading_kind == "capture_root" and d.project_folder then
			d.title = i18n.t("workspaces.checking_capture_root", "Checking capture root…")
			d.body = {c.note(i18n.t("workspaces.project_folder", "Project folder: {folder}", { folder = d.project_folder }))}
		elseif d.checkout then
			d.title = i18n.t("workspaces.checking_title", "Checking {name}…", { name = d.checkout.name })
			d.body = {c.note(i18n.t("workspaces.reading_ovnfs_git", "Reading OVNFS and Git…"))}
		end
		apply_btns(buttons())
	elseif d.kind == "apply" and d.checkout and d.info then
		local title, body, btns = apply_spec(d.checkout, d.info)
		d.title = title; d.body = body; apply_btns(btns)
	elseif d.kind == "remove" and d.checkout and d.info then
		local title, body, btns = remove_spec(d.checkout, d.info)
		d.title = title; d.body = body; apply_btns(btns)
	elseif d.kind == "cleanup" then
		local title, body, btns = cleanup_spec(d.label, d.items)
		d.title = title; d.body = body; apply_btns(btns)
	elseif d.kind == "result" and d.skipped then
		local title, body, btns = cleanup_result(d.removed, d.skipped)
		d.title = title; d.body = body; apply_btns(btns)
	elseif d.kind == "changes" and d.checkout and d.info then
		d.title = i18n.t("workspaces.changes_title", "Changes: {name}", { name = d.checkout.name })
		d.body = info_body(d.info)
		apply_btns({{id = "cancel", label = i18n.t("common.close", "Close")}})
	elseif d.kind == "result" and d.checkout and d.info then
		d.title = i18n.t("workspaces.apply_result_title", "Apply result: {name}", { name = d.checkout.name })
		d.body = result_body(d.info)
		apply_btns({{id = "cancel", label = i18n.t("common.close", "Close")}})
	end
end
local function choose(s: any, verb: string, key: string)
	local w = s.workspaces
	if verb == "refresh" then
		M.detect(s, function(available)
			if not available or not w.active then return end
			w.error = nil; w.cache = {}; load_library(s); M.refresh(s)
		end)
		return
	end
	if verb == "cancel" then close(w); return end
	if verb == "start" then operate(s, {action = "start"}, nil, function() close(w) end); return end
	if verb == "add-project" then w.add_project(s, key); return end
	if verb == "new" then
		close(w)
		local d = dialog(w, "loading", i18n.t("workspaces.checking_capture_root", "Checking capture root…"), {c.note(i18n.t("workspaces.project_folder", "Project folder: {folder}", { folder = key }))}, buttons(), {loading_kind = "capture_root", project_folder = key})
		local flow = w.flow
		request({action = "roots", paths = {key}}, function(roots, err)
			if w.dialog ~= d then return end
			local root = roots and roots[key]
			if err or not root or root.error then failure(s, err or (root and root.error) or i18n.t("workspaces.cannot_resolve_source", "Cannot resolve source folder")); return end
			w.roots[key] = root
			form(s, "new", nil, root.source)
			w.dialog.project_folder = key
			table.insert(w.dialog.body, 1, c.note(i18n.t("workspaces.project_folder", "Project folder: {folder}", { folder = key })))
			s.cx:render()
		end, function() return alive(s) and w.active and w.flow == flow end)
		return
	end
	if verb == "toggle" then set_open(w, key, not is_open(w, key)); w.selected = key; return end
	if verb == "fold" then set_open(w, "workspace:" .. key, not is_open(w, "workspace:" .. key)); return end
	if verb == "cleanup" then
		local entry = w.groups[key]
		if not entry or #entry.clean == 0 or not w.agents_ready or w.agents_unknown then return end
		close(w)
		local title, body, choices = cleanup_spec(entry.label, entry.clean)
		dialog(w, "cleanup", title, body, choices, {label = entry.label, items = table.clone(entry.clean)})
		return
	end
	if verb == "agent" then s.cx:open("tern-projects://workspace?focus=" .. key); return end
	local checkout = target(w, key)
	if not checkout then return end
	if verb == "menu" then
		close(w); dialog(w, "menu", checkout.name, {}, menu_choices(checkout), {checkout = checkout}); return
	end
	if verb == "open" then close(w); w.launch(s, checkout.path)
	elseif verb == "fork" or verb == "branch" then form(s, verb, checkout, nil)
	elseif verb == "changes" or verb == "preview" or verb == "remove" then
		local reason = if verb ~= "changes" then blocked(w, checkout, verb == "remove") else nil
		if reason then failure(s, reason); return end
		show(s, checkout, verb)
	end
end
local function valid_agents(agents: any): boolean
	if type(agents) ~= "table" then return false end
	for index, agent in agents do
		if type(index) ~= "number" or type(agent) ~= "table" or type(agent.live) ~= "boolean" or type(agent.state) ~= "string" then return false end
		if (agent.live or agent.state == "working" or agent.state == "waiting_input") and (type(agent.cwd) ~= "string" or agent.cwd == "") then return false end
	end
	return true
end
function M.event(s: any, ev: any): boolean
	local w = s.workspaces
	if not w.available then return false end
	if ev.ev == "action" and ev.act == "workspace-agents" then
		local ok, data = pcall(tern.json.decode, ev.value or "")
		if ok and type(data) == "table" then
			local became_visible = data.visible == true and not w.visible
			w.visible = data.visible == true
			w.agents_ready = valid_agents(data.agents)
			w.agents_unknown = not w.agents_ready
			w.agents = if type(data.agents) == "table" and w.agents_ready then data.agents else {}
			if w.nonce and data.nonce == w.nonce and w.authorization then
				if w.agents_ready and w.visible and w.active and alive(s) then w.authorization(w.agents, nil)
				else w.authorization(nil, i18n.t("workspaces.cannot_read_agents", "Cannot read live Tern agents. Focus this local Projects panel and retry.")) end
			end
			if w.active and w.visible then
				local paths = {}
				for _, agent in w.agents do if type(agent.cwd) == "string" then table.insert(paths, agent.cwd) end end
				local seq = w.seq
				request({action = "resolve", paths = (tern.json :: any).array(paths)}, function(locations, err)
					if not err then w.locations = locations; s.cx:render() end
				end, function() return alive(s) and w.active and w.visible and w.seq == seq end)
			end
			if became_visible and w.active then M.refresh(s) end
		end
		return true
	end
	if not w.active then return false end
	if w.dialog and w.dialog.field and (ev.ev == "edit" or ev.ev == "focus") and ev.id == "layer.workspace.form.name" then
		w.dialog.focus = 0
		if ev.ev == "focus" then s.cx:frame({{"focus", ev.id}})
		else input.edit(w.dialog.field, ev); w.dialog.all = false end
		return true
	end
	local row_key = string.match(ev.id or "", "^main%.workspace%.(.+)$") or string.match(ev.item or "", "^main%.workspace%.(.+)$")
	local menu_verb = if ev.ev == "action" then string.match(ev.act or "", "^ws%-menu%-(.+)$") else nil
	if menu_verb and row_key then
		local row = w.rows[row_key]
		local checkout = if row and row.kind == "menu" then target(w, row.key) else nil
		if checkout then
			for _, choice in menu_choices(checkout) do
				if choice.id == menu_verb then w.selected = row_key; choose(s, menu_verb, row.key); break end
			end
		end
		return true
	end
	if ev.ev == "action" and ev.act == "ws" then
		local verb, key = string.match(ev.value or "", "^([^:]+):(.*)$")
		if not verb then return true end
		key = fmt.unpct(key)
		if verb == "dialog" then
			local d = w.dialog
			if d and d.kind == "menu" then choose(s, key, d.checkout.name) else submit(s, key) end
		else
			if verb == "fold" and row_key and w.rows[row_key] then w.selected = row_key end
			choose(s, verb, key)
		end
		return true
	end
	if (ev.ev == "select" or ev.ev == "activate") and ev.id == "main.workspace" then
		local key = string.match(ev.item or "", "^main%.workspace%.(.+)$") or ev.item
		w.selected = key
		local row = w.rows[key]
		if ev.ev == "activate" and row then choose(s, if row.fold then "fold" else row.kind, row.key) end
		return true
	end
	return false
end
function M.key(s: any, k: any): boolean
	local w, d = s.workspaces, s.workspaces.dialog
	if d then
		if k.name == "escape" then submit(s, "cancel")
		elseif w.busy then return true
		elseif k.name == "enter" then
			local b = d.buttons[if d.field and d.focus == 0 then #d.buttons else d.focus]
			if b and not b.disabled then if d.kind == "menu" then choose(s, b.id, d.checkout.name) else submit(s, b.id) end end
		elseif k.name == "tab" or (not d.field and (k.name == "up" or k.name == "down" or k.name == "left" or k.name == "right")) then
			local step = if k.shift or k.name == "up" or k.name == "left" then -1 else 1
			if d.field then
				d.focus = (d.focus + step) % (#d.buttons + 1)
				s.cx:frame({{"focus", if d.focus == 0 then "layer.workspace.form.name" else (tern.json :: any).null}})
			else d.focus = (d.focus - 1 + step) % #d.buttons + 1 end
		elseif d.field and d.focus == 0 then local _, all = input.key(d.field, d.all, k, tern.runtime.os); d.all = all end
		return true
	end
	if k.name == "tab" or k.name == "/" then return false end
	if k.name == "r" and k.ctrl then choose(s, "refresh", ""); return true end
	local idx = table.find(w.order, w.selected) or 0
	if #w.order > 0 and (k.name == "down" or k.name == "up") then w.selected = w.order[math.clamp(idx + (if k.name == "down" then 1 else -1), 1, #w.order)]; return true end
	local row = w.rows[w.selected or ""]
	if row and (k.name == "left" or k.name == "right") then
		local fold = if row.kind == "toggle" then row.key else row.fold
		if fold and is_open(w, fold) ~= (k.name == "right") then set_open(w, fold, k.name == "right"); return true end
		if row.kind == "toggle" then return true end
		local up = if k.name == "left" then row.up or row.group else nil
		if up and w.rows[up] then w.selected = up; return true end
		return false
	end
	if k.name == "n" and (k.meta or (k.ctrl and tern.runtime.os ~= "macos")) then
		local checkout = if row and row.kind == "menu" then target(w, row.key) else nil
		if checkout then w.launch(s, checkout.path, k.shift == true) end
		return checkout ~= nil
	end
	if row and k.name == "enter" then choose(s, if row.fold then "fold" else row.kind, row.key); return true end
	if row and k.name == "f10" and k.shift and row.kind == "menu" then choose(s, "menu", row.key); return true end
	return false
end
function M.view(s: any): {any}
	local w, rows, order, keys, groups = s.workspaces, {}, {}, {}, {}
	local group: string? = nil
	local function item(key: string, kind: string, value: string, props: any)
		keys[key] = {kind = kind, key = value, group = group}; table.insert(order, key)
		props.key = key
		props.actions = props.actions or {click = act(kind, value)}
		table.insert(rows, ui.node("item", props))
	end
	local state_labels = {
		loading = i18n.t("workspaces.state_loading", "loading"),
		running = i18n.t("workspaces.state_running", "running"),
		stopped = i18n.t("workspaces.state_stopped", "stopped"),
		error = i18n.t("workspaces.state_error", "error"),
		missing = i18n.t("workspaces.state_missing", "missing"),
	}
	local state = state_labels[w.state] or w.state
	local status = ui.el("div", {class = "tp-ws-status", title = i18n.t("workspaces.bar_label", "OVNFS · {state}", {state = state})}, {
		ui.el("span", {class = "tp-ws-dot " .. (if w.state == "running" then "on" elseif w.state == "error" then "bad" else "off")}),
		ui.el("span", {class = "tp-ws-status-t", text = i18n.t("workspaces.bar_label", "OVNFS · {state}", {state = if w.state == "running" then i18n.plural("workspaces.workspace_count", #w.checkouts, "{count} workspace", "{count} workspaces") else state})}),
	})
	local nodes: {any} = {ui.el("div", {key = "wsbar", class = "tp-bar"}, {status, c.grow(), c.button(i18n.t("workspaces.add_project", "Add project"), "create", {size = "sm", icon = "plus"}), c.icon_button("redo", act("refresh"), i18n.t("workspaces.refresh_title", "Refresh workspaces"), {size = "sm"})})}
	if w.state ~= "running" then
		local text = if w.state == "loading" then i18n.t("workspaces.status_checking", "Checking OVNFS…") elseif w.state == "stopped" then i18n.t("workspaces.status_stopped", "OVNFS is not running") else i18n.t("workspaces.status_error", "OVNFS error")
		table.insert(nodes, c.banner("ws-status", if w.state == "error" then "error" else "info", nil, text .. (if w.state ~= "stopped" and w.status_error then ": " .. fmt.error(w.status_error) else ""), if w.state == "stopped" then {c.button(i18n.t("common.start", "Start"), act("start"), {size = "sm", variant = "primary"})} else nil))
	end
	if w.agents_unknown then table.insert(nodes, c.banner("ws-agents", "info", nil, i18n.t("workspaces.agents_unknown", "Agent status is unavailable. Applying or removing still requires a live Tern agent check."))) end
	if w.external_busy or w.busy then table.insert(nodes, c.banner("ws-pending", "info", nil, i18n.t("workspaces.op_in_progress", "A workspace operation is in progress. It continues across plugin reloads; no operation will be replayed."), nil, true)) end
	if w.error then table.insert(nodes, c.banner("ws-error", "error", "warn", w.error)) end
	if w.membership == "loading" then table.insert(nodes, c.banner("ws-membership", "info", nil, i18n.t("workspaces.membership_loading", "Loading Mine projects and workspace membership…")))
	elseif w.membership == "error" then table.insert(nodes, c.banner("ws-membership", "error", "warn", i18n.t("workspaces.membership_error", "Cannot load workspace project membership: {err}", { err = fmt.error(w.membership_error) }))) end
	local agents = grouped_agents(w)
	local touched: {[string]: number} = {}
	for _, checkout in w.checkouts do touched[checkout.name] = touched_ms(checkout) end
	local function newest(list: {any})
		table.sort(list, function(a, b)
			if touched[a.name] ~= touched[b.name] then return touched[a.name] > touched[b.name] end
			return a.name < b.name
		end)
	end
	local function joined(parts: {any}): {any}?
		if #parts == 0 then return nil end
		local out = {}
		for i, part in parts do
			if i > 1 then table.insert(out, ui.span(" · ", "muted")) end
			table.insert(out, part)
		end
		return out
	end
	local function attention(tally: any): {any}
		local parts = {}
		if tally.waiting_input > 0 then table.insert(parts, ui.span(i18n.t("workspaces.waiting_count", "{count} waiting", {count = tally.waiting_input}), "warning")) end
		if tally.working > 0 then table.insert(parts, ui.span(i18n.t("workspaces.working_count", "{count} working", {count = tally.working}), "accent")) end
		return parts
	end
	local function save_count(n: number): any
		return ui.span(i18n.plural("workspaces.save_count", n, "{count} commit to save", "{count} commits to save"), "warning")
	end
	local function tally_agents(tally: any, checkout: any): boolean
		local live = false
		for _, agent in agents[checkout.name] or {} do
			if agent.state == "working" or agent.state == "waiting_input" then tally[agent.state] += 1; live = true
			else tally.agents += 1 end
			if agent.live then live = true end
		end
		return live
	end
	local function header(key: string, label: string, icon: string, checkouts: {any}, title: string): boolean
		group = key
		local open = is_open(w, key)
		local tally = {working = 0, waiting_input = 0, agents = 0}
		local clean, commits = {}, 0
		for _, checkout in checkouts do
			local info, changes, _, total, failed = counts(w, checkout)
			commits += total
			local live = tally_agents(tally, checkout)
			if w.agents_ready and not w.agents_unknown and info and not failed and changes == 0 and total == 0 and not live then
				table.insert(clean, {checkout = checkout, token = info.token})
			end
		end
		groups[key] = {label = label, clean = clean}
		local parts = if open then {} else attention(tally)
		if not open and commits > 0 then table.insert(parts, save_count(commits)) end
		item(key, "toggle", key, {label = label, detail = joined(parts), icon = icon, value = if #checkouts > 0 then tostring(#checkouts) else nil, title = title,
			role = if open then "tern-projects.project-open" else "tern-projects.project", actions = {click = act("toggle", key), dblclick = "ignore"}})
		return open
	end
	local function depth_role(depth: number): string return "tern-projects.ws-row-" .. tostring(math.min(depth, 3)) end
	local labels = {working = i18n.t("state.working", "Working"), waiting_input = i18n.t("state.waiting_input_long", "Waiting for you"), idle = i18n.t("state.idle", "Idle"), done = i18n.t("state.done", "Done"), failed = i18n.t("state.failed", "Failed"), exited = i18n.t("workspaces.exited", "Exited")}
	local tones = {working = "accent", waiting_input = "warning", failed = "error", done = "success"}
	local icons = {working = "play", waiting_input = "bell", failed = "warn", done = "check", idle = "prompt", exited = "power"}
	local function checkout_rows(prefix: string, checkouts: {any})
		local seen, names, kids, roots = {}, {}, {}, {}
		for _, checkout in checkouts do names[checkout.name] = true end
		for _, checkout in checkouts do
			local parent = checkout.parent_name
			if parent and names[parent] then kids[parent] = kids[parent] or {}; table.insert(kids[parent], checkout)
			else table.insert(roots, checkout) end
		end
		local function hide(checkout: any, tally: any)
			tally_agents(tally, checkout)
			for _, child in kids[checkout.name] or {} do
				if not seen[child.name] then seen[child.name] = true; tally.forks += 1; hide(child, tally) end
			end
		end
		local function checkout_row(checkout: any, depth: number, up: string?)
			if seen[checkout.name] then return end
			seen[checkout.name] = true
			local key = "checkout:" .. prefix .. checkout.name
			local fold = if agents[checkout.name] or kids[checkout.name] then "workspace:" .. checkout.name else nil
			local open = fold == nil or is_open(w, fold)
			local tally = {working = 0, waiting_input = 0, agents = 0, forks = 0}
			if not open then hide(checkout, tally) end
			local info, changes, head, total, failed = counts(w, checkout)
			local parts = attention(tally)
			if head > 0 then table.insert(parts, save_count(head)) end
			if total > head then table.insert(parts, ui.span(i18n.plural("workspaces.other_refs_count", total - head, "{count} commit on other refs", "{count} commits on other refs"), "warning")) end
			if changes > 0 then table.insert(parts, ui.span(i18n.t("workspaces.changed_count", "{count} changed", {count = changes}))) end
			if failed then table.insert(parts, ui.span(i18n.t("workspaces.row_details_unavailable", "Details unavailable"), "error")) end
			local clean = info ~= nil and not failed and changes == 0 and total == 0
			if clean then table.insert(parts, ui.span(i18n.t("workspaces.no_changes", "No changes"), "muted"))
			elseif not info and not failed then table.insert(parts, ui.span("…", "muted")) end
			if tally.agents > 0 then table.insert(parts, ui.span(i18n.plural("workspaces.agent_count", tally.agents, "{count} agent", "{count} agents"), "muted")) end
			if tally.forks > 0 then table.insert(parts, ui.span(i18n.plural("workspaces.fork_count", tally.forks, "{count} fork", "{count} forks"), "muted")) end
			local ms = touched[checkout.name]
			local tip = {checkout.name}
			if failed then table.insert(tip, i18n.t("workspaces.row_details_unavailable", "Details unavailable"))
			elseif info then
				table.insert(tip, i18n.t("workspaces.row_changes", "{count} source changes", {count = changes}) .. i18n.t("workspaces.row_commits", " · {count} commits not brought back", {count = total}))
			else table.insert(tip, i18n.t("workspaces.reading_ovnfs_git", "Reading OVNFS and Git…")) end
			if ms > 0 then table.insert(tip, i18n.t("workspaces.last_touched", "Last touched {date}", {date = os.date("%Y-%m-%d %H:%M", ms // 1000)})) end
			table.insert(tip, checkout.path)
			if fold then table.insert(tip, if open then i18n.t("workspaces.fold_tip", "Click to fold; right-click for actions") else i18n.t("workspaces.unfold_tip", "Click to unfold; right-click for actions")) end
			local menu = {}
			for _, choice in menu_choices(checkout) do
				table.insert(menu, {id = "ws-menu-" .. choice.id, label = choice.label, icon = choice.icon, danger = choice.id == "remove"})
			end
			item(key, "menu", checkout.name, {
				label = if clean then {ui.span(checkout.name, "muted")} else checkout.name, detail = joined(parts), value = if ms > 0 then fmt.age(ms) else nil,
				icon = if depth > 1 then "branch" elseif fold and open then "folder-open" else "folder",
				role = depth_role(depth) .. (if not fold then "" elseif open then "-open" else "-folded"), title = table.concat(tip, "\n"),
				actions = {click = act(if fold then "fold" else "menu", checkout.name), menu = menu, dblclick = if fold then "ignore" else nil},
			})
			keys[key].fold = fold; keys[key].up = up
			if not open then return end
			for _, agent in agents[checkout.name] or {} do
				local title = agent.title or i18n.t("agent.fallback", "Agent")
				local name = if string.find(title, "^[/~]") then fmt.basename(title) else title
				local label = labels[agent.state] or labels.idle
				local value = {ui.span(label, tones[agent.state] or "muted")}
				if agent.closed then table.insert(value, ui.span(i18n.t("workspaces.closed_suffix", " · closed"), "muted")) end
				local agent_key = "agent:" .. prefix .. tostring(agent.pane)
				item(agent_key, "agent", tostring(agent.pane), {
					label = name, value = value, icon = icons[agent.state] or icons.idle, tone = tones[agent.state], role = depth_role(depth + 1),
					title = label .. " · " .. title .. (if agent.closed then "\n" .. i18n.t("workspaces.closed_tip", "Its pane is closed. Click to clear.") else ""),
				})
				keys[agent_key].up = key
			end
			local children = kids[checkout.name] or {}
			newest(children)
			for _, child in children do checkout_row(child, depth + 1, key) end
		end
		newest(roots)
		for _, checkout in roots do checkout_row(checkout, 1, nil) end
		for _, checkout in checkouts do checkout_row(checkout, 1, nil) end
	end
	local function cleanup_row(key: string)
		local count = #groups[key].clean
		if count == 0 then return end
		item("synthetic:" .. key .. ":cleanup", "cleanup", key, {label = i18n.plural("workspaces.cleanup_count", count, "Clean up {count} unchanged workspace", "Clean up {count} unchanged workspaces"), icon = "trash", role = "tern-projects.more-ws",
			title = i18n.t("workspaces.cleanup_tip", "Remove workspaces with no source changes, no commits to save and no live agent")})
	end
	local assigned = {}
	for _, project in w.projects do
		local folders, all, counted = {}, {}, {}
		for _, folder in project.folders or {} do
			local resolved = w.roots[folder]
			local root = resolved and resolved.source
			local list = {}
			for _, checkout in w.checkouts do
				if checkout.source == folder or (root and checkout.source_location == root) then
					assigned[checkout.name] = true
					table.insert(list, checkout)
					if not counted[checkout.name] then counted[checkout.name] = true; table.insert(all, checkout) end
				end
			end
			table.insert(folders, {folder = folder, resolved = resolved, checkouts = list})
		end
		local key = "project:" .. tostring(project.id)
		if header(key, project.name, project.icon or "folder", all, table.concat(project.folders or {}, "\n")) then
			for _, f in folders do
				local prefix = tostring(project.id) .. ":" .. f.folder .. ":"
				if #folders > 1 then
					table.insert(rows, ui.el("div", {key = "synthetic:" .. prefix .. "folder", class = "tp-ws-folder"}, {ui.node("text", {text = fmt.path(f.folder), title = f.folder, truncate = "start", role = "tern-projects.workspace-path"})}))
				end
				checkout_rows(prefix, f.checkouts)
				local detail = if f.resolved and f.resolved.error then i18n.t("workspaces.source_unavailable", "Source unavailable: {err}", {err = fmt.error(f.resolved.error)}) else nil
				item("synthetic:" .. prefix .. "new", "new", f.folder, {label = i18n.t("workspaces.new_workspace", "New workspace"), detail = detail, icon = "plus", role = "tern-projects.more-ws", title = f.folder})
			end
			cleanup_row(key)
		end
	end
	local sources, unassigned = {}, {}
	for _, checkout in w.checkouts do
		if w.membership == "ready" and not assigned[checkout.name] then
			local source = if type(checkout.source_location) == "string" then checkout.source_location else checkout.source
			if not sources[source] then
				sources[source] = {source = checkout.source, checkouts = {}}
				table.insert(unassigned, source)
			end
			table.insert(sources[source].checkouts, checkout)
		end
	end
	table.sort(unassigned)
	if #unassigned > 0 then
		group = nil
		table.insert(rows, c.header("synthetic:unassigned", i18n.t("workspaces.unassigned_header", "Not in a project")))
		for _, source in unassigned do
			local entry = sources[source]
			local key, prefix = "source:" .. source, "unassigned:" .. source .. ":"
			if header(key, fmt.path(entry.source), "folder", entry.checkouts, entry.source) then
				checkout_rows(prefix, entry.checkouts)
				item("synthetic:" .. prefix .. "add", "add-project", entry.source, {label = i18n.t("workspaces.add_as_project", "Add as project"), icon = "plus", role = "tern-projects.more-ws", title = entry.source})
				cleanup_row(key)
			end
		end
	end
	if w.membership == "ready" and #w.projects == 0 and #w.checkouts == 0 then table.insert(rows, c.empty("ws-empty", "folder-plus", i18n.t("workspaces.empty_title", "Add a project to see its workspaces"), i18n.t("workspaces.empty_body", "Uses the same curated Mine projects and folders as Projects. Non-Git folders work too."))) end
	w.rows, w.order, w.groups = keys, order, groups
	table.insert(nodes, ui.node("list", {key = "workspace", selected = if w.selected and keys[w.selected] then "main.workspace." .. w.selected else nil, max = 1, role = "tern-projects.rows"}, rows))
	return nodes
end
function M.layer(s: any): any
	local w, d = s.workspaces, s.workspaces.dialog
	if not d then return nil end
	local body = table.clone(d.body)
	if d.field then
		table.insert(body, c.label(if d.kind == "branch" or d.kind == "save-remove" then i18n.t("workspaces.field_branch_label", "New branch name") else i18n.t("workspaces.field_workspace_label", "Workspace name")))
		table.insert(body, ui.el("div", {key = "form"}, {ui.node("input", {key = "name", text = d.field.text, cursor = tf.utf16(d.field), anchor = if d.all then 0 else nil, placeholder = if d.kind == "branch" or d.kind == "save-remove" then "saved-work" else "workspace-name", aria = i18n.t("workspaces.field_aria", "Workspace or branch name")})}))
	end
	if w.busy and d.kind == "cleanup" then table.insert(body, c.note(i18n.t("workspaces.cleanup_busy", "Cleaning up… Cancel stops the next removal. Any removal already sent will finish.")))
	elseif w.busy then table.insert(body, c.note(i18n.t("workspaces.busy_note", "Working… The operation continues if this panel closes or the plugin reloads."))) end
	if d.error then table.insert(body, c.banner("error", "error", "warn", d.error)) end
	local choices = {}
	for i, b in d.buttons do table.insert(choices, c.button(b.label, act("dialog", b.id), {key = b.id, variant = b.variant, icon = b.icon, focused = d.focus == i, disabled = b.disabled or (w.busy and b.id ~= "cancel")})) end
	if d.kind == "menu" then
		return ui.node("overlay", {key = "workspace", modal = true, size = "sm", head = d.title, role = "tern-projects.dialog"}, {ui.el("div", {class = "tp-ws-menu"}, choices), c.footer({c.button(i18n.t("common.cancel", "Cancel"), act("dialog", "cancel"), {variant = "ghost"})})})
	end
	return ui.node("overlay", {key = "workspace", modal = true, size = if d.kind == "remove" or d.kind == "cleanup" then "md" else "sm", head = d.title, role = "tern-projects.dialog"}, {ui.el("div", {class = "tp-form tp-ws-form"}, body), c.footer(choices)})
end
return M
