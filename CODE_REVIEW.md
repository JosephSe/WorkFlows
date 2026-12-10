# WorkFlows Codebase Review

## Overview

`WorkFlows` is a dependency-free macOS 14+ SwiftUI/AppKit menu bar app (~3,900 LOC across 20 Swift files) combining a workflow runner with a built-in window manager.

**Strengths:**
- Clean separation between the workflow subsystem (`Store`, `Runner`, `StepExecutor`, `Launchers`, `Discovery`) and the window manager (`WindowStore`, `WindowEngine`, `WindowManager`, `SnapController`, `AutoLayoutController`, `RemoteServer`).
- Solid macOS engineering details: temp-file redirection in `Shell.swift` to prevent pipe hangs, size-position-size ordering in `WindowEngine.swift` for cross-display moves, atomic JSON writes with `.bak` recovery, and backward-compatible decoding in `WindowModels.swift`.

---

## High-Priority Issues (Bugs, Crashes, Security)

1. **AppleScript notification injection / newline breakage**
   - `Sources/WorkFlows/Runner.swift:201-204` and `Sources/WorkFlows/WindowManager.swift:109-113` interpolate arbitrary text (workflow names, error messages) into an AppleScript string after stripping only `\` and `"`. Newlines (`\n` / `\r`) will break the string literal or allow AppleScript injection.
   - **Fix:** Pass the message via `on run {msg}` arguments to `osascript`, or use `UserNotifications` (`UNUserNotificationCenter`).

2. **Force-unwraps / unsafe casts that can crash the app**
   - **Empty `NSScreen.screens`:** `Sources/WorkFlows/WindowEngine.swift:140-149` falls back to `NSScreen.screens[0]`. During display sleep/wake or clamshell transitions, `NSScreen.screens` can be empty and crash with an index-out-of-range trap.
   - **Unchecked `AXValue` cast:** `Sources/WorkFlows/WindowEngine.swift:97-103` force-casts `p as! AXValue` and `s as! AXValue` without checking `CFGetTypeID(...) == AXValueGetTypeID()` (unlike `isElement` above it).
   - **Raw array index bindings in SwiftUI:** `Sources/WorkFlows/WindowManagerView.swift:164-166` (`LayoutsTab`) and `Sources/WorkFlows/WindowManagerView.swift:385-424` (`GroupsTab`) bind via array index rather than ID. Deleting an item can cause SwiftUI to access a stale index and crash. (`EditorView.swift:45-54` already uses a safe ID-based `Binding` for this exact reason.)

3. **`RemoteServer` networking & error-handling bugs**
   - **Silent port-binding failures:** `Sources/WorkFlows/RemoteServer.swift:30-39` never sets `listener.stateUpdateHandler`. If the port is already in use, `NWListener(using:on:)` succeeds synchronously and fails asynchronously, so the `catch` block never runs and `running` remains set to the failed `(port, token)`.
   - **Single-chunk HTTP read & no connection timeout:** `Sources/WorkFlows/RemoteServer.swift:61-74` reads only one TCP chunk (`receive(minimumIncompleteLength: 1, maximumLength: 16384)`). Fragmented requests can fail to parse, and idle connections never time out (resource leak).
   - **Token interpolation in HTML:** `Sources/WorkFlows/RemoteServer.swift:140` embeds `const T = "\(token)";` directly into `<script>`. Safe for `makeToken()` hex output, but unsafe if `windows.json` is manually edited.

4. **Task cancellation does not stop running shell/shortcut steps**
   - `Sources/WorkFlows/Runner.swift:197-199` cancels the Swift `Task`, but `Sources/WorkFlows/Shell.swift:21-53` uses `withCheckedContinuation` without `withTaskCancellationHandler`. Clicking **Cancel** while a `runShell` or `runShortcut` step (120s timeout) is running leaves the child process running and keeps `runner.isRunning == true` until it finishes or times out.
   - Similarly, if a hung process ignores `SIGTERM` (`process.terminate()`), `process.waitUntilExit()` blocks a global GCD thread indefinitely—there is no `SIGKILL` fallback.

---

## Medium-Priority Issues (Reliability, Performance, UX)

