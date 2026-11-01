import XCTest

/// Components found from a project's files, with commands to check them.
final class StackDetectionTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "ab-stacks-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func project(_ name: String, _ files: [String: String]) throws -> ProjectComponent? {
        for (file, text) in files {
            let path = "\(root)/\(name)/\(file)"
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if file.hasSuffix("/") {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            } else {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        return ComponentDetector.component(at: URL(fileURLWithPath: "\(root)/\(name)"), id: name, path: name)
    }

    private func assert(_ component: ProjectComponent?, kind: String, stack: String, checks: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(component?.kind, kind, file: file, line: line)
        XCTAssertEqual(component?.stack, stack, file: file, line: line)
        XCTAssertEqual(component?.checks.map(\.value), checks, file: file, line: line)
    }

    func testXcodeGenProjectsAreGeneratedBeforeTheirChecks() throws {
        let ios = try XCTUnwrap(try project("calc", ["project.yml": "name: Calculator\ntargets:\n  Calculator:\n    type: application\n    platform: iOS\n",
                                                     "CalculatorTests/": ""]))
        XCTAssertEqual(ios.kind, "mobile-ios")
        XCTAssertEqual(ios.stack, "iOS, XcodeGen")
        let test = try XCTUnwrap(ios.checks.first?.value)
        XCTAssertTrue(test.hasPrefix("xcodegen generate --quiet && xcodebuild -project 'Calculator.xcodeproj' -scheme 'Calculator'"), test)
        XCTAssertTrue(test.hasSuffix(" test"), "it has a test folder, so its tests run on a simulator")
        let mac = try XCTUnwrap(try project("tool", ["project.yml": "name: Tool\ntargets:\n  Tool:\n    platform: macOS\n"]))
        XCTAssertEqual(mac.kind, "desktop")
        XCTAssertTrue(mac.checks.allSatisfy { $0.value.hasPrefix("xcodegen generate --quiet && ") })
        XCTAssertNil(try project("notes", ["project.yml": "name: Notes\ncomponents: []\n"]), "a project.yml without targets isn't XcodeGen's")
    }

    func testBackends() throws {
        assert(try project("spring", ["pom.xml": "<artifactId>spring-boot-starter-web</artifactId>", "mvnw": ""]),
               kind: "backend", stack: "Java, Spring Boot, Maven", checks: ["./mvnw -q test", "./mvnw -q -DskipTests package"])
        assert(try project("ktor", ["build.gradle.kts": "plugins { kotlin(\"jvm\"); id(\"io.ktor.plugin\") }", "gradlew": ""]),
               kind: "backend", stack: "Kotlin, Ktor, Gradle", checks: ["./gradlew test", "./gradlew build -x test"])
        assert(try project("api", ["Api.csproj": "<Project Sdk=\"Microsoft.NET.Sdk.Web\">"]),
               kind: "backend", stack: ".NET, ASP.NET Core", checks: ["dotnet test", "dotnet build"])
        assert(try project("shop", ["Gemfile": "gem \"rails\"", "config/application.rb": "", "spec/": "", ".rubocop.yml": ""]),
               kind: "backend", stack: "Ruby, Rails", checks: ["bundle exec rspec", "bundle exec rubocop"])
        assert(try project("blog", ["composer.json": "{}", "artisan": ""]), kind: "backend", stack: "PHP, Laravel", checks: ["php artisan test"])
        assert(try project("chat", ["mix.exs": "{:phoenix, \"~> 1.7\"}"]), kind: "backend", stack: "Elixir, Phoenix",
               checks: ["mix test", "mix format --check-formatted"])
        assert(try project("site", ["manage.py": "", "requirements.txt": "Django\nruff"]), kind: "backend", stack: "Python, Django",
               checks: ["python manage.py test", "ruff check ."])
        assert(try project("fast", ["pyproject.toml": "dependencies = [\"fastapi\"]"]), kind: "backend", stack: "Python, FastAPI", checks: ["pytest"])
        assert(try project("edge", ["deno.json": "{}"]), kind: "backend", stack: "Deno", checks: ["deno test", "deno lint"])
        assert(try project("engine", ["CMakeLists.txt": ""]), kind: "backend", stack: "C/C++, CMake",
               checks: ["cmake -S . -B build && cmake --build build", "ctest --test-dir build --output-on-failure"])
    }

    func testAppsAndGames() throws {
        assert(try project("kmp", ["build.gradle.kts": "plugins { kotlin(\"multiplatform\"); id(\"org.jetbrains.compose\") }", "gradlew": ""]),
               kind: "kmp", stack: "Kotlin Multiplatform, Compose Multiplatform", checks: ["./gradlew allTests"])
        assert(try project("desk", ["package.json": #"{"dependencies": {"electron": "1", "react": "18"}, "scripts": {"test": "x"}}"#]),
               kind: "desktop", stack: "Electron, React", checks: ["npm test"])
        assert(try project("tauri", ["package.json": #"{"dependencies": {"svelte": "4"}}"#, "src-tauri/tauri.conf.json": "{}"]),
               kind: "desktop", stack: "Tauri, Svelte", checks: ["cargo test --manifest-path src-tauri/Cargo.toml"])
        assert(try project("expo", ["package.json": #"{"dependencies": {"expo": "50", "react-native": "0.73", "react": "18"}}"#]),
               kind: "react-native", stack: "React, Expo, React Native", checks: [])
        assert(try project("mac", ["Notes.xcodeproj/project.pbxproj": "SDKROOT = macosx;", "NotesTests/": ""]),
               kind: "desktop", stack: "macOS", checks: ["xcodebuild -project 'Notes.xcodeproj' -scheme 'Notes' -quiet -destination 'platform=macOS' test"])
        XCTAssertEqual(try project("phone", ["Shop.xcodeproj/project.pbxproj": "SDKROOT = iphoneos;"])?.kind, "mobile-ios")
        assert(try project("game", ["ProjectSettings/ProjectVersion.txt": "m_EditorVersion: 2022.3.10f1\n"]),
               kind: "game-client", stack: "Unity 2022.3.10f1", checks: [])
        assert(try project("godot", ["project.godot": ""]), kind: "game-client", stack: "Godot", checks: [])
    }

    func testInfrastructure() throws {
        assert(try project("infra", ["main.tf": ""]), kind: "devops", stack: "Terraform",
               checks: ["terraform init -backend=false -input=false >/dev/null && terraform validate", "terraform fmt -check"])
        assert(try project("chart", ["Chart.yaml": ""]), kind: "devops", stack: "Helm", checks: ["helm lint ."])
        assert(try project("compose", ["compose.yaml": ""]), kind: "devops", stack: "Docker Compose", checks: ["docker compose config -q"])
    }

    func testProjectsOfSeveralParts() throws {
        _ = try project("product", ["package.json": #"{"dependencies": {"@tauri-apps/api": "2"}}"#, "src-tauri/Cargo.toml": "",
                                    "deploy/main.tf": "", "api/go.mod": ""])
        let found = ComponentDetector.detect(in: URL(fileURLWithPath: root + "/product"))
        XCTAssertEqual(found.map { "\($0.id):\($0.kind)" }, ["app:desktop", "api:backend", "deploy:devops"],
                       "the Tauri app's src-tauri belongs to it, not a component of its own")
        _ = try project("ops", ["docker-compose.yml": ""])
        XCTAssertEqual(ComponentDetector.detect(in: URL(fileURLWithPath: root + "/ops")).first?.id, "infra")
    }

    func testFrontendDesignGoesToUserInterfaces() {
        var config = ProjectConfig(name: "Shop")
        config.components = [ProjectComponent(id: "web", kind: "web", path: "web"), ProjectComponent(id: "api", kind: "backend", path: "api")]
        OfficialPlugins.add(NamedValue(name: "frontend-design", value: "~/fd"), to: &config)
        XCTAssertEqual(config.packs, [NamedValue(name: "frontend-design", value: "~/fd")])
        XCTAssertEqual(config.components.map(\.packs), [["frontend-design"], []])
        var backendOnly = ProjectConfig(name: "API")
        backendOnly.components = [ProjectComponent(id: "api", kind: "backend", path: ".")]
        OfficialPlugins.add(NamedValue(name: "frontend-design", value: "~/fd"), to: &backendOnly)
        XCTAssertTrue(backendOnly.packs.isEmpty, "no interface, no design pack")
    }
}
