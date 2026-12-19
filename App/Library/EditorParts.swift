import ScriptKit
import SwiftUI

/// Words, speaking time at the speaker's pace, sections, and the target time.
struct EditorFooter: View {
    @Bindable var model: AppModel
    let parsed: ParsedScript
    @State private var editingTarget = false

    var body: some View {
        let settings = model.settings
        let estimate = parsed.estimatedDuration(wordsPerMinute: settings.speakingRate)
        HStack(spacing: 14) {
            Text("\(parsed.spokenWordCount) words")
            Text("About \(Self.duration(estimate)) \(paceDescription)")
                .help(settings.measuredWordsPerMinute == nil && settings.defaultMode != .fixed
                      ? "Estimated at 150 words a minute until Eyeline has followed you through a session."
                      : "Estimated at the pace Eyeline measured while following you.")
            if parsed.sections.count > 1 {
                Text("\(parsed.sections.count) \(model.draft?.layout == .cards ? "cards" : "sections")")
            }
            Spacer(minLength: 8)
            Button {
                editingTarget = true
            } label: {
                Text(targetFit.map(Self.targetLabel) ?? "Set Target…")
            }
            .buttonStyle(.borderless)
            .help(model.draft?.layout == .cards
                  ? "The most time these cards should take: they are talking points for a conversation. The prompter shows whether you are ahead or behind."
                  : "A target time for the whole script. The prompter shows whether you are ahead or behind.")
            .popover(isPresented: $editingTarget, arrowEdge: .top) {
                TargetEditor(target: Binding(get: { model.draft?.targetDuration }, set: { model.draft?.targetDuration = $0 }))
            }
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }

    private var paceDescription: String {
        let settings = model.settings
        if settings.defaultMode == .fixed { return "at \(Int(settings.wordsPerMinute)) wpm" }
        if let measured = settings.measuredWordsPerMinute { return "at your pace, \(Int(measured)) wpm" }
        return "at 150 wpm"
    }

    private var targetFit: TargetFit? {
        guard let draft = model.draft, let target = draft.targetDuration else { return nil }
        return TargetFit(words: parsed.spokenWordCount, targetSeconds: Int(target), wordsPerMinute: model.settings.speakingRate, layout: draft.layout)
    }

    /// The target and how the script fits it, by the rule the AI tools use: a talk is short when it is more than the
    /// tolerance under, while a deck under its ceiling has time to spare.
    static func targetLabel(_ fit: TargetFit) -> String {
        let difference = TimeInterval(abs(fit.secondsOver))
        let comparison = switch (fit.secondsOver, fit.fits) {
        case (1..., _): "\(PrompterChrome.clock(difference)) over"
        case (_, false): "\(PrompterChrome.clock(difference)) short"
        case (..<0, true) where fit.rule == .ceiling: "\(PrompterChrome.clock(difference)) to spare"
        default: "on target"
        }
        return "Target \(PrompterChrome.clock(TimeInterval(fit.targetSeconds))), \(comparison)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }
}

/// Minutes and seconds for a script's target time.
private struct TargetEditor: View {
    @Binding var target: TimeInterval?
    @Environment(\.dismiss) private var dismiss

    private var minutes: Binding<Int> {
        Binding(get: { Int(target ?? 0) / 60 }, set: { target = TimeInterval(min(max($0, 0), 180) * 60 + Int(target ?? 0) % 60) })
    }
    private var seconds: Binding<Int> {
        Binding(get: { Int(target ?? 0) % 60 }, set: { target = TimeInterval(Int(target ?? 0) / 60 * 60 + min(max($0, 0), 59)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Target time")
                .font(.headline)
            HStack(spacing: 14) {
                field("Minutes", unit: "min", value: minutes, step: 1)
                field("Seconds", unit: "s", value: seconds, step: 5)
            }
            Text("While you speak, the prompter shows whether you are ahead of this or behind it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Clear Target") {
                    target = nil
                    dismiss()
                }
                .disabled(target == nil)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private func field(_ label: String, unit: String, value: Binding<Int>, step: Int) -> some View {
        HStack(spacing: 4) {
            TextField(label, value: value, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
                .accessibilityLabel(label)
            Stepper(label, value: value, step: step)
                .labelsHidden()
            Text(unit)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// The cards of a cards script, with the numbers their shortcuts use. Click one to go to it in the text.
struct CardOutline: View {
    @Bindable var model: AppModel
    let parsed: ParsedScript

    var body: some View {
        let current = parsed.section(atSourceOffset: model.editorCaret)
        let canPin = model.draft?.isPinnedCards == false
        let pinned = canPin ? model.pinnedTitles : []
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.draft?.isPinnedCards == true ? "Pinned cards" : "Cards")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                ForEach(parsed.sections.indices, id: \.self) { index in
                    let title = parsed.title(of: index)
                    OutlineRow(
                        number: index < 9 && canPin ? index + 1 : nil,
                        title: title,
                        detail: "\(parsed.spokenWordCount(in: index)) words · \(EditorFooter.duration(parsed.estimatedDuration(of: index, wordsPerMinute: model.settings.speakingRate)))",
                        isCurrent: index == current,
                        pinState: canPin ? (pinned.contains(title) ? .pinned : .pinnable) : .none,
                        onSelect: { model.reveal(section: index) },
                        onPin: { model.pinCard(index) }
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 30)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.automatic)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cards")
    }
}

private struct OutlineRow: View {
    enum PinState { case none, pinnable, pinned }

    let number: Int?
    let title: String
    let detail: String
    let isCurrent: Bool
    let pinState: PinState
    let onSelect: () -> Void
    let onPin: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number.map(String.init) ?? "")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 12, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            pin
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.6))
            } else if hovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.3))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([number.map { "Card \($0)" }, title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(pinState == .pinned ? "Pinned" : "")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onSelect)
        .accessibilityActions {
            if pinState == .pinnable { Button("Pin Card", action: onPin) }
        }
        .contextMenu {
            if pinState != .none {
                Button(pinState == .pinned ? "Already Pinned" : "Pin Card", action: onPin)
                    .disabled(pinState == .pinned)
            }
        }
    }

    /// Filled once pinned. Otherwise an outline pin appears on hover, to pin the card.
    @ViewBuilder private var pin: some View {
        switch pinState {
        case .pinned:
            Image(systemName: "pin.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Pinned: you can bring this card up during any script")
        case .pinnable where hovering:
            Button(action: onPin) {
                Image(systemName: "pin").font(.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Pin this card, to bring it up during any script")
        default:
            EmptyView()
        }
    }
}

/// The script in a real prompter at the size it will be, showing the card or line where the caret is.
struct EditorPreview: View {
    let model: AppModel
    let parsed: ParsedScript

    var body: some View {
        let settings = model.settings
        let appearance = settings.appearance
        let size = settings.prompterSize ?? CGSize(width: 420, height: appearance.lineHeight * 3.9 + Theme.Metric.statusBand)
        let cards = model.draft?.layout == .cards
        let section = parsed.section(atSourceOffset: model.editorCaret)
        let caretToken = parsed.tokens.isEmpty ? 0 : parsed.token(atSourceOffset: model.editorCaret)
        let range = parsed.sections[section].tokens
        let visible = cards ? range : 0..<parsed.tokens.count
        let position = cards && !range.contains(caretToken) ? range.lowerBound : caretToken
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: Theme.Metric.bodyRadius, bottomTrailingRadius: Theme.Metric.bodyRadius, style: .continuous)

        PreviewStage(tokens: parsed.tokens, visible: visible, position: Double(position), appearance: appearance, fitsCard: cards)
            .frame(maxWidth: size.width)
            .frame(height: size.height - Theme.Metric.statusBand)
            .background(Color.black, in: shape)
            .clipShape(shape)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
            .accessibilityElement()
            .accessibilityLabel("Prompter preview")
            .accessibilityValue(parsed.tokens[visible].prefix(40).map(\.text).joined(separator: " "))
    }
}

private struct PreviewStage: NSViewRepresentable {
    let tokens: [ScriptToken]
    let visible: Range<Int>
    let position: Double
    let appearance: PrompterAppearance
    let fitsCard: Bool

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ host: Host, context: Context) {
        host.show(tokens: tokens, visible: visible, appearance: appearance, fitsCard: fitsCard, position: position)
    }

    final class Host: NSView {
        private let text = PrompterTextView(frame: .zero)
        private var shown: (tokens: [ScriptToken], visible: Range<Int>, appearance: PrompterAppearance, fits: Bool)?
        private var position: Double = 0

        init() {
            super.init(frame: .zero)
            addSubview(text)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func show(tokens: [ScriptToken], visible: Range<Int>, appearance: PrompterAppearance, fitsCard: Bool, position: Double) {
            self.position = position
            if shown?.tokens != tokens || shown?.visible != visible || shown?.appearance != appearance || shown?.fits != fitsCard {
                shown = (tokens, visible, appearance, fitsCard)
                text.setContent(tokens: tokens, visible: visible, appearance: appearance, fitsCard: fitsCard)
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            text.frame = bounds
            text.layoutSubtreeIfNeeded()
            text.show(position: position)
        }
    }
}
