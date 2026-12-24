import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runtime", default="luau")
    args = parser.parse_args()
    runtime = shutil.which(args.runtime)
    if runtime is None:
        parser.error(f"Luau runtime not found: {args.runtime}")
    root = Path(__file__).resolve().parent.parent
    names = ("textfield", "input")
    def source_text(name: str) -> str:
        text = (root / "lib" / (name + ".luau")).read_text(encoding="utf-8")
        return text.replace('require("./textfield")', "...") if name == "input" else text
    sources = "local sources = {\n" + "".join(
        f"[{json.dumps(name)}] = {json.dumps(source_text(name), ensure_ascii=False)},\n"
        for name in names
    ) + "}\n"
    fixture = r'''
local loaded = {}
local function load_module(name)
    if loaded[name] then return loaded[name] end
    local chunk = assert(loadstring(sources[name]))
    local value = chunk(if name == "input" then load_module("textfield") else nil)
    loaded[name] = value
    return value
end
local tf = load_module("textfield")
local input = load_module("input")

local assertions = 0
local function check(cond, msg)
    assert(cond, msg)
    assertions += 1
end

local c0, p0 = input.take_clipboard()
check(c0 == nil and p0 == false, "initial clipboard state is empty")

local field = tf.new("Hello world")
local handled, all = input.key(field, false, {name = "a", ctrl = true}, "linux")
check(handled and all and field.cur == #field.text, "Ctrl+A selects field")

local text_before = field.text
handled, all = input.key(field, true, {name = "c", ctrl = true}, "linux")
check(handled and all and field.text == text_before, "Ctrl+C with select-all keeps text and selection")
local copied, want_paste = input.take_clipboard()
check(copied == text_before and want_paste == false, "take_clipboard returns copied text once")
local c_again, p_again = input.take_clipboard()
check(c_again == nil and p_again == false, "clipboard action is consumed once")

input.key(field, false, {name = "x", ctrl = true}, "linux")
local c_nosel = input.take_clipboard()
check(c_nosel == nil and field.text == text_before, "Ctrl+X without select-all does not copy or cut")

input.key(field, true, {name = "x", ctrl = true}, "linux")
local cut_text, cut_paste = input.take_clipboard()
check(cut_text == text_before and cut_paste == false and field.text == "" and input.take_clipboard() == nil, "Ctrl+X with select-all cuts text and resets selection")

field = tf.new("Replace me")
handled, all = input.key(field, true, {name = "v", ctrl = true}, "linux")
check(handled and all, "Ctrl+V marks paste pending without losing selection before paste key arrives")
local vc, vp = input.take_clipboard()
check(vc == nil and vp == true, "Ctrl+V sets paste flag for window route")
handled, all = input.key(field, all, {name = "paste", text = "貼上"}, "linux")
check(handled and field.text == "貼上" and all == false, "returned paste key replaces selected text with multibyte content")

field = tf.new("MacField")
input.key(field, true, {name = "v", meta = true}, "macos")
local _, mac_paste = input.take_clipboard()
check(mac_paste == true, "Cmd+V on macOS requests paste")
input.key(field, true, {name = "v", ctrl = true}, "macos")
local _, mac_ctrl_paste = input.take_clipboard()
check(mac_ctrl_paste == false, "Ctrl+V on macOS is not treated as Cmd+V")
input.key(field, true, {name = "c", meta = true}, "macos")
local mac_copy = input.take_clipboard()
check(mac_copy == "MacField", "Cmd+C on macOS copies select-all field")

local ufield = tf.new("Hello 世界")
local utf16_len = tf.utf16({text = ufield.text, cur = #ufield.text})
check(utf16_len == 8 and #ufield.text == 12, "fixture UTF-16 length and UTF-8 byte length differ as expected")
local moved = input.edit(ufield, {from = 6, to = 6, cursor = 6, len = utf16_len, text = ""})
check(moved and ufield.text == "Hello 世界" and ufield.cur == 6, "native caret edit event moves byte cursor across multibyte boundary without changing text")
local inserted = input.edit(ufield, {from = 6, to = 6, cursor = 7, len = utf16_len, text = "A"})
check(inserted and ufield.text == "Hello A世界" and ufield.cur == 7, "native edit inserts text at placed caret and advances byte cursor")
local before_stale = ufield.text
local rejected = input.edit(ufield, {from = 0, to = 0, cursor = 0, len = 3, text = "X"})
check(not rejected and ufield.text == before_stale, "stale edit event with mismatched len is rejected")

print("Input keys: " .. tostring(assertions) .. " assertions passed (no window or network)")
'''
    with tempfile.TemporaryDirectory(prefix="tern-input-keys-") as temp:
        script = Path(temp) / "test_input_keys.luau"
        script.write_text(sources + fixture, encoding="utf-8")
        return subprocess.run([runtime, str(script)], check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
