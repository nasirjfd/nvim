-- Handles nvimopen:// links only (see README.md). install.sh fills in the node and script paths.
on open location theURL
	do shell script "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin " & quoted form of "__NODE__" & " " & quoted form of "__SCRIPT__" & " " & quoted form of theURL & " >/dev/null 2>&1 &"
end open location
