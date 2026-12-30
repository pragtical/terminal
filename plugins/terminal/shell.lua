local native = require "plugins.terminal.libterminal"
local M = {}

---@param path? string
---@return boolean
local function executable(path)
  if not path or path:sub(1, 1) ~= "/" then return false end
  local info = system.get_file_info(path)
  -- Older native modules can only use Pragtical's file check.
  return info ~= nil and info.type == "file"
    and (not native.is_executable or native.is_executable(path))
end

---A desktop session may still export SHELL after an uninstall.
---@param inherited? string COMSPEC on Windows, SHELL on Unix.
---@return string
function M.default(inherited)
  if PLATFORM == "Windows" then
    if inherited and inherited ~= "" then return inherited end
    return [[C:\Windows\System32\cmd.exe]]
  end

  -- Leave relative names to execvp with the child's PATH and cwd.
  if inherited and inherited ~= "" then
    if inherited:sub(1, 1) ~= "/" or executable(inherited) then
      return inherited
    end
  end
  local login = native.login_shell and native.login_shell()
  if executable(login) then return login end
  return "/bin/sh"
end

return M
