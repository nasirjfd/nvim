local t = require("lib")
local h = require("support")

local function insert(screen, keys)
  screen:input("i")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'i'")
  end, "Could not enter Insert mode")
  screen:input(keys)
end

t.test("insert Ctrl: unhandled keys never insert control characters or notation", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec("vim.cmd('enew')")
  insert(screen, "before<C-z><C-b><C-1><C-.><C-S-z>after<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Unhandled Ctrl keys interrupted insertion")
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Ctrl: assigned mappings and native editing still work", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.bo.expandtab = false
    vim.keymap.set('i', '<C-z>', 'GLOBAL')
    vim.keymap.set('i', '<C-b>', 'LOCAL', { buffer = 0 })
    vim.keymap.set('i', '<C-1>', function() vim.g.ctrl_callback = true end)
  ]])
  insert(screen, "<C-z><C-b><C-1> word<C-w>x<BS>y<Tab>z<CR>end<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.g.ctrl_callback == true and vim.api.nvim_get_mode().mode == 'n'")
  end, "Assigned Ctrl shortcuts were swallowed")
  t.eq(
    { "GLOBALLOCAL y\tz", "end" },
    screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
  )
end)

t.test("insert Ctrl: native word navigation, digraphs and literal ordinary text survive", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    -- Use the native digraph command, not LSP signature help.
    pcall(vim.keymap.del, 'i', '<C-k>')
  ]])
  insert(screen, "one two<C-Left>X<C-Right><C-k>o:<C-v>!<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Native Ctrl commands interrupted insertion")
  t.eq({ "one Xtwoö!" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Ctrl: literal control bytes cannot reintroduce caret notation", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec("vim.cmd('enew')")
  insert(screen, "before<C-v><C-z><C-v><C-a>after<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Literal Ctrl input interrupted insertion")
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Cmd: unassigned characters never become buffer text", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec("vim.cmd('enew')")
  insert(screen, "before<D-q><D-S-q><D-1><D-M-q><D-C-q>after<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Cmd keys interrupted insertion")
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Cmd: assigned and late buffer/global mappings still work", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.keymap.set('i', '<D-q>', 'GLOBAL')
    vim.keymap.set('i', '<D-e>', 'LOCAL', { buffer = 0 })
    vim.keymap.set('i', '<D-1>', function() vim.g.cmd_callback = true end)
  ]])
  insert(screen, "<D-q><D-e><D-1><Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.g.cmd_callback == true and vim.api.nvim_get_mode().mode == 'n'")
  end, "Assigned Cmd shortcuts were swallowed")
  t.eq({ "GLOBALLOCAL" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Cmd: real save shortcut survives and ordinary text is unchanged", function()
  local dir = h.tmpdir()
  h.write(dir .. "/note.txt", { "" })
  local screen = h.nvim(dir)
  screen:exec("vim.cmd('edit note.txt')")
  insert(screen, "plain text<D-s>")
  h.wait(screen, function()
    return table.concat(h.read(dir .. "/note.txt"), "\n") == "plain text"
  end, "Cmd+S did not save from Insert mode")
  screen:input("<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Could not leave Insert mode after saving")
  screen:exec("vim.cmd('enew')")
  insert(screen, "<D-q><Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Could not leave Insert mode in a new buffer")
  t.eq({ "" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Cmd: late normal shortcuts run without losing the insertion point", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.keymap.set('n', '<D-q>', function() vim.g.normal_cmd = vim.fn.mode() end)
  ]])
  insert(screen, "before<D-q>after<Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.g.normal_cmd ~= nil and vim.api.nvim_get_mode().mode == 'n'")
  end, "Normal Cmd shortcut did not run from Insert mode")
  t.eq("n", screen:exec("return vim.g.normal_cmd"))
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test("insert Cmd: Insert mappings take priority over normal shortcuts", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.keymap.set('n', '<D-q>', function() vim.g.wrong_mode_action = true end)
    vim.keymap.set('i', '<D-q>', 'INSERT', { buffer = 0 })
  ]])
  insert(screen, "<D-q><Esc>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
  end, "Insert Cmd mapping interrupted insertion")
  t.eq({ "INSERT" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
  t.eq(false, screen:exec("return vim.g.wrong_mode_action == true"))
end)

t.test("insert Cmd: Cmd E opens Recent Files with an editable search", function()
  local dir = h.tmpdir()
  h.write(dir .. "/recent.txt", { "recent file" })
  local screen = h.nvim(dir)
  screen:exec([[
    vim.cmd('enew')
    vim.g.original_insert_buf = vim.api.nvim_get_current_buf()
    vim.v.oldfiles = { vim.fn.getcwd() .. '/recent.txt' }
  ]])
  insert(screen, "draft<D-e>")
  h.wait(screen, function()
    return screen:exec([[
      local p = Snacks.picker.get({ source = 'recent' })[1]
      return p and vim.api.nvim_get_current_buf() == p.input.win.buf
        and vim.api.nvim_get_mode().mode:sub(1, 1) == 'i'
    ]])
  end, "Cmd E did not open Recent Files from Insert mode")
  screen:input("needle")
  h.wait(screen, function()
    return screen:exec([[
      local p = Snacks.picker.get({ source = 'recent' })[1]
      return p and p.input.filter.pattern == 'needle'
    ]])
  end, "Recent Files search was not editable")
  t.eq(
    { "draft" },
    screen:exec("return vim.api.nvim_buf_get_lines(vim.g.original_insert_buf, 0, -1, false)")
  )
end)

t.test("insert Cmd: normal buffer mappings, expressions and remapping resolve normally", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.keymap.set('n', '<D-q>', '<Cmd>let g:wrong_normal = 1<CR>')
    vim.keymap.set('n', '<D-q>', function()
      return '<Cmd>let g:normal_expression = get(g:, "normal_expression", 0) + 1<CR>'
    end, { buffer = 0, expr = true })
    vim.keymap.set('n', '<D-1>', '<D-q>', { remap = true })
  ]])
  insert(screen, "before<D-q><D-1>after<Esc>")
  h.wait(screen, function()
    return screen:exec([[
      return vim.g.normal_expression == 2 and vim.api.nvim_get_mode().mode == 'n'
    ]])
  end, "Normal buffer mapping did not resolve from Insert mode")
  t.eq(false, screen:exec("return vim.g.wrong_normal == 1"))
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)

