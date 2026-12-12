import { execFileSync } from "node:child_process"

export const defaultVoice = "System default"

export function parseVoices(list) {
  const voices = new Map([[defaultVoice, { id: defaultVoice, name: defaultVoice, accent: "macOS" }]])
  for (const line of list.split(/\r?\n/)) {
    const match = /^(.+?)\s+([a-z]{2,3}(?:[_-][A-Za-z0-9]+)+)\s+#/.exec(line)
    if (!match) continue
    const [, name, locale] = match
    voices.set(name, { id: name, name, accent: locale })
  }
  return [...voices.values()]
}

let voices
export function systemVoices() {
  if (!voices) {
    try {
      voices = parseVoices(execFileSync("/usr/bin/say", ["-v", "?"], { encoding: "utf8", timeout: 2500 }))
    } catch {
      return parseVoices("")
    }
  }
  return voices
}

export const isSystemVoice = (name) =>
  typeof name === "string" && systemVoices().some((voice) => voice.id === name)
