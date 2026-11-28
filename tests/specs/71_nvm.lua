local lib = require("lib")
local h = require("support")

package.path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
  .. "/lua/?.lua;"
  .. package.path
local nvm = require("core.nvm")

lib.test("nvm: finds the default Node binary for GUI-launched Neovim", function()
  local dir = h.tmpdir() .. "/nvm"
  local node = dir .. "/versions/node/v22.14.0/bin/node"
  h.write(dir .. "/alias/default", { "v22.14.0" })
  h.write(node, { "#!/bin/sh" })
  vim.uv.fs_chmod(node, 493)
  lib.eq(node, nvm.node_bin(dir))
end)
