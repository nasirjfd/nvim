import { Plugin } from "@opencode/plugin/tui"
import { references, targetPane, resolveReference, sendToNeovim, focusPane } from "./references.mjs"

export default Plugin.define({
  id: "local.nvim-references",
  setup(context) {
    let busy = false
    const localSessions = new Set<string>()
    context.keymap.layer(() => ({
      commands: [{
        id: "local.nvim-references.open",
        title: "Open response reference in Neovim",
        group: "Neovim",
        bind: "<leader>o",
        palette: true,
        slash: { name: "nvim" },
        run: async () => {
          if (busy) return
          busy = true
          try {
            const route = context.ui.router.current()
            if (route.type !== "session") throw new Error("Open a conversation first, then choose a response reference.")
            // Check the label first, even when the response contains no references.
            await targetPane()
            await context.data.session.message.sync(route.sessionID)
            const messages = context.data.session.message.list(route.sessionID)
            const message = messages.filter((item) => item.type === "assistant" &&
              item.content.some((part) => part.type === "text" && part.text.trim()))
              .sort((a, b) => b.time.created - a.time.created)[0]
            const refs = references(message?.content.filter((part) => part.type === "text").map((part) => part.text).join("\n") ?? "")
            if (!refs.length) throw new Error("No file references found in the latest response. Ask for file paths with line numbers.")
            const ref = await context.ui.dialog.select({
              title: "Open in Neovim",
              options: refs.map((value) => ({
                title: `${value.path}:${value.line}`,
                description: value.column > 1 ? `Column ${value.column}` : undefined,
                value,
              })),
            })
            if (!ref) return
            const session = context.data.session.get(route.sessionID)
            if (session?.location?.workspaceID || context.location?.workspaceID) {
              throw new Error("Remote workspace references cannot be opened in a local Neovim pane.")
            }
            const root = session?.location?.directory ?? context.location?.directory
            if (!root) throw new Error("Cannot determine this session's project directory.")
            // The public client API cannot prove that its server shares this
            // computer's filesystem. Require explicit local access per session.
            const localKey = `${route.sessionID}:${root}`
            if (!localSessions.has(localKey)) {
              const confirmed = await context.ui.dialog.confirm({
                title: "Use this session's paths as local files?",
                message: `Project: ${root}\nOnly confirm if this session runs on this computer. Remote paths may refer to different local files.`,
                label: { confirm: "Use local files", cancel: "Cancel" },
              })
              if (!confirmed) return
              localSessions.add(localKey)
            }
            const matches = await resolveReference(ref, root)
            const chosen = matches.length === 1 ? matches[0] : await context.ui.dialog.select({
              title: "Several files match — choose the full path",
              options: matches.map((value) => ({ title: value.path, value })),
            })
            if (!chosen) return
            // Recheck the live pane label after the user has spent time in the picker.
            const pane = await targetPane()
            await sendToNeovim(chosen, pane)
            await focusPane(pane)
          } catch (error) {
            context.ui.toast.show({
              title: "Open in Neovim",
              message: error instanceof Error ? error.message : String(error),
              variant: "error",
              duration: 9000,
            })
          } finally { busy = false }
        },
      }],
    }))
  },
})
