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
    dependencies = { "nvim-lua/plenary.nvim" },
    config = function()
      require("CopilotChat").setup({
        log_level = "warn",
        providers = { copilot = { get_models = require("core.copilot-draft-client").models } },
      })
      require("core.commit-sparkle").listen_for_auth()
    end,
  },
}
