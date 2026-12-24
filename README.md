# Perch

A small native macOS app that sits in your **notch** and **menu bar** and holds quick switches
for your development setup.

The first switch, **Stay Awake**, replaces typing `sudo pmset -a disablesleep 1` / `0` by hand.
Your Mac keeps running even with the lid closed. A second switch, **Screen On**, stops the
display from dimming (like `caffeinate -d`).

> **The name will change.** "Perch" is a working name: a [notch app on the Mac App Store](https://apps.apple.com/app/perch/id6742724228)
> and a [Claude Code menu bar app on GitHub](https://github.com/ik-labs/perch) already use it. The app, its
> bundle ID and its files (`~/.perch`, `perch-hook`, `/etc/sudoers.d/perch`) will be renamed with it.

<p align="center">
  <img src="docs/images/notch-closed.png" width="572" alt="The closed notch: an owl with a clipboard and the project's name left of the camera, the file it writes on the right, and a blue light below for each agent at work">
  <br>
  <img src="docs/images/notch-agents.png" width="572" alt="Perch open under the notch: three Claude Code sessions, Claude's usage limits, and the Stay Awake, Screen On, StandBy and Sleep switches">
</p>

## Install

Download `Perch-<version>.dmg` from [Releases](https://github.com/BerkkanB/perch/releases) and
drag Perch to Applications. It isn't notarized, so macOS stops it the first time: open it once,
then press **Open Anyway** in System Settings → Privacy & Security.

Or build it from source. You need:

- macOS 14 (Sonoma) or later
- Xcode 15.3 or later, or just the Command Line Tools (`xcode-select --install`).
  Running the tests (`make test`) needs the full Xcode.

```bash
git clone https://github.com/BerkkanB/perch.git
cd perch
make install      # builds Perch.app, copies it to /Applications and opens it
```

The first build takes about a minute. To update, run `git pull` and `make install` again.

Other targets: `make run` (build and run from `./build`), `make test`, `make icon`, `make clean`.

### First launch

A short tour connects Claude Code, lets you choose how the notch looks while the notch itself shows
it with sample agents, and asks for what Perch can use: password-free switching for Stay Awake,
Accessibility for StandBy, notifications, and opening at login. Every page can be skipped;
**Settings → Permissions** opens the tour again.

### Set it up with Claude

Turn on **Settings → Agents → Teach Claude about Perch** and just ask: "make Perch's notch
narrower and sort sessions by name". It adds a small skill to the Claude Code setups you
connected; without it, **Copy Prompt** gives you something to paste. Claude uses
`~/.perch/bin/perch`, which you can run yourself:

```bash
~/.perch/bin/perch settings                               # every setting and what it takes
~/.perch/bin/perch set notch.full-text on notch.width 180  # the app follows at once
```

What StandBy asks for before it closes, and permissions, aren't among them: a page an agent reads
could talk it into turning them off.

Claude can also draw a character to stand in for the owls. **Settings → Notch → Make your own**
has the prompt. A character is a JSON file of small pixel drawings in `~/.perch/characters`, and
changes in Perch while Claude works on it. `perch guide` explains the format.

### Updates

Every hour Perch asks GitHub for the latest release. A newer one is downloaded in the background,
and the notch, the menu bar panel and, if you allowed them, a notification say it's ready.
**Restart to Update** puts it in place and opens it; nothing is installed before that click. The
request carries no version and nothing about you or the Mac, and you can turn it off in
**Settings → General → Auto update**.

Before it offers the restart, Perch compares the download with the checksum GitHub publishes for
it, and checks that the app inside is Perch, in that version, with its signature intact. If Perch
can't replace itself (it's in a folder you can't change, or still runs from the disk image),
**Download** opens the disk image in your browser instead.

Releases aren't signed with a Developer ID, so macOS sees each one as a new app and forgets
StandBy's Accessibility access. Perch asks for it again after an update.

### Password-free switching

The first time you use Stay Awake, macOS asks for your password, and that once is enough: Perch
then writes `/etc/sudoers.d/perch`, which allows only these two exact commands for
your user, with no password:

```
/usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -a disablesleep 1
```

The file is checked with `visudo` before it is moved into place. You can view or remove it in
**Settings → Permissions**. Once you remove it, macOS asks for your password on every change,
until you allow it there again.

## Using it

| Where | What |
| --- | --- |
| **Notch** | Rest the pointer on the notch (or click it) and a black list drops out of it: a stats line (Claude's limits, or awake time, battery and temperature), your agents, Stay Awake with a duration track, and buttons for Screen On, StandBy and Sleep. Disk space and memory join them only when nearly full, unless you turn them on in Settings → Notch. Changes made with the shortcut or by a timer show briefly beside the camera. |
| **Menu bar** | Click for the same list with everything in it: also gauges for free disk space and memory (yellow when the disk has under 30 GB free or memory pressure rises, red under 10 GB; click Storage for System Settings → Storage, Memory for Activity Monitor), and today's network traffic, downloaded and uploaded, over Wi-Fi, Ethernet and tethering. Click Network for today's top apps; Settings → Network Data keeps 30 days of per-app history and sets alerts for a daily limit and for an app that uses a lot within 10 minutes. Right-click (or ⌃-click) for a quick menu. ⌥-click toggles Stay Awake. |
| **Shortcut** | `⌃⌥⌘S` toggles Stay Awake from any app. Change it, or add one for any switch, in Settings. |

The duration track (`∞ 15m 30m 1h 2h 4h`) turns Stay Awake on for that long; ∞ means until you turn it off.
The owl beside it turns Stay Awake on by itself while agents work, and off a minute after they
finish. Scripts that will end count as work; servers, monitors and agents waiting for you don't,
unless you choose otherwise in Settings → Stay Awake.
While a timer runs, the track gives way to a countdown: the time left in large digits, **+15m**,
and a stop button whose ring shows the time left. Click the time to pick another.

<p align="center">
  <img src="docs/images/notch-stay-awake.png" width="572" alt="Stay Awake on for one hour, with the awake time, battery and temperature above it">
</p>

### Safety

A closed MacBook that never sleeps can overheat in a bag, so Stay Awake also:

- lets the Mac sleep when running on battery below a chosen level (default 15%),
- lets the Mac sleep when it is critically hot, or hot with the lid closed,
- puts the Mac to sleep when a timer ends or one of these guards trips with the lid closed
  (macOS only sleeps at the moment the lid closes, so it would otherwise keep running), and
  shows what happened in the notch once you open the lid and unlock,
- remembers timers across relaunches, and turns sleep back on at quit if a timer is running,
- can optionally turn sleep back on whenever Perch quits.

Changes made in the Terminal (`sudo pmset -a disablesleep …`) show up in Perch within 10 seconds.

## Coding agents

Perch can follow your Claude Code sessions in the notch, like the Dynamic Island:

- **Sessions**: the most important one written out (project, your last prompt, what it's doing
  now in blue), the others one line each. Click one to list its agents (what each was asked and is
  doing now), background shells and steps under the switches. One that waits for you opens in its app
  instead, and the arrow that shows under the pointer opens any of them there. Beside the camera, a click right of it
  opens the session shown in its app, without the notch opening; elsewhere it opens the notch.
- **Owls** (or plain loading dots: Settings → Notch → **Character**): each session is a little pixel owl, a manager in glasses and a tie. It paces with a
  clipboard while working (blue), waves when it needs you (orange), flutters when done (green), dozes off
  when idle (gray), and drinks coffee while only its subagents work (cyan). Each subagent is a
  worker typing on a laptop; background shells are a small terminal on legs.
- **Background work**: when the turn is over but subagents or background shells (dev servers,
  monitors) still run, the card says "In the background: 2 agents, 1 script", and its details name
  each script with its port, memory and how long it has run, and a button that stops it with
  everything it started. Scripts that go on after their agent is gone show as "Left running". Sessions already running when Perch starts show too. The "Done" message
  waits for the agents, and for scripts that will end. Beside the camera, workers and terminals show while no session is busy.
- **Beside the camera** (Settings → Notch): the character and text, only the character, or only text.
  The text is normally the project and a word or file name, and scrolls when it doesn't fit: to the
  left in English, to the right in Persian or Arabic. **Show full questions and plans** (off by
  default) makes the notch wider for session names and questions in full; when the agent keeps a task
  list, it shows what it's about to do on the left, and the current step and the next ones on the
  right.
- **Light** (Settings → Notch → **Light Under the Notch**): a soft glow under the
  closed notch, with a part for each busy agent: blue and slowly breathing while it works, larger
  and steady orange when it needs you, green for a moment when it's done. It can also be a thin line,
  small pills, or off; picking one shows it for a moment.
  Set **Show Agents** to **Never** to have only the light. A switch below it (off by default) adds a
  faint glow around each session in the open notch.
- **Displays** (Settings → Notch → **Show It On**): with more than one display, the notch follows
  your pointer to the one you're using, or stays on the main or built-in one. On a display without a
  notch, Perch draws one while there's something to show; rest the pointer on the middle of the top
  edge to open it. There it hides while an app is in full screen, except for an agent's request; a
  switch turns that off.
- **Approvals**: when Claude Code asks for permission, the notch opens with just that session: the
  whole command (long ones scroll) and **Allow** / **Deny**, or type what Claude should do instead.
  Settings → Agents can leave this to the agent's app while that's in front. "Answer in Claude" (or Ghostty, VS Code, … whichever
  app the session runs in, with its icon) brings that app forward and leaves the choice to Claude
  Code's own prompt, as does ignoring it. When Perch can't tell the app, it reads "I'll answer".
  **Later** closes the notch; the request waits in the list.
  Settings → Shortcuts can give Allow, Deny, Later and "Answer in …" a shortcut each (none by
  default). They work only while the notch is open for a request; Claude's questions take only the
  last two.
- **Names**: sessions go by their names in Claude Code, or by their project until they have one.
- **Sounds**: one when an agent needs you, another when it finishes (silent while its app is in
  front). Pick them, or none, in Settings → Agents.
- **Questions**: when Claude asks you something (its multiple-choice questions), the notch shows
  the question with its options, as radio buttons or checkboxes when you can pick several. You can
  also type an answer of your own. Several questions come one to a page: picking an answer turns
  to the next, the tabs go to any of them, and **Submit** sends them all. **Later** keeps your picks.
- **Questions at the end of a turn**: in the Claude app a turn can end with a question and a button
  or two. Such a session turns orange and comes first, with the question beside the camera, until
  you answer or dismiss it. "Answer in Claude" opens that very session; the notch can't send the
  answer, since nothing waits for it.
- **Usage**: the top line shows Claude's 5-hour and weekly limits: `5h 11% 4h1m | 7d 2% 6h1m`.
- **What just happened** shows beside the camera one thing at a time, for as long as you set in
  Settings → Notch: an agent that needs you before one that finished, and that before one that
  starts. What's cut short comes back after. "+2" counts the other busy agents, in orange when one
  of them needs you.
- A message beside the camera when a session finishes: "✓ my-project ··· Done 4m", with how long
  the turn took. The tick pops in and draws itself, the name and "Done" slide out
  from the camera, and a soft green glow blooms around the notch once. In the list it says "Done"
  for five minutes, then that it waits for your next prompt.

<p align="center">
  <img src="docs/images/notch-approval.png" width="380" alt="A Bash command waiting for approval in the notch, with Allow and Deny">
  &nbsp;
  <img src="docs/images/notch-question.png" width="380" alt="The second of three questions from Claude in the notch, with a tab for each and checkboxes to pick several">
</p>

Until it's connected the notch says **Connect Claude Code**; open it and press **Connect** (or
use **Settings → Agents**). That adds hooks and a status line to `~/.claude/settings.json` (your
previous file is kept in `~/.perch/backups`, and any status line you had keeps working). Sessions
started after connecting show up. **Disconnect** removes only Perch's entries.

If you run more than one Claude Code setup, such as a second account with
`CLAUDE_CONFIG_DIR=~/.claude-work claude`, each `~/.claude-*` folder is listed on its own: connect
the ones you want in the notch.

How it works: Claude Code runs `~/.perch/bin/perch-hook` for each event; the helper forwards it
to Perch over a Unix socket in `~/.perch` that only your user can open. If Perch isn't running,
the helper exits at once and Claude Code behaves as if Perch weren't there.

## StandBy

A full-screen status screen, like StandBy on iPhone: a large clock and the date, the
`5h / 7d / battery` line, and your coding agents: the owls large, with the plan, subagents and
steps of the one that's busy. Open it from the right-click menu, the menu bar
panel, a shortcut (Settings → Shortcuts), or after the Mac is idle for a while (Settings →
StandBy). While it shows, the display stays on, so the screen saver and macOS's auto-lock don't
start. After 10 minutes (Settings → StandBy → **Lock the Mac after**) it turns the display off so
macOS locks, but not while Stay Awake or Screen On is on: the minutes count from when they're off.

<p align="center">
  <img src="docs/images/standby.png" alt="StandBy: a large clock and the date, Claude's usage and battery, and the coding agents on the right">
</p>

It opens by fading the screen to black and letting the clock, then your agents, settle in out of
a soft blur (slower when it opens on its own, like the display dimming). Closing zooms it toward
you as the desktop comes back. When macOS locks or the Mac sleeps it closes at once, and with
Reduce Motion on it only cross-fades.

Closing it takes a touch of the Touch ID sensor by default, with nothing to click first; click or
press a key to type your password instead, in a field inside StandBy, so it never has to step
aside for a system dialog. Until then agent approvals can't be answered from it, and it holds
the Mac as a kiosk: no app switching, Force Quit, logging out, or Spotlight and Mission Control
shortcuts, and it takes the front back from any app that gets there. With Accessibility access
(Settings → StandBy) it also stops keys and trackpad gesture events before macOS sees them.

It's still not a lock. Without Accessibility access a trackpad swipe opens Mission Control over
it, and with it that swipe hasn't been confirmed to be blocked. Siri still answers when you call it by voice, and anything that quits
Perch (`kill` over SSH, a crash) takes StandBy with it. When you walk away, lock the Mac
(⌃⌘Q): agents keep running behind the lock, and Stay Awake keeps the Mac from sleeping.

## Adding a switch

Every tool is a class that conforms to `PerchModule`. The menu panel, notch controls, right-click
menu, shortcut setting and sudoers rule are all built from it.

```swift
@MainActor
@Observable
final class HiddenFilesModule: PerchModule {
    let id = "hidden-files"
    let title = "Hidden Files"
    let caption = "Shows dotfiles in Finder"
    let tint = Color.purple
    private(set) var isOn = false
    private(set) var isBusy = false

    var symbol: String { isOn ? "eye.fill" : "eye.slash" }
    var statusText: String { isOn ? "Visible in Finder" : "Hidden" }

    func refresh() async {
        let result = await Shell.run("/usr/bin/defaults", ["read", "com.apple.finder", "AppleShowAllFiles"])
        isOn = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    func setOn(_ on: Bool, source: ToggleSource) async {
        isBusy = true
        defer { isBusy = false }
        _ = await Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", on ? "true" : "false"])
        _ = await Shell.run("/usr/bin/killall", ["Finder"])
        isOn = on
    }
}
```

Then add it to `AppModel.makeModules()`. A module that needs root lists its exact commands in
`privilegedCommands` and runs them with `context.access.run(...)`. Perch then offers to update
the sudoers rule. A module with a `timer` gets the duration track automatically.

See [docs/PLAN.md](docs/PLAN.md) for the architecture and ideas for more switches.

## Project layout

```
Sources/Perch/
  App/        entry point, AppDelegate, AppModel (module registry), icon/preview renderer
  Core/       module protocol, timers, preferences, shell, sudoers access, hotkeys, power monitor
  Modules/    StayAwake (pmset), ScreenOn (IOPMAssertion)
  UI/         DesignSystem, MenuBar (status item + glass panel), Notch (canvas + hot zone), Settings
scripts/      build-app.sh (bundle + ad-hoc signing), make-icon.sh
Tests/        pmset parsing, sudoers rule, formatting, timers
docs/         PLAN.md, README screenshots
```

### Debug helpers

```bash
swift build
.build/debug/Perch --snapshot /tmp/perch-shots   # PNGs of every window and notch state, plus open/close frames
.build/debug/Perch --snapshot /tmp/tour --setup-only  # only the welcome tour and the update messages
.build/debug/Perch --demo-notch expanded         # pin the notch open (idle|badge|hud|expanded)
.build/debug/Perch --demo-menu                   # open the menu bar panel
```

The screenshots in this README come from `--snapshot`, which fills in made-up agent sessions
(add `-AppleLanguages '(en)' -AppleLocale en_US` for an English date in StandBy).

## Uninstall

1. **Settings → Agents → Disconnect**, for each Claude Code setup. It takes out Perch's hooks and
   skill and leaves the rest of `settings.json` as it was.
2. Turn Stay Awake off, or the Mac stays awake without Perch too. Then
   **Settings → Permissions → Remove…**, and turn off **Settings → General → Open Perch at login**.
3. Quit Perch and drag it to the Trash, or run `make uninstall`.

Your settings, characters and network history stay behind. To remove those too:

```bash
rm -rf ~/.perch ~/Library/Application\ Support/Perch ~/Library/Logs/Perch
defaults delete com.berkkanbutun.perch
```

If Perch is already gone, delete the permission with `sudo rm /etc/sudoers.d/perch`.
