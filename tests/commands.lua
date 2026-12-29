local core = require "core"
local command = require "core.command"
local config = require "core.config"
local test = require "core.test"
local plugin = require "plugins.terminal"
local windows = PLATFORM == "Windows"

local function until_true(predicate)
  local deadline = system.get_time() + 6
  repeat
    core.root_view:update()
    if predicate() then return end
    coroutine.yield(0.01)
  until system.get_time() >= deadline
  test.fail("Timed out waiting for terminal command")
end

local function marker(ctx)
  local path = core.temp_filename(".txt", USERDIR)
  table.insert(ctx.files, path)
  return path, 'echo OK > "' .. path .. '"'
end

local function is_written(path)
  local file = io.open(path, "r")
  if not file then return false end
  local text = file:read("*a")
  file:close()
  return text:find("OK", 1, true)
end

test.describe("terminal session commands", function()
  test.before_each(function(ctx)
    ctx.active, ctx.files, ctx.views = core.active_view, {}, {}
    local settings = config.plugins.terminal
    ctx.shell, ctx.args, ctx.policy, ctx.env = settings.shell, settings.arguments, settings.agent_close_on_exit, settings.environment
    settings.shell = windows and os.getenv("COMSPEC") or "/bin/sh"
    settings.arguments, settings.agent_close_on_exit = {}, "never"
    settings.environment = windows and {} or { HOME = USERDIR, ZDOTDIR = USERDIR, XDG_CONFIG_HOME = USERDIR }
  end)
  test.after_each(function(ctx)
    if core.active_view == core.command_view then core.command_view:exit() end
    for _, view in ipairs(ctx.views) do if not view.closed then view:close() end end
    if core.terminal_view then core.terminal_view:close() end
    for _, path in ipairs(ctx.files) do os.remove(path) end
    local settings = config.plugins.terminal
    settings.shell, settings.arguments, settings.agent_close_on_exit, settings.environment = ctx.shell, ctx.args, ctx.policy, ctx.env
    core.set_active_view(ctx.active)
  end)

  test.test("uses login mode only for recognized interactive shells on macOS", function()
    local expected = PLATFORM == "Mac OS X" and {"-l"} or {}
    for _, name in ipairs {
      "bash", "csh", "dash", "ksh", "sh", "tcsh", "zsh", "ash", "fish", "ksh93",
      "mksh", "nu", "oksh", "pdksh", "posh", "pwsh", "rc", "xonsh", "yash"
    } do
      test.same(plugin.class({shell = "/opt/local/bin/" .. name}):get_shell_arguments(), expected)
    end
    test.same(plugin.class({shell = "fish"}):get_shell_arguments(), expected)
    test.same(plugin.class({shell = "/usr/local/bin/mysh"}):get_shell_arguments(), {})
    local shell = "/bin/zsh"
    config.plugins.terminal.shell = shell
    local view = plugin.class()
    test.same(view:get_shell_arguments(), expected)
    test.same(plugin.class({arguments = {"-i"}}):get_shell_arguments(), {"-i"})
    test.same(plugin.class({environment = {PATH = "/bin"}}):get_shell_arguments(), {})
    test.same(plugin.class({shell = "DUMMY"}):get_shell_arguments(), {})
    local argv
    view.agent_command = "echo ok"
    function view:start_task(args) argv = args end
    view:spawn()
    test.same(argv, {shell, "-i", "-c", "echo ok"})
    test.same(config.plugins.terminal.arguments, {})
  end)

  test.test("reset restores both buffers, parser and input modes", function(ctx)
    local view = plugin.class({shell="DUMMY"})
    table.insert(ctx.views, view)
    view.size.x, view.size.y = 300, 80
    view:update()
    core.set_active_view(view)
    local t = view.terminal
    view:input(string.rep("界é\r\n", 20))
    test.ok(select(2, t:scrollback()) > 0)
    view:input("\27[?1049hALT\27]2;old\7\27[?1002;1006;2004;25l\27[?1002;1006;2004;1;2026h\27=\27[31")
    test.equal(t:paste_mode(), "bracketed")
    view.selection, view.mouse_buttons[1], view.pressing = {0,0,1,0}, true, true
    test.ok(command.perform("terminal:reset"))
    test.equal(t, view.terminal)
    test.is_nil(t:name())
    test.same({t:scrollback()}, {0,0})
    test.equal(t:paste_mode(), "normal")
    test.is_nil(t:mouse_tracking_mode())
    test.equal(t:cursor_keys_mode(), "normal")
    test.equal(t:keypad_keys_mode(), "normal")
    test.equal(select(2,t:screen_state()), false)
    test.same({t:cursor()}, {0,0,"solid","block"})
    test.is_nil(view.selection)
    test.same(view.mouse_buttons, {})
    view:input("OK")
    test.equal(t:lines()[1][2], "OK\n")
    view:input("\27[?1049hALT\27cOK2")
    test.equal(t:lines()[1][2], "OK2\n")
    view:input("\27[?1049l")
    test.equal(t:lines()[1][2], "OK2\n")
  end)

  test.test("prompt cancellation and blank submissions leave editor focus intact", function(ctx)
    for _, name in ipairs {"terminal:run-command-in-tab", "terminal:run-command-in-drawer", "terminal:spawn-agent"} do
      test.ok(command.perform(name))
      test.equal(core.active_view, core.command_view)
      core.command_view:exit()
      test.equal(core.active_view, ctx.active)
      test.ok(command.perform(name, "  "))
      test.equal(core.active_view, ctx.active)
    end
    test.is_nil(core.terminal_view)
  end)

  local shells = windows and {os.getenv("COMSPEC")} or {"/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/fish"}
  for _, shell in ipairs(shells) do
    test.test("opens a reusable command tab with " .. shell, function(ctx)
      test.skip_if(not system.get_file_info(shell), "Shell unavailable")
      config.plugins.terminal.shell = shell
      -- A fresh ZDOTDIR without rc files opens zsh's first-run setup wizard.
      if shell == "/bin/zsh" then config.plugins.terminal.arguments = {"-f"} end
      local path, text = marker(ctx)
      test.ok(command.perform("terminal:run-command-in-tab"))
      core.command_view:set_text(text)
      core.command_view:submit()
      local view = core.active_view
      table.insert(ctx.views, view)
      test.ok(view:is(plugin.class))
      until_true(function() return is_written(path) end)
      local next_path, next_text = marker(ctx)
      view:input(next_text .. view.options.newline)
      until_true(function() return is_written(next_path) end)
      test.is_nil(core.terminal_view)
    end)
  end

  test.test("reuses and focuses the drawer even when another terminal has focus", function(ctx)
    local path, text = marker(ctx)
    test.ok(command.perform("terminal:run-command-in-drawer", text))
    local drawer = core.terminal_view
    test.equal(core.active_view, drawer)
    until_true(function() return is_written(path) end)
    local term = drawer.terminal
    test.ok(command.perform("terminal:toggle-drawer"))
    test.ok(command.perform("terminal:open-tab"))
    table.insert(ctx.views, core.active_view)
    local next_path, next_text = marker(ctx)
    test.ok(command.perform("terminal:run-command-in-drawer", next_text))
    test.equal(core.active_view, drawer)
    test.ok(drawer.size.y > 0)
    until_true(function() return is_written(next_path) end)
    test.equal(term, drawer.terminal)
  end)

  test.test("agent launches with interactive shell settings and retains output in the background", function(ctx)
    test.skip_if(windows or not system.get_file_info("/bin/bash"), "requires bash")
    local rc = core.temp_filename(".bashrc", USERDIR)
    table.insert(ctx.files, rc)
    local f = assert(io.open(rc, "w"))
    f:write("agent_demo() { echo dynamic-result; }\n")
    f:close()
    config.plugins.terminal.shell, config.plugins.terminal.arguments = "/bin/bash", {"--rcfile", rc}
    test.ok(command.perform("terminal:spawn-agent", "read value; agent_demo"))
    local view = core.active_view
    table.insert(ctx.views, view)
    test.ok(command.perform("terminal:open-tab"))
    local other = core.active_view
    table.insert(ctx.views, other)
    test.ok(view:input("go\r"))
    until_true(function() return view.exit_status ~= nil end)
    test.equal(core.active_view, other)
    test.equal(view.exit_status, 0)
    test.contains(view:get_text(0,0,view.lines-1,view.columns), "dynamic-result")
    test.same(config.plugins.terminal.arguments, {"--rcfile", rc})
  end)

  test.test("clear and reset leave pending shell input unsubmitted", function(ctx)
    local ready, startup = marker(ctx)
    test.ok(command.perform("terminal:run-command-in-tab", startup))
    local view = core.active_view
    table.insert(ctx.views, view)
    until_true(function() return is_written(ready) end)
    local path, text = marker(ctx)
    view:input(text)
    test.ok(command.perform("terminal:clear"))
    test.ok(command.perform("terminal:reset"))
    coroutine.yield(0.15)
    test.not_ok(is_written(path))
    view:input(view.options.newline)
    until_true(function() return is_written(path) end)
  end)

  test.test("closing a completed agent leaves another pane focused", function(ctx)
    config.plugins.terminal.agent_close_on_exit = "always"
    local text = windows and "set /p answer= & exit /b 0" or "read value"
    test.ok(command.perform("terminal:spawn-agent", text))
    local agent = core.active_view
    table.insert(ctx.views, agent)
    test.ok(command.perform("terminal:open-drawer"))
    local drawer = core.active_view
    agent:input("done" .. agent.options.newline)
    until_true(function() return agent.closed end)
    test.equal(core.active_view, drawer)
  end)

  test.test("a missing agent shell retains its error and exit status", function(ctx)
    config.plugins.terminal.shell = USERDIR .. PATHSEP .. "no-such-agent-shell"
    test.ok(command.perform("terminal:spawn-agent", "echo hello"))
    local agent = core.active_view
    table.insert(ctx.views, agent)
    until_true(function() return agent.exit_status ~= nil end)
    test.equal(agent.exit_status, 127)
    test.not_ok(agent.closed)
    test.ok(agent:get_text(0,0,agent.lines-1,agent.columns):find("%S"))
  end)

  for _, case in ipairs {{"never", 0, false}, {"clean_exit", 0, true}, {"clean_exit", 7, false}, {"always", 7, true}} do
    local policy, status, close = table.unpack(case)
    test.test(("agent policy %s with exit %d"):format(policy, status), function(ctx)
      config.plugins.terminal.agent_close_on_exit = policy
      local text = ("echo final-agent-output%s"):format(windows and (" & exit /b " .. status) or ("; exit " .. status))
      test.ok(command.perform("terminal:spawn-agent", text))
      local view = core.active_view
      table.insert(ctx.views, view)
      until_true(function() return view.exit_status ~= nil end)
      test.equal(view.exit_status, status)
      test.equal(not not view.closed, close)
      if not close then
        test.contains(view:get_name(), "[exit " .. status .. "]")
        test.contains(view:get_text(0,0,view.lines-1,view.columns), "final-agent-output")
        test.not_ok(view:input("unhandled"))
      end
    end)
  end
end)
