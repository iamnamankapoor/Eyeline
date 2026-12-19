# latency

Feeds an audio file to Apple's recognisers at real-time pace and reports how long after a word is
spoken it first appears in a live result.

```bash
swift build -c release
LATENCY_COUNT_TAIL=1 .build/release/latency spoken.aiff 100 dictation
```

Variants: `fast` (SpeechTranscriber with fastResults), `nofast`, `dictation`, `dictation-frequent`.

Measured 2026-12-15, macOS 27.2.1, synthesised voice, 122 words, counting a word once any part of it appears:

| Recogniser | p50 | p90 | max | Results arrive |
|---|---|---|---|---|
| SpeechTranscriber, fastResults | 0.70 s | 0.99 s | 1.07 s | in bursts 1 s apart |
| DictationTranscriber | 0.43 s | 0.59 s | 0.75 s | about every 0.3 s |

Chunk size (20 ms or 100 ms) made no difference. Not yet measured with a human voice or a microphone.

## Why the app still uses SpeechTranscriber

The app was switched to DictationTranscriber on these numbers and switched back the same day. In a live
reading with a human voice, dictation misheard much more ("This is a book" for "This is Eyeline"), never
finalised a sentence, and let its running guess grow past 60 words, at which point tracking stalled.
Speed measured on a synthesised voice did not predict usefulness on a real one.
