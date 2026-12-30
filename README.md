# Kill Process for Tinycast

Lists the running processes by CPU or memory use, and ends or restarts them.

This is a native Swift extension for [Tinycast](https://github.com/abue-ammar/tinycast), an
open source launcher for macOS. It brings over Raycast's
[Kill Process](https://github.com/raycast/extensions/tree/main/extensions/kill-process) and runs
without Raycast and Node.js.

See also [Safari for Tinycast](https://github.com/tlhc/tinycast-safari).

> [!IMPORTANT]
> Release builds of Tinycast can't run native extensions yet. Until they can, this needs
> **Tinycast Dev**, a debug build that you make yourself. It has its own settings, so it can stay
> next to the normal app.

## Actions

| Action | Shortcut | |
| --- | --- | --- |
| Kill | Return | Asks the process to quit, and says so when it doesn't. |
| Force Kill | ⌘F | Ends the process at once. |
| Restart | ⌥⌘R | Only for apps. |
| Force Restart | ⌥⇧⌘R | Only for apps. |
| Kill All, Force Kill All | | For processes that share a name. |
| Copy Path | ⇧⌘C | |
| Turn App Grouping On or Off | ⌘G | A group adds up the use of an app and its helpers. |
| Reload | ⌘R | |

Sort by CPU or memory with the menu next to the search field. The extension's settings have the refresh interval,
what happens to the list after a kill, and whether to show or search process IDs and paths.

## Limits

Tinycast ends the processes on behalf of its extensions, and it has rules of its own:

- It asks before every kill and restart. An extension can't turn that off.
- It never touches the processes of other users, nor system programs: anything in `/System` (Finder and
  Safari are there too), `/bin`, `/sbin`, `/usr/bin`, `/usr/sbin` or `/usr/libexec`.

## Install

You need an Apple silicon Mac with macOS 26 or later, and Xcode 27 to build Tinycast Dev.

1. Build and open Tinycast Dev. The commit is the one that this extension was tested with.

   ```sh
   git clone https://github.com/abue-ammar/tinycast.git && cd tinycast
   git checkout 84261ea0b660adc2a86dbae05b8154d365d87963
   xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Debug \
     -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
   open "build/DerivedData/Build/Products/Debug/Tinycast Dev.app"
   ```

   With this ad hoc signature macOS forgets the app's permissions after each build. Tinycast's
   [signing guide](https://github.com/abue-ammar/tinycast/blob/main/docs/signing.md) has a way around that.

2. In its **Settings › Manage Extensions**, turn on **Enable Extensions**. Then select **Developer Mode** in the
   sidebar and turn on **Run bundles from the developer folder**.

3. Put the extension into that folder:

   ```sh
   folder="$HOME/Library/Application Support/com.abueammar.tinycast.dev/DeveloperExtensions"
   curl -fLO https://github.com/tlhc/tinycast-kill-process/releases/latest/download/kill-process.tcext.zip
   mkdir -p "$folder" && ditto -xk kill-process.tcext.zip "$folder"
   ```

   The release isn't notarized. If you download it with a browser instead, macOS blocks it until you run
   `xattr -dr com.apple.quarantine "$folder/kill-process.tcext"`.

## Build

This takes the place of step 3:

```sh
git clone https://github.com/tlhc/tinycast-kill-process.git && cd tinycast-kill-process
swift test
./scripts/pack.sh
folder="$HOME/Library/Application Support/com.abueammar.tinycast.dev/DeveloperExtensions"
mkdir -p "$folder" && ditto -xk build/kill-process.tcext.zip "$folder"
```

`Sources/KillProcess/Protocol` holds the message types of Tinycast, because its extension SDK isn't public yet. To
update them, change `TINYCAST_COMMIT` and run `./scripts/sync-protocol.sh <Tinycast checkout>`.

## License

AGPL-3.0-or-later, the license of the files copied from Tinycast. See [NOTICE.md](NOTICE.md) for the work this
builds on. This project has no connection to Raycast or to the makers of Tinycast.
