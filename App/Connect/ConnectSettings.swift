import ConnectKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings, Connect: AI tools on this Mac, and a phone on the local network.
struct ConnectSettings: View {
    let model: AppModel

    var body: some View {
        Form {
            if let mcp = model.mcp { AIToolsSection(mcp: mcp) }
            if let remote = model.remote { PhoneRemoteSection(remote: remote) }
        }
        .settingsPane()
    }
}

// MARK: AI tools

private struct AIToolsSection: View {
    @Bindable var mcp: MCPService
    @State private var kind = ToolKind.url

    var body: some View {
        Section {
            Toggle(isOn: $mcp.isOn) {
                Text("Connect AI tools")
                Text("Lets AI tools on this Mac, such as Claude Code or Claude Desktop, read and change your scripts and open them in the prompter. They cannot reach anything else on your Mac, and nothing leaves your Mac unless the AI tool sends it.")
            }
            LabeledContent("Status", value: status)
            if let notice = mcp.portNotice {
                InlineNote(notice) {
                    Button("OK") { mcp.portNotice = nil }
                }
            }
        }

        if mcp.isOn, let url = mcp.url {
            Section {
                Picker("Set up a tool that", selection: $kind) {
                    Text("Takes a URL").tag(ToolKind.url)
                    Text("Launches a command").tag(ToolKind.command)
                }
                .pickerStyle(.segmented)
                switch kind {
                case .url:
                    CopyRow(label: "URL", shown: url, copied: url)
                    CopyRow(label: "Header", shown: "Authorization: Bearer \(Self.masked(mcp.token))", copied: "Authorization: Bearer \(mcp.token)")
                    ConfigBlock(
                        caption: "For example, in Claude Code run:",
                        shown: "claude mcp add --transport http eyeline \(url) --header \"Authorization: Bearer \(Self.masked(mcp.token))\"",
                        copied: "claude mcp add --transport http eyeline \(url) --header \"Authorization: Bearer \(mcp.token)\"",
                        button: "Copy Command"
                    )
                case .command:
                    ConfigBlock(caption: "For example, add this to Claude Desktop's claude_desktop_config.json. Eyeline opens by itself when a tool needs it.", shown: Self.commandConfig, copied: Self.commandConfig, button: "Copy")
                }
                LabeledContent {
                    Button("New Token") { mcp.newToken() }
                } label: {
                    Text("Token")
                    Text("A new token stops tools set up with a URL until you give them the new one. Tools that launch a command pick it up by themselves.")
                }
            }
        }
    }

    enum ToolKind { case url, command }

    private var status: String {
        switch mcp.state {
        case .off: "Off"
        case .starting: "Starting…"
        case .listening(let port): "Listening on this Mac only, port \(port)"
        case .failed(let reason): "Not listening. \(reason)"
        }
    }

    /// The token as Settings shows it: enough to tell two apart, not enough to use. Copy gives the whole token.
    static func masked(_ token: String) -> String {
        token.count > 6 ? String(repeating: "•", count: 8) + token.suffix(4) : token
    }

    static var commandConfig: String {
        let path = Bundle.main.executablePath ?? "/Applications/Eyeline.app/Contents/MacOS/Eyeline"
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {
          "mcpServers": {
            "eyeline": {
              "command": "\(escaped)",
              "args": ["--mcp-stdio"]
            }
          }
        }
        """
    }
}

// MARK: Phone remote

private struct PhoneRemoteSection: View {
    @Bindable var remote: RemoteService

    var body: some View {
        Section {
            Toggle(isOn: $remote.isOn) {
                Text("Phone Remote")
                Text("Play, pause and move between sections from your phone's browser. Your phone and this Mac need to be on the same Wi-Fi network.")
            }
            if !remote.isOn {
                Text("When you turn this on, macOS may ask to let Eyeline find devices on your local network. Allow it, or your phone cannot connect.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let reason) = remote.state {
                InlineNote("Phone Remote could not start. \(reason)")
            }
            if remote.isOn {
                if remote.pairing.isPaired {
                    paired
                } else if let url = remote.pairingURL {
                    pairingCode(url)
                } else if remote.address == nil, case .listening = remote.state {
                    InlineNote("This Mac is not on a network. Connect to Wi-Fi to use Phone Remote.")
                }
            }
        }
    }

    private func pairingCode(_ url: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            QRCode(text: url)
                .accessibilityLabel("QR code for Phone Remote")
            VStack(alignment: .leading, spacing: 8) {
                Text("Scan this code with your phone's camera.")
                Text("It works once: the first phone that opens it is connected, and the code stops working.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(url)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                CopyButton(title: "Copy Link", text: url)
            }
        }
        .padding(.vertical, 4)
    }

    private var paired: some View {
        LabeledContent {
            Button("Disconnect") { remote.disconnect() }
        } label: {
            Text(remote.connectedPhones.isEmpty ? "A phone is paired" : "Phone connected")
            Text(remote.connectedPhones.isEmpty
                ? "It reconnects when you open the remote page on it again. Disconnect forgets it and shows a new code."
                : "Connected from \(remote.connectedPhones.joined(separator: ", ")). Disconnect forgets it and shows a new code.")
        }
    }
}

// MARK: Pieces

/// A label, a value in a fixed-width face, and a button that copies it.
private struct CopyRow: View {
    let label: String
    let shown: String
    let copied: String

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 10) {
                Text(shown)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                CopyButton(title: "Copy", text: copied, accessibilityName: label)
            }
        }
    }
}

/// A configuration to paste somewhere else, shown as it will be pasted.
private struct ConfigBlock: View {
    let caption: String?
    let shown: String
    let copied: String
    let button: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let caption { Text(caption) }
            Text(shown)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityLabel(caption ?? "Configuration")
            HStack {
                Spacer()
                CopyButton(title: button, text: copied, accessibilityName: caption)
            }
        }
    }
}

/// Copies text and says so for a moment.
private struct CopyButton: View {
    let title: String
    let text: String
    var accessibilityName: String?
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
        .accessibilityLabel(accessibilityName.map { "\(title), \($0)" } ?? title)
    }
}

/// A QR code drawn with square modules, black on white with a quiet zone, as phone cameras read best. The image is
/// made at the size it is shown, two pixels a point, so every module has sharp edges.
struct QRCode: View {
    let text: String
    var side: CGFloat = 148

    var body: some View {
        if let image = Self.image(text, side: side) {
            Image(decorative: image, scale: 2)
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    static func image(_ text: String, side: CGFloat) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(floor(side * 2 / output.extent.width), 1)
        let scaled = output.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}
