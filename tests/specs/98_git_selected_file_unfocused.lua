local lib = require("lib")
local h = require("support")

-- With the cursor in the diff, the file shown there must still stand out in the Git pane: a
-- visible blue tint, not the editor's CursorLine (barely different from the background).
lib.test(
  "Git pane keeps the open file clearly highlighted while the diff has the cursor",
  function()
    local path = "a-selected-file.txt"
    local dir = h.repo({ [path] = { "one" }, ["other.txt"] = { "two" } })
    h.write(dir .. "/" .. path, { "changed" })
    local screen = h.nvim(dir, 200, 40)
    screen:exec("vim.cmd('CodeDiff scm')")
    h.wait(screen, function()
      return screen:exec(
        [[
      local p = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
      if not p then return false end
      for line = 1, vim.api.nvim_buf_line_count(p.bufnr) do
        local node = p.tree:get_node(line)
        if node and node.data and node.data.path == ... then
          vim.api.nvim_set_current_win(p.winid)
          vim.api.nvim_win_set_cursor(p.winid, { line, 0 })
          _G.selected_panel = p
          return true
        end
      end
      return false
    ]],
        { path }
      )
    end, "file did not appear in Git")
    screen:input("<CR>")
    h.wait(screen, function()
      return screen:exec("return vim.api.nvim_get_current_win() ~= _G.selected_panel.winid")
    end, "Enter did not move the cursor into the diff")

    local colors = screen:exec([[
    local function bg(name) return vim.api.nvim_get_hl(0, { name = name, link = false }).bg end
    return { nc = bg('CodeDiffExplorerSelectedNC'), normal = bg('Normal'), cursorline = bg('CursorLine') }
  ]])
    lib.ok(colors.nc ~= nil, "the unfocused selection has no background")
    lib.ok(colors.nc ~= colors.cursorline, "the unfocused selection is still the subtle CursorLine")
    local function distance(a, b)
      local d = 0
      for _, shift in ipairs({ 16, 8, 0 }) do
        d = d
          + math.abs(bit.band(bit.rshift(a, shift), 0xff) - bit.band(bit.rshift(b, shift), 0xff))
      end
      return d
    end
    lib.ok(
      distance(colors.nc, colors.normal) >= 60,
      "the unfocused selection is too close to the background"
    )

    h.wait(screen, function()
      screen:flush()
      local row, col = h.find_on_screen(screen, path)
      return row ~= nil and screen:highlight(row, col).background == colors.nc
    end, "the open file's row does not use the unfocused selection colour")

    screen:exec("vim.cmd('colorscheme jb')")
    lib.ok(
      screen:exec(
        "return vim.api.nvim_get_hl(0, { name = 'CodeDiffExplorerSelectedNC', link = false }).bg"
      ) == colors.nc,
      "the colour is not restored after a colour scheme change"
    )
    screen:close()
  end
)
