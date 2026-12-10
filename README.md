# WorkFlows

A menu bar app for macOS 14+ that runs a list of actions ("Start Work", "Start Timepass", …) when you click one, and a built-in window manager (layouts, drag-to-snap, shortcuts) so a workflow can open your apps *and* put their windows where they belong.

## Install

```bash
brew install blueutil switchaudio-osx     # Bluetooth + audio output steps
cd WorkFlows
./build_app.sh --install                  # builds, copies to /Applications, launches
```

Needs Xcode (or its command line tools) for `swift build`. You can also run `open Package.swift` to edit in Xcode, but run the app via `build_app.sh`, because the menu-bar-only behaviour and the Bluetooth permission text live in the Info.plist that the script generates.

Click the ⚡ menu bar icon → **Launch at Login** to start it at boot.

## Use

- Click a workflow in the menu bar to run it. Steps run top to bottom; a failed step is logged and the rest still run.
- **Edit Workflows…** opens the editor: add/rename/duplicate/delete workflows, add/reorder/disable steps, and watch the run log.
- Workflows are stored in `~/Library/Application Support/WorkFlows/workflows.json`.

## Step types

| Step | What it does |
|---|---|
| Open App | `open -a "<App>"` |
| Quit App | asks every running copy of the app to quit cleanly (matches display name or bundle ID) |
| Disconnect Tunnelblick VPN | disconnects active Tunnelblick VPN connections via AppleScript |
| Open URL | `open -a "<Browser>" <url>`, or the default browser if none is chosen |
| Connect Bluetooth Device | `blueutil --connect <address>`, turns Bluetooth on first, waits up to 15s for connected |
| Set Audio Output | `SwitchAudioSource -s <name>`, retried for ~18s so it works right after the speaker connects |
| Set Volume | `osascript -e "set volume output volume N"` |
| Run Shortcut | `shortcuts run "<name>"` |
| Run Shell Command | `zsh -lc "<command>"`, 120s timeout |
| Wait | sleep N seconds |
| Arrange Window | waits up to 20s for the app's window, then places it with a layout (optionally on a chosen display) |
| Move Window | moves the app's window to an edge, corner or the centre without resizing it |
| Capture Window | saves a picture of the app's window to the Desktop or clipboard |
| Apply Auto Layout | applies every Auto Layout rule to the windows open right now |

The default workflows ship with the Bluetooth, audio-output and Focus steps **disabled** because they need your device names. Pick them from the dropdowns, then tick the checkbox.

## Focus / Do Not Disturb

macOS has no public API to toggle Focus. In the Shortcuts app, make a Shortcut containing **Set Focus** (e.g. Work → On), then add a *Run Shortcut* step pointing at it.

## First run

- macOS will ask for **Bluetooth** access the first time a Bluetooth step runs. Allow it (System Settings → Privacy & Security → Bluetooth if you missed it).
- If **Launch at Login** errors, make sure the app is in `/Applications` (use `--install`) and check System Settings → General → Login Items.

## Window manager

Open it from the menu bar: **Windows → Window Manager…**. Everything below is free and runs inside WorkFlows.

**Permissions.** Moving other apps' windows needs **Accessibility** (System Settings → Privacy & Security → Accessibility). Window Capture also needs **Screen Recording**. The Permissions section of the General tab shows both and links to the right pane. By default the app is ad-hoc signed, so macOS may treat each rebuild as a new app—if permissions stop working after rebuilding, remove **WorkFlows** (`−`) and re-add it. To preserve permissions across rebuilds, create a local **Code Signing** certificate named `WorkFlows Dev` in Keychain Access (or pass `CODESIGN_IDENTITY`), and `build_app.sh` will sign with it automatically.

| Feature | How it works |
|---|---|
| Drag & Drop | Drag any window and a layout panel appears; drop on a layout to resize and place the window. Choose when it shows (always, or while holding ⌥ / ⇧ / ⌃ / ⌘). |
| Layouts | 15 built-in (halves, quarters, thirds, two-thirds, maximize, center). Make your own: **Basic** (drag across a grid) or **Advanced** (x, y, width, height, each in % or points). |
| Quick Layout | A shortcut or **Windows → Quick Layout…** shows a full-screen grid; drag across it to place the window once, without saving a layout. Esc cancels. |
| Customisation | Gap around windows, panel size, activation method, Quick Layout and Basic layout grid sizes. |
| Multi-monitor | The panel opens on the display you're dragging on. Arrange steps and Auto Layout rules can target a specific display. |
| View modes | Top Strip, Bottom Dock, Side Bar, Pop-up, and Zones (layouts drawn as regions over the whole screen). |
| Shortcuts | Record a global shortcut for any layout, Quick Position, Quick Layout, capture, Auto Layout or view-mode switch. They act on the window you were last using. |
| Quick Positions | Move a window to any edge, corner or the centre without resizing it. |
| Auto Layout | Per-app rules: when the app launches or opens a window, it is placed with the chosen layout. Rules only act when a window appears. |
| Window Capture | Drop a window on the camera tile (Desktop) or clipboard tile while dragging, or use a shortcut, the menu, or a workflow step. |
| Groups | Named sets of layouts. Each view mode shows its own group (Groups tab). |
| Remote Control | Off by default. Turn it on in the Remote tab, then open the address (or scan the QR code) on a phone or tablet on the same network to apply layouts, move or capture the active window, and run workflows. |

Settings live in `~/Library/Application Support/WorkFlows/windows.json`.

**Remote Control security.** The secret in the address is the only protection, and the connection is plain HTTP. Use it on a network you trust and switch it off when you don't need it. "New Secret Address" invalidates old links.

**Not included.** A system-wide Touch Bar layout bar needs private macOS APIs (and no Mac sold since 2021 has a Touch Bar), and a native iPhone/iPad companion app isn't part of this package. The Remote page covers the phone use case from any browser.

## App icon

The icon is `Assets/AppIcon.icns`, built from `Assets/AppIcon-source.png` (full-bleed artwork). To change it, replace the PNG and run `swift Assets/make_icns.swift`; `build_app.sh` copies the result into the app.

## Tests

The logic tests use Swift Testing. With the full Xcode installed, `swift test` is enough. With only the Command Line Tools:

```bash
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L
```