1. **Disk I/O, `codesign`, and `mdimport` storm on every keystroke / slider drag**
   - `Sources/WorkFlows/Store.swift:7-9` calls `save()` → `syncLaunchers()` on every mutation of `workflows`. Typing a workflow name in `Sources/WorkFlows/EditorView.swift:132` writes `workflows.json`, deletes/recreates `.app` bundles, runs `codesign`, and invokes `mdimport` on every single character.
   - `Sources/WorkFlows/WindowStore.swift:7-9` + `Sources/WorkFlows/WindowManager.swift:33-44` similarly rewrite `windows.json` and call `apply()` on every slider tick (`gutter`, `panelScale`) or text edit. Debouncing persistence and launcher sync (e.g., 300–500 ms) would eliminate this.

2. **`AutoLayoutController` observer lifecycle & duplicate placement**
   - `Sources/WorkFlows/AutoLayout.swift:37-42` attaches `AXObserver`s for apps with rules, but never detaches them when rules are deleted or `autoLayoutEnabled` is disabled, and `observers[pid] = nil` on line 31 doesn't explicitly call `CFRunLoopRemoveSource`.
   - `Sources/WorkFlows/AutoLayout.swift:53-63` attaches an `AXObserver` *and* spawns a `waitForWindow` task on launch, which can place the first window twice; it also re-searches by `app.localizedName` instead of using `app.processIdentifier`.

3. **Window capture edge cases**
   - `Sources/WorkFlows/WindowCapture.swift:71` constructs `NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))` using pixel dimensions as point dimensions, so clipboard captures on Retina displays paste at 2× size.
   - `Sources/WorkFlows/WindowCapture.swift:78-80` doesn't sanitize `/` or `:` in `appName` and overwrites existing files if two captures occur within the same second.

4. **Custom layouts & workflow step coupling**
   - `Sources/WorkFlows/Models.swift:96-99` only looks up `BuiltInLayouts.all`, so custom layouts always log as `"custom layout"` in `Step.summary`.
   - Deleting a custom layout in `Sources/WorkFlows/WindowStore.swift:64-71` cleans up groups, hotkeys, and auto-rules, but leaves dangling `step.secondary` IDs in `Store.workflows` (causing invalid `Picker` tags in `Sources/WorkFlows/EditorView.swift:254-257`).

5. **Thread-safety & AppKit main-thread expectations**
   - `Sources/WorkFlows/Runner.swift:81-94` (`quitApp`) and `Sources/WorkFlows/Runner.swift:97-103` (`disconnectTunnelblick`) call `NSWorkspace.shared.runningApplications` and `app.terminate()` from a nonisolated async context rather than `@MainActor`.

6. **URL launch edge cases**
   - `Sources/WorkFlows/WorkFlowsApp.swift:22-31`: If multiple URLs arrive in `application(_:open:)`, all after the first are silently dropped because `runner.isRunning` is already true. Also, the `Date().timeIntervalSince(launchedAt) < 3` heuristic can unexpectedly quit the app if the user launches it manually and triggers a launcher within 3 seconds.

---

## Low-Priority / Polish & Repo Hygiene

- **Cannot bind `⌘⌫` / `⌥⌫` shortcuts:** `Sources/WorkFlows/ShortcutRecorder.swift:74` handles `case 51:` (Delete) before checking modifiers, so any modified Delete shortcut clears the binding instead of recording it.
- **Unnecessary background polling & recomputation:**
  - `Sources/WorkFlows/WindowManagerView.swift:26` polls permissions every 1 second forever even after both are granted.
  - `Sources/WorkFlows/WindowManagerView.swift:585` regenerates the `CIQRCodeGenerator` `NSImage` on every `RemoteTab` re-render (e.g., when clicking Copy).
- **Empty snap panel:** `Sources/WorkFlows/SnapPanel.swift:119-140` renders a 1-tile empty panel if the active group has no layouts and `captureTiles` is off.
- **Stale display pickers:** `Sources/WorkFlows/EditorView.swift:261` and `Sources/WorkFlows/WindowManagerView.swift:531` read `NSScreen.screens` without observing `NSApplication.didChangeScreenParametersNotification`.
- **Docs & untracked files:**
  - `README.md:25-38` omits `Quit App` and `Disconnect Tunnelblick VPN` from the step table.
  - An untracked image (`gpt-image-2.5-sunburst_a_Create_a_macOS_app_i.png`) is present in the repo root.
- **Test coverage:** `Tests/WorkFlowsTests/WindowLogicTests.swift` covers layout math, settings decoding, and step summaries, but there are no tests for `Launchers.workflow(for:in:)`, `RemoteServer` request parsing/auth, `Discovery` output parsing, or `Runner` execution/cancellation.
