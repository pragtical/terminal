local test = require "core.test"
local empty_environment = PLATFORM == "Windows" and "\0\0" or {}

local function executable(path)
  -- Wine may expose the host's POSIX executables via the Z: drive.
  if PLATFORM == "Windows" then return nil end
  local info = system.get_file_info(path)
  return info and info.type == "file" and path or nil
end

local function shell_path()
  return executable("/bin/sh") or executable("/usr/bin/sh")
end

local function fish_path()
  return executable("/usr/bin/fish") or executable("/bin/fish")
end

local function terminal_text(term)
  local chunks = {}
  for _, line in ipairs(term:lines()) do
    for i = 2, #line, 2 do
      table.insert(chunks, line[i])
    end
  end
  return table.concat(chunks)
end

local function line_text(line)
  local chunks = {}
  for i = 2, #line, 2 do
    table.insert(chunks, line[i])
  end
  return table.concat(chunks)
end

local function update_until(term, predicate, timeout)
  local deadline = system.get_time() + (timeout or 5)
  local text = ""
  while system.get_time() < deadline do
    term:update()
    text = terminal_text(term)
    if predicate(text) then
      return text
    end
    if term:exited() and predicate(text) then
      return text
    end
    coroutine.yield(0.01)
  end
  return text
end

local function close_terminal(term)
  if term then
    pcall(function()
      term:input("exit\r")
    end)
    for _ = 1, 50 do
      local ok = pcall(function()
        term:update()
      end)
      if not ok or term:exited() then
        break
      end
      coroutine.yield(0.01)
    end
    pcall(function()
      term:close()
    end)
  end
end

