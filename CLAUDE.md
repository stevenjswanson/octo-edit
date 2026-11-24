# Building the app

`/Applications/OctoEdit.app` is a symlink to the Release build below, so double-clicking a
project always opens whatever was built there last. Build the app you want the user to run
with exactly:

    cd App && xcodegen generate && xcodebuild -project OctoEdit.xcodeproj -scheme OctoEdit -configuration Release -derivedDataPath ../.build/xcode build

Use Release: Debug builds are ~25× slower at face scanning and still picking.

Every build is registered with Launch Services, and macOS may open projects with any registered
copy. A throwaway build somewhere else (a scratchpad, another `-derivedDataPath`, Xcode's own
DerivedData) must be unregistered (or deleted) when you are done with it:

    /System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -u <path>/OctoEdit.app

Never replace the symlink in /Applications with a copy.
