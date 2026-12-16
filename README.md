# ClockOffice

See which Claude Code session is waiting for you, and answer it from the Mac menu bar.

<img src="docs/assets/menubar-dropdown.gif" width="747" alt="The top of a Mac screen. In the menu bar, next to the date, the ClockOffice icon with the number 1. A click on it drops down a list: one Claude Code session waits 51 minutes with the question &quot;Homepage is built. Put it on the preview link?&quot; and the answers yes and not yet; below it, sessions that are working and sessions that are done. A click on yes, the row says sent and the number goes.">

A coding agent stops to ask you something, and you are looking at another window. In four weeks of my own Claude Code sessions about one question in ten was never answered, and the slowest tenth waited more than twelve minutes. I counted that from the saved transcripts of my sessions, 19 October to 16 November 2026.

ClockOffice is a small Mac app for people who run several Claude Code sessions at once. It sits in the menu bar, so it is on screen whichever app you are working in, and it shows one number: how many sessions are waiting for you. Click it and you see every session, which one is waiting and what it asks, and you answer on the spot, with one click on a suggested answer or with a reply you type.

A notification tells you that something is waiting and is gone a moment later. ClockOffice sends none on your Mac: the number stays in the menu bar until you have answered, and the list shows the question itself.

| | Where it stands today |
|---|---|
| Replying from the app | when Claude Code runs in VS Code or an editor built on it |
| Terminal, iTerm, tmux | you see the question and jump to its window |
| Permission prompts | Allow and Deny from the app, once "Show the words of Claude Code dialogs" is switched on |
| On your phone | iPhone, or Android (beta), over your own Tailscale network: Allow, Deny, questions and plans in any session, the Claude app's included; typed messages to sessions in VS Code or an editor built on it. Off by default, [set it up](docs/phone-setup.md) |
| Version | 0.1.0, built on your Mac with one script, used on one Mac so far |

## How it differs

On 17 November 2026 I looked at four other Mac apps for Claude Code sessions. Each does part of what ClockOffice does, and each does something ClockOffice doesn't.

| App | It has, ClockOffice hasn't | ClockOffice has, it hasn't |
|---|---|---|
| Nudge | Homebrew install; answers Codex too | one-click answers to multiple-choice questions (Nudge sends you to the terminal for those); every session in one list with its waiting time |
| Vibe Notch | sits in the notch; a ready-built download | typed replies; every session in one list |
| c9watch | also watches Cursor Agent and Pi; a command line; Homebrew install | answers a session (c9watch can watch, stop and open one) |
| cc-status-bar | an Apple-notarized download; notifications | answers from the list (cc-status-bar opens the terminal) |

I didn't find one that lists every waiting session with how long it has waited and lets you answer each from that list.

## What you get

- Every Claude Code session on your Mac in one list, whichever window it runs in: VS Code, Cursor, Windsurf, Antigravity or a terminal.
- Your Codex conversations in the same list. You see what each one is doing and what it asks, and you answer in its own window.
- The question itself, and how long it has waited. No more opening five windows to find the one that stopped.
- An answer from the menu bar. One click when the question offers choices, a reply box when it does not.
- Your plan usage at the foot of the list, on the Mac and on the phone, if you switch it on.
- The same list on your iPhone or Android phone, if you [set it up](docs/phone-setup.md), and the answers too: no Remote Control needed, and no server in between. The page comes from your own Mac, so the Mac has to be awake: it is kept awake on the charger, not on battery.
- On the phone, the pictures a session looked at or names, up close; what is changed in its folder since the last commit; and a way to stop a session that is at work.
- Permission requests of helpers (subagents) that work in the background. While you are away they are held for your phone; at the Mac they come up in the session's own window.
- It runs on your Mac. No server, no telemetry. Only the phone page needs an account, with Tailscale.

<img src="mac/docs/demo.gif" width="442" alt="A seven-second recording of the ClockOffice dropdown. Two sessions are waiting. A click on the suggested answer &quot;yes&quot; answers the first, a typed reply answers the second, and the number next to the clock in the menu bar goes from 2 to 1 to none.">

