export function registerCommands(api, voice) {
  const location = api.location ?? api.data.location.default()
  const setEnabled = async (enabled) => {
    await voice.setEnabled({ enabled }, { location })
    api.ui.toast.show({
      variant: "success",
      message: `Spoken Replies ${enabled ? "enabled" : "disabled"}`,
    })
  }
  api.keymap.layer(() => ({
    mode: "global",
    commands: [
      {
        id: "local.tts-on",
        title: "Enable Spoken Replies",
        group: "Voice",
        palette: true,
        slash: { name: "tts-on" },
        run: () => setEnabled(true),
      },
      {
        id: "local.tts-off",
        title: "Disable Spoken Replies and stop speech",
        group: "Voice",
        palette: true,
        slash: { name: "tts-off" },
        run: () => setEnabled(false),
      },
      {
        id: "local.tts-stop",
        title: "Stop current speech without disabling Spoken Replies",
        group: "Voice",
        palette: true,
        slash: { name: "tts-stop" },
        run: () => api.keymap.dispatch("tts.play-pause"),
      },
    ],
  }))
}
