-- Capture a local TUI workload in the same format as Ghostty's profiler.
-- Run from the repository root with a fresh, private PRAGTICAL_USERDIR.
-- PROFILE_APP=btop|lazygit|nvim pragtical run scripts/capture.lua
-- Recordings can contain file contents, git history and process names.
local system = require "system"
local style = require "core.style"
local terminal = require "plugins.terminal.libterminal"
local app = os.getenv("PROFILE_APP")
assert(app == "btop" or app == "lazygit" or app == "nvim", "Set PROFILE_APP")
assert(PLATFORM ~= "Windows", "Capture requires a POSIX PTY")
local dir = assert(os.getenv("PRAGTICAL_USERDIR"), "Use a private profile directory")
local width, height = 1600, 900
local font = style.code_font
local cols = math.floor(width / math.ceil(font:get_width("M")))
local rows = math.floor(height / math.ceil(font:get_height()))
local env = { COLORTERM = "truecolor", XDG_CONFIG_HOME = dir, XDG_STATE_HOME = dir }
local args, down, up
if app == "nvim" then
  args, down, up = {"--clean", "-n", "src/libterminal.c"}, "\005", "\025"
elseif app == "lazygit" then
  env.LG_CONFIG_FILE = dir .. "/profile-lazygit.yml"
  local config = assert(io.open(env.LG_CONFIG_FILE, "w"))
  config:write("disableStartupPopups: true\nnotARepository: quit\ngit:\n  autoFetch: false\n  autoRefresh: false\n")
  config:close()
  args, down, up = {}, "j", "k"
else
  local path = dir .. "/profile-btop.conf"
  local config = assert(io.open(path, "w"))
  config:write('proc_sorting = "pid"\nupdate_ms = 10000\n')
  config:close()
  args, down, up = {"--config", path, "--force-utf"}, "\27[B", "\27[A"
end

local term = terminal.new(cols, rows, 1000, "xterm-256color", app, args, env, false)
local frames = {}
local function collect(seconds)
  local deadline = system.get_time() + seconds
  local parts = {}
  repeat
    local _, chunk = term:update(true)
    if chunk then parts[#parts+1] = chunk else system.sleep(.001) end
  until system.get_time() >= deadline
  assert(term:exited() == false, app .. " exited during capture")
  if #parts > 0 then frames[#frames+1] = table.concat(parts) end
end

collect(1)
if app == "lazygit" then
  term:input("4") -- Commit list, independent of the number of changed files.
  collect(.4)
end
for i = 0, 89 do
  term:input(i % 60 < 30 and down or up)
  collect(1/30)
end
collect(.1)
term:close()
assert(#frames > 10, "Too few frames captured")
local path = dir .. "/" .. app .. ".frames"
local file = assert(io.open(path, "wb"))
file:write(width, " ", height, "\n")
for _, data in ipairs(frames) do file:write(#data, "\n", data) end
file:close()
print(string.format("Captured %d frames at %dx%d cells: %s", #frames, cols, rows, path))
