import AppKit
import ScriptKit
import SwiftUI

/// A field over the prompter that finds a card by typing. It takes the keyboard only while it is open, without
/// bringing Eyeline to the front, so it works during a call in another app.
final class QuickJumpController: NSObject, NSWindowDelegate {
    private let session: PrompterSession
    private let state = QuickJumpState()
    private let panel: QuickJumpPanel
    private var host: NSHostingView<QuickJumpView>!
    /// The prompter's body, in screen coordinates: the field hangs from its top edge at its width.
    private var anchor: CGRect = .zero
    private var hasNotch = true

    init(session: PrompterSession) {
        self.session = session
        panel = QuickJumpPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.delegate = self
        panel.setAccessibilityTitle("Go to card")
        host = NSHostingView(rootView: QuickJumpView(session: session, state: state, onChoose: { [weak self] in self?.choose($0) }, onClose: { [weak self] in self?.close() }, onHeight: { [weak self] in self?.setHeight($0) }))
        panel.contentView = host
    }

    var isOpen: Bool { panel.isVisible }

    func show(below body: CGRect, hasNotch: Bool, sharing: NSWindow.SharingType, query: String = "") {
        anchor = body
        self.hasNotch = hasNotch
        state.query = query
        state.selection = 0
        state.hasNotch = hasNotch
        panel.sharingType = sharing
        setHeight(host.fittingSize.height)
        panel.makeKeyAndOrderFront(nil)
        state.focusRequest += 1
    }

    func close() {
        guard panel.isVisible else { return }
        // Ordering out hands the keyboard back to whatever app had it.
        panel.orderOut(nil)
    }

    private func choose(_ section: Int) {
        close()
        session.jump(toSection: section)
    }

    private func setHeight(_ height: CGFloat) {
        let width = max(anchor.width, 340)
        panel.setFrame(CGRect(x: anchor.midX - width / 2, y: anchor.maxY - height, width: width, height: height).integral, display: true)
    }

    /// Clicking anywhere else closes the field, as a menu would.
    func windowDidResignKey(_ notification: Notification) { close() }
}

final class QuickJumpPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@Observable
final class QuickJumpState {
    var query = ""
    var selection = 0
    var hasNotch = true
    /// Bumped each time the field opens, so it takes focus again.
    var focusRequest = 0
}

struct QuickJumpView: View {
    let session: PrompterSession
    @Bindable var state: QuickJumpState
    var onChoose: (Int) -> Void
    var onClose: () -> Void
    var onHeight: (CGFloat) -> Void
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    private var ink: StageInk { StageInk(contrast: contrast) }

    private static let visibleRows = 7

    private var results: [PrompterSession.Card] {
        let cards = session.cards
        return CardSearch.rank(state.query, in: cards.map { CardSearch.Card(title: $0.title, text: $0.text) }).map { cards[$0] }
    }

    var body: some View {
        let results = results
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ink.secondary)
                    .accessibilityHidden(true)
                TextField(session.showsCards || session.script.layout == .cards ? "Go to card" : "Go to section", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .focused($fieldFocused)
                    .accessibilityLabel("Go to card")
                    .onSubmit { if results.indices.contains(state.selection) { onChoose(results[state.selection].section) } }
                    .onKeyPress(.downArrow) { move(1, in: results); return .handled }
                    .onKeyPress(.upArrow) { move(-1, in: results); return .handled }
                    .onKeyPress(.escape) { onClose(); return .handled }
                    .onExitCommand(perform: onClose)
            }
            .padding(.horizontal, 16)
            .frame(height: 40)

            Rectangle().fill(ink.hairline).frame(height: 1).padding(.horizontal, 12)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if results.isEmpty {
                            Text("No card matches “\(state.query)”.")
                                .foregroundStyle(ink.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, card in
                            if card.isPinned, index == 0 || !results[index - 1].isPinned {
                                Text("Pinned")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(ink.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.top, index == 0 ? 2 : 8)
                                    .padding(.bottom, 2)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            row(card, selected: index == state.selection)
                                .id(card.id)
                                .onTapGesture { onChoose(card.section) }
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
                .frame(height: listHeight(for: results))
                .onChange(of: state.selection) { _, selection in
                    if results.indices.contains(selection) { proxy.scrollTo(results[selection].id) }
                }
            }
        }
        .background(Color.black, in: shape)
        .clipShape(shape)
        .environment(\.colorScheme, .dark)
        .onChange(of: state.query) { state.selection = 0 }
        .onChange(of: results.count, initial: true) { onHeight(40 + 1 + listHeight(for: results)) }
        .onChange(of: state.focusRequest, initial: true) { fieldFocused = true }
    }

    private var shape: UnevenRoundedRectangle {
        let radius = Theme.Metric.bodyRadius
        return UnevenRoundedRectangle(topLeadingRadius: state.hasNotch ? 0 : radius, bottomLeadingRadius: radius, bottomTrailingRadius: radius, topTrailingRadius: state.hasNotch ? 0 : radius, style: .continuous)
    }

    private func listHeight(for results: [PrompterSession.Card]) -> CGFloat {
        let headers = results.contains(where: \.isPinned) ? 26 : 0
        return CGFloat(min(max(results.count, 1), Self.visibleRows) * 29 + headers + 14)
    }

    private func move(_ offset: Int, in results: [PrompterSession.Card]) {
        guard !results.isEmpty else { return }
        state.selection = min(max(state.selection + offset, 0), results.count - 1)
    }

    private func row(_ card: PrompterSession.Card, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if let number = card.number {
                    Text("\(number)").monospacedDigit()
                } else if card.isPinned {
                    Image(systemName: "pin").font(.system(size: 10, weight: .semibold))
                } else {
                    Text("")
                }
            }
            .foregroundStyle(ink.secondary)
            .frame(width: 16, alignment: .trailing)
            Text(card.title)
                .foregroundStyle(Color.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if card.section == session.currentSection {
                Text("Showing").foregroundStyle(ink.secondary)
            }
            if selected {
                Image(systemName: "return").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.secondary)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(selected ? Color.stageRaised : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([card.number.map { "Card \($0)" } ?? (card.isPinned ? "Pinned card" : "Card"), card.title].joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
