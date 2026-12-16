local lib = require("lib")
local h = require("support")

lib.test("Cmd+A selects the whole buffer from normal, insert and visual mode", function()
  local dir = h.tmpdir()
  h.write(dir .. "/a.txt", { "one", "two", "three", "four" })
  local screen = h.nvim(dir)
  screen:exec("vim.cmd.edit('a.txt')")

  local function selects_all(keys)
    screen:input("<Esc>")
    h.wait(screen, function()
      return screen:exec("return vim.fn.mode() == 'n'")
    end, "Esc did not return to normal mode")
    screen:input("2G" .. keys .. "<D-a>")
    h.wait(screen, function()
      return screen:exec([[
        return vim.fn.mode() == 'V' and vim.fn.line('v') == 1 and vim.fn.line('.') == 4
      ]])
    end, "Cmd+A after '" .. keys .. "' did not select every line")
    lib.eq(
      { "one", "two", "three", "four" },
      screen:exec("return vim.api.nvim_buf_get_lines(0, 0, -1, false)")
    )
  end

  selects_all("")
  selects_all("i")
  selects_all("v")
  screen:close()
end)
