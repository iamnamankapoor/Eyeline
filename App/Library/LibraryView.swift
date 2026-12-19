import ConnectKit
import ScriptKit
import SwiftUI

struct LibraryView: View {
    @Bindable var model: AppModel
    /// The window opens with the script list focused, so arrow keys move between scripts and a stray key press
    /// cannot replace the title of the open script.
    @FocusState private var listFocused: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.introduction.isShowing {
                        IntroductionPanel(model: model)
                    }
                }
                .toolbar {
                    ToolbarItemGroup {
                        Button { model.presentImportPanel() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                            .help("Import a document as a new script")
                        Button { model.newScript() } label: { Label("New Script", systemImage: "square.and.pencil") }
                            .help("New script")
                    }
                }
        } detail: {
            if model.draft != nil {
                EditorView(model: model)
            } else {
                ContentUnavailableView {
                    Label("No script selected", systemImage: "text.alignleft")
                } description: {
                    Text("Choose a script, make a new one, or drop a document here to import it.")
                } actions: {
                    Button("New Script") { model.newScript() }
                    Button("Import…") { model.presentImportPanel() }
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search scripts")
        .searchFocused($searchFocused)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await model.importDocuments(files) }
            return true
        } isTargeted: { model.isDropTargeted = $0 }
        .overlay { if model.isDropTargeted { DropHighlight() } }
        .sheet(item: $model.versionBrowser) { request in
            VersionBrowser(model: model, request: request)
        }
        .task {
            // AppKit gives the first text field focus once the window is key, which selects the whole title.
            // Take focus for the list just after that.
            try? await Task.sleep(for: .milliseconds(250))
            listFocused = true
        }
        .onChange(of: model.searchFocusRequest) { searchFocused = true }
        .alert(model.errorTitle ?? "Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var sidebar: some View {
        if model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            List(selection: $model.selection) {
                if let pinned = model.pinnedSummary {
                    row(pinned)
                }
                ForEach(model.scriptSummaries) { row($0) }
            }
            .focused($listFocused)
            .onDeleteCommand { if let selection = model.selection { model.delete(selection) } }
            .accessibilityLabel("Scripts")
        } else {
            SearchResultsList(model: model)
        }
    }

    private func row(_ summary: ScriptSummary) -> some View {
        ScriptRow(summary: summary, wordsPerMinute: model.settings.speakingRate, lastUsed: model.lastUsed(summary), toolChange: model.toolChanges[summary.id])
            .tag(summary.url)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([summary.url]) }
                Divider()
                Button("Move to Trash", role: .destructive) { model.delete(summary.url) }
            }
    }
}

/// Title, then how long it takes to say, its layout and when it was last used.
private struct ScriptRow: View {
    let summary: ScriptSummary
    let wordsPerMinute: Double
    let lastUsed: Date
    /// Set while an AI tool's change has not been opened yet; the row says so in place of the day.
    var toolChange: ScriptChange?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(summary.title)
                    .lineLimit(1)
                if summary.isPinnedCards {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(summary.wordCount) words")
        .help("\(summary.wordCount) words")
    }

    private var detail: String {
        if summary.isPinnedCards {
            let cards = ScriptParser.parse(summary.body).sections.filter { $0.title != nil || !$0.tokens.isEmpty }.count
            return "\(cards == 1 ? "1 card" : "\(cards) cards") · Pinned"
        }
        let time = summary.wordCount == 0 ? "Empty" : Self.duration(words: summary.wordCount, wordsPerMinute: wordsPerMinute)
        let when = switch toolChange {
        case .created?: "Added by an AI tool"
        case .updated?: "Changed by an AI tool"
        case nil: Self.day(lastUsed)
        }
        return [time, summary.layout == .cards ? "Cards" : "Scroll", when].joined(separator: " · ")
    }

    static func duration(words: Int, wordsPerMinute: Double) -> String {
        let seconds = Double(words) / wordsPerMinute * 60
        if seconds < 60 { return "\(max(Int((seconds / 5).rounded()) * 5, 5)) s" }
        return "\(Int((seconds / 60).rounded())) min"
    }

    /// Today, Yesterday, a weekday within the week, otherwise the date.
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        let sameYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }
}

/// Matches across every script: each script, then the lines that matched in it. Choosing one opens the script there.
private struct SearchResultsList: View {
    @Bindable var model: AppModel
    @State private var selection: SearchHit?

