import Common

// hbak fork: per-monitor workspace numbers, formerly ws.sh + compact.sh. Running them here makes a switch one
// session in this process instead of bash -> CLI -> socket -> second session.
//
// The main monitor uses workspaces 1-10 (1 and 2 are reserved, 3-10 are kept gap-free), other monitors 11-20.

private let mainMonitorSlots = 3 ... 10
private let secondaryMonitorSlots = 11 ... 20

@MainActor
func focusWorkspaceSlot(_ target: WorkspaceTarget, current: Workspace) -> Bool {
    switch target {
        case .relative(let nextPrev):
            guard let workspace = neighbourSlot(nextPrev, current: current) else { return true }
            return workspace.focusWorkspace()
        case .direct(let name):
            guard let slot = Int(name.raw) else { return false }
            let number = current.workspaceMonitorInfo.isMain ? slot : slot + 10
            return Workspace.get(byName: String(closeGapsAndResolve(number))).focusWorkspace()
    }
}

@MainActor
private func neighbourSlot(_ nextPrev: NextPrev, current: Workspace) -> Workspace? {
    let monitor = current.workspaceMonitorInfo.rect.topLeftCorner
    let numbers = Workspace.all
        .filter { !$0.isEffectivelyEmpty && $0.workspaceMonitorInfo.rect.topLeftCorner == monitor }
        .compactMap { Int($0.name) }
        .sorted()
    let currentNumber = Int(current.name) ?? 0
    let number = switch nextPrev {
        case .next: numbers.first { $0 > currentNumber } ?? numbers.first
        case .prev: numbers.last { $0 < currentNumber } ?? numbers.last
    }
    return number.map { Workspace.get(byName: String($0)) }
}

/// Renumbers the range `number` is in so it has no gaps. Returns where the windows of `number` ended up,
/// or the first free number if it's empty.
@MainActor
private func closeGapsAndResolve(_ number: Int) -> Int {
    guard let range = [mainMonitorSlots, secondaryMonitorSlots].first(where: { $0.contains(number) }) else { return number }
    var free = range.lowerBound
    var result: Int? = nil
    for candidate in range {
        let workspace = Workspace.get(byName: String(candidate))
        if workspace.isEffectivelyEmpty { continue }
        if candidate != free {
            let target = Workspace.get(byName: String(free))
            let mostRecent = workspace.mostRecentWindowRecursive
            for window in workspace.allLeafWindowsRecursive {
                window.bind(
                    to: window.isFloating ? target.floatingWindowsContainer : target.rootTilingContainer,
                    adaptiveWeight: WEIGHT_AUTO,
                    index: INDEX_BIND_LAST,
                )
            }
            mostRecent?.markAsMostRecentChild()
        }
        if candidate == number { result = free }
        free += 1
    }
    return result ?? min(free, range.upperBound)
}
