import AppKit

/// Launch arguments that drive a build into a known state for screenshots and checks. See AGENTS.md.
struct LaunchOptions {
    static let current = LaunchOptions(arguments: CommandLine.arguments)

    var startsPrompter = false
    var plays = false
    var hovers = false
    var cards = false
    var settingsTab: SettingsTab?
    var appearance: NSAppearance.Name?
    /// Shows the introduction as if for the first time.
    var showsIntroduction = false
    /// A clean first launch: empty preferences and an empty scripts folder that are thrown away afterwards.
    var firstRun = false
    /// Throwaway preferences and scripts like `firstRun`, without the introduction. For screenshots.
    var scratch = false
    var runsCaptureTest = false
    /// Steps of a reading to play through the session without a microphone. See `ReadingSimulation`.
    var simulation: String?

    init(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            let value = arguments[index + 1]
            return value.hasPrefix("--") ? nil : value
        }
        startsPrompter = arguments.contains("--start-prompter")
        plays = arguments.contains("--play")
        hovers = arguments.contains("--hover")
        cards = arguments.contains("--cards")
        if arguments.contains("--settings") { settingsTab = value(after: "--settings").flatMap(SettingsTab.init) ?? .general }
        switch value(after: "--appearance") {
        case "light": appearance = .aqua
        case "dark": appearance = .darkAqua
        default: appearance = nil
        }
        showsIntroduction = arguments.contains("--onboarding")
        firstRun = arguments.contains("--first-run")
        scratch = arguments.contains("--scratch")
        runsCaptureTest = arguments.contains("--capture-test")
        simulation = value(after: "--simulate")
    }
}
