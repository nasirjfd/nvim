import path from "node:path"
import os from "node:os"
import { createHash } from "node:crypto"
import { realpath, stat, lstat, readFile } from "node:fs/promises"
import { fileURLToPath } from "node:url"
import { execFile } from "node:child_process"
import { promisify } from "node:util"
import net from "node:net"

const exec = promisify(execFile)
export const missingPane = 'Label your Neovim pane "nvim" in this herdr tab, then try again.'

export async function command(program, args) {
  const { stdout } = await exec(program, args, { timeout: 5000, maxBuffer: 2 * 1024 * 1024 })
  return stdout
}

export function parseReference(input) {
  let text = input.trim().replace(/^@/, "")
  if (/^(?:https?:|[a-z][a-z\d+.-]*:\/\/(?!\/))/i.test(text) && !text.startsWith("file://")) return
  const location = text.match(/(?:#L?(\d+)(?:-L?\d+)?|:(\d+)(?::(\d+))?)$/)
  let line = 1, column = 1
  if (location) {
    line = Number(location[1] ?? location[2])
    column = Number(location[3] ?? 1)
    text = text.slice(0, location.index)
  }
  if (/^[a-z][a-z\d+.-]*:/i.test(text) && !text.startsWith("file://")) return
  if (!Number.isSafeInteger(line) || !Number.isSafeInteger(column) || line < 1 || column < 1) return
  try {
    text = text.startsWith("file://") ? fileURLToPath(text) : decodeURIComponent(text)
  } catch { return }
  if (!text || /[\0\r\n]/.test(text) || !/(?:^|\/)[^/]+\.[\w.-]+$/.test(text)) return
  return { path: text, line, column }
}

export function references(text) {
  const found = new Map()
  const add = (value) => {
    const ref = parseReference(value)
    if (ref) found.set(`${ref.path}:${ref.line}:${ref.column}`, ref)
  }
  // A Markdown label can be abbreviated: trust the full target, not the label.
  text = text.replace(/\[[^\]\n]*\]\(\s*(?:<([^>\n]+)>|([^\s)]+))(?:\s+"[^"]*")?\s*\)/g,
    (_match, angle, target) => { add(angle ?? target); return " " })
  text = text.replace(/`([^`\n]+)`/g, (_match, code) => { add(code); return " " })
  for (const match of text.matchAll(/(?:^|[\s([{"'])((?:@|\/|\.\.?\/)?[\w./~+-]+\.[\w.-]+(?::\d+(?::\d+)?|#L?\d+(?:-L?\d+)?)?)(?=$|[\s)\]},.;!?'"`])/gm)) {
    add(match[1].replace(/\.$/, ""))
  }
  return [...found.values()]
}

export function findPane(panes, callerID) {
  const caller = panes.find((pane) => pane.pane_id === callerID)
  if (!caller) throw new Error("Cannot identify this OpenCode pane. Run OpenCode inside herdr.")
  const matches = panes.filter((pane) => pane.tab_id === caller.tab_id && pane.label === "nvim")
  if (!matches.length) throw new Error(`Neovim pane not found. ${missingPane}`)
  if (matches.length > 1) throw new Error('More than one pane is labeled "nvim" in this tab. Keep that label on just one pane.')
  return matches[0]
}

// OpenCode 2.5.1 has no link-opening hook. Intercept file links at the
// renderer's dispatch boundary, before its browser-only handler sees them.
// Never reinterpret a hover, selection drag, right click or modified click.
export function installFileClicks(renderer, open, onError) {
  if (typeof renderer.sendMouseEvent !== "function" ||
      typeof renderer.getLinkAt !== "function" ||
      typeof renderer.getSelection !== "function") {
    throw new Error("This OpenCode renderer does not support Neovim file clicks. HTTP links are unchanged.")
  }
  const original = renderer.sendMouseEvent
  let active = true
  let pending = Promise.resolve()
  function dispatch(target, event) {
    const modifiers = event.modifiers ?? {}
    if (active && event.type === "up" && event.button === 0 && event.isDragging &&
        !modifiers.ctrl && !modifiers.alt && !modifiers.shift && !modifiers.meta) {
      const selection = renderer.getSelection()
      if (selection?.isStart === true && selection.behavior === "cell") {
        const href = renderer.getLinkAt(event.x, event.y)
        // HTTP(S), fragments and other non-file schemes retain native behavior.
        const ref = typeof href === "string" ? parseReference(href) : undefined
        if (ref) {
          event.preventDefault?.()
          event.stopPropagation?.()
          // Keep native selection cleanup synchronous; serialize only the opens.
          pending = pending.then(() => active ? open(ref) : undefined).catch(onError)
          return pending
        }
      }
    }
    return original.call(this, target, event)
  }
  renderer.sendMouseEvent = dispatch
  return () => {
    active = false
    if (renderer.sendMouseEvent === dispatch) renderer.sendMouseEvent = original
  }
}

