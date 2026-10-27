import AppKit
import ApplicationServices

// Drives one process's own controls through Accessibility, addressed by PID (no global keystrokes), so a test
// instance can be driven while your own AgentBoard keeps running. The terminal running it needs Accessibility
// permission (System Settings > Privacy & Security > Accessibility).
// usage: axtool <pid> front | dump | quit
//        axtool <pid> set <description> <text> | confirm <description>
//        axtool <pid> press <title-or-description> [menu item] | menu <title> | menudump <button>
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
case "quit":
    print(NSRunningApplication(processIdentifier: pid)?.terminate() ?? false)
case "front":
    NSRunningApplication(processIdentifier: pid)?.activate()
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
