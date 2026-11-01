#!/bin/zsh
# Generates the Xcode project, builds AgentBoard, and opens it.
set -euo pipefail
cd "${0:A:h}/.."

xcodegen generate --quiet
xcodebuild -project AgentBoard.xcodeproj -scheme AgentBoard -configuration Debug \
  -derivedDataPath build -destination "platform=macOS,arch=$(uname -m)" \
  -skipPackagePluginValidation -skipMacroValidation -quiet build
app=build/Build/Products/Debug/AgentBoard.app
# Signed with your Apple Development (or Developer ID) certificate when you have one, macOS knows every build as the
# same app and keeps what you allowed it, like reading your Desktop folder. With the ad-hoc signature each build is a
# new app: macOS asks again, and the launch waits for your answer.
identity=$(security find-identity -v -p codesigning 2>/dev/null | awk '/"(Apple Development|Developer ID Application): /{print $2; exit}') || identity=""
if [[ -n $identity ]]; then
  codesign --force --deep --sign "$identity" "$app" >/dev/null 2>&1 \
    || echo "Couldn't sign AgentBoard with your certificate; macOS may ask for its permissions again" >&2
fi
open "$app"
