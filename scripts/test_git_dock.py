#!/usr/bin/env python3
"""Exercise stacked sidebar pairing (Projects on top, native GitGraph directly below)."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", default="luau")
    args = parser.parse_args()
    runtime = shutil.which(args.runtime)
    if runtime is None:
        parser.error(f"Luau runtime not found: {args.runtime}")
    source = (Path(__file__).resolve().parent.parent / "lib/git-dock.luau").read_text()
    fixture = r'''
local assertions = 0
local function check(value, message)
    assert(value, message)
    assertions += 1
end

local PANEL = "tern-projects.panel"
local shared_kv = {}
local next_id = 900

local function make_env(win_key)
    local hooks, timers = {}, {}
    local panes, focused_id = {}, nil
    local toasts, closed, moves, opened = {}, {}, {}, {}
    local git_repo_behavior, git_open_behavior = nil, nil
    local layout_by_tab = {}
    local host_kind = "local"

    local function find(id)
        for i, p in panes do
            if p.pane == id then return p, i end
        end
        return nil, nil
    end

    local function remove(id)
        local _, i = find(id)
        if i then table.remove(panes, i) end
    end

    local cx
    cx = {
        window_key = function() return win_key end,
        hosts = { current = function() return { kind = host_kind } end },
        toast = function(_, level, text, sub) table.insert(toasts, { level = level, text = text, sub = sub }) end,
        session = {
            panes = function() return panes end,
            focused = function() return focused_id end,
            layout = function(_, tab) return layout_by_tab[tab] end,
        },
        layout = {
            focus = function(_, id) focused_id = id end,
            move = function(_, a, b, dir, reveal)
                table.insert(moves, { a = a, b = b, dir = dir, reveal = reveal })
                local p = find(b)
                if p and p.tab and dir == "down" then
                    layout_by_tab[p.tab] = { tab = p.tab, root = { split = "right", [1] = { pane = 10 }, [2] = { split = "down", [1] = { pane = b }, [2] = { pane = a } } } }
                end
                return true
            end,
            close = function(_, id)
                table.insert(closed, id)
                remove(id)
            end,
        },
        git = {
            repo = function(_, target)
                return {
                    next = function(_, fn)
                        local repo, err = git_repo_behavior(target)
                        fn(repo, err, cx)
                    end,
                }
            end,
            open = function(_, repo, opts)
                return {
                    next = function(_, fn)
                        local gid, err = git_open_behavior(repo, opts)
                        fn(gid, err, cx)
                    end,
                }
            end,
        },
    }

    git_repo_behavior = function(target)
        if target == "/tmp/not-a-repo" or string.sub(target, 1, 12) == "/tmp/nogit/" then
            return nil, "not a git repository"
        end
        local root = string.match(target, "^(/repo/[^/]+)") or target
        return { root = root, branch = "main" }, nil
    end

    git_open_behavior = function(repo, opts)
        next_id += 1
        local gid = next_id
        local f = find(focused_id)
        local tab = f and f.tab or 1
        table.insert(opened, { git = gid, root = repo.root, how = opts and opts.how })
        table.insert(panes, { pane = gid, kind = "git", tab = tab, path = repo.root })
        focused_id = gid
        -- Simulate Tern placing it elsewhere initially so git-dock verifies and moves it directly below panel.
        layout_by_tab[tab] = { tab = tab, root = { split = "right", [1] = { pane = f and f.pane or 10 }, [2] = { pane = gid } } }
        return gid, nil
    end

    tern = {
        kv = {
            get = function(k) return shared_kv[k] end,
            set = function(k, v) shared_kv[k] = v end,
        },
        on = function(name, fn) hooks[name] = fn end,
        timer = function(_ms, fn) table.insert(timers, fn) end,
    }

    local mod = (function()
__SOURCE__
    end)()
    mod.start(PANEL)

    local function tick()
        local due = timers
        timers = {}
        for _, fn in due do fn(cx) end
    end

    return {
        mod = mod,
        cx = cx,
        hooks = hooks,
        tick = tick,
        panes = panes,
        find = find,
        toasts = toasts,
        closed = closed,
        moves = moves,
        opened = opened,
        set_focus = function(id) focused_id = id end,
        get_focus = function() return focused_id end,
        set_repo_behavior = function(fn) git_repo_behavior = fn end,
        set_open_behavior = function(fn) git_open_behavior = fn end,
        set_layout = function(tab, l) layout_by_tab[tab] = l end,
        git_open_raw = function(fn) cx.git.open = fn end,
    }
end

-- 1. auto_open opens GitGraph directly below Projects, moves it down if needed, and keeps focus on Projects.
local e = make_env("w1")
table.insert(e.panes, { pane = 10, kind = "terminal", tab = 1, cwd = "/repo/alpha" })
table.insert(e.panes, { pane = 11, kind = "plugin", block = PANEL, tab = 1, cwd = "/repo/alpha" })
e.set_focus(11)
e.tick()

e.mod.auto_open(e.cx, 11, "/repo/alpha", 10)
local g1 = e.mod.git_for(e.cx, 11)
check(g1 ~= nil, "auto_open paired a GitGraph below Projects")
check(e.mod.is_paired(g1) == true and e.mod.is_paired(10) == false, "is_paired flags only paired GitGraph")
check(#e.moves == 1 and e.moves[1].a == g1 and e.moves[1].b == 11 and e.moves[1].dir == "down", "moved GitGraph directly below Projects")
check(e.get_focus() == 11, "auto_open kept focus on Projects")
for _, p in e.panes do
    check(not p.parked and p.tab ~= nil, "zero parked panes exist")
end

-- 2. Explicit toggle on the SAME repo closes the paired GitGraph and returns focus to Projects.
e.mod.toggle(e.cx, 11, "/repo/alpha", 10)
check(e.find(g1) == nil and e.mod.git_for(e.cx, 11) == nil, "toggling same repo hides bottom GitGraph")
check(e.find(11) ~= nil and e.get_focus() == 11, "Projects stayed open and focused")

-- 3. Explicit toggle re-opens GitGraph below Projects and focuses GitGraph; retargeting to another repo replaces bottom GitGraph.
e.mod.toggle(e.cx, 11, "/repo/alpha", 10)
local g2 = e.mod.git_for(e.cx, 11)
check(g2 ~= nil and e.get_focus() == g2, "explicit toggle opens GitGraph below and focuses it")

e.mod.toggle(e.cx, 11, "/repo/beta", 10)
local g3 = e.mod.git_for(e.cx, 11)
check(g3 ~= nil and g3 ~= g2 and e.find(g2) == nil, "toggling a different repo replaces the bottom GitGraph")

-- 4. Closing Projects automatically closes its paired GitGraph.
e.cx.layout:close(11)
e.hooks.pane_closed({ pane = 11 }, e.cx)
check(e.find(g3) == nil and e.mod.is_paired(g3) == false, "closing Projects closes its paired GitGraph")

-- 5. Non-Git folder: auto_open stays silent, explicit toggle shows info toast.
table.insert(e.panes, { pane = 12, kind = "plugin", block = PANEL, tab = 1, cwd = "/tmp/not-a-repo" })
e.set_focus(12)
e.mod.auto_open(e.cx, 12, "/tmp/not-a-repo", 10)
check(#e.toasts == 0 and e.mod.git_for(e.cx, 12) == nil, "auto_open is silent on non-git folder")
e.mod.toggle(e.cx, 12, "/tmp/not-a-repo", 10)
check(#e.toasts == 1 and e.toasts[1].text == "Not a Git repository", "explicit toggle warns on non-git folder")

-- 6. Pre-existing manual GitGraph is never hijacked or closed.
table.insert(e.panes, { pane = 975, kind = "git", tab = 1, path = "/repo/alpha" })
e.set_open_behavior(function(_repo, _opts)
    e.set_focus(975)
    return 975, nil
end)
e.mod.auto_open(e.cx, 12, "/repo/alpha", 10)
check(e.mod.git_for(e.cx, 12) == nil and e.mod.is_paired(975) == false, "pre-existing manual GitGraph is not hijacked")

-- 7. Reload + multi-window KV isolation.
local w1 = make_env("winA")
table.insert(w1.panes, { pane = 101, kind = "terminal", tab = 1, cwd = "/repo/a" })
table.insert(w1.panes, { pane = 102, kind = "plugin", block = PANEL, tab = 1, cwd = "/repo/a" })
w1.set_focus(102)
w1.tick()
w1.mod.auto_open(w1.cx, 102, "/repo/a", 101)
local w1_git = w1.mod.git_for(w1.cx, 102)
check(w1_git ~= nil, "winA paired GitGraph")

local w2 = make_env("winB")
table.insert(w2.panes, { pane = 201, kind = "terminal", tab = 1, cwd = "/repo/b" })
w2.set_focus(201)
w2.tick()
check(shared_kv["git-dock:v1"] ~= nil and shared_kv["git-dock:v1"]["winA"] ~= nil, "winB prune preserves winA KV bucket")

local w1_reloaded = make_env("winA")
table.insert(w1_reloaded.panes, { pane = 101, kind = "terminal", tab = 1, cwd = "/repo/a" })
table.insert(w1_reloaded.panes, { pane = 102, kind = "plugin", block = PANEL, tab = 1, cwd = "/repo/a" })
table.insert(w1_reloaded.panes, { pane = w1_git, kind = "git", tab = 1, path = "/repo/a" })
w1_reloaded.tick()
check(w1_reloaded.mod.git_for(w1_reloaded.cx, 102) == w1_git and w1_reloaded.mod.is_paired(w1_git), "reload restores paired GitGraph tracking")
check(w1_reloaded.mod.close_for_panel(w1_reloaded.cx, 102) == true and w1_reloaded.find(w1_git) == nil, "close_for_panel closes paired GitGraph after reload")

-- 8. Terminal cd following: same repo subdir is no-op, different repo switches, non-git hides silently,
--    re-entering a repo reopens, and terminal focus is always preserved.
local f = make_env("wFollow")
table.insert(f.panes, { pane = 301, kind = "terminal", tab = 1, cwd = "/repo/alpha" })
table.insert(f.panes, { pane = 302, kind = "plugin", block = PANEL, tab = 1, cwd = "/repo/alpha" })
f.set_focus(302)
f.tick()
f.mod.auto_open(f.cx, 302, "/repo/alpha", 301)
local fg1 = f.mod.git_for(f.cx, 302)
check(fg1 ~= nil, "initial auto_open paired GitGraph for follow test")
f.set_focus(301)
local opens_before = #f.opened
f.mod.follow(f.cx, 302, "/repo/alpha/sub/dir", 301)
check(f.mod.git_for(f.cx, 302) == fg1 and #f.opened == opens_before and f.get_focus() == 301, "cd inside same repo keeps existing GitGraph and terminal focus")
f.mod.follow(f.cx, 302, "/repo/beta", 301)
local fg2 = f.mod.git_for(f.cx, 302)
check(fg2 ~= nil and fg2 ~= fg1 and f.find(fg1) == nil and f.get_focus() == 301, "cd to another repo swaps GitGraph and preserves terminal focus")
f.mod.follow(f.cx, 302, "/tmp/not-a-repo", 301)
check(f.mod.git_for(f.cx, 302) == nil and f.find(fg2) == nil and #f.toasts == 0 and f.get_focus() == 301, "cd to non-git folder silently closes GitGraph without stealing focus")
check(f.mod.is_dismissed(302) == false, "auto-closing on non-git folder does not mark panel dismissed")
f.mod.follow(f.cx, 302, "/repo/alpha", 301)
local fg3 = f.mod.git_for(f.cx, 302)
check(fg3 ~= nil and f.get_focus() == 301, "cd back into a git repo silently reopens GitGraph below Projects")

-- 9. Manual close or toggle-off marks panel dismissed so later cd/focus does not pop GitGraph back open.
f.cx.layout:close(fg3)
f.hooks.pane_closed({ pane = fg3 }, f.cx)
check(f.mod.is_dismissed(302) == true, "manually closing paired GitGraph marks panel dismissed")
f.mod.follow(f.cx, 302, "/repo/beta", 301)
check(f.mod.git_for(f.cx, 302) == nil, "follow respects manual dismissal")
f.mod.toggle(f.cx, 302, "/repo/beta", 301)
local fg4 = f.mod.git_for(f.cx, 302)
check(fg4 ~= nil and f.mod.is_dismissed(302) == false, "explicit toggle clears dismissal and reopens GitGraph")
f.set_focus(301)
f.mod.follow(f.cx, 302, "/repo/alpha", 301)
local fg5 = f.mod.git_for(f.cx, 302)
check(fg5 ~= nil and fg5 ~= fg4 and f.get_focus() == 301, "follow resumes after explicit toggle reopen")
f.mod.toggle(f.cx, 302, "/repo/alpha", 301)
check(f.mod.git_for(f.cx, 302) == nil and f.mod.is_dismissed(302) == true, "explicit toggle off marks panel dismissed")
f.mod.follow(f.cx, 302, "/repo/beta", 301)
check(f.mod.git_for(f.cx, 302) == nil, "follow respects toggle-off dismissal")

-- 10. Async race: cd to non-git while git:open is in flight closes the stale newly spawned GitGraph.
local r = make_env("wRace")
table.insert(r.panes, { pane = 401, kind = "terminal", tab = 1, cwd = "/tmp/not-a-repo" })
table.insert(r.panes, { pane = 402, kind = "plugin", block = PANEL, tab = 1, cwd = "/tmp/not-a-repo" })
r.set_focus(401)
r.tick()
local deferred_open = nil
r.git_open_raw(function(_, repo, opts)
    return {
        next = function(_, fn)
            deferred_open = function()
                next_id += 1
                local gid = next_id
                table.insert(r.panes, { pane = gid, kind = "git", tab = 1, path = repo.root })
                fn(gid, nil, r.cx)
                return gid
            end
        end,
    }
end)
r.mod.follow(r.cx, 402, "/repo/alpha", 401)
check(deferred_open ~= nil, "in-flight git:open captured")
r.mod.follow(r.cx, 402, "/tmp/not-a-repo", 401)
local stale_gid = deferred_open()
check(r.find(stale_gid) == nil and r.mod.git_for(r.cx, 402) == nil, "superseded git:open closes its stale pane instead of leaking")
check(r.get_focus() == 401, "focus restored to terminal after superseded open")

-- 11. In-place repo upgrade (e.g. `task init` / `git init` without changing cwd):
--     recheck detects the new repo and opens GitGraph while keeping terminal focus;
--     already-paired or manually dismissed panels are skipped with zero repo lookups.
local u = make_env("wInit")
table.insert(u.panes, { pane = 501, kind = "terminal", tab = 1, cwd = "/work/proj" })
table.insert(u.panes, { pane = 502, kind = "plugin", block = PANEL, tab = 1, cwd = "/work/proj" })
u.set_focus(501)
u.tick()
local initialized, repo_calls = false, 0
u.set_repo_behavior(function(target)
    repo_calls += 1
    if initialized then return { root = target, branch = "main" }, nil end
    return nil, "not a git repository"
end)
u.mod.auto_open(u.cx, 502, "/work/proj", 501, 501)
check(u.mod.git_for(u.cx, 502) == nil and #u.toasts == 0, "before task init: non-git stays silent")
u.mod.recheck(u.cx, 502, "/work/proj", 501)
check(u.mod.git_for(u.cx, 502) == nil, "recheck before init stays silent")
initialized = true
u.mod.recheck(u.cx, 502, "/work/proj", 501)
local ug1 = u.mod.git_for(u.cx, 502)
check(ug1 ~= nil and u.get_focus() == 501, "after task init: recheck opens GitGraph below Projects and preserves focus")
local calls_when_paired = repo_calls
u.mod.recheck(u.cx, 502, "/work/proj", 501)
check(repo_calls == calls_when_paired, "recheck is a zero-cost no-op once paired")
u.cx.layout:close(ug1)
u.hooks.pane_closed({ pane = ug1 }, u.cx)
local calls_when_dismissed = repo_calls
u.mod.recheck(u.cx, 502, "/work/proj", 501)
check(repo_calls == calls_when_dismissed and u.mod.git_for(u.cx, 502) == nil, "recheck respects manual dismissal")

print("Git dock: " .. tostring(assertions) .. " assertions passed (no window)")
'''.replace("__SOURCE__", source)
    with tempfile.TemporaryDirectory() as tmp:
        file = Path(tmp) / "test.luau"
        file.write_text(fixture)
        return subprocess.run([runtime, str(file)], check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
