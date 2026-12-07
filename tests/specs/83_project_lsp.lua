local lib = require("lib")
local h = require("support")

lib.test("Neovim uses Intelephense for PHP without enabling Laravel LSP", function()
  local screen = h.nvim(h.tmpdir())
  lib.eq(
    { true, false },
    screen:exec([[
    return { vim.lsp.is_enabled('intelephense'), vim.lsp.is_enabled('laravel_lsp') }
  ]])
  )
  screen:close()
end)

lib.test("project LSP names the missing executable and still starts the other servers", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    _G.project_lsp_test = { notices = {}, started = {} }
    _G.missing_lsp = vim.fn.getcwd() .. '/missing-laravel-lsp'
    vim.g.project_lsp_filetypes = { 'php', 'blade' }
    vim.lsp.get_configs = function()
      return {
        { name = 'laravel_lsp', cmd = { _G.missing_lsp }, filetypes = { 'php', 'blade' } },
        { name = 'intelephense', cmd = function() end, filetypes = { 'php' } },
      }
    end
    vim.lsp.is_enabled = function() return true end
    local start = vim.lsp.start
    vim.lsp.start = function(config, opts)
      table.insert(_G.project_lsp_test.started, { config.name, config.root_dir, opts.attach })
      if config.name == 'laravel_lsp' then
        return start(config, opts)
      end
    end
    vim.notify = function(message, level)
      table.insert(_G.project_lsp_test.notices, { message, level })
    end
    require('core.project-lsp').setup()
    vim.api.nvim_exec_autocmds('VimEnter', { group = 'ProjectLspBootstrap' })
  ]])
  h.wait(screen, function()
    return screen:exec(
      "return #_G.project_lsp_test.notices > 0 and #_G.project_lsp_test.started > 0"
    )
  end, "the project LSP bootstrap did not finish")
  local result = screen:exec("return _G.project_lsp_test")
  local missing = screen:exec("return _G.missing_lsp")
  local root = screen:exec("return vim.fs.normalize(vim.fn.getcwd())")
  lib.eq({
    {
      ("Laravel LSP could not start: `%s` was not found or is not executable. Install it or add it to Neovim's PATH."):format(
        missing
      ),
      vim.log.levels.WARN,
    },
  }, result.notices)
  lib.eq({ { "intelephense", root, false } }, result.started)
  screen:close()
end)
