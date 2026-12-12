import { Plugin } from "@opencode/plugin/tui"
import { Rpc } from "@opencode/plugin/rpc"
import { registerCommands } from "./commands.mjs"

// Match Spoken Replies' public RPC contract; do not edit its installed package.
const state = {
  type: "object",
  properties: { enabled: { type: "boolean" } },
  required: ["enabled"],
  additionalProperties: false,
}
const VoiceRpc = Rpc.define({
  id: "opencode-spoken-replies",
  methods: {
    getEnabled: { input: { type: "object", additionalProperties: false }, output: state },
    setEnabled: { input: state, output: state },
  },
  events: { stateChanged: { schema: state } },
})

export default Plugin.define({
  id: "local.spoken-replies-commands",
  setup(api) {
    registerCommands(api, api.client.rpc(VoiceRpc))
  },
})
