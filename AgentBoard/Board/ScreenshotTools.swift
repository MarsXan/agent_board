import Foundation

/// Commands that let agents look at what they build: a web page in headless Chrome, an iOS app on a simulator, an
/// Android emulator's screen. Installed into AgentBoard's `bin` folder at launch and put on Claude consoles' PATH.
/// Claude reads the PNGs they save, so reviewers can judge the running app rather than only its code.
enum ScreenshotTools {
    static var folder: String { BoardStore.supportDirectory.appendingPathComponent("bin").path }

    static func install() {
        let files = FileManager.default
        Log.attempt("Couldn't install the screenshot tools") {
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for (name, script) in scripts {
                let path = folder + "/" + name
                try script.write(toFile: path, atomically: true, encoding: .utf8)
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            }
        }
    }

    private static let scripts: [(String, String)] = [("ab-screenshot-web", web), ("ab-screenshot-ios", ios), ("ab-screenshot-android", android)]

    private static let web = #"""
    #!/bin/sh
    # Written by AgentBoard. A screenshot of a web page, in a headless browser with a fresh profile:
    #   ab-screenshot-web <url> [file.png] [width] [height]
    # Start the app's dev server first (in the background), and stop it afterwards.
    url="$1"; out="${2:-screenshot.png}"; width="${3:-1280}"; height="${4:-800}"
    [ -n "$url" ] || { echo "usage: ab-screenshot-web <url> [file.png] [width] [height]" >&2; exit 2; }
    mkdir -p "$(dirname "$out")"
    for browser in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
                   "/Applications/Chromium.app/Contents/MacOS/Chromium" \
                   "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser" \
                   "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"; do
      [ -x "$browser" ] || continue
      profile=$(mktemp -d)
      "$browser" --headless=new --disable-gpu --hide-scrollbars --no-first-run --no-default-browser-check \
        --user-data-dir="$profile" --window-size="$width,$height" --virtual-time-budget=8000 \
        --screenshot="$out" "$url" >/dev/null 2>&1
      rm -rf "$profile"
      if [ -s "$out" ]; then echo "Saved $out: $url at ${width}x${height}"; exit 0; fi
      echo "The browser couldn't capture $url; is the server running?" >&2; exit 1
    done
    if command -v npx >/dev/null 2>&1; then
      npx --yes playwright screenshot --viewport-size="$width,$height" --wait-for-timeout=2000 "$url" "$out" >/dev/null 2>&1 \
        && [ -s "$out" ] && { echo "Saved $out: $url at ${width}x${height}"; exit 0; }
    fi
    echo "No headless browser: install Google Chrome, or run: npx playwright install chromium" >&2
    exit 1
    """#

    private static let ios = #"""
    #!/bin/zsh
    # Written by AgentBoard. Builds an iOS app for the simulator, runs it, and saves a screenshot:
    #   ab-screenshot-ios [file.png] [-scheme Name] [-project X.xcodeproj | -workspace X.xcworkspace] [-url myapp://path] [-dark]
    #   ab-screenshot-ios -done
    # Run it in the app's folder. -url opens a deep link after launch; -dark switches the simulator to dark mode.
    # The simulator stays booted, so more screenshots are quick; -done shuts it down, but only if this tool started it.
    out="screenshot.png"; scheme=""; container=""; link=""; appearance="light"; done_=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -scheme) scheme="$2"; shift 2 ;;
        -project|-workspace) container="$1 $2"; shift 2 ;;
        -url) link="$2"; shift 2 ;;
        -dark) appearance="dark"; shift ;;
        -done) done_=1; shift ;;
        *) out="$1"; shift ;;
      esac
    done
    marks="${TMPDIR:-/tmp}/ab-screenshot-ios-booted"
    if [ -n "$done_" ]; then
      for mark in "$marks"-*(N); do xcrun simctl shutdown "${mark##*-booted-}" 2>/dev/null; rm -f "$mark"; done
      echo "Done; simulators you started yourself are left running"
      exit 0
    fi
    if [ -z "$container" ]; then
      ws=(*.xcworkspace(N)); pj=(*.xcodeproj(N))
      if [ -n "${ws[1]}" ]; then container="-workspace ${ws[1]}"; elif [ -n "${pj[1]}" ]; then container="-project ${pj[1]}"
      else echo "No Xcode project or workspace in $PWD" >&2; exit 2; fi
    fi
    name="${${container#* }%.*}"
    [ -n "$scheme" ] || scheme="$name"
    # A typical iPhone (a Pro, else any but the SE) on the newest installed iOS, by ID: a name like "iPhone 15 Pro" may
    # exist only on an older iOS.
    device=$(xcrun simctl list devices available | awk '
      /^-- iOS /{ios=1; pro=""; other=""; any=""; next} /^-- /{ios=0}
      ios && /iPhone/ && match($0, /\([0-9A-F-]{36}\)/) {
        id=substr($0, RSTART+1, 36); if (any=="") any=id
        if ($0 ~ /iPhone [0-9]+ Pro \(/ && pro=="") pro=id
        if ($0 !~ /SE/ && other=="") other=id
      }
      END{print (pro!="" ? pro : (other!="" ? other : any))}')
    [ -n "$device" ] || { echo "No iPhone simulator is installed (Xcode > Settings > Components)" >&2; exit 1; }
    derived="${TMPDIR:-/tmp}/ab-screenshot-ios-$(printf '%s' "$PWD" | shasum | cut -c1-12)"
    echo "Building $scheme for the simulator..."
    xcodebuild ${=container} -scheme "$scheme" -destination "id=$device" -derivedDataPath "$derived" -quiet build >"$derived.log" 2>&1 \
      || { tail -20 "$derived.log" >&2; echo "The build failed (log: $derived.log)" >&2; exit 1; }
    app=$(find "$derived/Build/Products" -maxdepth 2 -name '*.app' -path '*iphonesimulator*' | head -1)
    [ -n "$app" ] || { echo "The build made no app" >&2; exit 1; }
    bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
    # Remember booting it, so -done shuts down only what this tool started.
    xcrun simctl boot "$device" 2>/dev/null && touch "$marks-$device"
    xcrun simctl bootstatus "$device" -b >/dev/null 2>&1
    xcrun simctl ui "$device" appearance "$appearance" 2>/dev/null
    # The same status bar in every screenshot.
    xcrun simctl status_bar "$device" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null
    xcrun simctl install "$device" "$app" || { echo "Couldn't install $app" >&2; exit 1; }
    xcrun simctl terminate "$device" "$bundle" 2>/dev/null
    xcrun simctl launch "$device" "$bundle" >/dev/null || { echo "Couldn't launch $bundle" >&2; exit 1; }
    [ -n "$link" ] && { sleep 2; xcrun simctl openurl "$device" "$link"; }
    sleep "${AB_SCREENSHOT_WAIT:-4}"
    mkdir -p "$(dirname "$out")"
    xcrun simctl io "$device" screenshot "$out" >/dev/null 2>&1 \
      && echo "Saved $out: $scheme on $(xcrun simctl list devices | grep "$device" | sed 's/ (.*//; s/^ *//')" \
      || { echo "The screenshot failed" >&2; exit 1; }
    """#

    private static let android = #"""
    #!/bin/sh
    # Written by AgentBoard. A screenshot of the running Android emulator or device:
    #   ab-screenshot-android [file.png] [package/.Activity]
    # Install the app first (./gradlew installDebug, or flutter run); the second argument launches it.
    out="${1:-screenshot.png}"
    command -v adb >/dev/null 2>&1 || { echo "adb isn't installed: it comes with Android Studio's platform-tools" >&2; exit 1; }
    adb get-state >/dev/null 2>&1 || { echo "No emulator or device is running: start one with: emulator -avd <name>" >&2; exit 1; }
    if [ -n "$2" ]; then adb shell am start -n "$2" >/dev/null && sleep "${AB_SCREENSHOT_WAIT:-4}"; fi
    mkdir -p "$(dirname "$out")"
    adb exec-out screencap -p > "$out" && [ -s "$out" ] && echo "Saved $out" || { echo "The screenshot failed" >&2; exit 1; }
    """#
}
