# hbak fork of AeroSpace

Upstream AeroSpace releases plus a few local fixes, on branch `hbak/patches`
(based on the upstream release tag it was last rebased onto).

| Fix | Files |
|---|---|
| No focus bounce on workspace switch: ignore a native-focus report for a window on a hidden workspace for 300 ms after AeroSpace focuses a window itself. Chromium/Electron apps (Helium, Notion, Linear, Spotify) post a focused-window notification when hidden, and macOS still reports them frontmost for a moment, so AeroSpace followed them back to the workspace just left. | `Sources/AppBundle/focusCache.swift`, `Sources/AppBundle/tree/MacApp.swift` |
| Granola's in-call Nub and notifications are popups, not windows. AeroSpace hid them with their workspace and Granola put them back, up to 20 times a second. | `Sources/AppBundle/model/AxUiElementWindowType.swift` |
| `route-new-window` command (was `route-new-app.sh` / `route-away-from-1-2.sh` via `exec-and-forget`): sends a new window to the first free workspace of its monitor inside `on-window-detected`, before the first layout. The scripts ran after AeroSpace had already tiled the window on the old workspace, so it flashed there and jumped. | `Sources/AppBundle/command/impl/RouteNewWindowCommand.swift`, `Sources/Common/cmdArgs/impl/RouteNewWindowCmdArgs.swift`, `docs/aerospace-route-new-window.adoc` |
| `windows-changed` subscribe event: the full window list (id, workspace, app) whenever it changes, so a status bar paints new windows from the event instead of polling `list-windows`. | `Sources/AppBundle/subscriptions.swift`, `Sources/AppBundle/model/ServerEvent.swift`, `Sources/Common/cmdArgs/impl/SubscribeCmdArgs.swift` |
| New windows detected in a light refresh of just their app on `kAXWindowCreated`, instead of waiting for the full refresh. Window matchers check app id, name and workspace before the AX title fetch. | `Sources/AppBundle/layout/refresh.swift`, `Sources/AppBundle/tree/MacApp.swift`, `Sources/AppBundle/tree/MacWindow.swift` |
| Closing the last window of a workspace focuses a neighbouring workspace (previous, else nearest non-empty), instead of upstream pulling focus back to the empty one. Workspace gaps close up in the same refresh, moving tiling trees whole. | `Sources/AppBundle/tree/MacWindow.swift`, `Sources/AppBundle/command/impl/WorkspaceSlots.swift` |

## Build and install

    ./hbak-build.sh --install     # app + CLI, replaces the Homebrew copy, restarts AeroSpace

Needs Xcode (its Swift builds both; `swiftly` with the `.swift-version`
toolchain is used if installed) and the self-signed
`aerospace-codesign-certificate` in the login keychain. Keep the same
certificate: macOS ties AeroSpace's Accessibility permission to it.

## New upstream release

    ./hbak-sync-upstream.sh       # rebase onto the newest v* tag, build, install, push

The Homebrew cask is uninstalled (and commented out of the dotfiles
Brewfile): reinstalling or upgrading it would replace this build.
