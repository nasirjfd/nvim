// Handles nvimopen:// links (made by claude-nvim.py from file paths Claude Code prints): opens the file
// in a running Neovim inside herdr, over the RPC registry of lua/core/herdr-open.lua. Never types into a
// terminal and never starts another editor.
// Which Neovim: among the registered ones whose herdr pane still exists, the one whose working directory
// contains the file (deepest wins); ties prefer the Claude pane's tab, then its workspace.
import os from "node:os"
import path from "node:path"
import { readdir, readFile, stat, appendFile } from "node:fs/promises"
import { execFile } from "node:child_process"
import { sendToNeovim, focusPane, command } from "../opencode/nvim-references/references.mjs"

const log = path.join(os.homedir(), "Library/Logs/nvim-open.log")
const note = (text) => appendFile(log, `${new Date().toISOString()} ${text}\n`).catch(() => {})
const notify = (message) => new Promise((resolve) => execFile("osascript",
  ["-e", `display notification ${JSON.stringify(String(message))} with title "Open in Neovim"`], () => resolve()))

export function parseLink(href) {
  const url = new URL(href)
  if (url.protocol !== "nvimopen:") throw new Error(`Not an nvimopen link: ${href}`)
  const number = (key) => {
    const value = Number(url.searchParams.get(key) ?? 1)
    return Number.isSafeInteger(value) && value >= 1 ? value : 1
  }
  const file = url.searchParams.get("path")
  if (!file || !path.isAbsolute(file) || /[\0\r\n]/.test(file)) throw new Error("The link has no absolute file path.")
  return { ref: { path: path.normalize(file), line: number("line"), column: number("col") }, from: url.searchParams.get("pane") }
}

const inside = (dir, file) => dir && (file === dir || file.startsWith(dir.endsWith("/") ? dir : dir + "/"))

export function choose(candidates, file, from) {
  const caller = candidates.panes.find((p) => p.pane_id === from)
  const score = (c) => {
    const dirs = [c.pane.foreground_cwd, c.pane.cwd].filter((d) => inside(d, file))
    const depth = dirs.length ? Math.max(...dirs.map((d) => d.length)) : -1
    return [depth, c.pane.tab_id === caller?.tab_id ? 1 : 0, c.pane.workspace_id === caller?.workspace_id ? 1 : 0]
  }
  const ranked = candidates.nvims.map((c) => ({ c, s: score(c) }))
    .sort((a, b) => b.s[0] - a.s[0] || b.s[1] - a.s[1] || b.s[2] - a.s[2])
  return ranked[0]?.c
}

async function registered(panes) {
  const dir = path.join(os.tmpdir(), `nvim-herdr-${process.getuid()}`)
  const found = []
  for (const name of await readdir(dir).catch(() => [])) {
    if (!name.endsWith(".json")) continue
    try {
      const entry = JSON.parse(await readFile(path.join(dir, name), "utf8"))
      const pane = panes.find((p) => p.pane_id === entry.pane)
      process.kill(entry.pid, 0) // still running
      if (pane && typeof entry.herdr === "string") found.push({ entry, pane })
    } catch {}
  }
  return found
}

export async function main(href) {
  await note(`link ${href}`)
  const { ref, from } = parseLink(href)
  if (!(await stat(ref.path).catch(() => undefined))?.isFile()) throw new Error(`File no longer exists: ${ref.path}`)
  const panes = JSON.parse(await command("herdr", ["pane", "list"])).result?.panes ?? []
  const nvims = await registered(panes)
  if (!nvims.length) throw new Error("No Neovim is running in herdr.")
  const { entry, pane } = choose({ nvims, panes }, ref.path, from)
  const env = { ...process.env, HERDR_SOCKET_PATH: entry.herdr }
  await sendToNeovim(ref, pane, env)
  const caller = panes.find((p) => p.pane_id === from)
  if (pane.tab_id !== caller?.tab_id) await command("herdr", ["tab", "focus", pane.tab_id]).catch(() => {})
  await focusPane(pane, env)
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main(process.argv[2] ?? "").catch(async (error) => {
    await note(`error ${error.message}`)
    await notify(error.message)
    process.exitCode = 1
  })
}
