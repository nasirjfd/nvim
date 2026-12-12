import fs from "node:fs"
import path from "node:path"
import os from "node:os"
import { fileURLToPath } from "node:url"
import { createRequire } from "node:module"
import { source, upstream, stamp } from "./build.mjs"

export const packagePath = "./local-packages/spoken-replies-continuous"
export const options = JSON.parse(fs.readFileSync(path.join(source, "options.json")))
const commands = path.resolve(source, "../spoken-replies-commands")
const configDir = path.join(process.env.XDG_CONFIG_HOME ?? path.join(os.homedir(), ".config"), "opencode")

export function mergeConfig(config, target) {
  if (!config || Array.isArray(config) || typeof config !== "object")
    throw new Error("OpenCode config must be an object")
  if (config.plugins !== undefined && !Array.isArray(config.plugins))
    throw new Error("OpenCode plugins must be an array")
  const isVoice = (entry) => {
    const name = typeof entry === "string" ? entry : entry?.package
    return name === packagePath || name === target ||
      name === "@scotteza/opencode-spoken-replies" ||
      name?.startsWith("@scotteza/opencode-spoken-replies@")
  }
  const entries = config.plugins ?? []
  const current = entries.find(isVoice)
  const entry = {
    ...(typeof current === "object" ? current : {}),
    package: packagePath,
    options: { ...(current?.options ?? {}), ...options },
  }
  const result = []
  for (const item of entries) {
    if (!isVoice(item)) result.push(item)
    else if (!result.includes(entry)) result.push(entry)
  }
  if (!result.includes(entry)) result.push(entry)
  return { ...config, plugins: result }
}

function readConfig() {
  if (fs.existsSync(path.join(configDir, "opencode.jsonc")))
    throw new Error("Merge speech options into opencode.jsonc manually; comments will not be overwritten")
  const file = path.join(configDir, "opencode.json")
  if (fs.existsSync(file) && fs.lstatSync(file).isSymbolicLink())
    throw new Error("Refusing to replace a symlinked OpenCode config; merge speech options manually")
  if (!fs.existsSync(file)) return { $schema: "https://opencode.ai/config.json" }
  try {
    return JSON.parse(fs.readFileSync(file))
  } catch {
    throw new Error("Invalid JSON in OpenCode config; fix it before syncing")
  }
}

export function configure() {
  const file = path.join(configDir, "opencode.json")
  const config = readConfig()
  const merged = mergeConfig(config, path.join(configDir, packagePath))
  if (JSON.stringify(config) === JSON.stringify(merged)) return
  fs.mkdirSync(configDir, { recursive: true })
  const temp = `${file}.${process.pid}.tmp`
  const mode = fs.existsSync(file) ? fs.statSync(file).mode & 0o777 : 0o600
  try {
    fs.writeFileSync(temp, JSON.stringify(merged, null, 2) + "\n", {
      flag: "wx", mode,
    })
    fs.chmodSync(temp, mode)
    fs.renameSync(temp, file)
  } finally {
    fs.rmSync(temp, { force: true })
  }
}

function equal(a, b) {
  if (!fs.readFileSync(a).equals(fs.readFileSync(b))) throw new Error(`Outdated speech file: ${b}`)
}

function* files(dir, prefix = "") {
  for (const entry of fs.readdirSync(path.join(dir, prefix), { withFileTypes: true })) {
    const name = path.join(prefix, entry.name)
    if (entry.isDirectory()) yield* files(dir, name)
    else yield name
  }
}

export function check() {
  const target = path.join(configDir, packagePath)
  const config = readConfig()
  if (JSON.stringify(config) !== JSON.stringify(mergeConfig(config, target)))
    throw new Error("Speech plugin registration/options need syncing")
  for (const file of ["package.json", "package-lock.json"])
    equal(path.join(source, file), path.join(target, file))
  const { dir, tui } = upstream(target)
  for (const file of files(path.join(dir, "dist"))) {
    if (file === "tui-plugin.js") {
      if (fs.readFileSync(path.join(target, "dist", file), "utf8") !== tui)
        throw new Error("Continuous playback patch needs syncing")
    } else equal(path.join(dir, "dist", file), path.join(target, "dist", file))
  }
  equal(path.join(source, "continuous-player.mjs"), path.join(target, "dist/continuous-player.mjs"))
  equal(path.join(source, "coreaudio-player.swift"), path.join(target, "bin/coreaudio-player.swift"))
  equal(path.join(source, "LICENSE"), path.join(target, "LICENSE"))
  fs.accessSync(path.join(target, "bin/coreaudio-player"), fs.constants.X_OK)
  if (JSON.stringify(stamp(target)) !== fs.readFileSync(path.join(target, "bin/build.json"), "utf8"))
    throw new Error("Rebuild the native speech helper on this machine")
  for (const name of ["kokoro-js", "@huggingface/transformers"])
    fs.accessSync(path.join(target, "node_modules", name, "package.json"))
  const require = createRequire(path.join(target, "package.json"))
  if (!require("onnxruntime-node").listSupportedBackends().some((backend) => backend.name === "cpu"))
    throw new Error("Speech inference CPU backend is unavailable")
  for (const file of ["commands.mjs", "index.js", "tui.js"])
    equal(path.join(commands, file), path.join(configDir, "plugins/spoken-replies-commands", file))
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    if (process.argv[2] === "configure") configure()
    else if (process.argv[2] === "validate")
      mergeConfig(readConfig(), path.join(configDir, packagePath))
    else if (process.argv[2] === "check") check()
    else throw new Error("Usage: node manage.mjs configure|validate|check")
  } catch (error) {
    // Do not print config values: unrelated settings may contain credentials.
    console.error(error.message)
    process.exitCode = 1
  }
}
