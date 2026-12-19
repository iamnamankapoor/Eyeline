import SwiftUI

/// The strip along the bottom of the prompter: a status light that is always there,
/// and controls that appear while the pointer is over the prompter.
struct PrompterChrome: View {
    let session: PrompterSession
    var onClose: () -> Void
    var onOpenVoiceSettings: () -> Void
    var onOpenSettings: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var ink: StageInk { StageInk(contrast: contrast) }

    /// The status band stays put. Hovering adds the controls above it, and in cards the strip of neighbouring
    /// cards above those, so nothing moves out from under the pointer on its way to the band.
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                if session.isHovering {
                    ViewThatFits(in: .vertical) {
                        VStack(spacing: 3) {
                            if session.cardStrip != nil {
                                CardStrip(session: session).frame(height: 20)
                            }
                            hoverControls
                        }
                        hoverControls
                    }
                    .transition(transition)
                }
                StatusBand(session: session)
                    .padding(.horizontal, Theme.Metric.bodyRadius - 4)
                    .frame(height: Theme.Metric.statusBand)
            }
            // Solid behind the hover rows and fading out just above them, so text never shows through a row.
            .background {
                if session.isHovering {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82), .init(color: .black.opacity(0), location: 1)], startPoint: .bottom, endPoint: .top)
                        .padding(.top, -18)
                        .transition(transition)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(reduceMotion ? nil : Theme.Motion.quick, value: session.isHovering)
        .foregroundStyle(ink.secondary)
        .font(.system(size: 11, weight: .medium))
    }

    private var hoverControls: some View {
        controls
            .padding(.leading, 10)
            .frame(height: 26)
            .padding(.top, 12)
    }

    private var transition: AnyTransition { reduceMotion ? .identity : .opacity }

    private var controls: some View {
        HStack(spacing: 2) {
            ChromeButton(symbol: session.isPlaying ? "pause.fill" : "play.fill", label: session.isPlaying ? "Pause" : "Play") {
                session.togglePlaying()
            }

            modeMenu

            if session.voice == .listening {
                MicrophoneBars(session: session)
                    .padding(.trailing, 4)
            }

            ChromeButton(symbol: "minus", label: "Slower") { session.changeSpeed(by: -10) }
            Text("\(Int(session.wordsPerMinute)) wpm")
                .monospacedDigit()
                .frame(minWidth: 52)
                .accessibilityLabel("\(Int(session.wordsPerMinute)) words per minute")
            ChromeButton(symbol: "plus", label: "Faster") { session.changeSpeed(by: 10) }

            Divider().frame(height: 12).overlay(ink.hairline).padding(.horizontal, 4)

            ChromeButton(symbol: "textformat.size.smaller", label: "Smaller text") { session.appearance.fontSize = max(session.appearance.fontSize - 1, PrompterAppearance.fontSizes.lowerBound) }
            ChromeButton(symbol: "textformat.size.larger", label: "Larger text") { session.appearance.fontSize = min(session.appearance.fontSize + 1, PrompterAppearance.fontSizes.upperBound) }

            if session.cards.count > 1 {
                Menu {
                    ForEach(session.cards.filter { !$0.isPinned }) { card in sectionButton(card) }
                    let pinned = session.cards.filter(\.isPinned)
                    if !pinned.isEmpty {
                        Section("Pinned") {
                            ForEach(pinned) { card in sectionButton(card) }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet").frame(width: 26, height: 24)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Sections")
                .help("Sections")
            }

            Spacer(minLength: 4)

            Group {
                if let target = session.targetDuration {
                    Text("\(Self.clock(session.elapsed)) of \(Self.clock(target))")
                        .accessibilityLabel("Elapsed \(Self.clock(session.elapsed)) of \(Self.clock(target))")
                } else {
                    Text(Self.clock(session.elapsed))
                        .accessibilityLabel("Elapsed \(Self.clock(session.elapsed))")
                }
            }
            .monospacedDigit()

            ChromeButton(symbol: "gearshape", label: "Settings", action: onOpenSettings)
            ChromeButton(symbol: "xmark", label: "Close prompter", action: onClose)
                .padding(.trailing, 8)
        }
    }

    private func sectionButton(_ card: PrompterSession.Card) -> some View {
        Button {
            session.jump(toSection: card.section)
        } label: {
            if card.section == session.currentSection { Label(card.title, systemImage: "checkmark") } else { Text(card.title) }
        }
    }

    /// How the prompter moves. When voice has failed, the menu leads with what went wrong and how to fix it.
    private var modeMenu: some View {
        Menu {
            if let problem = session.voiceProblem {
                Section(problem.shortMessage) {
                    switch problem {
                    case .microphoneDenied:
                        Button("Turn On the Microphone in System Settings…") { SystemSettings.open(.microphone) }
                    case .languageUnsupported:
                        Button("Choose a Language in Voice Settings…", action: onOpenVoiceSettings)
                    case .noInput, .deviceChanged, .failed:
                        Button("Try the Microphone Again") { session.retryVoice() }
                    }
                }
            }
            Picker("How the prompter moves", selection: Binding(get: { session.mode }, set: { session.mode = $0 })) {
                ForEach(PrompterSession.Mode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: session.voiceProblem == nil ? "waveform" : "exclamationmark.triangle.fill")
                .foregroundStyle(session.voiceProblem == nil ? ink.secondary : Color.signal)
                .frame(width: 26, height: 24)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("How the prompter moves")
        .accessibilityValue(session.voiceProblem.map { "\(session.mode.label). \($0.shortMessage)" } ?? session.mode.label)
        .help(session.voiceProblem?.localizedDescription ?? session.mode.label)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "0:20 behind", "1:05 ahead", or "On time" within five seconds of the target pace.
    static func leadText(_ lead: Int) -> String {
        abs(lead) < 5 ? "On time" : "\(clock(TimeInterval(abs(lead)))) \(lead > 0 ? "ahead" : "behind")"
    }
}

/// The cards either side of the one showing, and where it sits in the deck. Click a neighbour to go to it.
private struct CardStrip: View {
    let session: PrompterSession
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        if let strip = session.cardStrip {
            StripLayout {
                neighbour(strip.previous, direction: "Previous", symbol: "chevron.left") { session.previousSection() }
                HStack(spacing: 6) {
                    Text(strip.current)
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Text(strip.count)
                        .monospacedDigit()
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Showing \(strip.current), \(strip.count)")
                neighbour(strip.next, direction: "Next", symbol: "chevron.right") { session.nextSection() }
            }
            .padding(.horizontal, 14)
        }
    }

    @ViewBuilder
    private func neighbour(_ title: String?, direction: String, symbol: String, action: @escaping () -> Void) -> some View {
        if let title {
            StripButton(title: title, symbol: symbol, leading: direction == "Previous", label: "\(direction) card, \(title)", action: action)
        } else {
            Color.clear.frame(height: 1).accessibilityHidden(true)
        }
    }
}

/// Three views in a row with the middle one centred: it gets the room it needs, up to what leaves each side a fair
/// share, and the sides split what is left equally and truncate.
private struct StripLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 300, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let available = max(bounds.width - spacing * 2, 0)
        let center = min(subviews[1].sizeThatFits(.unspecified).width, available * 0.6)
        let side = (available - center) / 2
        let y = bounds.midY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), anchor: .leading, proposal: ProposedViewSize(width: side, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: y), anchor: .center, proposal: ProposedViewSize(width: center, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: y), anchor: .trailing, proposal: ProposedViewSize(width: side, height: bounds.height))
    }
}

