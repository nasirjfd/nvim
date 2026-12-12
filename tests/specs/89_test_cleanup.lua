local t = require("lib")
local h = require("support")

t.test(
  "test supervisor reaps detached children on success, failure, crash and interruption",
  function()
    local result = vim
      .system({ "python3", "tests/supervisor_checks.py" }, { text = true })
      :wait(90000)
    t.eq(0, result.code, (result.stdout or "") .. (result.stderr or ""))
  end
)

t.test("screen cleanup kills an unresponsive embedded editor and is repeatable", function()
  local screen = h.nvim()
  local pid = screen:exec("return vim.fn.getpid()")
  t.ok(vim.uv.kill(pid, "sigstop"))
  screen:close()
  t.ok(screen.exit_code ~= nil, "close returned before the editor exited")
  screen:close()
end)
