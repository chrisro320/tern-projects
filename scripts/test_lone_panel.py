#!/usr/bin/env python3
"""Exercise the window rule that closes a Projects panel left alone in its tab."""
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
    source = (Path(__file__).resolve().parent.parent / "lib/lone-panel.luau").read_text()
    fixture = r'''
local assertions = 0
local function check(value, message)
    assert(value, message)
    assertions += 1
end
local hooks, timers = {}, {}
tern = {on = function(name, fn) hooks[name] = fn end, timer = function(_ms, fn) table.insert(timers, fn) end}
local PANEL = "tern-projects.panel"
local panes, closed = {}, {}
local function find(id) for i, p in panes do if p.pane == id then return p, i end end end
local function remove(id) local _, i = find(id); table.remove(panes, i) end
local cx = {
    session = {panes = function() return panes end},
    layout = {close = function(_, id) table.insert(closed, id); remove(id) end},
}
local function take() local out = closed; closed = {}; return out end
local function was_closed(list, id) return #list == 1 and list[1] == id end
local function focus(id) hooks.focus({pane = id}, cx) end
local function close(id) remove(id); hooks.pane_closed({pane = id}, cx) end
local function tick() local due = timers; timers = {}; for _, fn in due do fn(cx) end end
local function load(companion)
    hooks, timers = {}, {}
    local lone = (function()
__SOURCE__
    end)()
    lone.start(companion)
    return lone
end

load()
panes = {
    {pane = 100, kind = "plugin", block = PANEL, tab = 1},
    {pane = 1, kind = "terminal", tab = 1},
    {pane = 200, kind = "plugin", block = PANEL, tab = 2},
    {pane = 2, kind = "agent", tab = 2},
    {pane = 300, kind = "plugin", block = PANEL, tab = 3},
    {pane = 3, kind = "terminal", tab = 3},
    {pane = 400, kind = "plugin", block = PANEL, tab = 4},
    {pane = 4, kind = "terminal", tab = 4},
    {pane = 5, kind = "terminal", tab = 4},
    {pane = 500, kind = "plugin", block = PANEL, tab = 5},
    {pane = 6, kind = "terminal", tab = 5},
    {pane = 600, kind = "plugin", block = PANEL, tab = 6},
    {pane = 601, kind = "plugin", block = PANEL, tab = 6},
    {pane = 7, kind = "terminal", tab = 6},
    {pane = 800, kind = "plugin", block = PANEL, tab = 8},
    {pane = 8, kind = "file", tab = 8},
    {pane = 9, kind = "terminal", tab = 8},
}
focus(1)
check(#take() == 0, "panels with company stay")

close(1)
check(was_closed(take(), 100), "closing the tab's last terminal closes its panel")

local parked = find(2); parked.tab = nil; parked.parked = true
focus(200)
check(was_closed(take(), 200), "parking the tab's last agent closes its panel")

find(3).tab = 9
hooks.tab_created({tab = 9}, cx)
check(was_closed(take(), 300), "moving the tab's last terminal to another tab closes its panel")

close(5)
check(#take() == 0, "a panel keeps its tab while another terminal remains")

find(500).tab = 10
focus(500)
check(#take() == 0 and find(500) ~= nil, "a panel the user moved into a tab of its own stays")
focus(6)
check(#take() == 0, "its old tab keeps the terminal")

close(7)
local both = take()
check(#both == 2 and find(600) == nil and find(601) == nil, "two panels without a terminal both close")

close(9)
check(#take() == 0, "any other block, not only a shell, keeps the panel")

close(400)
check(#take() == 0, "closing a panel itself closes nothing else")

-- After a plugin reload nothing is remembered: a panel already alone is left as it is.
load()
table.insert(panes, {pane = 700, kind = "plugin", block = PANEL, tab = 7})
focus(700)
check(#take() == 0 and find(700) ~= nil, "a panel already alone after a reload stays")
-- A panel seen with company after a reload closes once that company leaves.
table.insert(panes, {pane = 11, kind = "terminal", tab = 7})
hooks.pane_created({pane = 11}, cx)
close(11)
check(was_closed(take(), 700), "a panel seen with company after a reload closes once alone")
-- A reload seeds panels that still share their tab, so the first event can already close one.
load()
panes = {{pane = 900, kind = "plugin", block = PANEL, tab = 9}, {pane = 12, kind = "terminal", tab = 9}}
tick()
close(12)
check(was_closed(take(), 900), "a panel seeded after a reload closes on the next event")
-- A move that keeps focus sends no event; the slow sweep still closes the panel it left alone.
panes = {{pane = 910, kind = "plugin", block = PANEL, tab = 10}, {pane = 13, kind = "terminal", tab = 10}}
hooks.pane_created({pane = 910}, cx)
find(13).tab = 11
tick()
check(was_closed(take(), 910), "a background move is caught by the slow sweep")
tick()
check(#timers == 0, "the slow sweep stops once the window has no Projects panel")
-- A GitGraph paired beneath Projects does not count as independent company when the terminal closes.
load(function(id) return id == 922 end)
panes = {
    {pane = 920, kind = "plugin", block = PANEL, tab = 12},
    {pane = 921, kind = "terminal", tab = 12},
    {pane = 922, kind = "git", tab = 12},
}
tick()
close(921)
check(was_closed(take(), 920), "closing the last terminal closes Projects even while its paired GitGraph is open")
-- An unrelated manual GitGraph still keeps Projects open.
panes = {
    {pane = 930, kind = "plugin", block = PANEL, tab = 13},
    {pane = 931, kind = "terminal", tab = 13},
    {pane = 932, kind = "git", tab = 13},
}
focus(931)
close(931)
check(#take() == 0, "an unrelated manual GitGraph keeps Projects open")
-- Parking the last terminal saves sidebar state and restores it when that terminal unparks.
local saved_parks, restored_parks = {}, {}
load({
    is_companion = function(id) return id == 942 end,
    on_park_close = function(_cx, panel, parked_pane, tab)
        table.insert(saved_parks, {panel = panel, parked = parked_pane, tab = tab})
        return {mode = "workspaces", had_git = true}
    end,
    on_unpark_restore = function(_cx, pane, saved)
        table.insert(restored_parks, {pane = pane.pane, tab = pane.tab, saved = saved})
    end,
})
panes = {
    {pane = 940, kind = "plugin", block = PANEL, tab = 14},
    {pane = 941, kind = "terminal", tab = 14},
    {pane = 942, kind = "git", tab = 14},
}
tick()
local p941 = find(941); p941.tab = nil; p941.parked = true
focus(940)
check(was_closed(take(), 940), "parking the last terminal still closes its Projects panel")
check(#saved_parks == 1 and saved_parks[1].panel == 940 and saved_parks[1].parked == 941, "on_park_close captured parked terminal")
check(#timers > 0, "polling stays active while a parked pane awaits restore")
-- Unparking into a fresh tab without Projects triggers on_unpark_restore once.
p941.parked = false; p941.tab = 15
focus(941)
check(#restored_parks == 1 and restored_parks[1].pane == 941 and restored_parks[1].tab == 15 and restored_parks[1].saved.had_git == true, "unparking restores sidebar state once")
focus(941)
check(#restored_parks == 1, "restore is one-shot")
-- Unparking into a tab that ALREADY has a Projects panel does not duplicate it.
panes = {
    {pane = 950, kind = "plugin", block = PANEL, tab = 16},
    {pane = 951, kind = "terminal", tab = 16},
    {pane = 960, kind = "plugin", block = PANEL, tab = 17},
    {pane = 961, kind = "terminal", tab = 17},
}
tick()
local p951 = find(951); p951.tab = nil; p951.parked = true
focus(950)
check(was_closed(take(), 950), "parking second terminal closes its panel")
p951.parked = false; p951.tab = 17
focus(951)
check(#restored_parks == 1, "unparking into a tab that already has Projects does not open a duplicate")
print("Lone panel: " .. tostring(assertions) .. " assertions passed (no window)")
'''.replace("__SOURCE__", source)
    with tempfile.TemporaryDirectory(prefix="lone-panel-") as directory:
        file = Path(directory) / "lone-panel.luau"
        file.write_text(fixture)
        return subprocess.run([runtime, str(file)], check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
