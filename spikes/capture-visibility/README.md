# Spike: is a `sharingType = .none` window hidden from screen capture?

Shows two 240pt squares for about five seconds: magenta (`sharingType = .none`) and cyan (control).
Captures the display three ways and prints how many magenta and cyan pixels each capture contains.
No screenshot is kept; only pixel counts are printed.

```bash
swiftc -O main.swift -o captest && ./captest
```

Needs Screen Recording permission for whichever app runs it (System Settings > Privacy & Security >
Screen & System Audio Recording).

## Result, 2026-12-15, macOS 27.2.1 (Apple Silicon)

```
screencapture CLI: (magenta: 0, cyan: 230400)
SCShareableContent lists my windows: 2 (of 2)
SCScreenshotManager: (magenta: 0, cyan: 57598)
Screenshot, filter by applications: (magenta: 0, cyan: 57598)
Screenshot, filter naming every window: (magenta: 0, cyan: 57598)
Screenshot, hidden window targeted directly: (magenta: 0, cyan: 0)
SCStream first frame: (magenta: 0, cyan: 57597)
SCStream after filter update: (magenta: 0, cyan: 57597)
```

The `.none` window was hidden in every path. The control window was captured in every path that should include it.

Reading the result:

- cyan > 0 and magenta = 0: that capture path honours `.none` (window is hidden).
- cyan > 0 and magenta > 0: that capture path ignores `.none` (window leaks).
- cyan = 0: the capture did not work; fix permissions and rerun.

This covers `screencapture`, `SCScreenshotManager` and `SCStream`. It does not cover real meeting apps;
those need a manual check in each app.