    var body: some View {
        if model.searchResults.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            List(selection: $selection) {
                ForEach(model.searchResults) { result in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(highlighted(result.summary.title, matching: result.titleMatches ? model.searchText : nil))
                            .lineLimit(1)
                        Text(result.matches.isEmpty ? "Title" : result.matches.count == 1 ? "1 line" : "\(result.matches.count) lines")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(SearchHit(url: result.id, match: nil))
                    ForEach(result.matches.indices, id: \.self) { index in
                        let match = result.matches[index]
                        Text(excerpt(match))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .padding(.leading, 12)
                            .tag(SearchHit(url: result.id, match: index))
                            .accessibilityLabel("In \(result.summary.title): \(match.excerpt)")
                    }
                }
            }
            .accessibilityLabel("Search results")
            .onChange(of: selection) { _, hit in if let hit { model.open(hit) } }
        }
    }

    private func excerpt(_ match: SearchMatch) -> AttributedString {
        var text = AttributedString(match.excerpt)
        if let lower = AttributedString.Index(match.excerptRange.lowerBound, within: text),
           let upper = AttributedString.Index(match.excerptRange.upperBound, within: text) {
            text[lower..<upper].font = .callout.bold()
            text[lower..<upper].foregroundColor = .primary
        }
        return text
    }

    private func highlighted(_ title: String, matching query: String?) -> AttributedString {
        var text = AttributedString(title)
        if let query, let range = text.range(of: query.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].font = .body.bold()
        }
        return text
    }
}

/// While documents are dragged over the window: an outline around it and what will happen.
private struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .padding(4)
            .overlay(alignment: .bottom) {
                Label("Drop to import as a new script", systemImage: "square.and.arrow.down")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
    }
}

struct EditorView: View {
    @Bindable var model: AppModel

    private var draft: Binding<Script> {
        Binding(get: { model.draft ?? Script(title: "") }, set: { model.draft = $0 })
    }

    var body: some View {
        let script = draft.wrappedValue
        let parsed = ScriptParser.parse(script.body)

        VStack(spacing: 0) {
            if model.settings.showsEditorPreview {
                EditorPreview(model: model, parsed: parsed)
            }
            HStack(alignment: .top, spacing: 0) {
                if script.layout == .cards {
                    CardOutline(model: model, parsed: parsed)
                        .frame(width: 196)
                    Divider()
                }
                editor(script)
            }
            Divider()
            EditorFooter(model: model, parsed: parsed)
        }
        .background(.background)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Layout", selection: draft.layout) {
                    Text("Scroll").tag(ScriptLayout.scroll)
                    Text("Cards").tag(ScriptLayout.cards)
                }
                .pickerStyle(.segmented)
                .help("Scroll reads top to bottom. Cards shows one section at a time.")
            }
            ToolbarItem {
                Toggle(isOn: Bindable(model.settings).showsEditorPreview) {
                    Label("Prompter Preview", systemImage: "rectangle.topthird.inset.filled")
                }
                .help(model.settings.showsEditorPreview ? "Hide the prompter preview" : "Show this script in the prompter as you write")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.togglePrompter()
                } label: {
                    StartLabel(isRunning: model.isPrompterVisible)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.signal)
                .keyboardShortcut(.return, modifiers: .command)
                .help(model.isPrompterVisible ? "Close the prompter" : "Show this script under the camera")
            }
        }
    }

    private func editor(_ script: Script) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let note = model.editorNote, note.scriptID == script.id {
                EditorNoteView(text: note.text) { model.editorNote = nil }
            }
            // Wraps instead of scrolling sideways, so a long title stays readable at the smallest window size.
            TextField("Title", text: draft.title, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .semibold, design: .serif))
                .onSubmit { model.editorReveal = EditorReveal(location: model.editorCaret, length: 0, scrolls: false) }
                .accessibilityLabel("Script title")
            if script.isPinnedCards {
                Text("Each section here is a card you can bring up during any script, with \(ShortcutAction.quickJump.display(model.settings.shortcut(for: .quickJump))).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ZStack(alignment: .topLeading) {
                if script.body.isEmpty {
                    Text("Write or paste what you want to say.\n\nStart a line with # to begin a new section.\nPut [reminders to yourself] in brackets; they are shown but never expected to be spoken.")
                        .font(.system(size: 16, design: .serif))
                        .lineSpacing(6)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                ScriptTextView(text: draft.body, reveal: model.editorReveal) { model.editorCaret = $0 }
                    .id(script.id)
            }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 36)
        .padding(.top, 28)
        .frame(maxWidth: .infinity)
    }
}

/// One line about something that just happened to this script, such as what an import left out.
private struct EditorNoteView: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// Black on amber reads at 11.9:1. When the window is not key, macOS draws the button grey instead of amber,
/// so the label switches to the primary colour to stay readable in both light and dark.
private struct StartLabel: View {
    let isRunning: Bool
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        Label(isRunning ? "Stop" : "Start", systemImage: isRunning ? "stop.fill" : "play.fill")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(activeState == .inactive ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.black))
    }
}
