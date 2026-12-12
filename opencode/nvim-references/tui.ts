import { Plugin } from "@opencode/plugin/tui"
import { installFileClicks, targetPane, resolveReference, sendToNeovim, focusPane } from "./references.mjs"

export default Plugin.define({
  id: "local.nvim-references",
  setup(context) {
    const localSessions = new Set<string>()
    const report = (error: unknown) => context.ui.toast.show({
      title: "Open file in Neovim",
      message: error instanceof Error ? error.message : String(error),
      variant: "error",
      duration: 9000,
    })
    try {
      return installFileClicks(context.renderer, async (ref) => {
        const route = context.ui.router.current()
        if (route.type !== "session") throw new Error("Open file links from a conversation.")
        // Fail clearly before any filesystem lookup if this tab has no nvim pane.
        await targetPane()
        const session = context.data.session.get(route.sessionID)
        if (session?.location?.workspaceID || context.location?.workspaceID) {
          throw new Error("Remote workspace references cannot be opened in a local Neovim pane.")
        }
        const root = session?.location?.directory ?? context.location?.directory
        if (!root) throw new Error("Cannot determine this session's project directory.")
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
        const pane = await targetPane()
        await sendToNeovim(chosen, pane)
        await focusPane(pane)
      }, report)
    } catch (error) {
      report(error)
    }
  },
})
