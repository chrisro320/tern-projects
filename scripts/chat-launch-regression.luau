--!strict
-- `sources` is supplied by test_chat_launch.py; load production modules unchanged.
local function fixture()
	local f: any = {now = 100, pending = {}, claims = {}, links = {}, chats = 0}
	local updates = {tern_executable = function() return "tern" end}
	local fake: any = {
		ui = {}, runtime = {os = "macos"},
		json = {null = {}, decode = function(value) return value end},
		pane = {list = function() return {{pane = 42}} end},
		kv = {get = function(key) return f.claims[key] end, set = function(key, value) f.claims[key] = value end},
		now = function() return f.now * 1000 end,
		timer = function() return {cancel = function() end} end,
		on = function() end, command = function() end,
		log = {error = function(message) error(message) end},
		process = {run = function(argv, opts, cb) table.insert(f.pending, {argv = argv, cb = cb}) end},
		route = {link = function(handler) f.route = handler end},
	}
	local cache = {}
	local function load(name)
		if cache[name] then return cache[name] end
		local source = sources[name]
		local chunk = assert(loadstring(source, name))
		local environment = setmetatable({tern = fake, os = {time = function() return f.now end}, require = function(path)
			if path == "./lib/resume" or path == "./resume" then return load("lib/resume") end
			if path == "../lib/chat-launch" then return load("lib/chat-launch") end
			if path == "../lib/workspaces" then return load("lib/workspaces") end
			if path == "./lib/workspace-agents" then return load("lib/workspace-agents") end
			if path == "../lib/updates" or path == "./updates" then return updates end
			if path == "./lib/fmt" or path == "../lib/fmt" then return {pct = function(v) return v end, unpct = function(v) return v end} end
			-- Terminal-following events stay inert in this launch-only fixture; `f.followed` is the followed shell.
			if path == "./lib/follow-cwd" then return {start = function() end, track = function() end, followed = function() return f.followed end} end
			if path == "./lib/lone-panel" then return {start = function() end} end
			if path == "./lib/git-dock" then return {start = function() end, is_paired = function() return false end, git_for = function() return nil end, root_for = function() return nil end, is_dismissed = function() return false end, set_dismissed = function() end, seed_cwd = function() end, close_for_panel = function() return false end, auto_open = function() end, recheck = function() end, follow = function() end, toggle = function() end} end
			return {}
		end}, {__index = getfenv()})
		setfenv(chunk, environment)
		cache[name] = chunk()
		return cache[name]
	end
	local cx: any = {
		pane = 42, render = function() end, toast = function() end,
		open = function(_, url) table.insert(f.links, url) end,
		session = {panes = function() return {{pane = 42, block = "tern-projects.panel"}} end, focused = function() return 42 end},
		hosts = {current = function() return {kind = "local"} end},
		settings = {get = function() return {auto_acp = false} end},
		layout = {split = function(_, target, dir) f.chats += 1; f.beside = target; f.dir = dir; return 70 end},
	}
	local panel = load("blocks/panel")
	load("window")
	f.state = {cx = cx, alive = true, workspaces = {available = false}, confirm = {kind = "launch", buttons = {}}, pending_plan = {cwd = "/project", command = "codex"}}
	f.start = function() panel.event(f.state, {ev = "action", act = "confirm", value = "launch-accept"}, cx) end
	f.reply = function(status, value)
		local request = table.remove(f.pending, 1)
		assert(request, "Expected a pending CLI request")
		request.cb({status = status, stdout = value, stderr = "", timed_out = status == -1})
	end
	f.receive = function()
		assert(#f.links == 1, "Expected one fallback link")
		f.route({url = f.links[1], pane = 42}, cx)
	end
	return f
end

local delayed = fixture()
delayed.followed = 43
delayed.start()
assert(next(delayed.claims) == nil, "Do not start fallback authorization while the CLI is still running")
delayed.now = 110
delayed.reply(-1, "")
local _, claim = next(delayed.claims)
assert(claim and claim.created == 110, "Fallback authorization must start after the full CLI timeout")
delayed.now = 119
delayed.receive()
assert(delayed.chats == 1, "The fallback must still open a chat nine seconds after CLI failure")
assert(delayed.beside == 43 and delayed.dir == "right", "The fallback must open the chat right of the followed shell")
delayed.receive()
assert(delayed.chats == 1, "Consumed fallback authorization must reject replay")

local unfollowed = fixture()
unfollowed.start()
unfollowed.reply(-1, "")
unfollowed.receive()
assert(unfollowed.beside == 42, "Without a followed shell the fallback must open the chat right of the panel")

local expired = fixture()
expired.start()
expired.now = 110
expired.reply(-1, "")
expired.now = 120
expired.receive()
assert(expired.chats == 0, "Fallback authorization must expire ten seconds after CLI failure")

local function split_target(follow_pane: number?): string
	local f = fixture()
	f.state.follow_pane = follow_pane
	f.start()
	f.reply(0, {sessions = {{id = 7, tabs = {{blocks = {{id = 99}}}, {blocks = {{id = 42}, {id = 43}}}}}}})
	local split = f.pending[1]
	assert(split and split.argv[2] == "split" and split.argv[4] == "right", "The CLI must split, not open a tab")
	f.reply(0, {block = 70})
	assert(next(f.claims) == nil and #f.links == 0, "Successful CLI launches must not authorize or send a fallback link")
	return split.argv[3]
end
assert(split_target(43) == "7/43", "The CLI must open the chat right of the followed shell")
assert(split_target(99) == "7/42", "A followed shell outside the panel's tab must not receive the chat")
assert(split_target(nil) == "7/42", "Without a followed shell the CLI must open the chat right of the panel")

print("Chat launch regressions passed: delayed fallback, expiry, replay, CLI success, split targets")
