import CCRecCore
import Foundation
import os
import Testing
@testable import CCRecApp

@Suite("Engine supervisor")
struct EngineSupervisorTests {
    @Test("Asked for by several at once, the engine starts once, and again after it was stopped")
    func startsOnce() async throws {
        guard EngineLocator.resolve() != nil else { return } // no Java or no built engine here
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-supervisor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let supervisor = EngineSupervisor(
            paths: CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir))
        let started = OSAllocatedUnfairLock(initialState: [Int32]())
        await supervisor.setStateObserver { state in
            if case .running(let endpoint) = state { started.withLock { $0.append(endpoint.pid) } }
        }

        func askAtOnce() async throws {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<5 { group.addTask { _ = try await supervisor.ensureClient() } }
                try await group.waitForAll()
            }
        }
        try await askAtOnce()
        #expect(started.withLock { $0.count } == 1)

        await supervisor.stop()
        try await askAtOnce()
        #expect(Set(started.withLock { $0 }).count == 2)
        await supervisor.stop()
    }
}
