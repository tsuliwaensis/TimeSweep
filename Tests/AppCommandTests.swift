import Foundation

func runAppCommandTests() async {
    print("\n## App Command Execution")
    do {
        let result = try await AppCommand.shared.run("/bin/sh", arguments: [
            "-c", "head -c 262144 /dev/zero; head -c 262144 /dev/zero >&2; exit 7"
        ], timeout: .seconds(5))
        assertEqual(result.stdout.utf8.count, 262_144, "large stdout is captured without pipe backpressure")
        assertEqual(result.stderr.utf8.count, 262_144, "large stderr is captured without pipe backpressure")
        assertEqual(result.status, 7, "command preserves nonzero exit status")
        do {
            _ = try result.checkedOutput()
            fail("unsuccessful command must throw")
        } catch {
            pass("unsuccessful command throws")
        }
        await testAppCommandTimeoutAndCancellation()
        await testAppCommandMainActorResponsiveness()
        let success = try await AppCommand.shared.run("/usr/bin/printf", arguments: ["done\n"])
        assertEqual(try success.checkedOutput(), "done", "commands still run after timeout and cancellation")
        do {
            _ = try await AppCommand.shared.run("/nonexistent/timesweep-test-command", arguments: [])
            fail("missing executable must throw")
        } catch {
            pass("missing executable reports an error")
        }
    } catch {
        fail("app command tests", details: error.localizedDescription)
    }
}

private func testAppCommandTimeoutAndCancellation() async {
    let start = ContinuousClock.now
    do {
        _ = try await AppCommand.shared.run("/bin/sleep", arguments: ["30"], timeout: .milliseconds(150))
        fail("slow command must time out")
    } catch AppCommand.Failure.timedOut {
        pass("slow command times out")
    } catch {
        fail("unexpected timeout error", details: error.localizedDescription)
    }
    assertTrue(start.duration(to: .now) < .seconds(3), "timeout terminates and reaps the process promptly")
    let task = Task { try await AppCommand.shared.run("/bin/sleep", arguments: ["30"]) }
    try? await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do {
        _ = try await task.value
        fail("cancelled command must throw")
    } catch is CancellationError {
        pass("cancellation stops the command")
    } catch {
        fail("unexpected cancellation error", details: error.localizedDescription)
    }
}

@MainActor
private func testAppCommandMainActorResponsiveness() async {
    let task = Task { try await AppCommand.shared.run("/bin/sleep", arguments: ["1"]) }
    let start = ContinuousClock.now
    try? await Task.sleep(for: .milliseconds(50))
    assertTrue(start.duration(to: .now) < .milliseconds(800), "main actor remains responsive while command runs")
    _ = try? await task.value
}
