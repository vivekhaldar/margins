import Foundation
@testable import MarginsCore

func runCloudPRClassifierTests() {
    test("CloudPRClassifier policy overrides and invocation context") {
        let question = "Explain how sync works"
        let change = "Fix the crash when saving an empty document"
        check(CloudPRClassifier.shouldCreatePR(instruction: question, context: .composer, policy: .always), "Always opens a PR even for questions")
        check(!CloudPRClassifier.shouldCreatePR(instruction: change, context: .composer, policy: .never), "Never stays read-only even for fixes")
        check(CloudPRClassifier.shouldCreatePR(instruction: change, context: .inlineThread, policy: .auto), "Auto opens a PR for a fix from a thread")
        check(!CloudPRClassifier.shouldCreatePR(instruction: question, context: .composer, policy: .auto), "Auto stays read-only for a question")

        check(CloudInvocationContext(inThread: false, onParagraph: false) == .composer, "no thread or paragraph is the composer")
        check(CloudInvocationContext(inThread: true, onParagraph: false) == .inlineThread, "thread context")
        check(CloudInvocationContext(inThread: false, onParagraph: true) == .paragraphPrompt, "paragraph context")

        let ambiguous = "The sync status indicator flickers on launch"
        check(CloudPRClassifier.inferredIntent(of: ambiguous) == nil, "statement without signals is ambiguous")
        check(CloudPRClassifier.shouldCreatePR(instruction: ambiguous, context: .composer, policy: .auto), "ambiguous composer task opens a PR")
        check(!CloudPRClassifier.shouldCreatePR(instruction: ambiguous, context: .inlineThread, policy: .auto), "ambiguous thread message stays read-only")
        check(!CloudPRClassifier.shouldCreatePR(instruction: ambiguous, context: .paragraphPrompt, policy: .auto), "ambiguous paragraph prompt stays read-only")
        check(CloudPRPolicy(rawValue: "auto") == .auto && CloudPRPolicy.allCases == [.auto, .always, .never], "policy raw values are stable")
    }

    test("CloudPRClassifier explicit overrides") {
        let readOnly = [
            "Fix the parser, but no PR", "Refactor X without a PR", "Don't open a PR; just explain the bug",
            "Do not create a pull request for this", "Read-only: fix nothing, describe the race",
            "Update the docs? Don't edit, just tell me what's stale", "Look at the sync engine and do not modify anything",
            "No need to open a PR, implement it locally", "Sketch a rename plan without changing any files",
            "Don\u{2019}t edit the code", "Do a read-only pass over the migration",
        ]
        for text in readOnly {
            check(CloudPRClassifier.inferredIntent(of: text) == false, "read-only override: \(text)")
        }
        let pullRequest = [
            "Open a PR with your findings", "Explain the cache and create a pull request",
            "Investigate the leak and make a PR", "Submit a draft PR", "Send it as a PR",
            "Don't forget to open a PR",
        ]
        for text in pullRequest {
            check(CloudPRClassifier.inferredIntent(of: text) == true, "PR override: \(text)")
        }
    }

    test("CloudPRClassifier code-change and read-only signals") {
        let code = [
            "Check if we handle X and fix it", "Fix the crash in SyncEngine", "Implement retries in CopilotCloudClient",
            "Please add a Settings toggle for zen mode", "Can you refactor the parser?", "We need to migrate to Swift 6",
            "In the sync engine, replace polling with push", "Bump swift-tools-version to 6.0", "Wire up the new picker",
            "Write tests for CloudPRClassifier", "Let's rename AppState to DocumentState",
            "Fix the bug but don't change anything else", "Refactor the parser without changing behavior",
            "Add a read-only flag to the sync index", "Make the export read-only and update the tests",
            "Optimize sync without changing any code paths", "Review the PR and fix the failing tests",
        ]
        for text in code {
            check(CloudPRClassifier.inferredIntent(of: text) == true, "code change: \(text)")
        }
        let readOnly = [
            "explain how sync works", "Why does the editor lose focus after undo?", "audit the keychain usage",
            "Summarize the open issues in the parser", "How does the cloud poller back off?", "What is CloudTaskRef used for",
            "Where is the theme loaded?", "Does this handle unicode file names", "Is there a race in SyncEngine",
            "Explain the update loop", "Compare the Amp and Copilot clients", "How should we fix the flaky test?",
            "Explain how to add a provider", "Review PR 12", "List every place we call gh",
            "Should the parser accept tabs?", "Can you tell me where errors are logged?",
        ]
        for text in readOnly {
            check(CloudPRClassifier.inferredIntent(of: text) == false, "read-only: \(text)")
        }
    }

    test("CloudPRClassifier leaves prose edits and polite requests to the context") {
        let ambiguous = [
            "Add a paragraph about the sync design", "Update the intro with the new provider list",
            "Fix the typos", "Can you make the timeout configurable?", "Dark mode support",
            "Make the field read-only", "Summarize the design and add a section on sync",
        ]
        for text in ambiguous {
            check(CloudPRClassifier.inferredIntent(of: text) == nil, "ambiguous: \(text)")
        }
        check(CloudPRClassifier.shouldCreatePR(instruction: "Add a paragraph about sync", context: .composer, policy: .auto),
              "prose edit from the composer opens a PR")
        check(!CloudPRClassifier.shouldCreatePR(instruction: "Add a paragraph about sync", context: .paragraphPrompt, policy: .auto),
              "prose edit from a paragraph prompt stays read-only")
    }

    test("CloudPRClassifier separates task-level read-only, PR mentions, and embedded questions") {
        let expectations: [(String, Bool?)] = [
            ("The app crashes when saving to a read-only folder. Fix it.", true),
            ("In read-only mode, the toolbar still allows edits. Fix it.", true),
            ("Handle read-only files gracefully when syncing", nil), ("Support read-only mode in the editor", nil),
            ("Ensure read-only files are skipped during sync", nil),
            ("Stay read-only and explain the cache", false), ("Treat this as read-only", false),
            ("Explain the sync engine. Read-only please", false), ("Keep it read-only", false),
            ("Why is CI failing on the open PR?", false), ("Review the open PRs and summarize them", false),
            ("List open pull requests that touch the parser", false), ("Summarize what was merged via PR 42", false),
            ("Act as a PR reviewer and review the diff", false),
            ("Review the parser and tell me what we should refactor", false),
            ("Audit the code and list anything we should fix", false),
            ("Investigate whether we need to migrate to Swift 6", false),
            ("Explain what we need to change to support Swift 6", false),
            ("Check whether we should remove the legacy sync path", false),
            ("Fix the parser bug, no need for a PR", false), ("Fix the parser bug, I don't want a PR", false),
            ("Fix the parser bug, don't need a PR", false), ("Fix the parser bug but skip the PR", false),
            ("Fix the parser bug. PR not needed.", false),
            ("Add tests for the parser without touching the source", true),
            ("Write tests for SyncEngine but don't change the code", true),
            ("Fix the parser but don't touch the main app", true), ("Make sure you open a PR", true),
            ("There's no open PR for this yet. Fix the crash and open one.", true),
            ("The sidebar crashes when a task has no PR. Fix it.", true), ("Add a placeholder for tasks without a PR", true),
            ("Add tests without modifying any files in Sources", true),
            ("Don't change anything in the parser; just add tests for it", true),
            ("Write tests, don't touch any files in the app target", true),
            ("Read-only task cards show the PR badge. Fix it.", true), ("Read-only check in SyncEngine is wrong; fix it", true),
            ("Read-only and hidden files are skipped by the importer. Fix that.", true),
            ("Find the root cause of the crash but don't fix it", false), ("Diagnose the flaky test but don't fix it yet", false),
            ("Fix X but don't refactor anything", true),
            ("Deprecate the old sync API but don't remove it yet", nil), ("Move the export helper into Utils, don't rename it", nil),
            ("Read-only for now: look at the crash", false), ("Look at the sync engine, with no PR", false),
        ]
        for (text, expected) in expectations {
            check(CloudPRClassifier.inferredIntent(of: text) == expected, "\(text) → \(String(describing: expected))")
        }
    }

    test("CloudInstructionClause tokenization") {
        let clauses = CloudInstructionClause.split("Don't edit foo.swift, e.g. see https://x.dev/a?b=1 \u{2014} why? Read-only")
        check(clauses.map(\.words) == [
            ["dont", "edit", "foo", "swift"], ["e", "g"], ["see", "https", "x", "dev", "a", "b", "1"], ["why"], ["read", "only"],
        ], "words split at clause punctuation, not inside file names or URLs")
        check(clauses.map(\.asks) == [false, false, false, true, false], "only a clause-ending ? asks")
        check(CloudInstructionClause.split("  \n ").isEmpty, "blank instruction has no clauses")
    }
}
