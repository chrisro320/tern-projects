#!/usr/bin/env python3
"""Exercise the window sidebar: one panel per tab, no moves or resizes on tab switches."""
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
    root = Path(__file__).resolve().parent.parent
    i18n_source = (root / "lib/i18n.luau").read_text(encoding="utf-8")
    source = (root / "lib/sidebar.luau").read_text(encoding="utf-8")
    assert 'local i18n = require("./i18n")' in source, "lib/sidebar.luau must import ./i18n"
    source = source.replace('local i18n = require("./i18n")', f"local i18n = (function()\n{i18n_source}\nend)()", 1)
    fixture = r'''
local assertions = 0
local function check(value, message)
    assert(value, message)
    assertions += 1
end

local kv, timers, hooks, files = {}, {}, {}, {}
local function encode_state(v)
    return string.format("%s\t%s\t%s\t%s\t%s", tostring(v.open), tostring(v.width or ""), tostring(v.share or ""), tostring(v.total or ""), tostring(v.side or ""))
end
local function decode_state(text)
    local o, w, sh, tot, side = string.match(text, "^(.-)\t(.-)\t(.-)\t(.-)\t(.*)$")
    local t = {open = o == "true"}
    if w and w ~= "" then t.width = tonumber(w) end
    if sh and sh ~= "" then t.share = tonumber(sh) end
    if tot and tot ~= "" then t.total = tonumber(tot) end
    if side and side ~= "" then t.side = side end
    return t
end
tern = {
    kv = {get = function(key) return kv[key] end, set = function(key, value) kv[key] = value end},
    json = {encode = encode_state, decode = decode_state},
    plugin = {data = "/test"},
    fs = {
        read = function(path) if files[path] == nil then error("missing") end return files[path] end,
        write = function(path, text) files[path] = text end,
    },
    timer = function(ms, fn)
        local handle = {ms = ms, fn = fn, cancelled = false}
        function handle:cancel() self.cancelled = true end
        table.insert(timers, handle)
        return handle
    end,
    on = function(name, fn) hooks[name] = fn end,
}

local PANEL = "tern-projects.panel"
local panes, tabs = {}, {{id = 1, session = 1}, {id = 2, session = 1}, {id = 3, session = 99}}
local next_pane, next_split = 100, 1
local focused = 1
local events, moves, ratios, created = {}, {}, {}, {}
local current_host = {id = 0, name = "local", kind = "local", sessions = {1}}
local block_types = {{kind = PANEL}}
local sent_messages, toasts, remote_cols_store, remote_panes = {}, {}, {}, {}

local function find_pane(id) for _, p in panes do if p.pane == id then return p end end end
local function find_tab(id) for _, t in tabs do if t.id == id then return t end end end
local TOTAL = 200
local window_total = TOTAL
local function sync_cols(tab, total)
    total = total or window_total
    local function walk(node, width)
        if not node then return end
        if node.pane then
            local p = find_pane(node.pane)
            if p then
                p.cols = width
                if p.block == PANEL then
                    if remote_panes[node.pane] then remote_cols_store[node.pane] = width
                    else files["/test/sidebar-cols-" .. node.pane] = tostring(width) end
                end
            end
            return
        end
        if node.split == "right" then
            local left = math.floor(width * (node.ratio or 0.5) + 0.5)
            walk(node[1], left); walk(node[2], width - left)
        else
            walk(node[1], width); walk(node[2], width)
        end
    end
    walk(tab.root, total)
end
local function contains(node, pane)
    if not node then return false end
    if node.pane then return node.pane == pane end
    return contains(node[1], pane) or contains(node[2], pane)
end
local function insert_beside(node, target, pane, dir, ratio)
    if node.pane then
        if node.pane ~= target then return node, false end
        local share = ratio or 0.5
        local split = {id = next_split, split = "right", ratio = (if dir == "right" then 1 - share else share)}
        next_split += 1
        if dir == "left" then split[1] = {pane = pane}; split[2] = {pane = target}
        else split[1] = {pane = target}; split[2] = {pane = pane} end
        return split, true
    end
    local a, ok = insert_beside(node[1], target, pane, dir, ratio)
    if ok then node[1] = a; return node, true end
    local b, ok2 = insert_beside(node[2], target, pane, dir, ratio)
    if ok2 then node[2] = b; return node, true end
    return node, false
end
local function remove_pane(node, pane)
    if node.pane then
        if node.pane == pane then return nil, true end
        return node, false
    end
    local a, ok = remove_pane(node[1], pane)
    if ok then
        if a == nil then return node[2], true end
        node[1] = a; return node, true
    end
    local b, ok2 = remove_pane(node[2], pane)
    if ok2 then
        if b == nil then return node[1], true end
        node[2] = b; return node, true
    end
    return node, false
end
local function set_ratio_in(node, split, ratio)
    if not node or node.pane then return false end
    if node.id == split then node.ratio = ratio; return true end
    return set_ratio_in(node[1], split, ratio) or set_ratio_in(node[2], split, ratio)
end

local cx
cx = {
    hosts = {
        current = function() return current_host end,
        send = function(_, host, data, _opts)
            table.insert(sent_messages, {host = host, op = data and data.op, pane = data and data.pane})
            local answer = {cols = remote_cols_store[data and data.pane] or 0}
            return { next = function(_, cb) cb(answer, nil, cx) end }
        end,
    },
    toast = function(_, level, text, sub) table.insert(toasts, {level = level, text = text, sub = sub}) end,
    new_block = function(_, kind, args, _how, opts)
        local tp = find_pane(opts.target)
        if not tp then return nil end
        local tab = find_tab(tp.tab)
        local id = next_pane; next_pane += 1
        table.insert(panes, {pane = id, block = kind, kind = "plugin", tab = tp.tab, cwd = args[2] or "", title = "Projects"})
        if current_host.kind ~= "local" then remote_panes[id] = true end
        local root, ok = insert_beside(tab.root, opts.target, id, opts.dir or "left", opts.ratio or 0.5)
        assert(ok, "insert beside target")
        tab.root = root
        sync_cols(tab)
        table.insert(created, {pane = id, tab = tp.tab, args = args, ratio = opts.ratio, dir = opts.dir})
        return id
    end,
    layout = {
        set_ratio = function(_, tab, split, ratio)
            local t = find_tab(tab)
            if not t or not set_ratio_in(t.root, split, ratio) then return false end
            table.insert(ratios, {tab = tab, split = split, ratio = ratio})
            sync_cols(t)
            return true
        end,
        move = function(_, pane, target, dir)
            local p, tp = find_pane(pane), find_pane(target)
            if not p or not tp then return false end
            local from, to = find_tab(p.tab), find_tab(tp.tab)
            from.root = remove_pane(from.root, pane)
            local root, ok = insert_beside(to.root, target, pane, dir, 0.5)
            if not ok then return false end
            to.root = root; p.tab = tp.tab
            sync_cols(from); sync_cols(to)
            table.insert(moves, {pane = pane, target = target, dir = dir, tab = tp.tab})
            return true
        end,
        close = function(_, pane)
            local p = find_pane(pane)
            if not p then return end
            local tab = p.tab
            local t = find_tab(tab)
            if t then t.root = remove_pane(t.root, pane) end
            for i, x in panes do if x.pane == pane then table.remove(panes, i); break end end
            if focused == pane then
                local nextp = nil
                for _, x in panes do if x.tab == tab then nextp = x.pane; break end end
                focused = nextp or (panes[1] and panes[1].pane)
            end
            if t then sync_cols(t) end
        end,
        split = function(_, target, dir, launch)
            local tp = find_pane(target)
            if not tp then return nil end
            local id = next_pane; next_pane += 1
            table.insert(panes, {pane = id, block = launch.block, kind = "plugin", tab = tp.tab, cwd = launch.args[2] or "", title = "Projects"})
            local t = find_tab(tp.tab)
            t.root = insert_beside(t.root, target, id, dir, 0.5)
            sync_cols(t)
            table.insert(created, {pane = id, tab = tp.tab, args = launch.args})
            return id
        end,
        focus = function(_, pane) focused = pane end,
    },
    session = {
        panes = function() return panes end,
        tabs = function() return tabs end,
        focused = function() return focused end,
        tab_of = function(_, pane) local p = find_pane(pane); return p and p.tab end,
        layout = function(_, tab)
            local t = find_tab(tab)
            if not t then return nil end
            return {tab = tab, root = t.root, floats = {}, zoomed = false, focus = focused or 0}
        end,
        event = function(_, pane, ev) table.insert(events, {pane = pane, act = ev.act, value = ev.value}) end,
        block_types = function() return block_types end,
    },
}

local function run_timer(ms)
    for i = 1, #timers do
        local t = timers[i]
        if not t.cancelled and t.ms == ms then
            table.remove(timers, i)
            t.fn(cx)
            return true
        end
    end
    return false
end
local function run_soon()
    local count = 0
    while run_timer(0) do count += 1; assert(count < 20, "timer loop") end
end
local function run_settle()
    for _ = 1, 8 do
        local ran = false
        while run_timer(150) do ran = true end
        if not ran then break end
    end
end
local function take()
    local out = events
    events = {}
    return out
end
local function has(list, pane, act)
    for _, ev in list do if ev.pane == pane and ev.act == act then return true end end
    return false
end
local function near(a, b) return type(a) == "number" and math.abs(a - b) < 0.002 end
local function saved_state() return decode_state(files["/test/sidebar-window.json"] or "true\t\t\t\t") end

panes = {
    {pane = 1, block = "terminal", kind = "terminal", tab = 1, cwd = "/one"},
    {pane = 2, block = "terminal", kind = "terminal", tab = 2, cwd = "/two"},
    {pane = 3, block = "terminal", kind = "terminal", tab = 3, cwd = "/remote"},
}
tabs[1].root = {pane = 1}
tabs[2].root = {pane = 2}
tabs[3].root = {pane = 3}
for _, t in tabs do sync_cols(t) end

local function load_sidebar()
    return (function()
__SOURCE__
    end)()
end
local sidebar = load_sidebar()
sidebar.start()
check(run_timer(1200), "the startup tick runs")
run_settle()
-- Every tab gets its own panel at the left edge; the shown tab's panel is active, hidden tabs' passive.
check(#created == 2, "one panel per local tab; remote host tabs are skipped")
check(tabs[3].root.pane == 3 and #tabs[3].root == 0, "the remote tab is left untouched")
check(created[1].tab == 1 and created[2].tab == 2, "each panel lands in its own tab")
check(created[1].args[3] == "" and created[2].args[3] == "passive", "only the shown tab's panel starts active")
local p1, p2 = created[1].pane, created[2].pane
check(tabs[1].root.split == "right" and tabs[1].root[1].pane == p1, "tab 1's panel is the leftmost pane")
check(tabs[2].root.split == "right" and tabs[2].root[1].pane == p2, "tab 2's panel is the leftmost pane")
check(near(tabs[1].root.ratio, 64 / TOTAL), "a new panel settles at the saved 64-column width")
local initial = take()
check(has(initial, p1, "sidebar-sync"), "the shown tab's panel is synced and activated")
check(#moves == 0, "no pane moves")

-- Panels report their live columns; the window writes the share once, not by stepping cells.
focused = 1
ratios = {}
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
check(#ratios == 0 and #moves == 0, "panels settled at the saved width need no ratio write")
-- Window widens: panels report 80 columns at the same share; the window restores the saved 64 in one ratio write per tab.
window_total = 250
for _, t in ipairs(tabs) do sync_cols(t) end
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
check(#ratios == 2, "one ratio write per tab panel")
for _, r in ratios do check(near(r.ratio, 64 / 250), "the ratio targets the saved 64 columns") end
check(#moves == 0, "resizing never moves a pane")
window_total = TOTAL
for _, t in ipairs(tabs) do sync_cols(t) end
ratios = {}
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
check(#ratios == 2, "restoring the saved width writes each panel once")
ratios = {}
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
check(#ratios == 0, "a settled width is left alone")

-- Switching tabs neither moves nor resizes a pane; only the active panel changes.
take()
focused = 2
hooks.focus({pane = 2, tab = 2}, cx); run_soon()
local switched = take()
check(#moves == 0 and #ratios == 0 and #created == 2, "switching tabs leaves every layout untouched")
check(has(switched, p1, "sidebar-inactive"), "the previous tab's panel is deactivated")
check(has(switched, p2, "sidebar-sync"), "the new tab's panel is synced and activated")
take()
focused = 1
hooks.focus({pane = 1, tab = 1}, cx); run_soon()
switched = take()
check(#moves == 0 and #ratios == 0, "switching back leaves every layout untouched")
check(has(switched, p2, "sidebar-inactive") and has(switched, p1, "sidebar-sync"), "the active panel follows the shown tab")

-- Hiding removes the panels in every tab; showing recreates them in every tab.
sidebar.hide(cx)
check(#panes == 3, "hiding closes every tab's panel")
check(saved_state().open == false, "hiding is remembered")
sidebar.show(cx, "search", "/one")
local shown = created[#created - 1]
check(shown and shown.args[1] == "search", "showing creates the panel in the requested mode")
check(#panes == 5, "showing recreates a panel in every tab")
local new_p1 = created[#created - 1].pane
local new_p2 = created[#created].pane
check(created[#created].args[3] == "passive", "a panel in a hidden tab starts passive")
local show_events = take()
check(has(show_events, new_p1, "sidebar-sync") and has(show_events, new_p1, "open=search:/one"), "the shown panel is synced and switched to the mode")

-- Closing a panel while its tab stays open hides the sidebar everywhere.
cx.layout:close(new_p2)
hooks.pane_closed({pane = new_p2}, cx); run_soon()
check(saved_state().open == false, "closing a panel hides the sidebar")
check(#panes == 3, "the other tabs' panels close too")

-- A width changed in one tab propagates to the other tabs' panels.
sidebar.show(cx, "projects", "/one")
local a, b = created[#created - 1].pane, created[#created].pane
focused = 1
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
focused = 2
hooks.focus({pane = 2, tab = 2}, cx); run_soon(); run_settle()
ratios = {}
local split2 = tabs[2].root.id
tabs[2].root.ratio = 0.35
sync_cols(tabs[2])
hooks.split_resized({tab = 2, split = split2, ratio = 0.35}, cx); run_soon(); run_settle()
check(saved_state().width == 70, "a dragged width is remembered in columns")
check(#ratios == 1 and ratios[1].tab == 1 and near(ratios[1].ratio, 0.35), "the new share applies to the other tab's panel")
check(#moves == 0, "no move was ever needed")

-- A background tab's panel keeps its old reported width until shown. Visiting it
-- after a drag must use the known window total instead of correcting the stale width.
files["/test/sidebar-cols-" .. a] = "64"
ratios = {}
focused = 1
hooks.focus({pane = 1, tab = 1}, cx); run_soon(); run_settle()
check(#ratios == 0, "visiting a tab with a stale panel width does not resize it")
check(#moves == 0, "no move on the stale-width tab switch")

-- Remote host: the panel lives on the remote host, and its width comes from that host's host half.
current_host = {id = 1, name = "devbox", kind = "remote", sessions = {99}}
block_types = {{kind = PANEL}}
created, events, ratios, moves, sent_messages, toasts = {}, {}, {}, {}, {}, {}
focused = 3
sidebar.show(cx, "projects", "/remote")
check(#created == 1 and created[1].tab == 3, "showing on a remote host creates a panel in its tab")
local rp = created[1].pane
check(tabs[1].root.split ~= nil and tabs[2].root.split ~= nil, "remote host panels do not touch local tabs")
hooks.focus({pane = rp, tab = 3}, cx); run_soon(); run_settle()
check(#sent_messages >= 1 and sent_messages[1].host == 1, "remote panel width is requested from the host half")
check(not files["/test/sidebar-cols-" .. rp], "remote panel width is not read from a local file")
check(tabs[3].root.split == "right" and tabs[3].root[1].pane == rp, "remote tab's panel is leftmost")

-- A remote host without the plugin host half gets an actionable message.
block_types = {}
created, toasts = {}, {}
check(sidebar.show(cx, "projects", "/remote") == nil, "missing remote host half refuses to show")
check(#created == 0, "no panel is created without the remote host half")
check(#toasts == 1 and string.find(toasts[1].text, "isn't available on devbox", 1, true) ~= nil, "remote host toast explains how to install")
local function settle_all()
    for _ = 1, 10 do
        run_soon()
        run_settle()
        run_timer(250)
    end
    run_soon()
    run_settle()
end

local function panel_in(tab_id)
    for _, p in ipairs(panes) do if p.block == PANEL and p.tab == tab_id then return p.pane end end
    return nil
end

local function on_side(tree, pane, side)
    local idx = if side == "right" then 2 else 1
    local node = tree
    while node and not node.pane do
        if node.split == "right" then
            if not contains(node[idx], pane) then return false end
            node = node[idx]
        elseif contains(node[1], pane) then
            node = node[1]
        elseif contains(node[2], pane) then
            node = node[2]
        else
            return false
        end
    end
    return node ~= nil and node.pane == pane
end

local function user_move(pane, target, dir)
    local tp = find_pane(target)
    local t = find_tab(tp.tab)
    t.root = remove_pane(t.root, pane)
    local root, ok = insert_beside(t.root, target, pane, dir, 0.5)
    assert(ok, "user move target exists")
    t.root = root
    sync_cols(t)
end

local function reset_local(json_side, kv_side)
    timers = {}
    panes = {
        {pane = 1, block = "terminal", kind = "terminal", tab = 1, cwd = "/one"},
        {pane = 2, block = "terminal", kind = "terminal", tab = 2, cwd = "/two"},
        {pane = 3, block = "terminal", kind = "terminal", tab = 3, cwd = "/remote"},
    }
    tabs[1].root = {pane = 1}
    tabs[2].root = {pane = 2}
    tabs[3].root = {pane = 3}
    focused = 1
    current_host = {id = 0, name = "local", kind = "local", sessions = {1}}
    block_types = {{kind = PANEL}}
    kv = {}
    if kv_side ~= nil then kv["panel-side:v1"] = kv_side end
    files = {}
    if json_side ~= nil then
        files["/test/sidebar-window.json"] = encode_state({open = true, width = 64, share = 0.32, total = 200, side = json_side})
    end
    for _, t in ipairs(tabs) do sync_cols(t) end
    moves, ratios, created, events, toasts, sent_messages = {}, {}, {}, {}, {}, {}
    local sb = load_sidebar()
    sb.start()
    run_timer(1200)
    settle_all()
    moves = {}
    ratios = {}
    return sb
end

local sb_left = reset_local(nil, nil)
local lp1 = panel_in(1)
local lp2 = panel_in(2)
check(lp1 ~= nil and lp2 ~= nil, "default startup creates left panels")
check(on_side(tabs[1].root, lp1, "left") and on_side(tabs[2].root, lp2, "left"), "default startup pins left")
check(saved_state().side == "left", "default saved side is left")
check(find_pane(lp1).cols == 64, "left panel opens at saved 64 columns")

user_move(lp1, 1, "right")
hooks.focus({pane = lp1, tab = 1}, cx)
settle_all()
check(on_side(tabs[1].root, lp1, "right"), "dragging the shown panel to the right edge keeps it on the right")
check(on_side(tabs[2].root, lp2, "right"), "the other tab's panel follows to the right edge")
check(saved_state().side == "right", "moving to the right edge persists side=right")
check(saved_state().width == 64, "changing side does not overwrite the saved column width")
check(find_pane(lp1).cols == 64 and find_pane(lp2).cols == 64, "right panels settle at 64 columns, not inverted width")
check(find_pane(1).cols == 136 and find_pane(2).cols == 136, "terminals keep the remaining width beside right panels")

moves = {}
focused = 2
hooks.focus({pane = 2, tab = 2}, cx)
settle_all()
focused = 1
hooks.focus({pane = 1, tab = 1}, cx)
settle_all()
check(on_side(tabs[1].root, lp1, "right") and on_side(tabs[2].root, lp2, "right"), "tab switches never bounce right panels back left")
check(#moves == 0, "settled right panels need no further moves")

sb_left.hide(cx)
sb_left.show(cx, "projects", "/one")
local rp1, rp2 = panel_in(1), panel_in(2)
check(rp1 ~= nil and rp2 ~= nil and rp1 ~= lp1, "toggle hide/show recreates panels")
check(on_side(tabs[1].root, rp1, "right") and on_side(tabs[2].root, rp2, "right"), "reopened panels land on the remembered right side")
check(created[#created].dir == "right", "reopen passes dir=right to new_block")
settle_all()
check(find_pane(rp1).cols == 64, "reopened right panel returns to 64 columns")

timers = {}
local sb_restart = load_sidebar()
sb_restart.start()
run_timer(1200)
settle_all()
check(saved_state().side == "right" and on_side(tabs[1].root, panel_in(1), "right"), "a fresh window load keeps the saved right side")

local sb_right_boot = reset_local("right", nil)
check(sb_right_boot ~= nil and on_side(tabs[1].root, panel_in(1), "right") and on_side(tabs[2].root, panel_in(2), "right"), "side=right in sidebar-window.json opens directly on the right")
check(find_pane(panel_in(1)).cols == 64, "side=right startup panel is 64 columns wide")

reset_local(nil, "right")
check(saved_state().side == "right" and on_side(tabs[1].root, panel_in(1), "right"), "legacy panel-side:v1=right migrates into sidebar-window.json")

reset_local(nil, "up")
check(saved_state().side == "left" and on_side(tabs[1].root, panel_in(1), "left"), "legacy vertical side falls back to left")

reset_local("right", nil)
local mid_p = panel_in(1)
table.insert(panes, {pane = 50, block = "terminal", kind = "terminal", tab = 1, cwd = "/one"})
local s1 = next_split
next_split += 1
local s2 = next_split
next_split += 1
tabs[1].root = {split = "right", id = s1, ratio = 0.4, [1] = {pane = 50}, [2] = {split = "right", id = s2, ratio = 0.5, [1] = {pane = mid_p}, [2] = {pane = 1}}}
sync_cols(tabs[1])
hooks.split_resized({tab = 1, split = s2, ratio = 0.5}, cx)
settle_all()
local mid_moves = 0
for _, m in ipairs(moves) do if m.pane == mid_p then mid_moves += 1 end end
check(mid_moves == 0 and tabs[1].root[2].id == s2 and tabs[1].root[2][1].pane == mid_p, "a shown panel dropped away from the outer edge stays exactly where placed (no move, no resize)")
check(near(tabs[1].root[2].ratio, 0.5), "an inner-dropped shown panel's split ratio is untouched")
check(saved_state().side == "right", "an inner drop keeps the last outer side remembered for future opens")
check(run_timer(1200), "safety tick runs while panel is off outer edge")
settle_all()
local moves_of_mid_again = 0
for _, m in ipairs(moves) do if m.pane == mid_p then moves_of_mid_again += 1 end end
check(moves_of_mid_again == 0, "the periodic safety tick never moves a shown panel back to a side")

user_move(panel_in(1), 50, "left")
hooks.focus({pane = panel_in(1), tab = 1}, cx)
settle_all()
check(on_side(tabs[1].root, panel_in(1), "left"), "dragging the right-docked panel to the left edge switches back to left")
check(saved_state().side == "left", "switching back to left is persisted")
check(on_side(tabs[2].root, panel_in(2), "left"), "other tabs follow the switch back to left")

print("Sidebar: " .. tostring(assertions) .. " assertions passed (no terminal or window)")
'''.replace("__SOURCE__", source)
    with tempfile.TemporaryDirectory(prefix="sidebar-") as directory:
        file = Path(directory) / "sidebar.luau"
        file.write_text(fixture)
        return subprocess.run([runtime, str(file)], check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
