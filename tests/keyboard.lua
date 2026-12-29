local core = require "core"
local config = require "core.config"
local keymap = require "core.keymap"
local test = require "core.test"
local terminal = require "plugins.terminal"

local alt = PLATFORM == "Mac OS X" and "option" or "alt"

test.describe("focused terminal keyboard", function()
  test.before_each(function(ctx)
    ctx.previous_view, ctx.mods = core.active_view, keymap.modkeys
    ctx.omitted = config.plugins.terminal.omit_escapes
    ctx.popup = core.root_view.on_key_pressed
    ctx.saved = {}
    ctx.bind = function(stroke, actions)
      ctx.saved[#ctx.saved + 1] = {stroke, keymap.map[stroke]}
      keymap.map[stroke] = actions
    end
    ctx.view = terminal.class({shell = "DUMMY"})
    ctx.view.size.x, ctx.view.size.y = 400, 180
    ctx.view:update()
    ctx.view.input = function(_, bytes) ctx.bytes = bytes end
    core.set_active_view(ctx.view)
  end)
  test.after_each(function(ctx)
    for i = #ctx.saved, 1, -1 do
      local binding = ctx.saved[i]
      keymap.map[binding[1]] = binding[2]
    end
    keymap.modkeys = ctx.mods
    config.plugins.terminal.omit_escapes = ctx.omitted
    if ctx.original_root then core.root_view = ctx.original_root end
    core.root_view.on_key_pressed = ctx.popup
    ctx.view:close()
    core.set_active_view(ctx.previous_view)
  end)

  test.test("delivers Alt and modified editing keys to the PTY", function(ctx)
    local cases = {
      {"x", {[alt] = true}, "\27x"}, {"x", {[alt] = true, shift = true}, "\27X"},
      {"x", {[alt] = true, ctrl = true}, "\27\24"}, {"left", {[alt] = true}, "\27[1;3D"},
      {"right", {shift = true}, "\27[1;2C"}, {"tab", {shift = true}, "\27[Z"},
      {"h", {ctrl = true}, "\8"}, {"j", {ctrl = true}, "\n"}, {"space", {ctrl = true}, "\0"},
      {"return", {shift = true}, "\27[27;2;13~"}, {"insert", {}, "\27[2~"},
      {"f3", {shift = true}, "\27[13;2~"}, {"f12", {}, "\27[24~"}
    }
    for _, case in ipairs(cases) do
      keymap.modkeys, ctx.bytes = case[2], nil
      test.ok(keymap.on_key_pressed(case[1]))
      test.equal(ctx.bytes, case[3], case[1])
    end
    ctx.view.terminal:input("\27=")
    test.ok(keymap.on_key_pressed("keypad enter"))
    test.equal(ctx.bytes, "\27OM")
  end)

  test.test("keeps editor bindings outside the focused PTY and honors exemptions", function(ctx)
    local host = 0
    local function editor_action() host = host + 1 end
    ctx.bind(alt.."+x", {editor_action})
    keymap.modkeys = {[alt] = true}
    test.ok(keymap.on_key_pressed("x"))
    test.equal(host, 0)
    test.equal(ctx.bytes, "\27x")
    config.plugins.terminal.omit_escapes = "^"..alt.."%+x$"
    test.ok(keymap.on_key_pressed("x"))
    test.equal(host, 1)
    ctx.bind("ctrl+tab", {editor_action})
    keymap.modkeys = {ctrl = true}
    test.ok(keymap.on_key_pressed("tab"))
    test.equal(host, 2)
    ctx.bind("ctrl+shift+o", {editor_action})
    keymap.modkeys = {ctrl = true, shift = true}
    test.ok(keymap.on_key_pressed("o"))
    test.equal(host, 3)
    config.plugins.terminal.omit_escapes = nil
    core.set_active_view(ctx.previous_view)
    keymap.modkeys = {[alt] = true}
    test.ok(keymap.on_key_pressed("x"))
    test.equal(host, 4)
  end)

  test.test("lets floating UI handle keys first and uses SDL for printable text", function(ctx)
    keymap.modkeys = {[alt] = true}
    core.root_view.on_key_pressed = function(_, stroke) return stroke == alt.."+x" end
    test.ok(keymap.on_key_pressed("x"))
    test.equal(ctx.bytes, nil)
    ctx.bind("x", {function() error("plain typing reached the editor keymap") end})
    keymap.modkeys = {}
    test.not_ok(keymap.on_key_pressed("x"))
    keymap.modkeys = {altgr = true}
    test.not_ok(keymap.on_key_pressed("x"))
    ctx.view:on_text_input("é")
    test.equal(ctx.bytes, "é")
  end)

  test.test("Ctrl+wheel follows the application's current mouse tracking mode", function(ctx)
    local RootView = require "core.rootview"
    local scale = require "plugins.scale"
    ctx.original_root = core.root_view
    core.root_view = RootView()
    local root, view = core.root_view, ctx.view
    root.root_node.is_primary_node = true
    root.size.x, root.size.y = 900, 600
    root:get_primary_node():add_view(view)
    root:update()
    core.on_event("mousemoved", view.position.x + view.size.x / 2,
      view.position.y + view.size.y / 2, 0, 0)
    root:update()
    test.equal(root.overlapping_view, view)
    local buttons = {}
    view.send_mouse_event = function(_, button) buttons[#buttons + 1] = button end
    keymap.modkeys = {}
    local modifier = PLATFORM == "Mac OS X" and "left command" or "left ctrl"
    local initial_scale = scale.get()
    core.on_event("keypressed", modifier)
    core.on_event("mousewheel", 1, 0)
    test.ok(scale.get() > initial_scale)
    core.on_event("mousewheel", -1, 0)
    test.near(scale.get(), initial_scale)
    test.same(buttons, {})
    core.on_event("keyreleased", modifier)
    core.on_event("keypressed", "left ctrl")
    view.terminal:input("\27[?1000;1006h")
    core.on_event("mousewheel", 1, 0)
    core.on_event("mousewheel", -1, 0)
    test.same(buttons, {64, 65})
    test.near(scale.get(), initial_scale)
    core.on_event("keypressed", "left shift")
    core.on_event("mousewheel", 1, 0)
    test.same(buttons, {64, 65})
    core.on_event("keyreleased", "left shift")
    core.on_event("keyreleased", "left ctrl")
    core.on_event("mousewheel", 1, 0)
    core.on_event("mousewheel", -1, 0)
    test.same(buttons, {64, 65, 64, 65})
    view.terminal:input("\27[?1000l")
    core.on_event("keypressed", modifier)
    core.on_event("mousewheel", 1, 0)
    test.ok(scale.get() > initial_scale)
    core.on_event("mousewheel", -1, 0)
    test.same(buttons, {64, 65, 64, 65})
    core.on_event("keyreleased", modifier)
  end)
end)