/// A quiet text button for the stage: secondary ink, full ink under the pointer.
private struct StripButton: View {
    let title: String
    let symbol: String
    var leading = true
    let label: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if leading { Image(systemName: symbol).font(.system(size: 8, weight: .bold)) }
                Text(title).lineLimit(1).truncationMode(.tail)
                if !leading { Image(systemName: symbol).font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(hovering ? Color.ink : ink.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Always visible: the status light, a voice message when there is one, and the progress line.
private struct StatusBand: View {
    let session: PrompterSession
    @State private var showsPreparing = false
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        HStack(spacing: 8) {
            StatusLight(status: session.status)
            if let message {
                Text(message)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .accessibilityLabel(session.voiceMessage == nil ? "Notice" : "Voice")
                    .accessibilityValue(message)
            } else if let back = session.backOffer {
                BackLink(title: session.parsed.title(of: back), shortcut: session.settings.shortcut(for: .goBack)) { session.goBack() }
                    .layoutPriority(1)
            }
            progressLine
            if let lead = session.lead {
                Text(PrompterChrome.leadText(lead))
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel("Timing")
                    .accessibilityValue(PrompterChrome.leadText(lead))
            }
        }
        // Getting ready usually takes a moment; only say so when it takes long enough to notice.
        .task(id: session.voice == .preparing) {
            showsPreparing = false
            guard session.voice == .preparing else { return }
            try? await Task.sleep(for: .milliseconds(600))
            showsPreparing = !Task.isCancelled
        }
    }

    private var message: String? {
        if session.voice == .preparing && !showsPreparing { return session.notice }
        return session.voiceMessage ?? session.notice
    }

    /// A short upright mark shows where the speaker should be by now when the script has a target time.
    private var progressLine: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(ink.hairline).frame(height: 1.5)
                Capsule().fill(ink.secondary).frame(width: proxy.size.width * session.progress, height: 1.5)
                if let expected = session.expectedProgress {
                    Capsule().fill(Color.ink).frame(width: 1.5, height: 7)
                        .offset(x: min(max(proxy.size.width * expected - 0.75, 0), proxy.size.width - 1.5))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(session.progress * 100)) percent")
    }
}

/// Offered after the speaker jumps away: returns to the card or section they came from.
private struct BackLink: View {
    let title: String
    let shortcut: KeyCombo
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 9, weight: .semibold))
                Text("Back to \(title)").lineLimit(1).truncationMode(.tail)
            }
            .foregroundStyle(hovering ? Color.ink : ink.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Back to \(title)")
        .accessibilityHint("Or press \(shortcut.spoken)")
        .help("Back to \(title) (\(shortcut.display))")
    }
}

