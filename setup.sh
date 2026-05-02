#!/usr/bin/env bash
# Quick setup script for MeetNote
# Generates Xcode project via XcodeGen and opens it

set -e

cd "$(dirname "$0")"

echo "🎯 MeetNote Setup"
echo "================="
echo ""

# Check for XcodeGen
if ! command -v xcodegen &> /dev/null; then
    echo "❌ xcodegen not found."
    echo ""
    echo "Install with Homebrew:"
    echo "  brew install xcodegen"
    echo ""
    exit 1
fi

echo "✅ XcodeGen found"
echo ""
echo "🔨 Generating Xcode project..."
xcodegen generate

echo ""
echo "✅ Project generated: MeetNote.xcodeproj"
echo ""
echo "📖 Next steps:"
echo "  1. Open the project:    open MeetNote.xcodeproj"
echo "  2. Select your team in Signing & Capabilities"
echo "  3. Build & Run (⌘R)"
echo "  4. Grant permissions when prompted:"
echo "     - Screen Recording (for system audio)"
echo "     - Microphone"
echo "     - Automation (for browser detection)"
echo "  5. Open Settings from the menu bar icon"
echo "     - Add OpenAI API key"
echo "     - Add Anthropic API key"
echo "     - Select your Obsidian vault"
echo ""

read -p "Open Xcode now? (y/n) " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    open MeetNote.xcodeproj
fi
