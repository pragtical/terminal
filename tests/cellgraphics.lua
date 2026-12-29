local test = require "core.test"
local config = require "core.config"
local graphics = require "plugins.terminal.cellgraphics"
local Terminal = require "plugins.terminal"
local style = require "core.style"

local function raster(rects, w, h)
  local pixels = {}
  for _, r in ipairs(rects) do
    local x, y, rw, rh = table.unpack(r)
    test.ok(x >= 0 and y >= 0 and rw > 0 and rh > 0 and x+rw <= w and y+rh <= h)
    for py = y, y+rh-1 do
      for px = x, x+rw-1 do
        local p = py*w+px+1
        test.not_ok(pixels[p], "Translucent strokes must be painted only once")
        pixels[p] = true
      end
    end
  end
  return pixels
end

test.describe("cell graphics", function()
  test.test("batches borders and grid-aligned ASCII without trimming styled cells", function()
    local view = Terminal.class { shell = "DUMMY" }
    local rect, text = renderer.draw_rect, renderer.draw_text
    local ok, err = pcall(function()
      view.size.x, view.size.y = 400, 100
      view:update()
      local w, h = view.cell_width, view.cell_height
      view.cell_shapes = graphics.build(w, h)
      local content = "  abc ─── xy  "
      view:input("\27[?25l\27[4;48;2;12;34;56m" .. content)
      local glyphs, strokes = {}, {}
      renderer.draw_text = function(_, str, x)
        glyphs[#glyphs+1] = {str, (x - view.position.x - view.options.padding.x) / w}
      end
      renderer.draw_rect = function(x, y, width, height)
        if width == 3*w or width == 14*w then strokes[#strokes+1] = {width, height} end
      end
      view.integral_fonts[view.options.font] = true
      view:draw()
      test.same(glyphs, {{"abc",2}, {"xy",10}})
      test.same(strokes, {{14*w,h}, {3*w,view.cell_shapes["─"][1][4]}, {14*w,1}})
      test.equal(view:get_text(0,0,0,14), content)
      glyphs = {}
      view.integral_fonts[view.options.font] = false
      view.selection = {7,0,8,0}
      view:draw()
      test.same(glyphs, {{"a",2},{"b",3},{"c",4},{"x",10},{"y",11}})
    end)
    renderer.draw_rect, renderer.draw_text = rect, text
    view:close()
    assert(ok, err)
  end)

  test.test("switches box and block symbols to the font and back in an open terminal", function()
    local options = config.plugins.terminal
    local previous = options.draw_cell_graphics
    local draw_rect, draw_text = renderer.draw_rect, renderer.draw_text
    local view = Terminal.class { shell = "DUMMY" }
    local ok, err = pcall(function()
      local option
      for _, entry in ipairs(options.config_spec) do
        if entry.path == "draw_cell_graphics" then option = entry end
      end
      test.equal(option.default, true)
      options.draw_cell_graphics = option.default
      local symbols = {}
      for glyph in pairs(graphics.build(12, 28)) do symbols[#symbols+1] = glyph end
      table.sort(symbols)
      local content = table.concat(symbols) .. "⣿"
      view.size.x, view.size.y = 3000, 100
      view:update()
      view:input("\27[?25l" .. content)
      local session = view.terminal
      local drawn = {}
      renderer.draw_rect = function() end
      renderer.draw_text = function(_, glyph) drawn[#drawn+1] = glyph; return 0 end
      view:draw()
      test.same(drawn, {"⣿"})
      options.draw_cell_graphics = false
      view:update()
      drawn = {}
      view:draw()
      test.equal(table.concat(drawn), content)
      options.draw_cell_graphics = true
      view:update()
      drawn = {}
      view:draw()
      test.same(drawn, {"⣿"})
      test.equal(view.terminal, session)
      test.equal(view:get_text(0,0,0,#symbols+1), content)
    end)
    options.draw_cell_graphics = previous
    renderer.draw_rect, renderer.draw_text = draw_rect, draw_text
    view:close()
    assert(ok, err)
  end)

  test.test("Braille uses the regular and bold font faces on the terminal grid", function()
    local view = Terminal.class({shell="DUMMY"})
    local draw_rect, draw_text = renderer.draw_rect, renderer.draw_text
    local ok, err = pcall(function()
      view.size.x, view.size.y = 300, 100
      view:update()
      view:input("\27[?25l⠁⠀\27[1m⣿")
      local glyphs = {}
      renderer.draw_rect = function() end
      renderer.draw_text = function(face, text, x)
        glyphs[#glyphs+1] = {text, face, x-view.position.x}
        return x + face:get_width(text)
      end
      view:draw()
      local w = view.cell_width
      test.same(glyphs, {{"⠁", view.options.font, 0}, {"⠀", view.options.font, w},
        {"⣿", view.options.bold_font, 2*w}})
      test.equal(view:get_text(0,0,0,3), "⠁⠀⣿")
    end)
    renderer.draw_rect, renderer.draw_text = draw_rect, draw_text
    view:close()
    assert(ok, err)
  end)

  test.test("strokes stay within the cell and complementary blocks tile odd and even sizes", function()
    for _, size in ipairs {{1,1}, {2,3}, {9,19}, {12,28}, {24,51}} do
      local w, h = table.unpack(size)
      local shapes, pixels = graphics.build(w,h), {}
      for g, rects in pairs(shapes) do pixels[g] = raster(rects,w,h) end
      for p = 1,w*h do
        test.ok(pixels["█"][p])
        for _, pair in ipairs {{"▀","▄"}, {"▐","▌"}, {"▚","▞"}} do
          test.ok(pixels[pair[1]][p] ~= pixels[pair[2]][p])
        end
      end
    end
  end)

  test.test("rounded, single and double corners meet the neighboring strokes on both edges", function()
    for _, w in ipairs {9,12,24} do
      local h = 2*w+1
      local shapes = graphics.build(w,h)
      for _, group in ipairs {{"╭","╮","╰","╯","─","│"}, {"┌","┐","└","┘","─","│"},
                              {"╔","╗","╚","╝","═","║"}} do
        local line, bar = raster(shapes[group[5]], w,h), raster(shapes[group[6]],w,h)
        for i = 1,4 do
          local pixels = raster(shapes[group[i]],w,h)
          for y = 0,h-1 do
            test.equal(pixels[y*w+(i%2 == 1 and w or 1)],line[y*w+1])
          end
          for x = 1,w do test.equal(pixels[(i <= 2 and h-1 or 0)*w+x], bar[x]) end
        end
      end
    end
  end)

  test.test("draws full blocks at cell size and keeps ordinary and composed text on the font path", function()
    local view = Terminal.class({shell="DUMMY"})
    local draw_rect, draw_text = renderer.draw_rect, renderer.draw_text
    local previous = config.plugins.terminal.draw_cell_graphics
    config.plugins.terminal.draw_cell_graphics = true
    local ok, err = pcall(function()
      view.size.x, view.size.y = 800, 200
      view:update()
      view:input("\27[?25l\27[38;2;234;1;2m█a█é")
      view.selection = {2,0,3,0}
      local blocks, texts = {}, {}
      local w, h = view.cell_width, view.cell_height
      renderer.draw_rect = function(x,y,rw,rh,color)
        if rw == w and rh == h then blocks[#blocks+1] = {x-view.position.x,color[1]} end
      end
      renderer.draw_text = function(_,str) texts[#texts+1]=str; return 0 end
      view:draw()
      test.same(blocks, {{2*w,234},{0,234},{2*w,style.background[1]}})
      test.same(texts, {"a","é"})
      test.equal(view:get_text(0,0,0,4), "█a█é")
    end)
    renderer.draw_rect, renderer.draw_text = draw_rect, draw_text
    config.plugins.terminal.draw_cell_graphics = previous
    view:close()
    assert(ok,err)
  end)
end)