<img src="docs/assets/phone-answer.gif" width="720" alt="An eleven-second animation on a colourful desktop. Close up on a phone with the real ClockOffice page: a passcode unlocks it, the list says one session needs you, waiting 51 minutes, and a tap opens it: Claude asks to run npm run deploy:preview. The view pulls back to show a Mac beside the phone; a dashed line with a lock and the word Tailscale draws itself between them. A tap on Allow, then a dot travels along the line to the Mac, and the number 1 next to the clock in the Mac menu bar goes.">

## What the colours mean

Each session is a dial.

| Dial | Meaning |
|---|---|
| Yellow ring, the hand goes round | Working. Leave it alone. |
| Orange ring with a soft shine that breathes | It needs you: a question, or a permission. The only thing in the app that pulses. |
| Green ring, still | Finished. |
| Red ring, still | Your Claude plan's limit is used up. The Claude Code session waits until the limit resets. Shown only with "Show usage and model" switched on. |

The number next to the icon in the menu bar counts the sessions that need you.

<img src="docs/assets/window-light.png" width="720" alt="The ClockOffice window: every session on the left with its dial, the conversation of the selected session on the right, and a message box at the bottom.">

There is a desktop widget too, in two sizes.

## Install

You need a Mac on macOS 14 or later, Claude Code, and Apple's command-line tools (`xcode-select --install`; no Xcode). Node.js is needed only if you want to reply from the app.

```sh
git clone https://github.com/marykovziridze/clockoffice
cd clockoffice
./install.sh
```

The script checks your Mac first (macOS version, Apple's command-line tools, Claude Code) and tells you what's missing. Then it builds the app, puts it in `~/Applications` and starts it, and the icon shows up in your menu bar. On my Mac the first build took under two minutes. Installing changes nothing in `~/.claude`.

To take it out again, run `./install.sh --remove`. It puts `~/.claude/settings.json` back the way it was before ClockOffice, then deletes the app and everything it stored, except a backup of that settings file.

There is no download to double-click. I don't sign the app with an Apple developer certificate, so macOS would stop a ready-made copy. An app you build yourself runs.

To reply from the app, right-click the icon in the menu bar and choose "Set up replying in …". That installs a small extension in the editor that hosts your sessions. Without it you still see every question and jump to its window in one click.

On your phone: [docs/phone-setup.md](docs/phone-setup.md). Keyboard shortcuts and the widget: [mac/README.md](mac/README.md).

## What it does on your machine

- It reads Claude Code's own session files in `~/.claude/` to know which sessions exist and what each is doing.
- If you use Codex, it reads Codex's conversation files in `~/.codex/sessions/` the same way. It writes nothing there, changes no Codex setting, and what it reads stays on your Mac, or goes to your own phone with the phone page on.
- On by default: for an idle session it asks a small model, through your own Claude Code and inside your own plan, whether the last message ends on a question, and to write the one-line summary. About 2,000 tokens per message. Only Claude Code text goes there; a Codex conversation is never sent. Switch it off in the menu ("Summaries in plain words") and fixed wording rules do the job.
- Off by default: "Show the words of Claude Code dialogs" and "Show usage and model" each add an entry to `~/.claude/settings.json` and keep a backup.
- It listens on `127.0.0.1` only (port 47863), for its own widget and those optional entries. With the phone page on (off by default), also on this Mac's address in your own Tailscale network.
- The editor extension types your reply, plus one Enter, into that session's own terminal. Never into whichever terminal happens to be active.
- Close the app and your sessions behave exactly as they did without it.

More: [PRIVACY.md](PRIVACY.md).

## Not proven yet

- Version 0.1.0. So far it has run on my Mac only (macOS 26.5, Apple silicon).
- It reads Claude Code's session files, and Claude Code does not promise to keep their format. An update can break it.
- Mac only.

## Tests

```sh
cd mac && swift test                        # the logic
cd app && npm ci && npm run test:ext        # the editor extension, in an isolated copy of VS Code
```

`ClockOffice --render <folder>` draws every screen to PNG with sample sessions. The pictures on this page are made from those renders; in the first one, the menu bar and the pointer around the app are drawn.

## Related

[Clockwork](https://github.com/marykovziridze/clockwork) keeps parallel Claude Code sessions from overwriting each other's work. ClockOffice shows you which of them is waiting for you. Same dial.

## License

MIT. Provided as is, without support.

Made by [Mary Kovziridze](https://github.com/marykovziridze).
