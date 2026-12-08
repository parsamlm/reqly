#if os(Linux)
    import Foundation
    import Glibc
    import NIOCore
    import NIOHTTP1
    import Testing

    @testable import ProxyEngine

    /// A burst of connections to a proxy that has had none: each event loop makes an HTTP/1
    /// connection's handlers at once. Swift's runtime on Linux makes a generic class's metadata the
    /// first time it's used, and crashed when one thread checked `ByteToMessageHandler`'s requirement
    /// on `HTTPDecoder`'s metadata while another was finishing it, so the proxy makes them once before
    /// it listens. Metadata is made once a process, so each run is a process of its own, this test's
    /// program run again for only this test: it starts a proxy, then 12 threads, let go together, each
    /// make the handlers. Without the proxy making them first, 1 or 2 runs in 100 crashed.
    @Suite(.timeLimit(.minutes(3))) struct HandlersMadeOnceTests {
        /// Set in a run: the file it makes once its threads are done.
        static let runVariable = "REQLY_HANDLERS_RUN"
        static let runs = 400

        @Test func aBurstOnANewProxyFindsTheHandlersMade() async throws {
            if let done = ProcessInfo.processInfo.environment[Self.runVariable] {
                try await Self.run(done: done)
                return
            }
            let folder = FileManager.default.temporaryDirectory.appending(path: "handlers-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var failed: [String] = []
            for run in 0..<Self.runs {
                let done = folder.appending(path: "\(run)")
                let process = Process()
                process.executableURL = URL(filePath: CommandLine.arguments[0])
                process.arguments = ["--testing-library", "swift-testing", "--filter", "HandlersMadeOnceTests"]
                var environment = ProcessInfo.processInfo.environment
                environment[Self.runVariable] = done.path
                // A crash's report would take seconds; its signal is enough.
                environment["SWIFT_BACKTRACE"] = "enable=no"
                process.environment = environment
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                let ending =
                    process.terminationReason == .uncaughtSignal
                    ? "signal \(process.terminationStatus)" : "status \(process.terminationStatus)"
                if ending != "status 0" || !FileManager.default.fileExists(atPath: done.path) {
                    failed.append("run \(run): \(ending)")
                }
            }
            #expect(failed.isEmpty, "of \(Self.runs) runs, \(failed.count) failed: \(failed.prefix(5))")
        }

        /// A run: a proxy listening on 127.0.0.1, then each thread makes the handlers, all at once.
        private static func run(done: String) async throws {
            let proxy = ProxyServer()
            _ = try await proxy.start(ProxyServer.Configuration(port: 0))
            let threads = 12
            nonisolated(unsafe) let barrier = UnsafeMutablePointer<pthread_barrier_t>.allocate(capacity: 1)
            pthread_barrier_init(barrier, nil, UInt32(threads))
            defer {
                pthread_barrier_destroy(barrier)
                barrier.deallocate()
            }
            let group = DispatchGroup()
            for _ in 0..<threads {
                group.enter()
                Thread.detachNewThread {
                    pthread_barrier_wait(barrier)
                    _ = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
                    _ = ByteToMessageHandler(
                        HTTPResponseDecoder(
                            leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .forward))
                    group.leave()
                }
            }
            await withCheckedContinuation { finished in
                group.notify(queue: .global()) { finished.resume() }
            }
            await proxy.stop()
            #expect(FileManager.default.createFile(atPath: done, contents: nil))
        }
    }
#endif
