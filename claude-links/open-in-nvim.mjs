// Handles nvimopen:// links (made by claude-nvim.py from file paths Claude Code prints): opens the file
// in a running Neovim inside herdr, over the RPC registry of lua/core/herdr-open.lua. Never types into a
// terminal and never starts another editor.
// Like the opencode nvim-references plugin: the Neovim pane of Claude's own herdr tab (the one labelled
// "nvim" when there are several), and a project-relative path is looked up under Claude's directory. Only
// when that tab has no Neovim: the registered one whose directory contains the file (deepest wins).
// Started by NvimOpenLink.app (Cmd+click) or the herdr plugin in herdr-plugin/ (Ctrl+click).
import os from "node:os"
import path from "node:path"
import { readdir, readFile, stat, appendFile } from "node:fs/promises"
import { execFile } from "node:child_process"
import { sendToNeovim, focusPane, command, resolveReference } from "../opencode/nvim-references/references.mjs"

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
  const root = url.searchParams.get("root")
  if (!file || /[\0\r\n]/.test(file)) throw new Error("The link has no file path.")
  if (!path.isAbsolute(file) && !(root && path.isAbsolute(root))) throw new Error("The link has no project directory.")
  return {
    ref: { path: path.isAbsolute(file) ? path.normalize(file) : file, line: number("line"), column: number("col") },
    root, from: url.searchParams.get("pane"),
  }
}

const inside = (dir, file) => dir && (file === dir || file.startsWith(dir.endsWith("/") ? dir : dir + "/"))

export function choose(candidates, file, from) {
  const caller = candidates.panes.find((p) => p.pane_id === from)
  const own = candidates.nvims.filter((c) => caller && c.pane.tab_id === caller.tab_id)
  const labelled = own.filter((c) => c.pane.label === "nvim")
  if (labelled.length === 1) return labelled[0]
  if (own.length === 1) return own[0]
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

// Several files end with the path: the one under the chosen Neovim's directory, else ask.
async function pick(matches, dir) {
  const under = matches.filter((m) => inside(dir, m.path))
  if (under.length === 1 || matches.length === 1) return (under.length === 1 ? under : matches)[0]
  const list = (under.length ? under : matches).map((m) => m.path)
  const script = `choose from list ${JSON.stringify(list).replace(/^\[/, "{").replace(/\]$/, "}")} with title "Open in Neovim" with prompt "Several files match:"`
  const answer = (await command("osascript", ["-e", script]).catch(() => "false")).trim()
  return answer === "false" ? undefined : matches.find((m) => m.path === answer)
}

export async function main(href) {
  await note(`link ${href}`)
  const { ref: link, root, from } = parseLink(href)
  let ref = link
  const panes = JSON.parse(await command("herdr", ["pane", "list"])).result?.panes ?? []
  const nvims = await registered(panes)
  if (!nvims.length) throw new Error("No Neovim is running in herdr.")
  let chosen
  if (path.isAbsolute(ref.path)) {
    if (!(await stat(ref.path).catch(() => undefined))?.isFile()) throw new Error(`File no longer exists: ${ref.path}`)
    chosen = choose({ nvims, panes }, ref.path, from)
  } else {
    const matches = await resolveReference(ref, root)
    chosen = choose({ nvims, panes }, matches[0].path, from)
    ref = await pick(matches, chosen.pane.foreground_cwd ?? chosen.pane.cwd)
    if (!ref) return
  }
  const { entry, pane } = chosen
  const env = { ...process.env, HERDR_SOCKET_PATH: entry.herdr }
  await sendToNeovim(ref, pane, env)
  const caller = panes.find((p) => p.pane_id === from)
  if (pane.tab_id !== caller?.tab_id) await command("herdr", ["tab", "focus", pane.tab_id]).catch(() => {})
  await focusPane(pane, env)
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main(process.argv[2] || process.env.HERDR_PLUGIN_CLICKED_URL || "").catch(async (error) => {
    await note(`error ${error.message}`)
    await notify(error.message)
    process.exitCode = 1
  })
}
