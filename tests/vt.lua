local test = require "core.test"
local core = require "core"
local style = require "core.style"
local terminal = require "plugins.terminal.libterminal"
local plugin = require "plugins.terminal"
local esc = "\27"
local function dummy(cols, rows, history)
  return terminal.new(cols or 12, rows or 4, history or 10, "xterm-256color",
    "DUMMY", {}, PLATFORM == "Windows" and "\0\0" or {}, false)
end
local function row_text(line)
  local parts = {}
  for i = 2, #line, 2 do parts[#parts+1] = line[i] end
  return table.concat(parts):gsub("\n$", "")
end
local function feed(term, data)
  for i = 1, #data do term:input(data:sub(i,i)) end
end

test.describe("terminal VT operations", function()
  test.test("decodes split UTF-8 and terminated control strings", function()
    local t = dummy()
    feed(t, "é•"..esc.."]0;long title\7"..esc.."]2;new"..esc.."\\"..
      esc.."Pignored"..esc.."\\"..esc.."_ignored"..esc.."\\Z")
    test.equal(t:name(),"new")
    test.equal(row_text(t:lines()[1]),"é•Z")
    feed(t,esc.."]0;"..string.rep("x",5000).."\7ok")
    test.equal(t:name(),"new")
    test.equal(row_text(t:lines()[1]),"é•Zok")
    feed(t,"\226"..esc.."[2HX")
    test.equal(row_text(t:lines()[1]),"é•Zok�")
    test.equal(row_text(t:lines()[2]),"X")
    t:close()
  end)

  test.test("resolves inverse after bold and faint independently of color selection", function()
    local t=dummy()
    t:input(esc.."[7;1mA"..esc.."[27;22mB"..esc.."[2mC"..esc.."[22mD")
    local line=t:lines()[1]
    test.equal(line[3],"0")
    test.equal(line[5],"4611686018427387904")
    test.equal(line[7],"0")
    test.not_equal(line[1],"0")
    t:input(esc.."[38:2::31:32:33;48:5:42mE"..esc.."[0m"..esc.."[38;2;31;32;33;48;5;42mF")
    line=t:lines()[1]
    test.equal(line[#line],"EF\n")
    t:close()
  end)

  test.test("uses separate cells for wide glyphs and keeps combining sequences intact", function()
    local t=dummy(10,3)
    feed(t,"A界é🧑‍💻Z")
    local line=t:lines()[1]
    test.equal(row_text(line),"A界é🧑‍💻Z")
    test.equal(line.widths[4],2)
    test.equal(line.widths[6],1)
    test.equal(line.widths[8],2)
    test.equal(t:cursor(),7)
    t:input(esc.."[1;3HX")
    test.equal(row_text(t:lines()[1]),"A Xé🧑‍💻Z")
    t:input(esc.."[1;6H"..esc.."[P")
    test.ok(not row_text(t:lines()[1]):find("🧑",1,true))
    t:close()
  end)

  test.test("keeps the exact RGB shades of each letter across animation frames", function()
    local view = plugin.class({shell = "DUMMY"})
    view.size.x, view.size.y = 320, 120
    view:update()
    local draw_text, draw_rect = renderer.draw_text, renderer.draw_rect
    local ok, err = pcall(function()
      test.equal(view.contrast_ratio, 0)
      local painted = {}
      renderer.draw_rect = function() end
      renderer.draw_text = function(_, letter, _, _, color)
        painted[letter] = color
        return 0
      end
      for _, shades in ipairs { {118, 145, 191}, {191, 145, 118} } do
        local frame = { esc .. "[?2026h\r" }
        for i, letter in ipairs { "W", "o", "r" } do
          local r = shades[i]
          frame[#frame+1] = ("%s[38;2;%d;%d;%dm%s"):format(esc, r, r-1, r-2, letter)
        end
        view:input(table.concat(frame) .. esc .. "[?2026l")
        view:draw()
        for i, letter in ipairs { "W", "o", "r" } do
          local r = shades[i]
          test.same(painted[letter], {r, r-1, r-2, 255})
        end
      end
    end)
    renderer.draw_text, renderer.draw_rect = draw_text, draw_rect
    view:close()
    assert(ok, err)
  end)

  test.test("restores the primary cursor after using the alternate screen", function()
    local t = dummy()
    t:input("abc" .. esc .. "[?1049hAN" .. esc .. "[?1049hY")
    test.equal(row_text(t:lines()[1]), "ANY")
    t:input(esc .. "[?1049l" .. esc .. "[4;1H" .. esc .. "8!")
    test.equal(row_text(t:lines()[1]), "abc!")
    t:input(esc .. "[?1048h" .. esc .. "[3;1H" .. esc .. "[?1048l?")
    test.equal(row_text(t:lines()[1]), "abc!?")
    t:close()
  end)

  test.test("wraps at the margin after the last cell and honors autowrap mode", function()
    local t=dummy(4,3)
    t:input("abcd")
    test.equal(t:cursor(),3)
    t:input(esc.."[31me")
    test.equal(row_text(t:lines()[2]),"e")
    t:input(esc.."[?7l"..esc.."[1;4HXZ")
    test.equal(row_text(t:lines()[1]),"abcZ")
    t:input(esc.."[2;3H界X")
    test.equal(row_text(t:lines()[2]),"e  X")
    t:close()
  end)

  test.test("positions relative to margins and restores full-screen scrolling", function()
    local t=dummy(8,5)
    t:input(esc.."[2;4r"..esc.."[?6h"..esc.."[2Hinside")
    test.equal(row_text(t:lines()[3]),"inside")
    t:input(esc.."[?6l"..esc.."[5Hbottom\n")
    test.equal(row_text(t:lines()[3]),"inside")
    t:input(esc.."[r"..esc.."[5H\n")
    test.equal(row_text(t:lines()[2]),"inside")
    t:close()
  end)

  test.test("clears history and display independently and ignores private keyboard queries", function()
    local t=dummy(5,3)
    t:input("A\r\nB\r\nC\r\nD"..esc.."[3J")
    test.equal(row_text(t:lines()[1]),"B")
    test.equal(select(2,t:scrollback()),0)
    t:input(esc.."[2;3H"..esc.."[2J"..esc.."[>7u"..esc.."[?uX")
    test.equal(row_text(t:lines()[2]),"  X  ")
    t:input(esc.."[5 q"..esc.."[?25l"..esc.."[?25h")
    local x,y,mode,shape=t:cursor()
    test.same({x,y,mode,shape},{3,1,"blinking","bar"})
    t:close()
  end)

  test.test("ranges across history and the screen are bounded after eviction or resize", function()
    local t=dummy(10,3,5)
    for i=1,17 do t:input(("界é%02d\r\n"):format(i)) end
    t:scrollback(99)
    test.equal(t:scrollback(),5)
    test.equal(#t:lines(),3)
    test.equal(row_text(t:lines(-1,0)[1]):gsub(" +$",""),"界é15")
    test.equal(#t:lines(2,999999),1)
    t:size(3,2)
    t:input(esc.."[?1049h"..esc.."[?1049l")
    t:clear()
    t:close()
  end)

  test.test("a synchronized frame keeps its previous rows until the end marker", function()
    local view=plugin.class({shell="DUMMY"})
    view.size.x,view.size.y=320,120
    view:update()
    local draw_text,draw_rect=renderer.draw_text,renderer.draw_rect
    local ok,err=pcall(function()
      local painted={}
      renderer.draw_rect=function() end
      renderer.draw_text=function(_,text) painted[#painted+1]=text return 0 end
      view:input("before")
      view:draw()
      test.equal(table.concat(painted),"before")
      painted={}
      view:input(esc.."[?2026h\rAFTER!")
      view:draw()
      test.equal(table.concat(painted),"before")
      painted={}
      view:input(esc.."[?2026l")
      view:draw()
      test.equal(table.concat(painted),"AFTER!")
      view:input("\r"..esc.."[Ké界!")
      test.equal(view:get_text(0,0,0,3),"é界")
      test.equal(view:get_text(0,3,0,4),"!")
    end)
    renderer.draw_text,renderer.draw_rect=draw_text,draw_rect
    view:close()
    assert(ok,err)
  end)
end)
