-- Find the Node executable installed by nvm when Neovim was launched outside
-- an interactive shell (so nvm has not amended PATH).
local M = {}

local function read(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  return ok and lines[1] and vim.trim(lines[1]) or nil
end

function M.node_bin(nvm_dir)
  nvm_dir = nvm_dir or vim.env.NVM_DIR or (vim.env.HOME and vim.fs.joinpath(vim.env.HOME, ".nvm"))
  if not nvm_dir then
    return nil
  end

  local alias, seen = "default", {}
  while alias and not seen[alias] do
    seen[alias] = true
    local value = read(vim.fs.joinpath(nvm_dir, "alias", alias))
    if not value then
      break
    end
    local version = value:match("^(v?%d+%.%d+%.%d+)$")
    if version then
      if version:sub(1, 1) ~= "v" then
        version = "v" .. version
      end
      local node = vim.fs.joinpath(nvm_dir, "versions", "node", version, "bin", "node")
      return vim.fn.executable(node) == 1 and node or nil
    end
    alias = value:match("^([%w_./%-]+)$")
  end

  local candidates =
    vim.fn.glob(vim.fs.joinpath(nvm_dir, "versions", "node", "*", "bin", "node"), false, true)
  table.sort(candidates)
  for i = #candidates, 1, -1 do
    if vim.fn.executable(candidates[i]) == 1 then
      return candidates[i]
    end
  end
end

return M
