local lib = require("lib")
local h = require("support")

lib.test("GDScript uses Godot's TCP language server and project root", function()
  local dir = h.repo({ ["game/project.godot"] = { "config_version=5" } })
  h.write(dir .. "/game/scripts/player.gd", { "extends Node3D", "", "func _ready():", "\tpass" })
  local screen = h.nvim(dir)
  lib.ok(screen:exec("return vim.lsp.is_enabled('gdscript')"), "GDScript LSP is not enabled")
  lib.eq({ "gdscript" }, screen:exec("return vim.lsp.config.gdscript.filetypes"))
  lib.eq({ "project.godot" }, screen:exec("return vim.lsp.config.gdscript.root_markers"))
  lib.ok(screen:exec("return type(vim.lsp.config.gdscript.cmd) == 'function'"))
  lib.eq(
    { "127.0.0.1", 6005 },
    screen:exec([[
    local connect = vim.lsp.rpc.connect
    local endpoint
    vim.lsp.rpc.connect = function(host, port)
      endpoint = { host, port }
      return function() end
    end
    local ok, err = pcall(dofile, vim.fn.stdpath('config') .. '/lsp/gdscript.lua')
    vim.lsp.rpc.connect = connect
    assert(ok, err)
    return endpoint
  ]])
  )
  screen:exec([[
    vim.lsp.config('gdscript', {
      cmd = function(dispatchers, config)
        _G.gdscript_root = config.root_dir
        local closing, id = false, 0
        return {
          request = function(method, _, callback)
            id = id + 1
            vim.schedule(function()
              callback(nil, method == 'initialize' and { capabilities = {} } or nil)
            end)
            return true, id
          end,
          notify = function() return true end,
          is_closing = function() return closing end,
          terminate = function()
            closing = true
            dispatchers.on_exit(0, 0)
          end,
        }
      end,
    })
    vim.cmd('edit game/scripts/player.gd')
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.gdscript_root == vim.fn.getcwd() .. '/game'")
  end, "GDScript did not select project.godot instead of the enclosing Git root")
  lib.eq("gdscript", screen:exec("return vim.bo.filetype"))
  screen:close()
end)

lib.test("GDScript starts Tree-sitter highlighting on first open", function()
  local dir = h.tmpdir()
  h.write(dir .. "/player.gd", { "extends Node3D", "", "func _ready():", "\tpass" })
  local screen = h.nvim(dir)
  screen:exec([[
    vim.lsp.enable('gdscript', false)
    vim.cmd('edit player.gd')
  ]])
  h.wait(screen, function()
    return screen:exec([[
      local active = vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()]
      return vim.bo.filetype == 'gdscript' and active and active.tree:lang() == 'gdscript'
    ]])
  end, "GDScript Tree-sitter highlighting did not start")
  lib.ok(
    screen:exec([[
    local parser = vim.treesitter.get_parser(0)
    return not parser:parse()[1]:root():has_error()
  ]]),
    "GDScript fixture did not parse"
  )
  screen:close()
end)
