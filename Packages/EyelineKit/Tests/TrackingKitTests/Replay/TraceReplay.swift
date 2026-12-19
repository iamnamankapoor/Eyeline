import Foundation
@testable import TrackingKit

/// Replays a session log written by the app's `TraceLog` (App/Session/PrompterSession.swift): the same calls on
/// a `Tracker` and a `PaceController` that the app made live, plus a display tick every frame between them.
///
/// Lines read, after the seconds-since-launch column:
/// - `seek pos=N`: `tracker.seek(to: N)`.
/// - `speaking`, `silent`: `tracker.setSpeaking(true)`, `(false)`.
/// - `vol lag=… pos=P shown=S STATE [JUMP] next="…" heard="WORDS"`: `tracker.ingest` with WORDS, split on
///   whitespace, as the volatile hypothesis. `FIN …` is the same with WORDS finalised and no volatile words.
///   P, STATE and JUMP are what the tracker returned live, S where the display was.
/// Other lines (`state -> …`, `listening started`) record outputs, not inputs, and are skipped.
struct TraceReplay {
    enum Input {
        case seek(word: Int)
        case speaking(Bool)
        case transcript(TranscriptUpdate)
    }

    /// What the app logged for a transcript line.
    struct Logged {
        let snapshot: TrackerSnapshot
        let shown: Double
        let next: String
    }

    struct Event {
        var time: Double
        var input: Input
        var logged: Logged?
    }

    struct Frame {
        let time: Double
        let snapshot: TrackerSnapshot
        /// `PaceController.position`: where the app scrolled the text.
        let display: Double
        /// What the voice gate last reported.
        let speaking: Bool
        /// Index of the event applied in this frame; nil for a display tick.
        let event: Int?
    }

    static func parse(_ log: String) -> [Event] {
        log.split(separator: "\n").compactMap { parse(line: $0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func parse(line: String) -> Event? {
        guard let space = line.firstIndex(of: " "), let time = Double(line[..<space]) else { return nil }
        let rest = line[line.index(after: space)...]
        if rest.hasPrefix("seek pos="), let word = Int(rest.dropFirst("seek pos=".count)) {
            return Event(time: time, input: .seek(word: word))
        }
        if rest == "speaking" || rest == "silent" {
            return Event(time: time, input: .speaking(rest == "speaking"))
        }
        guard rest.hasPrefix("vol ") || rest.hasPrefix("FIN "),
              let nextStart = rest.range(of: " next=\""), let heardStart = rest.range(of: "\" heard=\""),
              rest.hasSuffix("\"") else { return nil }
        let fields = rest[..<nextStart.lowerBound].split(separator: " ")
        func value(_ name: String) -> Substring? {
            fields.first { $0.hasPrefix(name + "=") }?.dropFirst(name.count + 1)
        }
        guard let position = value("pos").flatMap({ Int($0) }), let shown = value("shown").flatMap({ Double($0) }),
              let state = fields.lazy.compactMap({ TrackingState(logged: $0) }).first else { return nil }
        let words = rest[heardStart.upperBound..<rest.index(before: rest.endIndex)].split(whereSeparator: \.isWhitespace).map(String.init)
        let update = rest.hasPrefix("FIN ") ? TranscriptUpdate(finalized: words) : TranscriptUpdate(volatile: words)
        let snapshot = TrackerSnapshot(position: position, state: state, confidence: 0, didJump: fields.contains("JUMP"))
        let next = String(rest[nextStart.upperBound..<heardStart.lowerBound])
        return Event(time: time, input: .transcript(update), logged: Logged(snapshot: snapshot, shown: shown, next: next))
    }

    /// Drives a fresh tracker and display through `events` in order, ticking both at `frameRate` between
    /// events, and returns every frame.
    static func run(_ events: [Event], script: PreparedScript, frameRate: Double = 60) -> [Frame] {
        guard let start = events.first?.time else { return [] }
        var tracker = Tracker(script: script)
        var pace = PaceController()
        var speaking = false
        var frames: [Frame] = []
        var frame = 1
        func record(_ snapshot: TrackerSnapshot, at time: Double, event: Int?) {
            pace.observe(snapshot, speaking: speaking, at: time)
            frames.append(Frame(time: time, snapshot: snapshot, display: pace.position(at: time), speaking: speaking, event: event))
        }
        for (index, event) in events.enumerated() {
            while start + Double(frame) / frameRate < event.time {
                let time = start + Double(frame) / frameRate
                record(tracker.tick(at: time), at: time, event: nil)
                frame += 1
            }
            let snapshot: TrackerSnapshot
            switch event.input {
            case .seek(let word):
                snapshot = tracker.seek(to: word, at: event.time)
            case .speaking(let value):
                speaking = value
                snapshot = tracker.setSpeaking(value, at: event.time)
            case .transcript(let update):
                snapshot = tracker.ingest(update, at: event.time)
            }
            record(snapshot, at: event.time, event: index)
        }
        return frames
    }
}

private extension TrackingState {
    init?(logged: Substring) {
        switch logged {
        case "idle": self = .idle
        case "tracking": self = .tracking
        case "waiting": self = .waiting
        default: return nil
        }
    }
}
