import AppKit
import ApplicationServices

// Drives one process's own controls through Accessibility, addressed by PID (no global keystrokes), so a test
// instance can be driven while your own AgentBoard keeps running. The terminal running it needs Accessibility
// permission (System Settings > Privacy & Security > Accessibility).
// usage: axtool <pid> front | dump | quit        (front prints ok once that app is in front, else exits 1)
//        axtool <pid> set <description> <text> | confirm <description>
//        axtool <pid> press <title-or-description> [menu item] | menu <title> | menudump <button>
//        axtool <pid> scroll <x 0…1> <y 0…1> [text]   (the innermost scroll area showing text, default START)
let args = CommandLine.arguments
let pid = pid_t(args[1])!
let app = AXUIElementCreateApplication(pid)

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func text(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }

func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement, Int) -> Bool) -> AXUIElement? {
    guard depth < 16 else { return nil }
    for child in children(element) {
        if visit(child, depth) { return child }
        if let found = walk(child, depth: depth + 1, visit) { return found }
    }
    return nil
}

func find(role: [String], name: String, in root: AXUIElement = app) -> AXUIElement? {
    walk(root) { element, _ in
        role.contains(text(element, kAXRoleAttribute) ?? "") &&
            (text(element, kAXTitleAttribute) == name || text(element, kAXDescriptionAttribute) == name)
    }
}

/// macOS can ignore `activate()` while you work in another app (it did with a full-screen app in front), and then
/// the window stays where Accessibility can't see it. Opening the app's bundle goes through Launch Services, as
/// `open` does, which brought it forward then. With two AgentBoards from one bundle it may pick the other one, so
/// this asks the app itself whether it ended up in front.
func bringToFront() -> Bool {
    func waitUntilFront(seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while (attribute(app, kAXFrontmostAttribute) as? Bool) != true {
            guard Date() < deadline else { return false }
            usleep(100_000)
        }
        return true
    }
    let running = NSRunningApplication(processIdentifier: pid)
    running?.activate()
    if waitUntilFront(seconds: 1.5) { return true }
    guard let bundle = running?.bundleURL else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = [bundle.path]
    guard (try? open.run()) != nil else { return false }
    open.waitUntilExit()
    return waitUntilFront(seconds: 3)
}

switch args[2] {
case "menudump":
    guard let button = find(role: ["AXMenuButton"], name: args[3]) else { print("no button"); exit(1) }
    AXUIElementPerformAction(button, kAXPressAction as CFString)
    usleep(500_000)
    _ = walk(app) { element, depth in
        if text(element, kAXRoleAttribute) == "AXMenuItem", depth > 2 {
            print(String(repeating: "  ", count: depth) + [kAXTitleAttribute, kAXDescriptionAttribute, "AXMenuItemMarkChar"].compactMap { text(element, $0) }.joined(separator: " | "))
        }
        return false
    }
    // Close the menu again.
    if let item = find(role: ["AXMenu"], name: "") { AXUIElementPerformAction(item, kAXCancelAction as CFString) }
case "menu":
    // A main-menu item by title; works while the app is in the background.
    guard let item = find(role: ["AXMenuItem"], name: args[3]) else { print("no menu item \(args[3])"); exit(1) }
    print("menu: \(AXUIElementPerformAction(item, kAXPressAction as CFString).rawValue)")
case "scroll":
    let marker = args.count > 5 ? args[5] : "START"
    var areas: [(AXUIElement, Int)] = []
    _ = walk(app) { element, depth in
        if text(element, kAXRoleAttribute) == "AXScrollArea",
           walk(element, { inner, _ in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains { text(inner, $0) == marker } }) != nil {
            areas.append((element, depth))
        }
        return false
    }
    guard let area = areas.max(by: { $0.1 < $1.1 })?.0 else { print("no scroll area showing \(marker)"); exit(1) }
    for (bar, value) in [(kAXHorizontalScrollBarAttribute, args[3]), (kAXVerticalScrollBarAttribute, args[4])] {
        if let bar = attribute(area, bar) { AXUIElementSetAttributeValue(bar as! AXUIElement, kAXValueAttribute as CFString, NSNumber(value: Double(value)!)) }
    }
    print("scrolled")
case "quit":
    print(NSRunningApplication(processIdentifier: pid)?.terminate() ?? false)
case "front":
    // ok only once the app says it is frontmost; otherwise only you can bring it forward.
    guard bringToFront() else { print("not in front: macOS kept another app in front; click the test AgentBoard's window"); exit(1) }
    print("ok")
case "dump":
    _ = walk(app) { element, depth in
        let parts = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            .compactMap { text(element, $0) }.filter { !$0.isEmpty }
        if depth < 9 { print(String(repeating: "  ", count: depth) + parts.joined(separator: " | ")) }
        return false
    }
case "set":
    guard let field = find(role: ["AXTextField", "AXTextArea"], name: args[3]) else { print("no field \(args[3])"); exit(1) }
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let result = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, args[4] as CFString)
    print("set: \(result.rawValue)")
case "value":
    // The text of the first field or text area with this role, like AXTextArea: for fields that have no title.
    guard let field = walk(app, { element, _ in text(element, kAXRoleAttribute) == args[3] }) else { print("no \(args[3])"); exit(1) }
    print(text(field, kAXValueAttribute) ?? "")
case "confirm":
    guard let field = find(role: ["AXTextField"], name: args[3]) else { print("no field \(args[3])"); exit(1) }
    print("confirm: \(AXUIElementPerformAction(field, kAXConfirmAction as CFString).rawValue)")
case "press":
    guard let button = find(role: ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox"], name: args[3]) else {
        print("no button \(args[3])"); exit(1)
    }
    print("press: \(AXUIElementPerformAction(button, kAXPressAction as CFString).rawValue)")
    if args.count > 4 {
        // Pick an item from the menu the button opened.
        usleep(400_000)
        guard let item = find(role: ["AXMenuItem"], name: args[4]) else { print("no menu item \(args[4])"); exit(1) }
        print("item: \(AXUIElementPerformAction(item, kAXPressAction as CFString).rawValue)")
    }
default:
    print("unknown command")
}
