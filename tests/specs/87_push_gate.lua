local lib = require("lib")

lib.test("push gate keeps every spec and bounds editor concurrency", function()
  local hook = table.concat(vim.fn.readfile(".githooks/pre-push"), "\n")
  lib.ok(hook:find("tests/run.sh --jobs 4 >", 1, true) ~= nil)
  lib.eq(nil, hook:find("--changed", 1, true))
  lib.eq(nil, hook:find("--no-verify", 1, true) and hook:match("\n[^#\n]*%-%-no%-verify"))
  lib.ok(hook:find("exit 1", 1, true) ~= nil, "failed tests must still refuse the push")
end)