/// State is carried by shape as well as colour: a filled dot is live, a ring is paused or waiting,
/// an open ring is getting ready, a triangle is voice not working, a square is the end.
struct StatusLight: View {
    let status: PrompterSession.Status
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        Group {
            switch status {
            case .tracking, .fixed, .manual:
                Circle().fill(Color.signal).padding(1)
            case .listening:
                Circle().fill(ink.secondary).padding(1)
            case .waiting:
                Circle().strokeBorder(Color.signal, lineWidth: 1.5).padding(1)
            case .paused:
                Circle().strokeBorder(ink.secondary, lineWidth: 1.5).padding(1)
            case .preparing:
                Circle().trim(from: 0, to: 0.7)
                    .stroke(ink.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.75)
            case .voiceOff:
                Triangle().fill(Color.signal)
            case .finished:
                RoundedRectangle(cornerRadius: 1.5).fill(ink.secondary).padding(1)
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityElement()
        .accessibilityLabel("Status")
        .accessibilityValue(status.label)
        .help(status.label)
    }
}

private nonisolated struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Two quiet bars that show the microphone hears something. Ink, never amber, so they do not compete with the text.
private struct MicrophoneBars: View {
    let session: PrompterSession
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let level = session.inputLevel
            HStack(alignment: .bottom, spacing: 2) {
                Capsule().fill(level > 0.04 ? ink.secondary : ink.hairline).frame(width: 2, height: 6)
                Capsule().fill(level > 0.2 ? ink.secondary : ink.hairline).frame(width: 2, height: 10)
            }
            .frame(height: 24)
        }
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
    }
}

struct ChromeButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 24)
                .background(hovering ? Color.ink.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .foregroundStyle(hovering ? Color.ink : ink.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}