test.describe("terminal native module", function()
  test.test("loads from the installed plugin module path", function()
    local terminal = require "plugins.terminal.libterminal"
    test.type(terminal.new, "function")
  end)

  test.test("recovers a missing inherited shell on Unix", function()
    test.skip_if(PLATFORM == "Windows", "requires POSIX shell discovery")
    local native = require "plugins.terminal.libterminal"
    local resolve = require("plugins.terminal.shell").default
    test.ok(native.is_executable("/bin/sh"))
    test.ok(not native.is_executable("/path/to/uninstalled/brush"))
    local login = native.login_shell()
    local fallback = login and login:sub(1, 1) == "/" and executable(login)
      and native.is_executable(login) and login or "/bin/sh"
    test.equal(resolve(nil), fallback)
    test.equal(resolve(""), fallback)
    test.equal(resolve("/path/to/uninstalled/brush"), fallback)
    test.equal(resolve("/bin"), fallback)
    test.equal(resolve("/dev/null"), fallback)
    test.equal(resolve("/bin/sh"), "/bin/sh")
    test.equal(resolve("fish"), "fish")
  end)

  test.test("starts macOS PTYs at a speed suitable for TUI repaints", function()
    test.skip_if(PLATFORM ~= "Mac OS X", "requires macOS")
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(80, 24, 0, "xterm-256color", "/bin/stty", {"speed"}, {}, false)
    local output = update_until(term, function(text) return text:find("%d") end)
    term:close()
    local speed = tonumber(output:match("%d+"))
    test.ok(speed and speed >= 9600, "unexpected PTY speed: " .. output)
  end)

  test.test("preserves a large PTY repaint across bounded reads", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires a POSIX shell")
    local terminal = require "plugins.terminal.libterminal"
    local block = string.rep("\27[0m", 1024)
    local command = 'i=0; while [ "$i" -lt 40 ]; do printf "%s" "' .. block
      .. '"; i=$((i+1)); done; printf DONE'
    local term = terminal.new(80, 24, 0, "xterm-256color", sh, {"-c", command}, {}, false)
    local chunks = {}
    local deadline = system.get_time() + 5
    repeat
      local _, data = term:update(true)
      if data then chunks[#chunks+1] = data else coroutine.yield(0.001) end
    until term:exited(true) or system.get_time() > deadline
    local text = terminal_text(term)
    term:close()
    local bytes = table.concat(chunks)
    test.equal(#bytes, #block * 40 + 4)
    test.ok(bytes == block:rep(40) .. "DONE")
    test.contains(text, "DONE")
  end)

  test.test("resumes a synchronized PTY repaint after the writer pauses", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires a POSIX shell")
    local terminal = require "plugins.terminal.libterminal"
    local repaint = string.rep("\27[0m", 2048) .. "DONE\27[?2026l"
    local command = 'printf "\\033[?2026hREADY"; read reply; printf "%s" "' .. repaint .. '"'
    local term = terminal.new(80, 24, 0, "xterm-256color", sh, {"-c", command}, {}, false)
    local ready = update_until(term, function(text) return text:find("READY") end)
    local _, pending = term:screen_state()
    term:input("go\r")
    local done = update_until(term, function(text)
      return text:find("DONE") and not select(2, term:screen_state())
    end)
    local _, synchronized = term:screen_state()
    term:close()
    test.contains(ready, "READY")
    test.ok(pending)
    test.contains(done, "DONE")
    test.not_ok(synchronized)
  end)

  test.test("answers tmux identification and size queries without consuming Escape", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires a POSIX shell")
    local terminal = require "plugins.terminal.libterminal"
    local da2 = "\27[>0;0;0c"
    local version = "\27P>|Pragtical Terminal(" .. terminal.version .. ")\27\\"
    local sizes = "\27[18t\27[14t"
    local queries = "\27[>c\27[>q\27[>0c\27[>0q\27[>1c\27[>1q" .. sizes
    local initial = da2 .. version .. da2 .. version .. "\27[8;24;80t\27[4;384;640t"
    local resized = "\27[8;30;100t\27[4;600;900t"
    -- Echo the replies verbatim. Wait for Escape before querying the resized grid.
    local command = "stty raw -echo min 0 time 10; printf '%s' '" .. queries .. "'; "
      .. "dd bs=1 count=" .. (#initial + 1) .. " 2>/dev/null; "
      .. "printf '%s' '" .. sizes .. "'; dd bs=1 count=" .. #resized .. " 2>/dev/null"
    local term = terminal.new(80, 24, 0, "xterm-256color", sh, {"-c", command}, {}, false, nil, 8, 16)
    local bytes, sent = "", false
    local deadline = system.get_time() + 5
    repeat
      local _, data = term:update(true)
      if data then bytes = bytes .. data end
      if not sent and #bytes >= #queries then
        term:size(100, 30, 9, 20)
        term:input("\27")
        sent = true
      end
      coroutine.yield(0.001)
    until term:exited(true) or system.get_time() > deadline
    term:close()
    test.equal(bytes, queries .. initial .. "\27" .. sizes .. resized)
  end)

  test.test("responds to cursor position reports with a complete CPR sequence", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires /bin/sh or /usr/bin/sh")

    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      80,
      24,
      1000,
      "xterm-256color",
      sh,
      {
        "-lc",
        "printf '\\033[6n'; dd bs=1 count=6 2>/dev/null | od -An -tx1"
      },
      {},
      false
    )

    local output
    local ok, err = pcall(function()
      output = update_until(term, function(text)
        return text:find("^[[1;1R", 1, true)
      end)
    end)
    close_terminal(term)

    test.ok(ok, err)
    test.contains(output or "", "^[[1;1R")
  end)

  test.test("delivers input to fish through the pty", function()
    local fish = fish_path()
    test.skip_if(not fish, "requires fish")

    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      80,
      24,
      1000,
      "xterm-256color",
      fish,
      {},
      {},
      false
    )

    local output
    local ok, err = pcall(function()
      local sent = false
      output = update_until(term, function(text)
        if not sent and text ~= "" then
          term:input("echo TERMINAL_FISH_OK\r")
          sent = true
        end
        return text:find("TERMINAL_FISH_OK", 1, true) ~= nil
      end)
    end)
    close_terminal(term)

    test.ok(ok, err)
    test.contains(output or "", "TERMINAL_FISH_OK")
  end)

  test.test("preserves leading empty cells before styled text", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires /bin/sh or /usr/bin/sh")

    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      20,
      5,
      1000,
      "xterm-256color",
      sh,
      {
        "-lc",
        "printf '\\033[2J\\033[1;3H\\033[31m  X\\033[0m'; sleep 0.2"
      },
      {},
      false
    )

    local output
    local ok, err = pcall(function()
      output = update_until(term, function(text)
        return text:find("    X", 1, true) ~= nil
      end)
    end)
    close_terminal(term)

    test.ok(ok, err)
    test.contains(output or "", "    X")
  end)

  test.test("resets bold styling with SGR 22", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      20,
      2,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("\027[31;1mA\027[22mB")
    local line = term:lines()[1]
    term:close()

    test.equal(line[2], "A")
    test.equal(line[4], "B\n")
    test.not_equal(line[1], line[3])
  end)

  test.test("keeps scrollback when newline scrolls a normal-buffer region", function()
    local sh = shell_path()
    test.skip_if(not sh, "requires /bin/sh or /usr/bin/sh")

    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      40,
      5,
      1000,
      "xterm-256color",
      sh,
      {
        "-lc",
        "printf '\\033[1;5r\\033[1;1Hone\\ntwo\\nthree\\nfour\\nfive\\nsix'; sleep 0.2"
      },
      {},
      false
    )

    local text = ""
    local ok, err = pcall(function()
      update_until(term, function()
        local _, total = term:scrollback()
        if total > 0 then
          term:scrollback(total)
          text = terminal_text(term)
          return text:find("one", 1, true) ~= nil
        end
        return false
      end)
    end)
    close_terminal(term)

    test.ok(ok, err)
    test.contains(text, "one")
  end)

  test.test("delete line clears overflow metadata from blanked rows", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      6,
      3,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("AAAAAAB\027[2;1HC\027[3;1HD\027[1;1H\027[M")
    local lines = term:lines()
    term:close()

    test.equal(line_text(lines[1]), "C\n")
    test.equal(line_text(lines[2]), "D\n")
    test.equal(line_text(lines[3]), "      \n")
  end)

  test.test("insert line moves overflow metadata with shifted rows", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      6,
      3,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("AAAAAAB\027[2;1HC\027[1;1H\027[L")
    local lines = term:lines()
    term:close()

    test.equal(line_text(lines[1]), "      \n")
    test.equal(line_text(lines[2]), "AAAAAA")
    test.equal(line_text(lines[3]), "C\n")
  end)

  test.test("index scrolls when the cursor is at the bottom margin", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      8,
      4,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("top\027[2;4r\027[2;1Hone\027[3;1Htwo\027[4;1Hthree\027D")
    local text = terminal_text(term)
    term:close()

    test.contains(text, "top")
    test.contains(text, "two")
    test.contains(text, "three")
    test.equal(text:find("one", 1, true), nil)
  end)

  test.test("restores cursor around temporary scroll region changes", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      8,
      5,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("top\027[2;1HA\027[3;1HB\027[4;1HC\027[5;1HD\027[5;1H\0277\027[2;5r\0278\n")
    local lines = term:lines()
    term:close()

    test.equal(line_text(lines[1]), "top\n")
    test.equal(line_text(lines[2]), "B\n")
    test.equal(line_text(lines[3]), "C\n")
    test.equal(line_text(lines[4]), "D\n")
    test.equal(line_text(lines[5]), "        \n")
  end)

  test.test("restores cursor for reverse index in temporary scroll regions", function()
    local terminal = require "plugins.terminal.libterminal"
    local term = terminal.new(
      8,
      5,
      100,
      "xterm-256color",
      "DUMMY",
      {},
      empty_environment,
      false
    )

    term:input("top\027[2;1HA\027[3;1HB\027[4;1HC\027[5;1HD\027[2;1H\0277\027[2;5r\0278\027M")
    local lines = term:lines()
    term:close()

    test.equal(line_text(lines[1]), "top\n")
    test.equal(line_text(lines[2]), "        \n")
    test.equal(line_text(lines[3]), "A\n")
    test.equal(line_text(lines[4]), "B\n")
    test.equal(line_text(lines[5]), "C\n")
  end)
