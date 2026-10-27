#!/bin/zsh
# Generates the Xcode project, builds AgentBoard, and opens it.
set -euo pipefail
cd "${0:A:h}/.."

xcodegen generate --quiet
xcodebuild -project AgentBoard.xcodeproj -scheme AgentBoard -configuration Debug \
  -derivedDataPath build -skipPackagePluginValidation -skipMacroValidation -quiet build
open build/Build/Products/Debug/AgentBoard.app
