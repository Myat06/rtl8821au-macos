-- Mac app: scan, pick a network, connect through the USB adapter, Stop to disconnect.
-- Built by scripts/build-app.sh (fills in __PROJECT__). A password you type is saved
-- in your Keychain through a private temp file (never on a command line), then deleted.
property proj : "__PROJECT__"
property stopFile : "/tmp/wifi-tplink.stop"
property logFile : "/tmp/wifi-tplink.log"
property ttl : "TP-Link Wi-Fi"

on sh(cmd)
	return do shell script "cd " & quoted form of proj & " && " & cmd
end sh

on alive()
	return (do shell script "pgrep -x alfa-netd || true") is not ""
end alive

on stopBridge()
	do shell script "touch " & quoted form of stopFile
	repeat 20 times
		if not my alive() then return true
		delay 1
	end repeat
	-- did not stop on its own: ask the system to stop it (one more password prompt)
	try
		do shell script "pkill -INT -x alfa-netd; sleep 6; pkill -TERM -x alfa-netd; sleep 3" with administrator privileges
	end try
	return not my alive()
end stopBridge

on esc(t)
	set AppleScript's text item delimiters to "\\"
	set parts to text items of t
	set AppleScript's text item delimiters to "\\\\"
	set t to parts as text
	set AppleScript's text item delimiters to "\""
	set parts to text items of t
	set AppleScript's text item delimiters to "\\\""
	set t to parts as text
	set AppleScript's text item delimiters to ""
	return t
end esc

-- Ask for the password (hidden; press Show to see and check it) and save it. Returns true if saved.
on askAndSave(ssid)
	set d to display dialog "Password for \"" & ssid & "\":" with title ttl default answer "" with hidden answer buttons {"Cancel", "Show", "Save"} default button "Save"
	set pw to text returned of d
	if button returned of d is "Show" then
		set d to display dialog "Password for \"" & ssid & "\" (visible):" with title ttl default answer pw buttons {"Cancel", "Save"} default button "Save"
		set pw to text returned of d
	end if
	if pw is "" then return false
	set f to my sh("umask 077; mktemp /tmp/wifipw.XXXXXX")
	set fh to open for access POSIX file f with write permission
	set eof of fh to 0
	write "add-generic-password -s alfa-netd -a \"" & my esc(ssid) & "\" -w \"" & my esc(pw) & "\"" & linefeed to fh as «class utf8»
	close access fh
	try
		do shell script "security -i < " & quoted form of f & "; rm -f " & quoted form of f
	on error
		do shell script "rm -f " & quoted form of f
		return false
	end try
	return true
end askAndSave

on quit
	try
		my stopBridge()
	end try
	continue quit
end quit

on run
	if my alive() then
		set r to display alert "Already connected" message "The adapter bridge is running." buttons {"Leave it", "Stop it"} default button "Leave it"
		if button returned of r is "Stop it" then
			if my stopBridge() then
				display notification "Disconnected, Mac Wi-Fi restored." with title ttl
			else
				display alert "Could not stop the bridge" message "Run in Terminal: sudo pkill -9 -x alfa-netd; networksetup -setairportpower en0 on" as critical
			end if
		end if
		return
	end if
	
	display notification "Scanning (about 20 s) ..." with title ttl
	try
		set raw to my sh("./scripts/wifi-list.sh")
	on error msg
		display alert "Cannot scan" message msg & return & return & "Is the TP-Link adapter plugged in?" as critical
		return
	end try
	if raw is "" then
		display alert "No suitable network" message "No 2.4 GHz password-protected network found nearby."
		return
	end if
	
	set names to {}
	set labels to {}
	set AppleScript's text item delimiters to tab
	repeat with ln in paragraphs of raw
		set parts to text items of (ln as text)
		set end of names to item 3 of parts
		set end of labels to (item 3 of parts) & "   (" & (item 1 of parts) & " dBm)"
	end repeat
	set AppleScript's text item delimiters to ""
	set picked to choose from list labels with prompt "Connect to:" with title ttl OK button name "Connect"
	if picked is false then return
	repeat with i from 1 to count of labels
		if item i of labels is (item 1 of picked) then set ssid to item i of names
	end repeat
	
	try
		set acct to my sh("./scripts/wifi-acct.sh " & quoted form of ssid)
	on error
		try
			if not my askAndSave(ssid) then return
		on error number -128
			return
		end try
		set acct to ssid
	end try
	
	try
		set pskFile to my sh("f=$(mktemp /tmp/wifipsk.XXXXXX) && security find-generic-password -s alfa-netd -a " & quoted form of acct & " -w > \"$f\" && echo \"$f\"")
	on error msg
		display alert "Could not read the saved password" message msg as critical
		return
	end try
	
	do shell script "rm -f " & quoted form of stopFile & "; : > " & quoted form of logFile
	display notification "Connecting to " & ssid & " ..." with title ttl
	-- macOS blocks a root helper from running files in ~/Documents, so the daemon and
	-- helper are copied to a root-owned folder (same prompt as starting the bridge).
	set stage to my sh("d=$(mktemp -d /tmp/tplink-stage.XXXXXX) && cp alfa-netd scripts/wifi-gui-run.sh \"$d\"/ && echo \"$d\"")
	set lib to "/usr/local/libexec/tplink-wifi"
	try
		do shell script "install -d -o root -g wheel -m 755 " & lib & " && install -o root -g wheel -m 755 " & quoted form of stage & "/alfa-netd " & quoted form of stage & "/wifi-gui-run.sh " & lib & "/ && rm -rf " & quoted form of stage & " && " & lib & "/wifi-gui-run.sh " & quoted form of acct & " " & quoted form of pskFile & " " & quoted form of stopFile & " > " & quoted form of logFile & " 2>&1 &" with administrator privileges
	on error
		do shell script "rm -rf " & quoted form of pskFile & " " & quoted form of stage
		return
	end try
	
	set ok to false
	repeat 45 times
		delay 2
		if (do shell script "grep -c 'Bridge running' " & quoted form of logFile & " || true") is not "0" then
			set ok to true
			exit repeat
		end if
		if (do shell script "grep -cE 'Connection failed|not found|Needs root|No supported' " & quoted form of logFile & " || true") is not "0" then exit repeat
	end repeat
	if not ok then
		set tailTxt to do shell script "tail -n 6 " & quoted form of logFile & " | cut -c1-120"
		my stopBridge()
		display alert "Could not connect to " & ssid message tailTxt as critical
		return
	end if
	
	repeat
		set r to display dialog "Connected to " & ssid & "." & return & "Mac's own Wi-Fi is off meanwhile." with title ttl buttons {"Stop"} default button "Stop" giving up after 15
		if gave up of r is false then exit repeat
		if not my alive() then
			display alert "Connection ended" message "The bridge stopped (the network may have dropped it)."
			return
		end if
	end repeat
	if my stopBridge() then
		display notification "Disconnected, Mac Wi-Fi restored." with title ttl
	else
		display alert "Could not stop the bridge" message "Run in Terminal: sudo pkill -9 -x alfa-netd; networksetup -setairportpower en0 on" as critical
	end if
end run
