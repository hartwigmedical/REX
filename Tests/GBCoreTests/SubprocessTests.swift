import Foundation
import Testing
@testable import GBCore

private let shell = URL(fileURLWithPath: "/bin/sh")

@Test func returnsTheStatusAndBothOutputs() throws {
    let result = try Subprocess.run(shell, arguments: ["-c", "echo out; echo err >&2; exit 3"])
    #expect(result.status == 3)
    #expect(String(decoding: result.stdout, as: UTF8.self) == "out\n")
    #expect(String(decoding: result.stderr, as: UTF8.self) == "err\n")
}

@Test func drainsBothPipesPastTheirBuffers() throws {
    // stderr is written first and far past a pipe's 64 KiB, so reading stdout
    // to the end before touching stderr would never return.
    let result = try Subprocess.run(shell, arguments: [
        "-c", "yes b | head -c 300000 >&2; yes a | head -c 300000",
    ])
    #expect(result.status == 0)
    #expect(result.stdout.count == 300_000)
    #expect(result.stderr.count == 300_000)
}

@Test func stopsAProgramThatOutrunsItsTimeout() throws {
    let started = Date()
    let result = try Subprocess.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"],
                                    timeout: 0.3)
    #expect(result.status != 0)
    #expect(Date().timeIntervalSince(started) < 5)
}

@Test func runsFromAsyncCode() async throws {
    let result = try await Subprocess.run(shell, arguments: ["-c", "echo hi"])
    #expect(String(decoding: result.stdout, as: UTF8.self) == "hi\n")
}
