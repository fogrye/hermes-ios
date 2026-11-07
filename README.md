# Hermes for iOS

A native iPhone client for a self-hosted [Hermes Agent](https://github.com/NousResearch/hermes-agent) dashboard. It signs in to your own Hermes dashboard and uses the same sessions, profiles and tools as Hermes Desktop. There is no Hermes-for-iOS backend and no telemetry. iPad is not supported yet (iPhone only, portrait).

MVP scope:
- **Sign-in:** username and password, browser sign-in for OIDC/OAuth providers (RFC 8252 loopback redirect), a deployment session token, or no sign-in for a loopback dashboard with the auth gate off. Gateways behind an auth proxy (Authelia, Cloudflare Access, …) get a proxy sign-in step first (see [Gateways behind a sign-in proxy](#gateways-behind-a-sign-in-proxy)).
- **Chats:** the sessions of every agent in one list with a Pinned section and date groups, search (each agent is searched and the answers merged), pin, rename, archive, mark read or unread, delete. A row is laid out like Messages, with no disclosure chevron (none of the Chats, Bots and Scheduled rows has one): the chat's agent avatar (Hermes' own for the default agent) with a status badge, the title, the age, and up to two lines of what was last said, with the unread dot and the pin on the trailing edge. The preview is the last assistant reply or the user's own last message ("You: …"), read from the transcripts the history prefetcher caches for pinned and recent chats (`ChatPreviewStore` is filled when a transcript is stored, so no row parses anything); other chats show the server's preview (the first user message) only when it adds something to the title (titles are often derived from it) and otherwise no preview at all, and a row has no empty reserved lines. While this app sees a turn run (a chat opened here, a session the Live Activity follows) the line reads "Running <tool>…", "Thinking…" or "Writing…" in blue (`RunningTools`, from the gateway events, no polling). A tap on the compose button starts a chat with Hermes; a long press offers "New Chat with…" every agent. Pins, cached transcripts and remembered model choices are kept per server, agent and session. A chat that waits for your answer to an approval or clarify request ("Needs your input", as in Desktop) shows a yellow badge on its avatar and "Waiting for your answer", and the Chats tab carries a badge with their number; the server's `session.active_list` (status `waiting`) finds them even when the request went to another client or arrived while the chat was closed, and the card is there when you open the chat.
- **Chat:** streaming replies with Markdown (code with highlighting, tables, lists, task lists), reasoning, tool calls with arguments and results, approval and clarify cards, stop, retry, image and file attachments, voice notes transcribed into the composer. More than two tool calls in a row fold into a one-line summary; a call that waits for an approval stays out of the fold with its card right under it, and the answer ("Allowed once") stays on that call. Links (in replies, lists, quotes, tables and your own messages) open on tap; long-pressing one shows its site and address with Open / Copy Link / Share Link. Any other settled text (replies, your messages, reasoning, code blocks, table cells) is selected in place by a long press with the system menu (Copy / Look Up / Share); a selection stays inside one block (paragraph, code block, table cell), so the whole message is copied from the action row: under a reply Branch / Copy / Regenerate / Share, under your own message (tap it) Copy / Edit & Resend / Share. A picture in a message opens full screen on tap (zoom, swipe down to close) with Copy / Save to Photos / Share in its toolbar; its long-press menu offers the same three (Save needs the add-only `NSPhotoLibraryAddUsageDescription`). A branched chat (`_branched_from` on its `/api/sessions` row, as Desktop nests them) is marked in the chat list (a branch glyph before its preview, or "Forked from <parent>" when the row has no preview; VoiceOver always says it) and by a banner under the chat's navigation bar that opens the parent. The model picker and reasoning level of a chat belong to the chat's agent (its own providers). A model is always the pair (provider, model id): the checkmark, pill, remembered choices and `config.set` (`<model> --provider <slug>`) never pair a model with a provider by its name, a `session.info` without a provider (or `auto`) never replaces a known one, and when two listed models share a display name the provider is shown ("Sonnet 4.6 · OpenRouter").
- **Sending while Hermes works:** while a reply runs, Send does what Settings → Chat → "While Hermes is working, Send…" says: "Delivers now" (the default; `session.steer`, the message joins the turn after its next tool call and the row says "Steered"; when the turn has just ended it is sent as a normal message) or "Adds to queue". A small "Add to queue" button next to Send always queues, whatever the setting; with an empty field the primary button is Stop. Queued messages stay on the device in a strip above the composer ("N Queued"; Send now steers it into the running turn, or sends it plainly once the turn is over; Edit takes it back into the field; Delete) and go out one by one when the turn ends. Attachments and a turn that waits for an approval always queue (a steer would sit undelivered). Stop pauses the queue until Resume or the next send. `/steer`, `/queue`, `/btw` (a side question answered in a card while the turn keeps running) and `/bg` (a background task whose result lands in the chat) are typed commands with autocomplete; a typed command is never queued.
- **Bots:** your agents (Hermes profiles), each with the look Desktop gives it (a shape, a color, optionally an emoji or a photo; faces are drawn from the same metadata as Desktop's). A photo is stored and drawn the way Desktop does it, so a picture looks the same on both: the app keeps the centered square of what you pick (side = the shorter side, orientation applied, at most 512 px, as `profiles.set_asset` takes it) and draws a stored picture full size in a plain rounded square with a 22 % radius, cutting any non-square picture to that same centered square; nothing sits behind or around it. Pinned agents come first, then the newest of creation and last message. Sections are folders you make ("Clients", "Team"): created from the "+" menu or an agent's Move to Section menu, renamed, reordered and deleted from the heading's context menu (deleting never deletes agents; Undo is offered), folded by tapping the heading. Membership (id and name) lives in each agent's `ui_meta["hermes-bots"]`, so Desktop and other devices show the same folders; the order and empty sections stay on the device. Swipe a row to Pin or Hide; hidden agents wait under "Hidden" and in Settings → Agents. Tapping an agent opens its "Bot Chat": one conversation that never resets (`/new` and `/reset` compact it, as in Desktop). The header shows the agent's face, name and what it is doing (blue "Working", yellow "Needs your input", else its role) and opens the agent's page; "Agent Settings" is also in the chat menu. `@agent` in any message identifies the mentioned agents to the model the way Desktop does (the agent then messages the teammate with its `message_agent` tool, and the teammate's reply lands in its Bot Chat); the composer completes `@` with the roster.
- **Scheduled:** the cron jobs of every agent, as Desktop shows them. Active / Paused / Completed sections (Completed holds one-shots that ran), each row with the schedule in words ("Weekdays at 9:00"), the next run ("in 2h" or "Overdue since 9:00"), the last run's status dot and age, and an agent badge for jobs of an agent other than Hermes. Swipe to Pause/Resume or Delete (with confirmation); long-press for Run Now, Pause/Resume, Edit, Delete. A job's page shows its facts, actions (Run Now with a Cancel while it runs, Pause/Resume, Edit, Delete), the prompt (expandable) and the run history: a run that left a transcript opens in the normal chat screen (the composer works, as in Desktop), a script-only run shows the start of its output. The editor (new or existing job) takes agent, name, prompt, frequency (Daily, Weekdays, Weekly, Monthly, Hourly, Every 15 minutes, Custom) with a time, delivery target, model (the model picker of the job's agent; "Default (global model)" clears a pin) and the missed-run policy; "Start from" a blueprint appears when the host offers any. The list refreshes on the gateway's `cron.changed` event and polls every 30 s while the tab is on screen. Cron-produced sessions (`cron`, `cron_output`) are left out of Chats (`exclude_sources` on the list and the search), they live in their job's history.
- **Agents:** Settings → Agents lists Hermes (the default agent) and the specialised ones. Each agent has a page with its default model and reasoning level, instructions (SOUL.md), skills, toolsets, look in Bots (shape, color, emoji, photo, section, pinned, hidden), Duplicate and Delete (not for Hermes). "New Agent" takes a handle (lowercase letters, digits, `-` and `_`; `hermes`, `default`, `test`, `tmp`, `root` and `sudo` are reserved), a name, a description, a shape, color, emoji or photo, and under Advanced: start from another agent, model, instructions, no bundled skills, copy API keys. Creating one opens its Bot Chat.
- **Memory:** an agent's page has a Memory screen (stock 0.22.7, REST `/api/learning/*`, `/api/memory*`, `/api/config`, all per agent). It lists the entries of `MEMORY.md` ("Agent Notes") and `USER.md` ("About You") with each file's character budget, search over both, edit (the editor warns about an empty text, a lone `§` line and the budget, and saves conflict-safe: a node id carries a digest of the entry's text, so an entry the agent or another device changed is refused as stale and the editor offers Keep Mine / Use Theirs with their text shown) and swipe-to-delete with confirmation. "Use in Chats" switches `memory.memory_enabled` / `user_profile_enabled`; Clear deletes a file. "Memory Provider" shows the external provider plugins with their readiness, selects one (or built-in only) and edits a provider's settings form (secrets are write-only). The server has no endpoint that adds an entry (the agent does that in chat), and staged writes (`memory.write_approval`) can only be reviewed with `/memory pending` in a chat; the screen says so when that setting is on.
- **Live Activities:** a running turn shows on the Lock Screen and in the Dynamic Island (agent avatar, chat title, timer, step: thinking, running a tool with its title, writing; "Needs your approval" / "Needs your input"; Finished, Failed or Stopped with the time it took). An approval shows its command with **Deny** and **Allow Once**, answered through the app's own gateway; a question opens the chat. Settings → Live Activities switches it off. See [Live Activities and Lock Screen approvals](#live-activities-and-lock-screen-approvals).
- **Settings:** account, gateway and version information, agents, reasoning and tool-activity display, dictation engine, which models the pickers list, sign out.

Live voice mode, push notifications, Watch, widgets and the Conduit plugin features are out of scope for now (see `../spec/`).

## Requirements

- Xcode 27 (iOS 27 SDK; deployment target iOS 26.0), [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.42+, SwiftLint 0.65+ for `scripts/lint.sh`.
- A Hermes dashboard (tested against Hermes Agent 0.22.7). Remote dashboards need https; plain http is accepted only for loopback, private (RFC 1918), link-local, Tailscale (100.64.0.0/10, `*.ts.net`) and `*.local` hosts.

## Build and run

```sh
xcodegen generate
open Hermes.xcodeproj        # scheme "Hermes"
```

Simulator builds need no signing. Device builds sign with the team in `Config/Signing.xcconfig`. The project file is generated; edit `project.yml`, not `Hermes.xcodeproj`.

App icon: SVG sources live in `Design/`; `scripts/render-icon.sh` renders the three 1024 px PNGs into `AppIcon.appiconset` (needs `rsvg-convert`, `brew install librsvg`).

## Architecture

MVVM on top of five local SwiftPM packages. `@Observable` view models own state and talk to services only through protocols in `HermesCore`, so every view model is tested with fakes. Views are thin, except the chat transcript screen, which carries the scroll and anchoring logic.

```mermaid
flowchart TB
  App["App target<br/>Login · Chats · Chat · Composer · Bots · Scheduled · Agents · Model · Settings<br/>AppModel → AppSession (per signed-in account)"]
  Net["HermesNetworking<br/>AuthService · DashboardClient · KeychainAccountStore · LoopbackRedirectListener"]
  Chat["HermesChat<br/>HermesGateway: GatewayClient (/api/ws JSON-RPC)<br/>HermesChat: ChatTranscript reducer · ToolPresentation"]
  Md["HermesMarkdown<br/>parser · code tokenizer · MarkdownView"]
  Media["HermesMedia<br/>VoiceRecorder · speech transcribers · AttachmentLoader · WebAuthPresenter"]
  Core["HermesCore<br/>models · wire decoding · service protocols"]
  App --> Net & Chat & Md & Media
  Net & Chat & Media --> Core
```

| Package | Responsibility |
|---|---|
| `HermesCore` | Domain models, JSON decoding of dashboard payloads, `ServerAddress` URL policy, and the service protocols (`AuthServicing`, `DashboardServicing`, `GatewayServicing`, `VoiceRecording`, `SpeechTranscribing`, …). No I/O. |
| `HermesNetworking` | Sign-in flows (password broker, browser loopback, session token), the authenticated REST client with single-flight token refresh and fenced session mutations, Keychain storage. |
| `HermesChat` | `HermesGateway`: the `/api/ws` JSON-RPC client (framing, typed events, server requests, heartbeat, reconnect with backoff). `HermesChat`: the pure transcript reducer that turns history rows and live events into transcript items, user-content parsing and tool presentation. |
| `HermesMarkdown` | Two targets: `HermesMarkdown` (a GFM-subset block parser and a lossless code tokenizer, no UI) and `HermesMarkdownUI` (the SwiftUI renderer). |
| `HermesMedia` | Voice-note recording, on-device (Speech framework) and server (`/api/audio/transcribe`) transcription with fallback, photo/file/camera attachment loading and downscaling, the browser sign-in sheet, haptics. |

Conventions: Swift 6 language mode with complete strict concurrency; the app target defaults to main-actor isolation; services are actors or `Sendable` types; Apple frameworks only.

Live lists (Chats, Bots, Scheduled, chats waiting for an answer) share one `LiveRefresh`: first load, pull to refresh, silent revalidation when the screen appears, a coalesced refetch on the relevant gateway push and after every reconnect, and ticketed answers so an older response never overwrites a newer one. A stored session is identified by its profile and id (`SessionKey`; ids are only unique within one agent's store), so the merged list, optimistic edits, pins, cached transcripts and remembered model choices all key on both. On returning to the foreground the app checks the socket at once (`GatewayServicing.reconnectNow()`) and the slow `session.active_list` poll runs only while the app is active.

How the app talks to Hermes (all verified against a live 0.22.7 dashboard):
- REST with `Authorization: Bearer` from `/auth/native/token`. Password sign-in uses the native broker flow, so no browser is involved.
- One WebSocket per account at `/api/ws?ticket=…` (ticket from `/api/auth/ws-ticket`), JSON-RPC with newline-delimited frames. Chats call `session.resume` / `session.create`, `prompt.submit`, `session.interrupt`, `image.attach_bytes`, `file.attach`; bots come from `profiles.list`.
- Pin, rename, archive and delete are fenced: `mutation-snapshot` first, then `PATCH`/`DELETE` with `request_id` and the expected revision.
- Pins are local first: pinning or unpinning changes `LocalPinStore` (per server, in UserDefaults) at once and the server `PATCH` is best effort, so a dashboard that refuses it (403 on sessions you do not own) neither shows an error nor undoes the pin. A row is pinned when the server says so or it is pinned locally; locally unpinning a server pin hides it until the server reports the row unpinned. Local pins come first, most recent first, then server-only pins.

## Live Activities and Lock Screen approvals

Stock Hermes 0.22.7 only, no push relay: the activity is started and updated by the app itself (`Activity.request(pushType: nil)`), so it needs nothing from the server. Code: `App/Features/LiveActivity` (coordinator, turn tracker, approval policy, ActivityKit host), `Widgets/` (the `HermesWidgets` extension: Lock Screen card, Dynamic Island), `App/Features/LiveActivity/Shared` (attributes, `LiveActivityIntent`s, deep link, compiled into both targets). App Group `group.xyz.kuvshynov.hermes` carries the agent avatars (an activity holds 4 KB); `hermes://chat?session=…&profile=…` is what a tap opens.

- **What it follows.** `LiveActivityCoordinator` listens to the same `events()` / `serverRequests()` streams as the chats (`TurnTracker`, a pure reducer with the transcript's sequence/replay rules) and learns request answers and `open_requests` from `AwaitingInput`. Sessions the server reports as working or waiting (`session.active_list`) when the app opens or relaunches are attached with `session.resume` and followed too.
- **When it starts.** ActivityKit starts activities only for an app in front: after the turn has run 8 s, at once for an approval or question, and at once when the user leaves the app while a turn runs. At most 3 at a time. A turn another client started gets an activity only once this app has seen it while open.
- **Which agent and chat.** A chat's agent comes from the chat list, the Bots list (a Bot Chat is hidden from the chat list), the server's hidden rows, or the profile a chat screen attached it under; the activity and a `hermes://` tap use it, so a Bot Chat shows its agent's name and opens (and answers) under that agent's profile. A waiting Bot Chat badges the Bots tab (its row shows "Needs your input"), not Chats; an approval answered from the Lock Screen clears the badge at once, and coming back to the app re-reads `session.active_list`.
- **While the app is not in front.** Updates continue while the process runs: a `beginBackgroundTask` keeps the socket alive for the time iOS grants (about 30 s); the system also relaunches the app in the background to run a Lock Screen button, which restores the session, reads the request back with `session.resume` and answers. When the time is taken back the activity says "Updates paused. Open Hermes to refresh." (its timer keeps counting; it also goes stale by ActivityKit's stale date), and coming back, `reconcile()` resumes each tracked session to learn what became of it. No audio, location or other background-mode tricks are used.
- **What needs a push relay.** Anything that must update while the app is suspended or killed: the activity moving on to "Finished" or "Needs your approval" with the phone untouched for minutes, starting an activity for a turn started on another client or by a schedule (push-to-start), and alerts. That needs APNs `liveactivity` pushes sent by something that sees the server's events; stock Hermes has no such component. A design note for a relay is kept in the project notes (`hermes-push-design.md`).
- **Answering from the Lock Screen.** Buttons are `LiveActivityIntent`s run in the app's process. "Allow Once" requires the device to be unlocked (`authenticationPolicy: .requiresAuthentication`); "Deny" does not. "Allow for this chat" and "Always allow" are never offered outside the app. Every approval is a command Hermes flagged, so the buttons appear only when `LockScreenApprovalPolicy` agrees: the whole command fits on one line (at most 100 characters, no hidden or bidi characters, no shell operators, globs or quotes, no `rm`/`sudo`/download/shell/interpreter word, no target as broad as `/` or `~`), the choices include once and deny and a session or always choice (a guardian-denied request is reduced to once/deny and goes to the app), and the flagged reason is one of: world/other-writable permissions, docker container lifecycle, force kill processes, git branch force delete. Everything else shows "Open Hermes to answer" and the tap opens the chat with its card. The policy runs again on the request the server lists when the button is tapped; a request the server no longer lists answers "already answered" and nothing is sent.

Not verified: a physical device (Face ID prompt for Allow Once, APNs/App Group provisioning for the `xyz.kuvshynov.hermes.widgets` extension and the App Group with team `X6MQJZ5R84`), the Dynamic Island layouts (only the Lock Screen card was captured on the simulator), a long (more than about 30 s) background period, and several concurrent activities.

## Gateways behind a sign-in proxy

Many self-hosted setups put an auth proxy (Authelia, Cloudflare Access, oauth2-proxy, …) in front of the dashboard: every unauthenticated request, `/api/status` included, is answered with a redirect (or a 401 with an HTML body) pointing at the proxy's login page. Hermes handles this as a first step before its own sign-in:

1. **Detection.** Discovery treats a redirect to another origin, a 401/403 with an HTML body, or HTML where JSON belongs as "behind a sign-in proxy" (`AuthDiscovery.isBehindSignInProxy`, `proxyLoginURL`). The redirect is never followed with credentials: followed redirects to another origin drop `Cookie`, `Authorization` and `X-Hermes-Session-Token`.
2. **Sign-in to the proxy.** The login screen offers **Sign in to proxy**. It opens a sheet with a `WKWebView` on the gateway URL. Its cookie store is a persistent `WKWebsiteDataStore(forIdentifier:)`, one per gateway origin, so the proxy remembers the device and nothing is shared with Safari or other gateways. The user signs in (password + second factor, or a passkey). The sheet closes as soon as the gateway itself accepts the web view's cookies (a real `GET /api/status` through `URLSession` that answers JSON), or when the web view reaches a gateway page outside `/auth`. The cookies that apply to the gateway host (including parent-domain ones such as `.example.com` `authelia_session`, excluding Hermes' own `hermes_*` web-session cookies) are then verified once more the same way before they are accepted.
3. **Hermes sign-in.** Discovery then continues through the proxy and the usual methods appear (password, browser, session token, or connect for a gate-off dashboard). The browser (OIDC) method runs in a sheet of the same web view (same cookie store), because the system browser has no access to the proxy session; the loopback redirect is received by the app's listener as usual and the token exchange carries the cookies. When Hermes offers exactly one method and it is a browser provider (typically the same Authelia), it starts automatically right after the proxy step.

   **Passkeys.** WebKit handles WebAuthn in `WKWebView` itself, but only for relying parties the app is associated with: `project.yml` declares `com.apple.developer.associated-domains = webcredentials:auth.kuvsh.pro` (Authelia's RP ID is the portal's host; change it for another proxy), and the portal must serve `https://<portal>/.well-known/apple-app-site-association` (HTTP 200, no redirect) containing `{"webcredentials":{"apps":["X6MQJZ5R84.xyz.kuvshynov.hermes"]}}`. Without it the passkey button fails inside the app; a password with TOTP/push works regardless.
4. **Every request carries the cookies.** The cookies are stored with the account in the Keychain (`Account.proxyCookies`) and sent as a `Cookie` header on all REST calls, token refresh, the WebSocket ticket request and the `/api/ws` upgrade. They never appear in URLs or logs, and the HTTP transport itself keeps no cookie jar.
5. **Expiry.** A later redirect to the proxy (or an HTML 401) on any request means the proxy session ended: the account is signed out through the normal session-expired path and the login screen comes back with the URL prefilled and the proxy sign-in offered again.

## Tests

```sh
scripts/lint.sh              # SwiftLint (strict) over app, tests and packages; --fix applies autocorrections
scripts/test.sh packages     # all package suites on macOS (no simulator, never touches a dashboard)
scripts/test.sh app          # view-model tests (HermesTests) on the simulator
scripts/test.sh              # lint + packages + app
```

`SIMULATOR` picks the simulator (default `iPhone 18 Pro`); use an iOS 26 runtime simulator, e.g. `SIMULATOR="iPhone 17 Pro"`, to check the deployment floor. Plain ⌘U in Xcode runs `HermesTests` only; the `HermesUITests` scheme runs the live UI flows.

Unit tests use Swift Testing with fakes, injected clocks and sleepers instead of real waits; app tests get their own `UserDefaults` suite and never read the simulator's real preferences. Package tests decode real frames and payloads captured from a live dashboard (`Packages/*/Tests/*/Fixtures`). The XCUITest flows run against a live dashboard and wait on real UI; every flow launches with all app state reset, signs in to its dashboard and refuses to continue unless Settings lists that dashboard.

### Live tests

Live tests talk to a real dashboard and are off unless asked for. Two kinds of dashboard, never mixed:

| Variable | Meaning | Used by |
| --- | --- | --- |
| `HERMES_LIVE_URL`, `HERMES_LIVE_USERNAME`, `HERMES_LIVE_PASSWORD` | A dashboard whose data may be read, never written | `scripts/test.sh live` (read-only package tests), `scripts/test.sh ui` (read-only classes: `LoginAndNavigationUITests`, `AgentPageUITests`) |
| `HERMES_UITEST_MUTATE_URL` | A **throwaway** dashboard (own data root, same username and password) | the classes that create, edit or delete data or run model turns: `AgentFlowUITests`, `CronFlowUITests`, `MemoryFlowUITests` (needs the default agent's `MEMORY.md` to hold "Prefers metric units." and "Delete me (UI test)", and a `USER.md` entry), `ChatFlowUITests`, `ChatPowerUITests` (busy-turn queue and steer, regenerate, edit, undo, compress, branch, context, slash and `@` autocomplete; needs `HERMES_UITEST_MANUAL_APPROVALS=1` too), `ApprovalFlowUITests`, and the package gateway turn in `scripts/test.sh live`; without it they skip |
| `HERMES_UITEST_MANUAL_APPROVALS=1` | The throwaway dashboard runs `approvals.mode: manual` (Allow once really runs `chmod -R 777 /tmp/hermes-approve-probe-dir` there) | `ApprovalFlowUITests` |
| `HERMES_UITEST_SCREENS` | Host directory for step screenshots (default `/tmp/hermes-ios/screens`) | UI flows |
| `HERMES_LIVE_NEGATIVE=1` | Also run the wrong-password test (counts against the sign-in rate limit) | `scripts/test.sh live` |

`HERMES_LIVE=1` (and `HERMES_LIVE_TURN=1`) switch the package live suites on; only `scripts/test.sh live` sets them, so exporting the variables above never makes `packages` or `all` hit a server. The scripts forward what the test runner needs (`TEST_RUNNER_…`), so call them rather than `xcodebuild` directly.

```sh
export HERMES_LIVE_URL=<read-only dashboard URL> HERMES_LIVE_USERNAME=… HERMES_LIVE_PASSWORD=…
export HERMES_UITEST_MUTATE_URL=<throwaway dashboard URL>    # optional
scripts/test.sh live         # HermesNetworking integration tests (read-only); with the mutate URL also one gateway turn
scripts/test.sh ui           # XCUITest flows
```

Seed data the read-only flows expect on `HERMES_LIVE_URL`: at least one stored session, one of them pinned on the server (the "List two fruits" session). The package gateway turn deletes the session it creates. The UI flows delete the agents and cron jobs they create (a failed run sweeps them too), but the chats they start stay on the throwaway dashboard.

A local dashboard with password sign-in for testing:

```sh
HERMES_DASHBOARD_PUBLIC_URL=http://hermes-test.invalid:<port> \
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=tester \
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=<password> \
HERMES_DASHBOARD_BASIC_AUTH_SECRET=<32+ random bytes, hex> \
hermes dashboard --host 127.0.0.1 --port <port> --no-open --skip-build
```

The public URL engages the auth gate on a loopback bind; without it a loopback dashboard needs no sign-in. The dashboard allows 10 password sign-ins per minute per IP; each UI test signs in once. The throwaway dashboard needs its own data root and a configured model for the chat flows:

```sh
HERMES_HOME=/tmp/hermes-test-home hermes dashboard --host 127.0.0.1 --port <other port> --no-open --skip-build --isolated   # plus the auth variables above
```