end)

test.describe("terminal view", function()
  test.test("advertises truecolor and honors shell and task environment overrides", function()
    local plugin = require "plugins.terminal"
    local shell = shell_path()
    local args = { "-c", [[printf '%s/%s\n' "$TERM" "$COLORTERM"; read answer]] }
    if PLATFORM == "Windows" then
      shell = os.getenv("COMSPEC")
      args = { "/d", "/c", "echo %TERM%/%COLORTERM% & pause >nul" }
    end
    test.skip_if(not shell, "requires a command shell")

    local function check(environment, task_options, expected)
      local view = plugin.class({ shell = shell, arguments = args, environment = environment })
      view.task_view = task_options ~= nil
      local ok, err = pcall(function()
        if task_options then
          view:start_task({shell, table.unpack(args)}, task_options)
        else
          view:spawn()
        end
        local output = update_until(view.terminal, function(text)
          return text:find(expected, 1, true)
        end)
        test.contains(output, expected)
      end)
      view:close()
      assert(ok, err)
    end

    check({}, nil, "xterm-256color/truecolor")
    check({ COLORTERM = "24bit" }, nil, "xterm-256color/24bit")
    check({}, {}, "xterm-256color/truecolor")
    check({ COLORTERM = "24bit" }, { environment = { COLORTERM = "custom" } }, "xterm-256color/custom")
  end)

  test.test("forwards text input to fish", function()
    local fish = fish_path()
    test.skip_if(not fish, "requires fish")

    local plugin = require "plugins.terminal"
    local view = plugin.class({
      shell = fish,
      term = "xterm-256color"
    })
    view.position = { x = 0, y = 0 }
    view.size = { x = 800, y = 400 }
    view:update()

    local output
    local ok, err = pcall(function()
      local sent = false
      output = update_until(view.terminal, function(text)
        if not sent and text ~= "" then
          view:on_text_input("echo TERMINAL_VIEW_FISH_OK")
          view:input("\r")
          sent = true
        end
        return text:find("TERMINAL_VIEW_FISH_OK", 1, true) ~= nil
      end)
    end)
    close_terminal(view.terminal)

    test.ok(ok, err)
    test.contains(output or "", "TERMINAL_VIEW_FISH_OK")
  end)
end)
