#!/bin/sh
# Runs open-in-nvim.mjs with the node install.sh recorded (herdr's server has no nvm in its PATH).
NODE=$(cat "$HERDR_PLUGIN_CONFIG_DIR/node" 2>/dev/null)
[ -x "$NODE" ] || NODE=$(command -v node)
exec "$NODE" ../open-in-nvim.mjs "$HERDR_PLUGIN_CLICKED_URL"
