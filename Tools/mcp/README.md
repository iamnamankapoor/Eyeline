# MCP session check

Drives Eyeline the way an AI tool does, over the `--mcp-stdio` bridge in the 2026-07-28 protocol: writes and
times a talk, checks the fit to a target time and its tolerance on every result, checks that a cards target is a
ceiling (a short deck fits and is never told to add words), builds and edits cards, keeps a final newline added from
outside through a section edit, makes the mistakes models make, drives the prompter (no lead before it has played,
opening at a section, the note naming the script it replaced, no fixed speed number while it follows the voice) and closes it, sends a burst of calls, and checks that a script nobody touched keeps its bytes, modification date and
last used date. Prints PASS or FAIL per check and exits non-zero on a failure.

```bash
python3 Tools/mcp/session.py --scratch
```

`--scratch` launches the Debug build in `build/DerivedData` with `--scratch --simulate ai-tools:on`: throwaway preferences,
its own port and a scripts folder in the container's tmp, which the run deletes when it stops that process. The
installed app and the real library are not touched. Build first. It never starts playback, so the microphone stays closed.

Without `--scratch` it drives the installed `~/Applications/Eyeline.app`, which must be running with "Connect AI
tools" on, and leaves test scripts in the real library.
