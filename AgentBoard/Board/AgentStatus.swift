import AppKit

/// What a console is doing, as far as the app can tell. Claude consoles report it through hooks;
/// other CLIs are only known to be running or not.
enum AgentStatus: String {
    case starting, idle, working, needsYou, done, paused, running, exited

    var label: String {
        switch self {
        case .starting: "Starting"
        case .idle: "Idle"
        case .working: "Working"
        case .needsYou: "Needs you"
        case .done: "Done"
        case .paused: "Paused"
        case .running: "Running"
        case .exited: "Exited"
        }
    }

    var color: NSColor {
        switch self {
        case .starting, .idle: Theme.idle
        case .working: Theme.working
        case .needsYou: Theme.needsYou
        case .done, .running: Theme.done
        case .paused: Theme.paused
        case .exited: Theme.exited
        }
    }

    var bucket: StatusBucket {
        switch self {
        case .working: .working
        case .needsYou: .needsYou
        case .done: .done
        case .exited: .exited
        case .starting, .idle, .paused, .running: .idle
        }
    }
}

/// The groups the mission map filters by.
enum StatusBucket: String, CaseIterable, Identifiable {
    case working, needsYou, idle, done, exited

    var id: String { rawValue }

    var label: String {
        switch self {
        case .working: "Working"
        case .needsYou: "Needs you"
        case .idle: "Idle"
        case .done: "Done"
        case .exited: "Exited"
        }
    }

    var color: NSColor {
        switch self {
        case .working: Theme.working
        case .needsYou: Theme.needsYou
        case .idle: Theme.idle
        case .done: Theme.done
        case .exited: Theme.exited
        }
    }
}
