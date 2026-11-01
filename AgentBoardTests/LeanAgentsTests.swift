import XCTest

/// Workflow agents that start without the account's plugins and MCP servers.
final class LeanAgentsTests: XCTestCase {
    let enabled: [String: Any] = ["atlassian@claude-plugins-official": true, "figma@claude-plugins-official": true,
                                  "design@knowledge-work-plugins": true, "old@somewhere": false, "swift-lsp@claude-plugins-official": true]

    func testPluginsAreSwitchedOffExceptTheOnesKept() {
        XCTAssertEqual(LeanAgents.disabledPlugins(enabled: enabled, keep: []),
                       ["atlassian@claude-plugins-official": false, "figma@claude-plugins-official": false, "design@knowledge-work-plugins": false],
                       "language servers stay on")
        XCTAssertEqual(LeanAgents.disabledPlugins(enabled: enabled, keep: ["figma", "design@knowledge-work-plugins"]),
                       ["atlassian@claude-plugins-official": false], "kept by plugin name or full name")
        XCTAssertEqual(LeanAgents.disabledPlugins(enabled: enabled, keep: ["all"]), [:])
        XCTAssertEqual(LeanAgents.disabledPlugins(enabled: [:], keep: []), [:], "an account without plugins needs nothing")
    }

    func testOnlyKeptServersArePassedOn() throws {
        let account: [String: Any] = ["codebase-memory": ["command": "cbm"], "notes": ["command": "notes"]]
        let project: [String: Any] = ["notes": ["command": "project-notes"], "db": ["url": "postgres://"]]
        XCTAssertEqual(LeanAgents.mcpServers(account: account, project: project, keep: [])?.count, 0, "none: --strict-mcp-config alone")
        let kept = try XCTUnwrap(LeanAgents.mcpServers(account: account, project: project, keep: ["notes", "db"]))
        XCTAssertEqual(Set(kept.keys), ["notes", "db"])
        XCTAssertEqual((kept["notes"] as? [String: String])?["command"], "project-notes", "the project's own wins")
        XCTAssertNil(LeanAgents.mcpServers(account: account, project: project, keep: ["all"]), "all: no strict MCP config")
    }

    func testAccountFiles() {
        XCTAssertEqual(LeanAgents.accountConfigFile(configFolder: "/Users/me/.claude", home: "/Users/me"), "/Users/me/.claude.json")
        XCTAssertEqual(LeanAgents.accountConfigFile(configFolder: "/Users/me/.claude-accountP", home: "/Users/me"), "/Users/me/.claude-accountP/.claude.json")
        XCTAssertEqual(LeanAgents.enabledPlugins(inSettings: Data(#"{"enabledPlugins": {"a@b": true}}"#.utf8)) as? [String: Bool], ["a@b": true])
        XCTAssertTrue(LeanAgents.enabledPlugins(inSettings: Data("not json".utf8)).isEmpty)
    }

    func testProjectsKeepTheirChoice() throws {
        var config = ProjectConfig(name: "Shop")
        config.agentPlugins = ["figma"]
        config.agentMCP = ["all"]
        let text = ProjectCodec.encode(config)
        XCTAssertTrue(text.contains("agent-plugins: [figma]"))
        let decoded = try ProjectCodec.decode(text)
        XCTAssertEqual(decoded.agentPlugins, ["figma"])
        XCTAssertEqual(decoded.agentMCP, ["all"])
        XCTAssertEqual(try ProjectCodec.decode("name: Old").agentPlugins, [], "projects from before keep nothing: agents start lean")
    }
}
