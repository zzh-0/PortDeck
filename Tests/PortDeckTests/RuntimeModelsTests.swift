import Testing
@testable import PortDeck

@Suite struct RuntimeModelsTests {
    @Test func externallyRunning_isActiveButNotManaged() {
        let state = ServiceRuntimeState.runningExternally(pid: 82216)

        #expect(state.isRunning)
        #expect(state.isActive)
        #expect(!state.isManaged)
        #expect(state.label == "外部运行（PID 82216）")
    }
}
