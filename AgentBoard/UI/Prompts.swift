import AppKit

/// Small AppKit alerts that ask for text or confirmation, shown as sheets on the board window.
enum Prompts {
    /// `completion` gets the trimmed text, or nil if cancelled.
    static func text(in window: NSWindow?, title: String, message: String = "", value: String,
                     multiline: Bool = false, confirm: String, completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        let read: () -> String
        if multiline {
            let (scroll, textView) = makeTextArea(value: value)
            alert.accessoryView = scroll
            alert.window.initialFirstResponder = textView
            read = { textView.string }
        } else {
            let field = NSTextField(string: value)
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            read = { field.stringValue }
        }
        run(alert, in: window) { confirmed in
            completion(confirmed ? read().trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        }
    }

    /// Asks for a team name and an optional role.
    static func team(in window: NSWindow?, title: String, confirm: String, name: String, role: String,
                     completion: @escaping ((name: String, role: String)?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "The role is added to the system prompt of each Claude console in the team when it starts."
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")

        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: 360, height: 176))
        let nameField = NSTextField(string: name)
        nameField.placeholderString = "Team name"
        nameField.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        let roleLabel = NSTextField(labelWithString: "Role (optional)")
        roleLabel.font = .systemFont(ofSize: 11)
        roleLabel.textColor = .secondaryLabelColor
        roleLabel.frame = NSRect(x: 0, y: 34, width: 360, height: 16)
        let (scroll, textView) = makeTextArea(value: role)
        scroll.frame = NSRect(x: 0, y: 54, width: 360, height: 120)
        for view in [nameField, roleLabel, scroll] { container.addSubview(view) }
        alert.accessoryView = container
        alert.window.initialFirstResponder = nameField

        run(alert, in: window) { confirmed in
            let newName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard confirmed, !newName.isEmpty else { return completion(nil) }
            completion((newName, textView.string.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }

    static func confirm(in window: NSWindow?, title: String, message: String, confirm: String,
                        completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        run(alert, in: window, completion: completion)
    }

    private static func run(_ alert: NSAlert, in window: NSWindow?, completion: @escaping (Bool) -> Void) {
        if let window {
            alert.beginSheetModal(for: window) { completion($0 == .alertFirstButtonReturn) }
        } else {
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    private static func makeTextArea(value: String) -> (NSScrollView, NSTextView) {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 120)
        scroll.borderType = .bezelBorder
        let textView = scroll.documentView as! NSTextView
        textView.string = value
        textView.font = .systemFont(ofSize: 12)
        textView.isRichText = false
        textView.allowsUndo = true
        return (scroll, textView)
    }
}