t.test(
  "insert Cmd: Insert chords take priority and Normal-only prefixes cannot steal text",
  function()
    local screen = h.nvim(h.tmpdir())
    screen:exec([[
    vim.cmd('enew')
    vim.keymap.set('n', '<D-q>', function() vim.g.wrong_normal = true end)
    vim.keymap.set('i', '<D-q>x', 'INSERT', { buffer = 0 })
    vim.keymap.set('n', '<D-1>x', function() vim.g.wrong_chord = true end)
  ]])
    insert(screen, "<D-q>x<D-1>after<Esc>")
    h.wait(screen, function()
      return screen:exec("return vim.api.nvim_get_mode().mode == 'n'")
    end, "Cmd prefix stole ordinary Insert-mode input")
    t.eq({ "INSERTafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
    t.eq(false, screen:exec("return vim.g.wrong_normal == true or vim.g.wrong_chord == true"))
  end
)

t.test("insert Cmd: Cmd R reads its second key without inserting it", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('enew')
    vim.notify = function(message) vim.g.rename_note = message end
  ]])
  insert(screen, "before<D-r>r<D-r><D-r>after<Esc>")
  h.wait(screen, function()
    return screen:exec([[
      return vim.g.rename_note == 'No language server can rename here'
        and vim.api.nvim_get_mode().mode == 'n'
    ]])
  end, "Cmd R did not run its rename action from Insert mode")
  t.eq({ "beforeafter" }, screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
end)
