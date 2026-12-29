local core = require "core"
local command = require "core.command"
local config = require "core.config"
local keymap = require "core.keymap"
local style = require "core.style"
local test = require "core.test"
local Terminal = require "plugins.terminal"

test.describe("terminal theme and drawer", function()
  test.before_each(function(ctx)
    ctx.active, ctx.modkeys = core.active_view, keymap.modkeys
    ctx.text, ctx.background, ctx.syntax = style.text, style.background, style.syntax
    ctx.caret, ctx.disable_blink = style.caret, config.disable_blink
    ctx.blink_caret = config.plugins.terminal.blink_caret
    ctx.clock, ctx.period = system.get_time, config.blink_period
    ctx.start, ctx.timer = core.blink_start, core.blink_timer
    ctx.draw_text, ctx.draw_rect = renderer.draw_text, renderer.draw_rect
  end)

  test.after_each(function(ctx)
    renderer.draw_text, renderer.draw_rect = ctx.draw_text, ctx.draw_rect
    style.text, style.background, style.syntax = ctx.text, ctx.background, ctx.syntax
    style.caret, config.disable_blink = ctx.caret, ctx.disable_blink
    config.plugins.terminal.blink_caret = ctx.blink_caret
    system.get_time, config.blink_period = ctx.clock, ctx.period
    core.blink_start, core.blink_timer = ctx.start, ctx.timer
    keymap.modkeys = ctx.modkeys
    if ctx.view then ctx.view:close() end
    if core.terminal_view then core.terminal_view:close() end
    core.set_active_view(ctx.active)
  end)

  test.test("redraws existing ANSI output with the active theme", function(ctx)
    style.background, style.text = {20, 20, 20, 255}, {230, 230, 230, 255}
    style.syntax = { keyword = {230, 95, 95, 255} }
    local obsolete = { 1, 2, 3, 255 }
    local view = Terminal.class({ shell = "DUMMY", colors = { [1] = obsolete },
      text = obsolete, background = obsolete })
    ctx.view = view
    view.size.x, view.size.y = 700, 150
    view:update()
    view:input("\27[31mANSI\27[0m")
    local rendered_text, rendered_background, rendered_caret
    renderer.draw_text = function(font, text, x, y, color)
      if x == view.position.x and text:sub(1, 1) == "A" then rendered_text = color end
      return x + font:get_width(text)
    end
    renderer.draw_rect = function(x, y, w, h, color)
      if w == view.size.x and h == view.size.y then rendered_background = color end
      if color == style.caret then rendered_caret = color end
    end
    view:draw()
    test.same(rendered_text, {230, 95, 95})
    test.equal(rendered_background, style.background)
    test.equal(view:convert_color(0, "foreground"), style.text)
    test.same(view:convert_color(0x02000000 + 196 * 65536, "foreground"), {255, 0, 0})
    test.same(view:convert_color(0x02000000 + 255 * 65536, "foreground"), {238, 238, 238})
    test.same(view:convert_color(0x03123456, "foreground"), {18, 52, 86, 255})
    local first = view.colors
    view:update()
    test.equal(view.colors, first)
    style.syntax.keyword[2], style.syntax.keyword[3] = 130, 130
    view:update()
    view:draw()
    test.not_equal(view.colors, first)
    test.same(rendered_text, {230, 130, 130})
    style.background, style.text = {250, 250, 250, 255}, {30, 30, 30, 255}
    view:update()
    view:draw()
    test.equal(rendered_background, style.background)
    test.ok(rendered_text[1] < 230)
    test.equal(view:convert_color(0x0A010000, "foreground", true), view.colors[9])
    style.caret, config.disable_blink = {85, 55, 180, 255}, true
    core.set_active_view(view)
    view:input("\27[1;1H\27[?25h")
    view:update()
    view:draw()
    test.equal(rendered_caret, style.caret)
    local task = Terminal.new_task_view()
    test.equal(task.colors, view.colors)
    task:close()
  end)

  test.test("typing and arrow keys restart the visible caret phase", function(ctx)
    local now = system.get_time()
    system.get_time = function() return now end
    config.disable_blink, config.blink_period = false, 1
    config.plugins.terminal.blink_caret = true
    core.blink_start, core.blink_timer = now, now
    keymap.modkeys = {}
    local view = Terminal.class({shell = "DUMMY"})
    ctx.view = view
    view.size.x, view.size.y = 400, 180
    core.set_active_view(view)
    view:update()
    view.terminal:input("\27[1 q")
    local caret
    renderer.draw_text = function() end
    renderer.draw_rect = function(x, _, _, _, color)
      if color == style.caret then caret = (x - view.position.x - view.options.padding.x) / view.cell_width end
    end
    local function frame(delay)
      now = now + delay
      caret = nil
      view:update()
      view:draw()
      return caret
    end
    test.equal(frame(0), 0)
    test.is_nil(frame(0.6))
    config.plugins.terminal.blink_caret = false
    test.equal(frame(0), 0)
    test.equal(frame(1), 0)
    config.disable_blink = true
    config.plugins.terminal.blink_caret = true
    test.equal(frame(0), 0)
    config.disable_blink = false
    test.is_nil(frame(0))
    config.blink_period = 4
    test.equal(frame(0), 0)
    config.blink_period = 1
    view:on_text_input("abc")
    test.equal(frame(0), 3)
    for _, key in ipairs({"left", "right", "left"}) do
      test.not_nil(frame(0.4))
      test.ok(keymap.on_key_pressed(key))
      test.equal(frame(0), key == "left" and 2 or 3)
    end
    -- An application repaint at the same position does not restart idle blinking.
    view.terminal:input("\27[?2026h\27[?25l\27[1;3H\27[?25h\27[?2026l")
    test.is_nil(frame(0.6))
    test.equal(frame(0.5), 2)
    config.plugins.terminal.blink_caret = false
    view.terminal:input("\27[?25l")
    view:on_text_input("d")
    test.is_nil(frame(0))
  end)

  test.test("toggle and focus shortcuts reuse the drawer and preserve editor focus", function(ctx)
    local function press(shift)
      local alt = PLATFORM == "Mac OS X" and "option" or "alt"
      keymap.modkeys = { [alt] = true, shift = shift }
      test.ok(keymap.on_key_pressed("t"))
    end
    press(true)
    local drawer = core.terminal_view
    test.ok(drawer)
    test.equal(core.active_view, drawer)
    core.root_view:update()
    core.root_view:update()
    local process = drawer.terminal
    test.ok(process)
    core.terminal_view_node:resize("y", 120)
    press(true)
    test.equal(core.active_view, drawer)
    core.set_active_view(ctx.active)
    press(false)
    test.equal(drawer.size.y, 0)
    test.equal(core.active_view, ctx.active)
    press(false)
    test.equal(drawer.size.y, 120)
    test.equal(core.active_view, drawer)
    press(false)
    test.equal(core.active_view, ctx.active)
    press(true)
    test.equal(drawer.size.y, 120)
    test.equal(core.active_view, drawer)
    core.set_active_view(ctx.active)
    press(true)
    test.equal(core.active_view, drawer)
    test.equal(drawer.terminal, process)
    test.ok(command.perform("terminal:swap-drawer"))
    test.equal(core.active_view, ctx.active)
    test.equal(drawer.size.y, 120)
  end)

  test.test("merges equal backgrounds across foreground changes but not gaps", function(ctx)
    local view = Terminal.class {shell = "DUMMY"}
    ctx.view = view
    view.size.x, view.size.y = 400, 100
    view:update()
    view:input("\27[?25l\27[48;2;12;34;56mAB\27[31m  \27[49mC\27[48;2;12;34;56mD")
    local runs = {}
    renderer.draw_text = function() end
    renderer.draw_rect = function(x, y, w, h, color)
      if color[1] == 12 and color[2] == 34 then
        runs[#runs+1] = {(x-view.position.x-view.options.padding.x)/view.cell_width, w/view.cell_width}
      end
    end
    view:draw()
    test.same(runs, {{0,4}, {5,1}})
  end)

  test.test("paints row backgrounds before neighboring box-drawing glyphs", function(ctx)
    style.background = {32, 33, 34, 255}
    local view = Terminal.class({shell = "DUMMY"})
    ctx.view = view
    view.size.x, view.size.y = 400, 100
    view:update()
    view:input("\27[?25l\27[48;2;32;33;34m─\27[48;2;120;121;122m┤")
    local events = {}
    renderer.draw_rect = function(x, y, w, h, color)
      if color[1] == 120 then events[#events+1] = "background"
      elseif color == style.text then events[#events+1] = "stroke" end
    end
    renderer.draw_text = function(_, text) events[#events+1] = text; return 0 end
    view:draw()
    test.same(events, {"background", "stroke", "stroke", "stroke", "stroke"})
  end)
end)
