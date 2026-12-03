return {
  {
    "zbirenbaum/copilot.lua",
    cmd = "Copilot",
    keys = {
      {
        "<C-CR>",
        function()
          require("core.copilot-suggestion").trigger()
        end,
        mode = "i",
        desc = "Request or accept Copilot suggestion",
      },
    },
    opts = {
      panel = { enabled = false },
      suggestion = {
        auto_trigger = false,
        trigger_on_accept = false,
        hide_during_completion = false,
        keymap = { accept = false, next = false, prev = false, dismiss = false },
      },
    },
  },
  {
    "CopilotC-Nvim/CopilotChat.nvim",
    lazy = true,
    main = "CopilotChat",
    dependencies = { "nvim-lua/plenary.nvim" },
    opts = { log_level = "warn" },
  },
}
