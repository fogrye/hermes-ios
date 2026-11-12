# Working agreement for agents

> Hard rule: nothing the user is looking at may change size or position on its own after first paint (list rows growing when data arrives, headers appearing late, values flipping). Final layout comes from cached/known data on the first frame; late data replaces content in place. Every review and QA pass must check cold launch and first open of each screen for this, frame by frame.

> Hard rule: nothing put into `.environment`, `focusedSceneValue`, `onKeyPress`/key-command handlers or other long-lived closures may capture a screen's view struct or its view model strongly (SwiftUI's rich-text `TextEditor` keeps its environment alive, so such closures leak the whole screen; the composer is a UIKit `ComposerTextView` for that reason, and a rich `TextEditor` must not come back). Pass bindings, values or weak references. Regression test: `ChatLeakTests.poppedScreenFreesItsModel`.

> Hard rule: the iPhone app runs in portrait and landscape (left and right, not upside down; iPad is still not supported). Nothing may assume a screen shape: no `UIScreen.main` / `scene.screen` widths, no fixed widths or heights taken from a portrait screenshot, no layout cached under a key that leaves out the width (anything measured is keyed by width, so a rotation measures again). Every UI change is checked in landscape too (Dynamic Island / notch side insets, short height with the keyboard, sheets, the reading column) and a rotation must keep the reader's place (the row at the top, or the end when it is followed). See README "Rotation".

Read `README.md` first (architecture, testing gates, servers). These rules apply to every change.

## Done means verified
- `scripts/lint.sh` clean, `scripts/test.sh packages` green, `xcodebuild test -only-testing:HermesTests` green, zero build warnings.
- Every user-visible change is exercised on a simulator and checked with screenshots or video. Report only what you observed; mark the rest unverified.
- Do not trust your memory of Swift or SDK APIs: check the installed SDK (`xcrun --sdk iphonesimulator --show-sdk-path` swiftinterfaces) or compile a probe.

## Motion and performance are part of done
Any change that adds or alters UI must also pass a slow, deliberate motion and performance check:
1. **Slow animations.** Turn on Simulator slow animations and record every transition the change touches (push/pop, sheets, tab switches, list insert/remove, expand/collapse, streaming, keyboard). Step through the frames: no pops, jumps, elements appearing after the transition ends, double animations, flicker, layout shift, or content moving under the reader.
2. **Redraw scope.** Confirm only the views that should change re-evaluate their body (SwiftUI instrument / `Self._printChanges()` in a throwaway debug build, removed before commit). Typing, streaming deltas, timers and pulses must not invalidate whole lists, the navigation chrome or the composer.
3. **Main thread.** Profile with Time Profiler / Hangs on a Release build for anything that loads data or opens a screen: no main-thread blocks over ~50 ms caused by our code (decoding, parsing, image decode, cache I/O run off the main actor).
4. **Idle cost.** No per-frame work when nothing changes: no `TimelineView(.animation)` or timers driving large subtrees, polls stop when their screen is gone, repeating animations run on the render server.
5. Record what you measured (before/after numbers, video paths) in your report.

## Servers and data
- Never mutate the user's real `~/.hermes`. Writes and model turns go to an isolated dashboard (`HERMES_HOME=/tmp/...`, `--isolated`) with a no-credentials mock provider. Mutating UI tests run only with `HERMES_UITEST_MUTATE_URL` pointing at such a server.
- Never invent an endpoint, RPC or JSON shape: verify against the Hermes source or a running server, and decode tolerantly.
- Creating test profiles with the CLI: always pass `--no-alias` (`hermes profile create --no-alias …`). Without it Hermes writes a wrapper script into the user's real `~/.local/bin` even for an isolated `HERMES_HOME`.

## Collaboration
- Commit only your own paths, in small commits that build. Shared hot files (`ChatViewModel*`, `ComposerView`, `TranscriptModels`, `GatewayModels`, `ServiceProtocols`, `project.yml`, `FakeServices`) change additively; tell other agents when you land.
- Clean up simulator clones, DerivedData, isolated homes and scratch you create. Put your scratch under `/tmp/hermes-ios/<name>`, your DerivedData under `.build/DD-<Name>`, and remove them with `scripts/clean.sh agent <Name>` (or `scripts/clean.sh path <path>`). Never run `rm -rf` yourself: the script only deletes inside `.build`, `Packages/*/.build` and `/tmp/hermes-ios`. Stop only processes you started (by PID); delete only simulator clones you created.
- **One simulator per `xcodebuild`.** An `xcodebuild test` that finds its simulator shut down boots it and shuts it down again when it ends, and that shutdown SIGTERMs every other test host on the device. Two runs on one device (another agent's, another project's UI tests, your own second run) therefore kill each other at random. The signature is always the same: Xcode reports whichever test was running as "Test crashed with signal term" (never a crash report, nothing wrong in the code), restarts the host after up to three quiet minutes ("Restarting after unexpected exit, crash, or test timeout"), reports only part of the tests and exits 65; `log show --predicate 'eventMessage CONTAINS "Terminated: 15"'` has `launchd … com.apple.CoreSimulator.SimDevice.<udid> … signaled service: Terminated: 15` at the moment of death. Run every gate on a simulator of your own (`xcrun simctl clone <udid> <Name>`, then `SIMULATOR=<Name> scripts/test.sh app` or `-destination "platform=iOS Simulator,id=<udid>"`), never on the shared default, and delete the clone when done.
