# Working on Eyeline

A Mac teleprompter that shows a script under the camera and follows the speaker's voice. `README.md` describes what it does; this file is for working on the code.

## Layout

- `App/` – the macOS app (SwiftUI and AppKit). Xcode picks up files in this folder automatically.
- `Packages/EyelineKit/` – logic with no UI: `ScriptKit` (parsing, files), `TrackingKit` (speech-to-script alignment) and `ConnectKit` (the MCP server for AI tools, HTTP and WebSocket framing, phone remote pairing, and the checks that keep web pages and other devices out; no sockets).
- `App/Connect/` – the listeners (Network.framework), the `--mcp-stdio` bridge, Settings, Connect, and `remote.html`, the phone remote's page.
- `Eyeline.xcodeproj` – one target, `Eyeline`. `Config/Eyeline.entitlements` holds the sandbox entitlements.

## Run, test, verify

```bash
# Logic tests
cd Packages/EyelineKit && swift test

# Build the app
xcodebuild -project Eyeline.xcodeproj -scheme Eyeline -configuration Debug -derivedDataPath build/DerivedData build

# Drive this build's MCP server the way an AI tool does, with throwaway preferences and scripts (see Tools/mcp/README.md)
python3 Tools/mcp/session.py --scratch

# Launch in a known state. EYELINE_CAPTURE_VISIBLE lets screenshots see the prompter, which is hidden from capture otherwise.
open -n build/DerivedData/Build/Products/Debug/Eyeline.app --env EYELINE_CAPTURE_VISIBLE=1 --args --scratch --start-prompter --play
```

A build launched without `--scratch` or `--first-run` shares the installed app's container: your own scripts and preferences. Showing the prompter there moves the open script's last used date, and edits change your real files.

To build, install to `~/Applications` and open the app the way a user would (this also refreshes its icon): `Tools/run.sh`.

Launch arguments:

| Argument | Effect |
|---|---|
| `--start-prompter`, `--play`, `--hover`, `--cards` | Show the prompter, start it moving, show its hover controls, switch the open script to cards |
| `--settings general\|appearance\|voice\|shortcuts\|connect\|privacy` | Open Settings on that tab |
| `--mcp-stdio` | Starts no interface: the MCP server for AI tools that launch a command, on stdin and stdout. Forwards tool calls to the running app. Add `--scratch` to reach a `--scratch` app instead of the installed one |
| `--appearance light\|dark` | Force the app's appearance |
| `--first-run` | A clean first launch: throwaway preferences and an empty scripts folder in the container's tmp |
| `--scratch` | Throwaway preferences and scripts like `--first-run`, without the introduction. Use it for screenshots so your own scripts and settings are untouched |
| `--onboarding` | Show the introduction even if it was finished |
| `--capture-test` | With `--settings privacy`, run "See what a screen share sees" without asking for permission |
| `--simulate <steps>` | Debug builds. Comma-separated steps run in order without a microphone: `reading` (the whole introduction: `play`, `read-start`, `off-script`, `come-back`, `skip-ahead`), `preparing`, `mic-off`, `no-input`, `pause`, `hover`, `restyle`, `missing-mic`, `french`, `shortcut-taken`, `long-title`, `min-size`, `default-size`, `close-library`, `dump-windows`, or a number of seconds to wait. Cards, timing and the library: see below |
| `--glow-level <0...1\|speech>` | Debug builds. Holds the voice glow at that level, or drives it with a speech-like rhythm, to look at it without speaking |
| `--self-test` | Debug builds. Checks settings, shortcuts, voice states, the library and the introduction (speech simulated through the real tracker), prints PASS or FAIL per check, exits 0 when all pass |

Steps for cards, timing and the library (arguments after a colon):

