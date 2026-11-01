import SwiftUI

@main
struct AgentBoardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("AgentBoard", id: "board") {
            ContentView()
        }
        .defaultSize(width: 1440, height: 900)
        .commands { BoardCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminationSource: DispatchSourceSignal?
    /// Set when a SIGTERM asked AgentBoard to quit: nobody is there to answer the confirmation.
    private var quittingOnSignal = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // AppKit exceptions that reach the top would otherwise leave nothing behind to diagnose.
        NSSetUncaughtExceptionHandler { exception in
            Log.error("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "no reason")\n"
                      + exception.callStackSymbols.prefix(40).joined(separator: "\n"))
            Log.flush()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // A SIGTERM (kill, killall) would otherwise end AgentBoard on the spot and leave its consoles' Claude
        // processes running unseen: quit properly instead, stopping them.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            Log.info("Asked to quit (SIGTERM)")
            self?.quittingOnSignal = true
            NSApp.terminate(nil)
            // An open sheet can hold up a normal quit; then the consoles are stopped and AgentBoard leaves anyway.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                Log.info("Quitting despite an open sheet or alert (SIGTERM)")
                BoardController.shared.shutdown()
                Log.flush()
                exit(0)
            }
        }
        source.resume()
        terminationSource = source
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = BoardController.shared.runningCount
        guard running > 0, !quittingOnSignal else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit AgentBoard?"
        alert.informativeText = "\(running) console\(running == 1 ? " is" : "s are") running. They will be stopped, and their Claude sessions resume the next time you open AgentBoard."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        BoardController.shared.shutdown()
    }
}

struct BoardCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Console") { BoardController.shared.newConsole() }
                .keyboardShortcut("t")
            Button("Spawn 4 Consoles") { BoardController.shared.spawn(4) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Menu("Spawn Preset") {
                ForEach(BoardController.presets) { preset in
                    Button(preset.title) { BoardController.shared.spawnPreset(preset) }
                }
            }
            Divider()
            Button("Choose Project Folder…") { BoardController.shared.chooseProject() }
                .keyboardShortcut("o")
        }
        CommandMenu("Agents") {
            Button("Message Agents…") { BoardController.shared.focusCommandBar() }
                .keyboardShortcut("k")
            Button("Group Selected into Team…") { BoardController.shared.groupSelection() }
                .keyboardShortcut("g")
            Divider()
            Button("Pause All") { BoardController.shared.pauseAll() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Resume All") { BoardController.shared.resumeAll() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
            Button("Mission Map") { BoardController.shared.showMap.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Close Selected Consoles…") { BoardController.shared.closeSelected() }
            Button("Close Exited Consoles") { BoardController.shared.closeExited() }
            Button("Close Idle and Done Consoles…") { BoardController.shared.closeFinished() }
            Button("Ungroup All Teams") { BoardController.shared.ungroupAll() }
            Button("Clear Board…") { BoardController.shared.clearBoard() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            ForEach(Array(AppMode.allCases.enumerated()), id: \.element) { index, mode in
                Button(mode.title) { BoardController.shared.mode = mode }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
            Divider()
            Button("Zoom In") { BoardController.shared.zoomIn() }
                .keyboardShortcut("=")
            Button("Zoom Out") { BoardController.shared.zoomOut() }
                .keyboardShortcut("-")
            Button("Actual Size") { BoardController.shared.zoomToActualSize() }
                .keyboardShortcut("0")
            Button("Zoom to Fit") { BoardController.shared.zoomToFitAll() }
                .keyboardShortcut("9")
            Divider()
            Button("Tidy Up") { BoardController.shared.tidy() }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("Show Log") {
                guard let url = Log.fileURL else { return }
                Log.flush()
                if !FileManager.default.fileExists(atPath: url.path) { Log.info("Log opened"); Log.flush() }
                NSWorkspace.shared.open(url)
            }
            Button("Reveal Log in Finder") {
                guard let url = Log.fileURL else { return }
                Log.flush()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
}
