import ScriptKit
import SwiftUI

/// Earlier saves of the open script: a dated list, the chosen one's text, and Restore. Restoring keeps the text it
/// replaces as a version, so it can be undone from here too.
struct VersionBrowser: View {
    let model: AppModel
    let request: VersionBrowserRequest
    @State private var selection: URL?
    @State private var versions: [ScriptVersion] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if versions.isEmpty {
                ContentUnavailableView {
                    Label("No earlier versions yet", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("As you edit, Eyeline keeps a version every few minutes, up to 20 for each script.")
                }
                .frame(maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(versions, selection: $selection) { version in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.label(for: version.date))
                            Text(detail(version))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 2)
                        .tag(version.url)
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.sidebar)
                    .frame(width: 220)
                    .accessibilityLabel("Versions")
                    Divider()
                    preview
                }
            }
            Divider()
            HStack {
                Text(versions.isEmpty ? "" : "Restoring keeps the current text as a version.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore") {
                    if let version = versions.first(where: { $0.url == selection }) { model.restore(version) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
            .padding(14)
        }
        .frame(width: 760, height: 520)
        .onAppear {
            versions = model.versionHistory()
            selection = request.selected ?? versions.first?.url
        }
    }

    @ViewBuilder private var preview: some View {
        if let url = selection, let version = versions.first(where: { $0.url == url }), let script = model.script(at: version) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(model.draft?.title ?? "")
                        .font(.system(size: 22, weight: .semibold, design: .serif))
                    Text(Self.styled(script.body))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
            }
            .background(.background)
            .accessibilityLabel("Text of the version from \(Self.label(for: version.date))")
        } else {
            Color.clear
        }
    }

    /// The text as the editor shows it: headings heavier with quiet marks, cues in a secondary colour.
    static func styled(_ body: String) -> AttributedString {
        var result = AttributedString()
        let lines = body.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("#") {
                let marks = trimmed.prefix { $0 == "#" }
                var mark = AttributedString(String(marks))
                mark.foregroundColor = .secondary
                mark.font = .system(size: 16, weight: .semibold, design: .serif)
                var title = AttributedString(String(trimmed.dropFirst(marks.count)))
                title.font = .system(size: 16, weight: .semibold, design: .serif)
                result += mark + title
            } else {
                var text = AttributedString(line)
                text.font = .system(size: 15, design: .serif)
                var searchStart = text.startIndex
                while let open = text[searchStart...].characters.firstIndex(of: "["),
                      let close = text[open...].characters.firstIndex(of: "]") {
                    let end = text.index(afterCharacter: close)
                    text[open..<end].foregroundColor = .secondary
                    searchStart = end
                }
                result += text
            }
            if index < lines.count - 1 { result += AttributedString("\n") }
        }
        return result
    }

    private func detail(_ version: ScriptVersion) -> String {
        guard let script = model.script(at: version) else { return "" }
        let words = ScriptParser.parse(script.body).spokenWordCount
        return "\(words) words"
    }

    /// "Today at 10:42 AM", "Yesterday at 9:05 PM", "Dec 12 at 4:30 PM".
    static func label(for date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today at \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday at \(time)" }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(time)"
    }
}