| Step | Effect |
|---|---|
| `call-script`, `call-script-library` | Saves a sales call in cards and a "Pinned cards" script, opens the call, and (first form) starts the prompter with it |
| `card:N`, `next`, `previous`, `back`, `pinned:N` | Jump to card N, step, go back, or bring up pinned card N |
| `quick-jump:<query>` | Opens the quick-jump field with a query (empty for all cards) |
| `read-card:N` | Speaks the start of card N through the real tracker, so voice following switches cards by itself |
| `target:<seconds>`, `elapsed:<seconds>` | Sets the open script's target time; sets the session's elapsed time, to see ahead or behind |
| `size:<width>x<height>` | Sets the prompter's text area, as dragging its edges would |
| `layout:cards\|scroll`, `caret:<text>`, `preview`, `pin:N` | Changes the layout, puts the editor caret on some text, shows the prompter preview, pins card N |
| `search:<query>`, `versions`, `drop-highlight` | Searches all scripts; writes dated versions and opens the versions sheet; shows the drop outline |
| `import:<path>` | Imports a file through the same code as File > Import. The sandbox reads paths inside the container, so put fixtures in `~/Library/Containers/app.eyeline.Eyeline/Data/tmp/` |
| `dump-draft`, `dump-library`, `quit` | Print the open script and its note, or the library rows and search results, to stderr; quit |
| `snapshot:<name>` | Draws Eyeline's own windows into PNGs in the container's `tmp/snapshots/`, for when the screen cannot be captured (a locked screen). Materials, the sidebar list and some toolbar controls do not draw offscreen |

Steps for connections, displays and the scripts folder:

| Step | Effect |
|---|---|
| `ai-tools:on\|off`, `remote:on\|off` | Turns the MCP server or the phone remote on or off, as the switches in Settings, Connect do |
| `dump-connect` | Prints the MCP URL and token and the remote's pairing link to stderr, for driving them with curl or a script |
| `remote-paired`, `port-notice`, `folder-missing`, `display-gone` | For screenshots: a paired phone, the note that the MCP port changed, a chosen scripts folder that is missing, the prompter's note that its display went away |
| `mode:fixed\|manual\|paced\|tracking` | How the prompter moves. Use `mode:fixed` before anything plays, so no microphone opens |
| `settings:<tab>` | Opens Settings on a tab partway through a run |

To drive the MCP server: `Eyeline --scratch --simulate "ai-tools:on,1,dump-connect" 2>log &`, then POST JSON-RPC to the URL in the log with `Authorization: Bearer <token>`. `Eyeline --mcp-stdio --scratch` talks to the same app over stdio. The phone remote also answers on 127.0.0.1 at its port, which macOS's Local Network permission does not cover, so it can be tested without a phone.

Do not use `--play` in a voice mode for screenshots on a machine where the microphone was never allowed for this build: it opens the system permission prompt. `--simulate play` listens without the microphone.

Check UI changes from a screenshot of the running app, not from the code:
`screencapture -x -R 456,0,600,220 out.png` captures the prompter on a 1512pt-wide built-in display. To capture only Eyeline, use `screencapture -x -o -l <window id>` with ids from `CGWindowListCopyWindowInfo` filtered to Eyeline's pid; launch with `open -n` so Stage Manager puts the windows on stage.
The self-test: `build/DerivedData/Build/Products/Debug/Eyeline.app/Contents/MacOS/Eyeline --self-test`.
With the screen locked, `screencapture` fails. Run with `--scratch --simulate "<steps>,2,snapshot:<name>"` and read the PNGs from the container's `tmp/snapshots/`. If SwiftUI does not present the library at launch (it can happen with the display asleep), a scripted run opens a stand-in library window after 2.5 seconds.

## Rules

- The prompter is black with warm white text and one amber accent. Colours, sizes and motion live in `App/Design/Theme.swift`; use them.
- Every control has an accessibility label. State is never shown by colour alone.
- The app target is sandboxed and uses no private API. Do not add anything that needs Accessibility permission.
- `TrackingKit` imports only Foundation. Changes to it must not regress the metrics its tests print.
- Scripts live in `~/Library/Containers/app.eyeline.Eyeline/Data/Documents/Eyeline` during development, unless a folder was chosen in Settings, General.
- The MCP listener binds 127.0.0.1 only and every request needs the token; the phone remote serves only its page and its socket. Keep the two apart, and keep every new route behind the same checks (`LoopbackGate`, `RemoteRouter`).
- Eyeline never rewrites a script nobody changed: saving identical contents writes nothing, so modification dates stay true for sync services and sorting. Bookkeeping such as last used and the measured pace lives in preferences, never in script files.
- A script file reads and saves back byte for byte: the body is everything after the front matter and its blank line, final newlines included. AI tools work on the file as it is on disk at the moment of the call (`AppModel.library()` takes in outside changes first), and change only what they were asked to.
- Last used is the later of the last prompter session that showed a script and its file's last change. Listing, reading and selecting a script never move it.
- AI tools never delete scripts and never reach a path outside the scripts folder. A change they make goes through `AppModel.saveFromTool`, which keeps the text it replaces as a version.
