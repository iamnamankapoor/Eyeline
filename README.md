<p align="center"><img src="design/icon-light.png" width="128" alt="Eyeline app icon"></p>

# Eyeline

A teleprompter for Mac that puts your script under the camera and keeps up with your voice.

Eyeline hangs from the notch, so you read while looking at the people you are talking to. It listens on-device and knows which word you are on: it follows you as you read, holds still when you go off script, and finds you again when you skip ahead.

## What it does

- **Follows your words.** On-device speech recognition tracks your position in the script. Ad-lib and it waits; skip a paragraph and it catches up.
- **Scripts and cards.** A script scrolls top to bottom for a recording. Cards show one section at a time for a call, with a type-to-jump field, pinned cards, and a way back to where you were.
- **Stays out of screen shares.** The prompter is excluded from screen sharing and screenshots where the meeting app honours it, and a built-in check shows you what a share would see.
- **Plain files.** Scripts are Markdown files in a folder you choose. `#` starts a section, `[brackets]` mark a cue that is shown but not spoken.
- **Import and export.** Word, PDF, rich text, Markdown and PowerPoint speaker notes in; Markdown, plain text and PDF out.
- **Timing.** Set a target length and see whether you are ahead or behind as you speak.
- **Works with AI tools.** A local MCP server lets Claude and other assistants write, time and edit scripts and drive the prompter.
- **Phone remote.** Scan a QR code to control the prompter from a phone on the same network.

Nothing leaves your Mac: speech is recognised on-device, there is no account, and there are no analytics.

## Requirements

- macOS 26 or later on Apple silicon
- Xcode 27 to build

## Build and run

```bash
# Build, install to ~/Applications and open
Tools/run.sh

# Run the logic tests
cd Packages/EyelineKit && swift test
```

Or open `Eyeline.xcodeproj` in Xcode and run the `Eyeline` scheme. `AGENTS.md` has the full set of launch arguments and checks.

## Connect an AI tool

Turn on **Settings > Connect > Connect AI tools**, then copy the setup shown there. For Claude Code:

```bash
claude mcp add eyeline -- ~/Applications/Eyeline.app/Contents/MacOS/Eyeline --mcp-stdio
```

The server listens on this Mac only and needs a token. A connected tool can read and change scripts and drive the prompter; it cannot delete scripts or reach anything outside the scripts folder, and every change it makes keeps the previous text as a version.

Then ask for something like "write a 90-second product update as an Eyeline script and open it in the prompter".

## How it is built

| Part | What it holds |
|---|---|
| `App/` | The macOS app: SwiftUI for the library and settings, AppKit for the prompter overlay |
| `Packages/EyelineKit/TrackingKit` | Aligns recognised speech to the script. Pure Swift, tested against simulated and recorded readings |
| `Packages/EyelineKit/ScriptKit` | Script parsing, the file store, import and export |
| `Packages/EyelineKit/ConnectKit` | The MCP server, the phone remote's pairing, and the checks that keep other devices and web pages out |
| `Tools/` | Scripts for measuring recogniser delay, replaying recordings through the tracker, and exercising the MCP server |

The app is sandboxed and uses no private API.

## Status

Early development. Voice following has been tested with one voice on a MacBook's built-in microphone; other voices, languages other than English, and use during a live call need more testing. Screen-share exclusion depends on the meeting app and macOS version, so check it with the built-in test before relying on it.
