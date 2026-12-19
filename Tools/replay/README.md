# replay

Runs an audio file through Apple's on-device recogniser and feeds the live results to the tracker,
printing where the tracker thinks the speaker is. Use it to check tracking against real recogniser
output without a microphone.

```bash
say -o spoken.aiff "What is actually said, which can differ from the script."
swift run -c release replay sample-script.md spoken.aiff
```

File analysis runs faster than real time and its timestamps are not meaningful, so this checks
positions, not latency.
