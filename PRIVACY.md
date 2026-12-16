# Privacy

ClockOffice runs on your Mac and has no server. Apart from the phone page below, which you switch on yourself, it sends nothing to its author or to any third party, has no telemetry and needs no account.

## What it reads

- Claude Code's session files and transcripts in `~/.claude/`, to list your sessions and show their last messages.
- Codex's conversation files in `~/.codex/sessions/`, if there are any, for the same purpose. It writes nothing there, and Codex text is not given to the summary model; it leaves your Mac only to your own phone, if you switch on the phone page.
- The list of running processes, to find which editor window hosts a session.

## What leaves your Mac

Without the phone page, one thing, and only while "Summaries in plain words" is on (it is on by default): the last message of an idle Claude Code session is given to a small model through your own Claude Code (`claude -p`), under your own Anthropic account and plan, to decide whether it ends on a question and to write a one-line summary. Anthropic handles that text under the terms of your own account. Switch the setting off in the menu and that stops too.

## What it stores, and where

- `~/Library/Application Support/ClockOffice/`: `events.jsonl` (when each question appeared and how long it waited), `summaries.json`, screenshots you pasted into a reply, backups of `~/.claude/settings.json` made before the optional dialog hook is switched on, and `diagnostics.txt`.
- `~/.clockoffice/`: a random secret shared between the app and its editor extension, and the port each editor window listens on.
- `~/Library/Caches/ClockOffice/pictures`: copies of the pictures you pasted into a session, so the app can show them in the conversation. A picture not looked at for two weeks is cleared out.

Besides these, macOS keeps the app's preferences (window size, the "Summaries in plain words" setting), a web cache and the widget's data under `io.github.marykovziridze.clockoffice` in `~/Library`. To remove everything, run `./install.sh --remove`. It takes ClockOffice's entries out of `~/.claude/settings.json` (and keeps a backup of that file in `~/Library/Application Support/ClockOffice settings backup`), then deletes the app and those three folders. If you delete the folders by hand while "Show usage and model" is on, your Claude Code status line keeps pointing at a script that no longer exists.

The phone page (off by default) adds `phone-passcode.json` (your passcode as a salted, slow hash, never the passcode itself) and `phone.log` (when the phone unlocked, when a passcode was wrong, and what the phone sent: the words of a reply, with clear secrets masked, or which request was allowed or denied) to the first folder. With the phone's notifications on, `phone-push.json` holds the address Apple gave your phone and the key this Mac signs with.

## What it changes

- Only if you switch on "Show the words of Claude Code dialogs": two hook entries in `~/.claude/settings.json`, with a backup. Switching it off removes them.
- Only if you switch on "Show usage and model": it puts a small script in front of your status line command in `~/.claude/settings.json`, with a backup. The script hands Claude Code's status data (how much of your plan's limits is used, and the model) to the app on this Mac, then runs your own status line exactly as before. Switching it off puts your command back.
- Only if you choose "Set up replying in …": it installs its extension in that editor.
- Only if you press "Close session": after a four-second Undo it asks that session's Claude Code process to quit. It first checks that the process started when Claude Code's own record of the session says, so it cannot end another program.

## Links in a conversation

Web addresses and file paths in a conversation are links. A file path becomes a link only when that file exists on your Mac. A click on a link opens a web page in your browser, a page, picture or document in its own app, and any other plain file in the editor the session runs in. A folder, an app or anything that could run is shown in the Finder, never opened. Nothing a conversation names is ever run.

## The phone page

Only if you switch on "Phone page": your sessions and their conversations can be read on your phone. They go from this Mac to your phone through your own Tailscale network, encrypted on the way; nothing is stored on a server. The app offers the page on this Mac's address in that network only, lets in only devices signed in with your own Tailscale login, and shows nothing before your passcode. The phone can only look until you also switch on "Answer from the phone"; then whoever has your passcode can type into your sessions and allow or deny what Claude asks. Switching the page off, or quitting the app, takes the address away.

So that your phone accepts only this Mac behind that address, the app makes a certificate here and you install its public half on the phone. Nothing about it is published. It is good for this one address; the key that could sign more certificates is deleted as soon as the page's own is made. The page's key stays in `phone-certificate/` in the app's folder, readable by your user only. To take it off the phone, remove the ClockOffice profile in Settings > General > VPN & Device Management.

A reply you have not sent yet is kept on the phone, in the page's own storage, for a day at most or until you send it, so a lock does not lose it. The bare page is kept there too, with the time your Mac last answered, so the icon can say when your Mac can't be reached. Nothing Claude said is kept there.

A photo or a file you add on the phone goes the same way to this Mac, into `attachments/phone/` in the app's folder, readable by your user only, and is deleted there after about a month. A photo is made smaller on the phone first, and its place and camera details are left out; any other file is kept as it is. The session is told where the file is, so Claude reads it, as with a file you attach on the Mac. Pictures in a conversation are shown on the phone while it is unlocked and not kept there.

A page a session opened on this Mac, or names in its words, can be opened on the phone: one this Mac serves itself (`http://localhost…`), or an `.html` file with the pictures, styles and scripts in its own folder. The app passes it on through your Tailscale network at an address of its own, apart from the phone page, so nothing in such a page can answer a session. Each page you tap gets a new port, and the one before closes, so one page can't read the next. An `.html` file is shown sandboxed: it can't read the other files of its folder, and it can't keep anything in the phone's storage. Only the page you tapped is shown, and only while the phone is unlocked. `phone.log` notes its name. A page can load things from the internet, as it would on the Mac.

Notifications, if you turn them on at the foot of the phone's list, go through Apple's push service, the only way a page can reach a phone. The message is empty: Apple learns that this Mac nudged that phone, and when, not which session or what about. The phone writes the words "A session needs you" itself. The app calls no other address for this.

Tailscale itself knows your account, your devices and when they connect, under its own terms.

## Network

The app listens on `127.0.0.1` (this Mac only), port 47863, for its own widget and the optional hook. With the phone page on, it also listens on this Mac's Tailscale address, port 47865 for that page and a passing port for each page of this Mac you open from it, while it is shown, and on port 47866 while the window that sets up your phone is open (the steps and the certificate's public half, nothing else). The editor extension listens on `127.0.0.1` too and answers only calls that carry the shared secret.
