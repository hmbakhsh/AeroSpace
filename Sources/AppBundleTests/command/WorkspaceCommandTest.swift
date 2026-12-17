@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WorkspaceCommandTest {
    init() {
        setUpWorkspacesForTests()
        _prevFocusedWorkspaceName = nil
    }

    @Test func testParseWorkspaceCommand() {
        testParseCommandFail("workspace my mail", msg: "ERROR: Unknown argument 'mail'", exitCode: 2)
        testParseCommandFail("workspace 'my mail'", msg: "ERROR: Whitespace characters are forbidden in workspace names", exitCode: 2)
        assertEquals(parseCommand("workspace").errorOrNil, "ERROR: Argument '(<workspace-name>|next|prev)' is mandatory")
        testParseSingleCommandSucc("workspace next", WorkspaceCmdArgs(target: .relative(.next)))
        testParseSingleCommandSucc("workspace --auto-back-and-forth W", WorkspaceCmdArgs(target: .direct(.parse("W").getOrDie()), autoBackAndForth: true))
        assertEquals(parseCommand("workspace --wrap-around W").errorOrNil, "--wrapAround requires using (next|prev) argument")
        assertEquals(parseCommand("workspace --auto-back-and-forth next").errorOrNil, "--auto-back-and-forth is incompatible with (next|prev)")
        testParseSingleCommandSucc("workspace next --wrap-around", WorkspaceCmdArgs(target: .relative(.next), wrapAround: true))
        assertEquals(parseCommand("workspace --stdin foo").errorOrNil, "--stdin and --no-stdin require using (next|prev) argument")
        testParseSingleCommandSucc("workspace --stdin next", WorkspaceCmdArgs(target: .relative(.next)).with(\.commonState.explicitStdinFlag, true))
        testParseSingleCommandSucc("workspace --no-stdin next", WorkspaceCmdArgs(target: .relative(.next)).with(\.commonState.explicitStdinFlag, false))
    }

    @Test func testParseDoubleDash() {
        testParseSingleCommandSucc("workspace -- foo", WorkspaceCmdArgs(target: .direct(.parse("foo").getOrDie())))
        assertEquals(parseCommand("workspace -- next").errorOrNil, "ERROR: 'next' is a reserved workspace name")
        assertEquals(parseCommand("workspace --").errorOrNil, "ERROR: Argument \'(<workspace-name>|next|prev)\' is mandatory")
        testParseSingleCommandSucc(
            "workspace --auto-back-and-forth -- foo",
            WorkspaceCmdArgs(target: .direct(.parse("foo").getOrDie()), autoBackAndForth: true),
        )
        assertEquals(parseCommand("workspace -- foo --fail-if-noop").errorOrNil, "ERROR: Unknown argument '--fail-if-noop'")
        assertEquals(parseCommand("workspace -- --help").errorOrNil, "ERROR: Workspace names starting with dash are disallowed")
    }

    @Test func testDirect_focusDifferentWorkspace() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(result.stdout, [])
        assertEquals(result.stderr, [])
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testDirect_alreadyFocused_succWithMessage() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace a").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(result.stdout, [])
        assertEquals(result.stderr, ["Workspace 'a' is already focused. Tip: use --fail-if-noop to exit with non-zero code"])
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testDirect_alreadyFocused_failIfNoop_fails() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace --fail-if-noop a").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(result.stdout, [])
        assertEquals(result.stderr, [])
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testAutoBackAndForth_alreadyFocused_focusesPrev() async {
        // Make "b" alive so it can be focused as the back-and-forth target.
        _ = Workspace.get(byName: "b")
        assertTrue(Workspace.get(byName: "a").focusWorkspace())
        _prevFocusedWorkspaceName = "b"

        let result = await parseCommand("workspace --auto-back-and-forth a").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testAutoBackAndForth_alreadyFocused_noPrev_fails() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())
        // _prevFocusedWorkspaceName is nil from setUp — WorkspaceBackAndForthCommand has nothing to focus.

        let result = await parseCommand("workspace --auto-back-and-forth a").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testAutoBackAndForth_differentWorkspace_focusesTarget() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())
        // --auto-back-and-forth only kicks in when the target equals the focused workspace.
        // Otherwise it's a regular direct focus.
        _prevFocusedWorkspaceName = "c" // should be ignored

        let result = await parseCommand("workspace --auto-back-and-forth b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testRelativeNext_stdin() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace --stdin next").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testRelativePrev_stdin() async {
        assertTrue(Workspace.get(byName: "b").focusWorkspace())

        let result = await parseCommand("workspace --stdin prev").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testRelativeNext_wrapAround_stdin() async {
        assertTrue(Workspace.get(byName: "c").focusWorkspace())

        let result = await parseCommand("workspace --wrap-around --stdin next").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testRelativePrev_wrapAround_stdin() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace --wrap-around --stdin prev").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "c")
    }

    @Test func testRelativeNext_noNext_failsWithoutWrap() async {
        assertTrue(Workspace.get(byName: "c").focusWorkspace())

        // "c" is the last workspace in the stdin list, no wrap-around → cannot resolve next.
        let result = await parseCommand("workspace --stdin next").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(globalFocus.workspace.name, "c")
    }

    @Test func testRelativePrev_noPrev_failsWithoutWrap() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace --stdin prev").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testRelativeNext_emptyStdin_fails() async {
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace --stdin next").cmdOrDie.run(.defaultEnv, CmdStdin(""))
        assertEquals(result.exitCode.rawValue, 2)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testRelativeNext_currentNotInStdin() async {
        // When current workspace isn't in the stdin list, index defaults to 0, so `next` lands on index 1.
        assertTrue(Workspace.get(byName: "z").focusWorkspace())

        let result = await parseCommand("workspace --stdin next").cmdOrDie.run(.defaultEnv, CmdStdin("a\nb\nc\n"))
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "a")
    }

    @Test func testRelativeNext_noStdin_picksFromAllWorkspaces() async {
        // Without --stdin, getNextPrevWorkspace pulls from Workspace.all on the focused monitor.
        _ = Workspace.get(byName: "b") // keep "b" alive in the registry
        _ = Workspace.get(byName: "c")
        assertTrue(Workspace.get(byName: "a").focusWorkspace())

        let result = await parseCommand("workspace next").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(globalFocus.workspace.name, "b")
    }

    @Test func testParseSlot() {
        testParseSingleCommandSucc("workspace --slot 3", WorkspaceCmdArgs(target: .direct(.parse("3").getOrDie())).with(\.slot, true))
        testParseSingleCommandSucc("workspace --slot next", WorkspaceCmdArgs(target: .relative(.next)).with(\.slot, true))
        assertEquals(parseCommand("workspace --slot 11").errorOrNil, "--slot requires a number from 1 to 10 or (next|prev)")
        assertEquals(parseCommand("workspace --slot W").errorOrNil, "--slot requires a number from 1 to 10 or (next|prev)")
        assertEquals(parseCommand("workspace --slot --wrap-around next").errorOrNil, "--slot is incompatible with other flags")
    }

    @Test func testSlot_closesGapsAndFollowsTheWindows() async {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "1").rootTilingContainer)
        TestWindow.new(id: 4, parent: Workspace.get(byName: "4").rootTilingContainer)
        TestWindow.new(id: 6, parent: Workspace.get(byName: "6").rootTilingContainer)
        TestWindow.new(id: 7, parent: Workspace.get(byName: "6").rootTilingContainer)
        assertTrue(Workspace.get(byName: "1").focusWorkspace())

        await parseCommand("workspace --slot 6").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "4")
        assertEquals(Workspace.get(byName: "3").allLeafWindowsRecursive.map(\.windowId), [4])
        assertEquals(Workspace.get(byName: "4").allLeafWindowsRecursive.map(\.windowId), [6, 7])

        // Past the end: first free one
        await parseCommand("workspace --slot 9").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "5")
        // Reserved numbers are never renumbered
        await parseCommand("workspace --slot 2").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "2")
    }

    @Test func testSlot_nextPrevSkipsEmptyAndWraps() async {
        TestWindow.new(id: 1, parent: Workspace.get(byName: "1").rootTilingContainer)
        TestWindow.new(id: 3, parent: Workspace.get(byName: "3").rootTilingContainer)
        TestWindow.new(id: 10, parent: Workspace.get(byName: "10").rootTilingContainer)
        TestWindow.new(id: 11, parent: Workspace.get(byName: "A").rootTilingContainer)
        assertTrue(Workspace.get(byName: "3").focusWorkspace())
        await parseCommand("workspace --slot next").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "10")
        await parseCommand("workspace --slot next").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "1")
        await parseCommand("workspace --slot prev").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(globalFocus.workspace.name, "10")
    }
}
