-- Replay scripts/capture.lua or ../ghostty/scripts/profile.lua recordings
-- in either Pragtical plugin. See scripts/README.md for the comparison setup.
-- SDL_VIDEO_DRIVER=dummy PRAGTICAL_RENDERER=surface PROFILE_INPUT=/tmp/btop.frames \
--   PROFILE_OUTPUT=/tmp/terminal pragtical run scripts/profile.lua
-- Set PROFILE_GHOSTTY=../ghostty to time the sibling checkout instead.
local core = require "core"
local renderer = require "renderer"
local renwindow = require "renwindow"
local system = require "system"
local ghostty = os.getenv("PROFILE_GHOSTTY")
if ghostty then
  assert(not package.loaded["plugins.ghostty"], "Use a clean Ghostty profile")
  package.path = ghostty .. "/?/init.lua;" .. ghostty .. "/?.lua;" .. package.path
end
local plugin = require(ghostty and "plugins.ghostty" or "plugins.terminal")
local prefix = os.getenv("PROFILE_OUTPUT")
local repeats = tonumber(os.getenv("PROFILE_REPEATS")) or 5
local input = assert(os.getenv("PROFILE_INPUT"), "Set PROFILE_INPUT to a local recording")
local file = assert(io.open(input, "rb"))
local w, h = file:read("*l"):match("^(%d+) (%d+)$")
local width, height = assert(tonumber(w)), assert(tonumber(h))
assert(width > 0 and width <= 4096 and height > 0 and height <= 4096)
local frames = {}
for line in file:lines() do
  local length = assert(tonumber(line))
  assert(length > 0 and length <= 32 * 1024 * 1024)
  local data = assert(file:read(length))
  assert(#data == length, "truncated frame")
  frames[#frames + 1] = data
end
file:close()
assert(#frames > 0 and repeats >= 1 and repeats % 1 == 0)
local window = renwindow.create("Terminal profile", width, height)
local samples = { feed = {}, update = {}, draw = {}, present = {}, total = {} }
local now = system.get_time
local view

local function draw()
  renderer.begin_frame(window)
  core.clip_rect_stack = { { 0, 0, width, height } }
  view:draw()
end

local function replay(measure)
  view = ghostty and plugin.new_terminal { command = false, close_on_exit = "never" }
    or plugin.class { shell = "DUMMY", arguments = {} }
  view.size.x, view.size.y = width, height
  view:update()
  local feed = ghostty and view.terminal.feed or view.terminal.input
  for _, data in ipairs(frames) do
    local start = now()
    feed(view.terminal, data)
    local fed = now()
    view:update()
    local updated = now()
    draw()
    local drawn = now()
    renderer.end_frame()
    local done = now()
    if measure then
      local n = #samples.total + 1
      samples.feed[n], samples.update[n] = fed - start, updated - fed
      samples.draw[n], samples.present[n] = drawn - updated, done - drawn
      samples.total[n] = done - start
    end
  end
end

replay(false)
view:close()
collectgarbage("collect")
local profiler
if prefix then
  local available, mod = pcall(require, "jit.p")
  if available then
    profiler = mod
    profiler.start("vf3i1m1", prefix .. ".jit.txt")
  else
    print("jit.p unavailable; recording timings and screenshot only")
  end
end
for i = 1, repeats do
  replay(true)
  if i < repeats then view:close() end
end
if profiler then profiler.stop() end

-- Count calls outside the measured loop.
local text, rect = renderer.draw_text, renderer.draw_rect
local texts, rects = 0, 0
renderer.draw_text = function(...) texts = texts + 1 return text(...) end
renderer.draw_rect = function(...) rects = rects + 1 return rect(...) end
draw()
renderer.end_frame()
renderer.draw_text, renderer.draw_rect = text, rect
if prefix then
  assert(renderer.to_canvas(window, 0, 0, width, height):save_image(prefix .. ".png"))
end
print(string.format("%dx%d cells, %d frames x %d, final frame: %d texts, %d rects",
  view.cols or view.columns, view.rows or view.lines, #frames, repeats, texts, rects))
for _, name in ipairs { "feed", "update", "draw", "present", "total" } do
  local times, sum = samples[name], 0
  table.sort(times)
  for _, t in ipairs(times) do sum = sum + t end
  print(string.format("%s ms: mean %.3f p50 %.3f p95 %.3f", name, sum * 1000 / #times,
    times[math.ceil(#times * .50)] * 1000, times[math.ceil(#times * .95)] * 1000))
end
view:close()
