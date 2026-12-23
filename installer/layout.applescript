-- Lays out the SSHEdit.dmg window: icon view, no toolbar, the background picture, the app on the
-- left and Applications on the right of the arrow. build.sh runs it while the disk is attached.
-- Window 600 x 380 like the picture; icon centres match the arrow in make-background.swift.
tell application "Finder"
	tell disk "SSHEdit"
		open
		set current view of container window to icon view
		set toolbar visible of container window to false
		set statusbar visible of container window to false
		set bounds of container window to {200, 120, 800, 500}
		set viewOptions to icon view options of container window
		set arrangement of viewOptions to not arranged
		set icon size of viewOptions to 128
		set text size of viewOptions to 13
		set background picture of viewOptions to file ".background:background.tiff"
		set position of item "SSHEdit.app" of container window to {150, 170}
		set position of item "Applications" of container window to {450, 170}
		close
		open
		update without registering applications
		delay 2
		close
	end tell
end tell
