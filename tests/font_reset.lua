local common = require "core.common"
local config = require "core.config"
local core = require "core"
local style = require "core.style"
local test = require "core.test"
local settings = require "plugins.settings"
local FontsList = require "widget.fontslist"
local Terminal = require "plugins.terminal"

test.describe("Terminal font settings", function()
  test.before_each(function(c)
    local terminal = config.plugins.terminal
    c.font, c.bold, c.custom = terminal.font, terminal.bold_font, terminal.use_custom_font
    c.editor_font, c.scale = style.code_font, SCALE
    c.saved, c.directory = settings.config, USERDIR
    USERDIR = core.temp_filename()
    assert(common.mkdirp(USERDIR))
  end)

  test.after_each(function(c)
    if c.terminal_view then c.terminal_view:close() end
    if c.other_terminal then c.other_terminal:close() end
    style.code_font, SCALE = c.editor_font, c.scale
    if c.view then
      core.root_view.root_node:get_node_for_view(c.view):close_view(core.root_view.root_node, c.view)
    end
    local terminal = config.plugins.terminal
    terminal.font, terminal.bold_font, terminal.use_custom_font = c.font, c.bold, c.custom
    settings.config = c.saved
    local temp = USERDIR
    USERDIR = c.directory
    assert(common.rm(temp, true))
  end)

  for _, custom in ipairs { true, false } do
    test.test("resets the font picker with Use Custom Font " .. tostring(custom), function(c)
      local terminal = config.plugins.terminal
      terminal.use_custom_font = custom
      settings.config = { plugins = { terminal = { use_custom_font = custom, font = {
        fonts = {{ name = "Fira Sans", path = "{datadir}/fonts/FiraSans-Regular.ttf" }},
        options = { size = 21 }
      } } } }
      local option
      for _, entry in ipairs(terminal.config_spec) do
        if entry.path == "font" then option = entry end
      end
      test.not_nil(option)
      c.view = settings.show_config("Terminal", { option }, "terminal")
      local picker
      for _, child in ipairs(c.view.childs) do
        if child:is(FontsList) then picker = child end
      end
      test.not_nil(picker)
      test.equal(picker:get_options().size, 21)
      picker.reset_button:on_click()
      test.equal(picker:get_fonts()[1].path, DATADIR .. "/fonts/JetBrainsMono-Regular.ttf")
      test.equal(picker:get_options().size, 15)
      test.not_ok(picker.reset_button.enabled)
      local saved = dofile(USERDIR .. "/user_settings.lua").config.plugins.terminal
      test.is_nil(saved.font)
      test.equal(saved.use_custom_font, custom)
      test.equal(terminal.font:get_size(), 15 * SCALE)
      test.equal(terminal.bold_font:get_size(), terminal.font:get_size())
      c.terminal_view = Terminal.class { shell = "DUMMY" }
      c.terminal_view:update()
      test.equal(c.terminal_view.options.font, custom and terminal.font or style.code_font)
    end)
  end

  test.test("an open terminal follows editor font replacement and zoom", function(c)
    local options = config.plugins.terminal
    options.use_custom_font = false
    local view = Terminal.class { shell = "DUMMY" }
    c.terminal_view = view
    view.size.x, view.size.y = 640, 480
    view:update()
    local session = view.terminal
    settings.config = {}
    local option
    for _, entry in ipairs(settings.core.Editor) do
      if entry.path == "code_font" then option = entry end
    end
    c.view = settings.show_config("Editor", {assert(option)})
    local picker
    for _, child in ipairs(c.view.childs) do
      if child:is(FontsList) then picker = child end
    end
    assert(picker):set_options(common.merge(picker:get_options(), {size = 24}))
    picker:on_change()
    test.ok(style.code_font ~= c.editor_font)
    view:update()
    test.equal(view.options.font, style.code_font)
    local w, h = view.terminal:size()
    style.code_font:set_size(14)
    view:update()
    local cols, rows = view.terminal:size()
    test.ok(cols > w and rows > h)
    test.equal(view.terminal, session)
    for _, f in ipairs {view.options.bold_font, view.italic_font, view.bold_italic_font} do
      test.same(f:get_path(), style.code_font:get_path())
      test.equal(f:get_size(), style.code_font:get_size())
    end
    local bold = view.options.bold_font
    view:update()
    test.equal(view.options.bold_font, bold)
  end)

  test.test("custom and per-view fonts stay independent of editor font changes", function(c)
    local options = config.plugins.terminal
    options.use_custom_font, options.bold_font = true, nil
    options.font = style.code_font:copy(19)
    local view = Terminal.class { shell = "DUMMY" }
    local other = Terminal.class { shell = "DUMMY", font = options.font }
    c.terminal_view, c.other_terminal = view, other
    view:update()
    other:update()
    style.code_font = style.code_font:copy(10)
    view:update()
    test.equal(view.options.font, options.font)
    test.equal(view.options.font:get_size(), 19)
    SCALE = 2 * c.scale
    view:update()
    other:update()
    test.equal(options.font:get_size(), 38)
    options.use_custom_font = false
    view:update()
    other:update()
    test.equal(view.options.font, style.code_font)
    test.equal(other.options.font, options.font)
    test.equal(view.options.bold_font:get_size(), 10)
    options.use_custom_font = true
    view:update()
    test.equal(view.options.font, options.font)
    test.equal(options.font:get_size(), 38)
  end)
end)
