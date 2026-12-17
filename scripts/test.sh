#!/bin/zsh
# Runs the tests with only Apple's Command Line Tools (no Xcode needed). Extra arguments go to `swift test`, e.g. --filter ShellTests
cd "${0:A:h}/.." || exit 1
FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
LIB=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
# The Foundation add-on for Swift Testing has no Swift module in the Command Line Tools, so it is switched off.
exec swift test --disable-automatic-resolution -Xswiftc -F$FW -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xlinker -F$FW -Xlinker -rpath -Xlinker $FW -Xlinker -rpath -Xlinker $LIB "$@"
