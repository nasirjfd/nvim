import { setTimeout as delay } from "node:timers/promises"

// /reload tears down and recreates server RPC registrations concurrently with
// TUI setup. A transient missing RPC must not permanently remove the keymap.
export async function waitForVoiceState(voice, location, {
  attempts = 40,
  sleep = delay,
} = {}) {
  for (let attempt = 0; ; attempt++) {
    try {
      return await voice.getEnabled({}, { location })
    } catch (error) {
      if (attempt + 1 >= attempts) throw error
      await sleep(100)
    }
  }
}
