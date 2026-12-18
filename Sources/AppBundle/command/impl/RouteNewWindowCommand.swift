import Common

// hbak fork: formerly route-away-from-1-2.sh and route-new-app.sh, run with exec-and-forget from on-window-detected.
// A script runs after AeroSpace has already laid the new window out on the current workspace, so the window showed
// there (squeezing its neighbours) and then jumped. Run as a command, it moves the window inside the same session,
// before the first layout.
//
// - On workspace 1 or 2 (reserved for Ghostty and Helium): move to the first free slot on the monitor and focus it.
// - On 3-20, only when its app had no other window (it was just launched) and the workspace already has windows:
//   move to the first free slot on the monitor and focus it.
// - Otherwise leave it where it opened.

private let mainMonitorSlots = 3 ... 10
private let secondaryMonitorSlots = 11 ... 20

struct RouteNewWindowCommand: Command {
    let args: RouteNewWindowCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else { return .fail(io.err(noWindowIsFocused)) }
        guard let workspace = window.nodeWorkspace, let number = Int(workspace.name) else { return .succ }
        let slots = workspace.workspaceMonitorInfo.isMain ? mainMonitorSlots : secondaryMonitorSlots
        let destination: Workspace
        if number == 1 || number == 2 {
            destination = firstFreeSlot(slots) ?? Workspace.get(byName: String(slots.upperBound - 1))
        } else {
            guard number >= 3 else { return .succ }
            let pid = window.app.pid
            if MacWindow.allWindowsMap.values.contains(where: { $0 !== window && $0.app.pid == pid && $0.nodeWorkspace != nil }) {
                return .succ
            }
            if !workspace.allLeafWindowsRecursive.contains(where: { $0 !== window }) { return .succ }
            guard let free = firstFreeSlot(slots) else { return .succ }
            destination = free
        }
        let container: NonLeafTreeNodeObject = window.isFloating
            ? destination.floatingWindowsContainer
            : destination.rootTilingContainer
        window.bind(to: container, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        return .from(bool: window.focusWindow())
    }
}

@MainActor
private func firstFreeSlot(_ slots: ClosedRange<Int>) -> Workspace? {
    slots.lazy.map { Workspace.get(byName: String($0)) }.first { $0.isEffectivelyEmpty }
}
