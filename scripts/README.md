# Profiling Terminal and Ghostty

Run from the Terminal checkout on Linux with Pragtical, the installed Terminal
plugin, and a built sibling Ghostty checkout. Use a private directory because
the recordings include process names, git history and editor contents.

```sh
work=$(mktemp -d)
mkdir -p "$work/terminal/plugins" "$work/ghostty"
cp -r ~/.config/pragtical/plugins/terminal "$work/terminal/plugins/"
export SDL_VIDEO_DRIVER=dummy PRAGTICAL_RENDERER=surface
export PRAGTICAL_USERDIR="$work/terminal"
PROFILE_APP=btop pragtical run scripts/capture.lua
export PROFILE_INPUT="$work/terminal/btop.frames"
pragtical run scripts/profile.lua
PRAGTICAL_USERDIR="$work/ghostty" PROFILE_GHOSTTY=../ghostty \
  pragtical run scripts/profile.lua
```

Repeat with `lazygit` or `nvim` in both the capture and input path. The
capture sends 90 navigation keys at about 30 Hz, alternating direction every
30 keys. It requires a running TUI that accepts these keys without prompting.
The replay also accepts `.frames` files from `../ghostty/scripts/profile.lua`.

Check that both runs report the same grid size. Replay uses one warmup and
five measured passes by default (`PROFILE_REPEATS`). Compare total frame
cost, not just draw time: the plugins extract screen data at different stages.
Total includes parsing, update, draw submission and presentation, but not
PTY delays, editor scheduling or display refresh. Run serially, alternate
order, and compare medians from multiple runs on the same recording.

For a separate diagnostic run, set `PROFILE_OUTPUT="$work/terminal-btop"`
to save a final PNG and a LuaJIT sample profile if `jit.p` is available.
On systems that ship it separately, link the matching LuaJIT module directory
into the isolated user directory, e.g. `ln -s /usr/share/luajit-2.1/jit "$work/terminal/jit"`.
Use a different prefix for each plugin. Keep these artifacts out of git.