export function registryPath(socket, pane, tmp = os.tmpdir(), uid = process.getuid()) {
  const key = createHash("sha256").update(`${socket}/${pane}`).digest("hex")
  return path.join(tmp, `nvim-herdr-${uid}`, `${key}.json`)
}

export async function targetPane(env = process.env, run = command) {
  if (!env.HERDR_PANE_ID || !env.HERDR_SOCKET_PATH) throw new Error("Run OpenCode inside herdr to open references in Neovim.")
  const result = JSON.parse(await run("herdr", ["pane", "list"]))
  return findPane(result.result?.panes ?? [], env.HERDR_PANE_ID)
}

export async function resolveReference(ref, root, run = command) {
  const base = await realpath(root)
  const inside = (file) => {
    const relative = path.relative(base, file)
    return relative !== ".." && !relative.startsWith(`..${path.sep}`) && !path.isAbsolute(relative)
  }
  const valid = async (file) => {
    try {
      const canonical = await realpath(file)
      return inside(canonical) && (await stat(canonical)).isFile() ? canonical : undefined
    } catch { return }
  }
  const exact = await valid(path.resolve(base, ref.path))
  if (exact) return [{ ...ref, path: exact }]
  if (path.isAbsolute(ref.path) || ref.path.split("/").includes("..")) {
    throw new Error(`File is missing or outside the session project: ${ref.path}`)
  }
  const name = path.basename(ref.path).replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  const output = await run("fd", ["--type", "f", "--absolute-path", "--max-results", "201", "--", `^${name}$`, base])
  const files = output.trim().split("\n").filter(Boolean)
  if (files.length >= 201) throw new Error("Too many matching files. Use a full project-relative path in the response.")
  const suffix = ref.path.replace(/^\.\//, "")
  const matches = await Promise.all(files.filter((file) => file.endsWith(`/${suffix}`)).map(valid))
  const unique = [...new Set(matches.filter(Boolean))]
  if (!unique.length) throw new Error(`File not found in the session project: ${ref.path}`)
  return unique.map((file) => ({ ...ref, path: file }))
}

function vimString(text) { return `'${text.replace(/'/g, "''")}'` }

export async function sendToNeovim(ref, pane, env = process.env, run = command) {
  let entry
  try {
    const file = registryPath(env.HERDR_SOCKET_PATH, pane.pane_id)
    const [directory, info] = await Promise.all([lstat(path.dirname(file)), lstat(file)])
    if (!directory.isDirectory() || !info.isFile() ||
        directory.uid !== process.getuid() || info.uid !== process.getuid() ||
        (directory.mode & 0o077) !== 0 || (info.mode & 0o077) !== 0) {
      throw new Error("Registry is not private")
    }
    entry = JSON.parse(await readFile(file, "utf8"))
  } catch {
    throw new Error('The "nvim" pane is not connected. In that Neovim, run :lua require("core.herdr-open").setup() and try again.')
  }
  if (entry.pane !== pane.pane_id || entry.herdr !== env.HERDR_SOCKET_PATH || typeof entry.server !== "string") {
    throw new Error('The "nvim" pane connection is stale. Run :lua require("core.herdr-open").setup() in Neovim.')
  }
  const payload = { ...ref, pane: pane.pane_id, herdr: env.HERDR_SOCKET_PATH }
  const expression = `json_encode(luaeval("require('core.herdr-open').open(_A)", json_decode(${vimString(JSON.stringify(payload))})))`
  let result
  try {
    result = JSON.parse(await run("nvim", ["--server", entry.server, "--remote-expr", expression]))
  } catch {
    throw new Error('Cannot reach the Neovim in the "nvim" pane. Run :lua require("core.herdr-open").setup() there and try again.')
  }
  if (!result.ok) throw new Error(result.error ?? "Neovim could not open the reference.")
}

export function focusPane(pane, env = process.env) {
  return new Promise((resolve, reject) => {
    const socket = net.createConnection(env.HERDR_SOCKET_PATH)
    let data = ""
    socket.setTimeout(3000, () => socket.destroy(new Error("Timed out focusing the Neovim pane.")))
    socket.on("error", reject)
    socket.on("connect", () => socket.write(JSON.stringify({
      id: "nvim-reference", method: "pane.focus", params: { pane_id: pane.pane_id },
    }) + "\n"))
    socket.on("data", (chunk) => {
      data += chunk.toString()
      if (!data.includes("\n")) return
      socket.end()
      try {
        const response = JSON.parse(data.split("\n")[0])
        if (response.error) reject(new Error(`File opened, but herdr could not focus Neovim: ${JSON.stringify(response.error)}`))
        else resolve()
      } catch (error) { reject(error) }
    })
    socket.on("end", () => { if (!data.includes("\n")) reject(new Error("herdr closed the connection before focusing Neovim.")) })
  })
}
