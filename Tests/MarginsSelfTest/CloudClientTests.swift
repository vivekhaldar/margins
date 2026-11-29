import Foundation
@testable import MarginsCore

func runCloudClientTests() {
    let cloudSem = DispatchSemaphore(value: 0)
    Task {
        // 1. Timeout / duplicate-launch recovery: never retry POST. List items omit `prompt`, so candidates
        //    created since the POST are fetched individually and matched on `sessions[].prompt`.
        do {
            struct SimulatedTimeout: Error {}
            let fixedNow = Date(timeIntervalSince1970: 1_730_000_000)
            let iso = ISO8601DateFormatter()
            let req = CloudTaskRequest(repo: "octo/repo", baseRef: "main", instruction: "Refactor parser", createPullRequest: false)
            let expectedPrompt = CopilotCloudClient.packagePrompt(for: req)
            func json(_ obj: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self) }
            let listJSON = json(["tasks": [
                ["id": "task-other", "state": "queued", "creator": ["id": 7], "created_at": iso.string(from: fixedNow.addingTimeInterval(5))],
                ["id": "task-recovered", "state": "queued", "creator": ["id": 42], "created_at": iso.string(from: fixedNow.addingTimeInterval(3))],
                ["id": "task-sibling", "state": "queued", "creator": ["id": 42], "created_at": iso.string(from: fixedNow.addingTimeInterval(1))],
                ["id": "task-old", "state": "completed", "creator": ["id": 42], "created_at": "2024-10-27T05:45:00Z"],
            ]])
            // GitHub may reflow whitespace; the initial session's prompt can also be empty.
            let recoveredDetail = json(["id": "task-recovered", "state": "queued", "html_url": "https://github.com/octo/repo/tasks/task-recovered",
                                        "sessions": [["id": "sess-a", "prompt": expectedPrompt.replacingOccurrences(of: "\n\n", with: "\n \n")],
                                                     ["id": "sess-0", "prompt": ""]]])
            let runner = MockCloudCommandRunner(handlers: [
                { _, _ in throw SimulatedTimeout() },
                { call, _ in
                    check(call.arguments == ["api", "agents/repos/octo/repo/tasks?per_page=20&sort=created_at&direction=desc"],
                          "queries newest-created tasks on ambiguous POST")
                    return ProcessResult(status: 0, stdout: listJSON, stderr: "")
                },
                { call, _ in
                    check(call.arguments == ["api", "user", "--jq", ".id"], "looks up viewer to filter other users' tasks")
                    return ProcessResult(status: 0, stdout: "42\n", stderr: "")
                },
                { call, _ in
                    check(call.arguments == ["api", "agents/repos/octo/repo/tasks/task-recovered"], "skips other creators and fetches newest candidate")
                    return ProcessResult(status: 0, stdout: recoveredDetail, stderr: "")
                },
            ])
            let client = CopilotCloudClient(runner: runner, now: { fixedNow })
            let recovered = try await client.startTask(req)
            check(recovered.taskID == "task-recovered", "recovered existing task instead of retrying POST")
            check(recovered.sessionID == "sess-a" || recovered.sessionID == "sess-0", "recovered snapshot carries session")
            let calls = await runner.calls()
            check(calls.filter { $0.arguments.contains("POST") }.count == 1, "POST is invoked exactly once")
        } catch {
            check(false, "timeout recovery test threw \(error)")
        }

        // 1b. Recovery refuses to guess when several candidates exist and none exposes a matching prompt.
        do {
            let fixedNow = Date(timeIntervalSince1970: 1_730_000_000)
            let created = ISO8601DateFormatter().string(from: fixedNow)
            let listJSON = #"{"tasks":[{"id":"t1","state":"queued","created_at":"\#(created)"},{"id":"t2","state":"queued","created_at":"\#(created)"}]}"#
            let empty: (String) -> String = { #"{"id":"\#($0)","state":"queued","sessions":[{"id":"s","prompt":""}]}"# }
            let runner = MockCloudCommandRunner(handlers: [
                { _, _ in ProcessResult(status: 1, stdout: "", stderr: "HTTP 502") },
                { _, _ in ProcessResult(status: 0, stdout: listJSON, stderr: "") },
                { _, _ in ProcessResult(status: 1, stdout: "", stderr: "no user scope") },
                { _, _ in ProcessResult(status: 0, stdout: empty("t1"), stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: empty("t2"), stderr: "") },
            ])
            let client = CopilotCloudClient(runner: runner, now: { fixedNow })
            do {
                _ = try await client.startTask(CloudTaskRequest(repo: "octo/repo", baseRef: "main", instruction: "Hi"))
                check(false, "ambiguous recovery should not attach to an arbitrary task")
            } catch {
                check(error.localizedDescription.contains("HTTP 502"), "surfaces original POST failure when recovery is ambiguous")
            }
        }

        // 1c. A single fresh candidate whose prompt GitHub has not exposed yet is accepted.
        do {
            let fixedNow = Date(timeIntervalSince1970: 1_730_000_000)
            let created = ISO8601DateFormatter().string(from: fixedNow.addingTimeInterval(2))
            let runner = MockCloudCommandRunner(handlers: [
                { _, _ in ProcessResult(status: 0, stdout: "not json", stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: #"{"tasks":[{"id":"only","state":"queued","created_at":"\#(created)"}]}"#, stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: "42", stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: #"{"id":"only","state":"queued","sessions":[{"id":"s1","prompt":""}]}"#, stderr: "") },
            ])
            let client = CopilotCloudClient(runner: runner, now: { fixedNow })
            let task = try await client.startTask(CloudTaskRequest(repo: "octo/repo", baseRef: "main", instruction: "Hi"))
            check(task.taskID == "only" && task.sessionID == "s1", "single unverified candidate is recovered")
        } catch {
            check(false, "single-candidate recovery threw \(error)")
        }

        // 2. Polling newest session selection, session metadata, log fetch, live log stream, and repo resolution
        do {
            let taskJSON = """
            {
              "id": "task-77",
              "html_url": "https://github.com/octo/repo/tasks/task-77",
              "state": "in_progress",
              "sessions": [
                {"id": "sess-1", "created_at": "2026-10-01T10:00:00Z"},
                {"id": "sess-3", "created_at": "2026-10-01T10:05:00.500Z"},
                {"id": "sess-2", "created_at": "2026-10-01T10:02:00Z"}
              ]
            }
            """
            let metaJSON = #"{"state":"completed","completedAt":"2026-10-01T10:12:00Z","pullRequestUrl":"https://github.com/octo/repo/pull/99"}"#
            let repoJSON = #"{"nameWithOwner":"octo/repo","defaultBranchRef":{"name":"trunk"}}"#

            final class LineCollector: @unchecked Sendable {
                private let lock = NSLock()
                private var lines: [String] = []
                func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
                var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
            }
            let streamed = LineCollector()

            let runner = MockCloudCommandRunner(handlers: [
                { _, _ in ProcessResult(status: 0, stdout: repoJSON, stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: taskJSON, stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: metaJSON, stderr: "") },
                { _, _ in ProcessResult(status: 0, stdout: "Final summary line\n", stderr: "") },
                { _, onLine in
                    onLine?("step 1")
                    onLine?("step 2")
                    return ProcessResult(status: 0, stdout: "step 1\nstep 2\n", stderr: "")
                },
            ])
            let client = CopilotCloudClient(runner: runner)
            let repoInfo = try await client.resolveRepo(in: URL(fileURLWithPath: "/tmp"))
            check(repoInfo == CloudRepoInfo(repo: "octo/repo", defaultBranch: "trunk"), "resolveRepo parses owner/repo and default branch")

            let polled = try await client.fetchTask(repo: "octo/repo", id: "task-77")
            check(polled.sessionID == "sess-3", "fetchTask selects newest session by timestamp")

            let meta = try await client.fetchSessionMetadata(repo: "octo/repo", sessionID: "sess-3")
            check(meta.state == "completed" && meta.pullRequestURL == "https://github.com/octo/repo/pull/99" && meta.completedAt != nil, "fetchSessionMetadata parses state, completedAt, pullRequestUrl")

            let log = try await client.fetchSessionLog(repo: "octo/repo", sessionID: "sess-3")
            check(log.contains("Final summary line"), "fetchSessionLog returns log output")

            _ = try await client.streamSessionLog(repo: "octo/repo", sessionID: "sess-3") { streamed.append($0) }
            check(streamed.all == ["step 1", "step 2"], "streamSessionLog delivers live lines")
        } catch {
            check(false, "polling and log parsing test threw \(error)")
        }

        // 3. Error handling: missing gh, unauthenticated, non-zero exit, malformed JSON, invalid repo
        do {
            let missingRunner = MockCloudCommandRunner(ghURL: nil)
            let missingClient = CopilotCloudClient(runner: missingRunner)
            let missingAuth = await missingClient.checkAuth()
            check(missingAuth == .missingBinary, "missing gh reported by checkAuth")
            do {
                _ = try await missingClient.fetchTask(repo: "octo/repo", id: "t1")
                check(false, "missing gh should throw")
            } catch let err as CopilotCloudError {
                check(err == .ghNotFound, "missing gh throws ghNotFound")
            }

            let errRunner = MockCloudCommandRunner(handlers: [
                { _, _ in ProcessResult(status: 1, stdout: "", stderr: "You are not logged into any GitHub hosts.") },
                { _, _ in ProcessResult(status: 1, stdout: "", stderr: "HTTP 403 Forbidden") },
                { _, _ in ProcessResult(status: 0, stdout: "not json at all", stderr: "") },
            ])
            let errClient = CopilotCloudClient(runner: errRunner)
            let unauth = await errClient.checkAuth()
            if case .notAuthenticated(let msg) = unauth {
                check(msg.contains("not logged into"), "unauthenticated gh auth status captured")
            } else {
                check(false, "expected notAuthenticated")
            }

            do {
                _ = try await errClient.fetchTask(repo: "octo/repo", id: "t1")
                check(false, "non-zero exit should throw")
            } catch let err as CopilotCloudError {
                if case .commandFailed(_, let status, let detail) = err {
                    check(status == 1 && detail.contains("403"), "commandFailed reports exit status and stderr")
                } else {
                    check(false, "expected commandFailed")
                }
            }

            do {
                _ = try await errClient.fetchTask(repo: "octo/repo", id: "t1")
                check(false, "malformed JSON should throw")
            } catch let err as CopilotCloudError {
                if case .invalidResponse = err {
                    check(true, "malformed JSON throws invalidResponse")
                } else {
                    check(false, "expected invalidResponse")
                }
            }

            do {
                _ = try await errClient.fetchTask(repo: "bad repo!", id: "t1")
                check(false, "invalid repo should throw")
            } catch let err as CopilotCloudError {
                if case .invalidInput = err {
                    check(true, "invalid repo throws invalidInput")
                } else {
                    check(false, "expected invalidInput")
                }
            }
        } catch {
            check(false, "error handling test threw \(error)")
        }

        cloudSem.signal()
    }
    cloudSem.wait()
}
