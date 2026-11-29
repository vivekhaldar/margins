import Foundation

/// Settings › Copilot Cloud › Pull requests: whether tasks are submitted with `create_pull_request`.
public enum CloudPRPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Decide per task from the instruction and where it was launched (`CloudPRClassifier`).
    case auto
    case always
    case never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .always: return "Always"
        case .never: return "Never"
        }
    }

    public var detail: String {
        switch self {
        case .auto:
            return "Opens a pull request when the instruction asks for code changes. Questions, reviews, and unclear thread or paragraph prompts run read-only."
        case .always: return "Every task may commit changes and open a pull request."
        case .never: return "Every task runs read-only and answers without changing the repository."
        }
    }
}

/// Where a cloud task was launched; breaks ties when the instruction alone is ambiguous.
public enum CloudInvocationContext: String, Equatable, Sendable {
    /// Top-level composer instruction.
    case composer
    /// Message in an inline selection thread.
    case inlineThread
    /// Direct `⌘↩` prompt on a document paragraph.
    case paragraphPrompt

    public init(inThread: Bool, onParagraph: Bool) {
        self = inThread ? .inlineThread : (onParagraph ? .paragraphPrompt : .composer)
    }

    /// Composer runs lean toward a PR: closing an unwanted draft PR is cheaper than waiting for a coding
    /// task that comes back as text. Threads and paragraph prompts usually want text for the document.
    public var prefersPullRequest: Bool { self == .composer }
}

/// Decides `create_pull_request` before submission. The API fixes it when the task is created, and a
/// PR-enabled task opens a draft PR right away, even if the run ends up changing nothing.
public enum CloudPRClassifier {
    public static func shouldCreatePR(instruction: String, context: CloudInvocationContext, policy: CloudPRPolicy) -> Bool {
        switch policy {
        case .always: return true
        case .never: return false
        case .auto: return inferredIntent(of: instruction) ?? context.prefersPullRequest
        }
    }

    /// `true` for a code change, `false` for a read-only request, `nil` when the wording alone is ambiguous.
    public static func inferredIntent(of instruction: String) -> Bool? {
        let clauses = CloudInstructionClause.split(instruction)
        if let override = explicitOverride(in: clauses) { return override }
        let edits = editRequests(in: clauses)
        if edits.code { return true }
        // A prose edit ("add a paragraph about…") may target the repo or the document: the context decides.
        if edits.prose { return nil }
        return clauses.contains(where: isReadOnlyRequest) ? false : nil
    }

    /// Read-only phrasing ("no PR", "read-only", "don't edit") wins over an explicit PR request ("open a PR").
    private static func explicitOverride(in clauses: [CloudInstructionClause]) -> Bool? {
        var requested = false
        for clause in clauses {
            if clause.declaresReadOnly || clause.forbidsEdits { return false }
            for start in clause.pullRequestMentions {
                switch clause.pullRequestStance(at: start) {
                case .declined: return false
                case .requested: requested = true
                case nil: break
                }
            }
        }
        return requested ? true : nil
    }

    /// Code-change verbs in imperative position; a prose object ("add a paragraph") marks a writing request.
    private static func editRequests(in clauses: [CloudInstructionClause]) -> (code: Bool, prose: Bool) {
        var result = (code: false, prose: false)
        for clause in clauses {
            for end in clause.imperativeMatches(of: CloudPRLexicon.codeChangeVerbs) {
                let object = clause.words[end..<min(end + 4, clause.words.count)]
                if object.contains(where: CloudPRLexicon.proseNouns.contains) { result.prose = true } else { result.code = true }
            }
        }
        return result
    }

    /// Analysis verbs ("explain", "audit") or a question ("why…", "how does…", "is there…", a trailing "?").
    private static func isReadOnlyRequest(_ clause: CloudInstructionClause) -> Bool {
        if clause.words.contains("why") || clause.opensQuestion { return true }
        if !clause.imperativeMatches(of: CloudPRLexicon.readOnlyVerbs).isEmpty { return true }
        return clause.asks && !clause.isPoliteRequest
    }
}

/// One clause of an instruction: lowercased words without apostrophes ("don't" → "dont"), split at
/// sentence punctuation, commas, dashes, and line breaks.
struct CloudInstructionClause: Equatable {
    enum Stance { case requested, declined }

    var words: [String] = []
    /// The clause ended with "?".
    var asks = false

    static func split(_ text: String) -> [CloudInstructionClause] {
        var clauses: [CloudInstructionClause] = []
        var current = CloudInstructionClause()
        var word = ""
        let chars = Array(text.lowercased())
        for (i, c) in chars.enumerated() {
            if c.isLetter || c.isNumber { word.append(c); continue }
            if c == "'" || c == "\u{2019}" { continue }
            if !word.isEmpty { current.words.append(word); word = "" }
            let atBreak = i + 1 == chars.count || chars[i + 1].isWhitespace
            guard c.isNewline || c == "\u{2014}" || c == "\u{2013}" || (atBreak && ".,;:!?".contains(c)) else { continue }
            current.asks = c == "?"
            if !current.words.isEmpty { clauses.append(current) }
            current = CloudInstructionClause()
        }
        if !word.isEmpty { current.words.append(word) }
        if !current.words.isEmpty { clauses.append(current) }
        return clauses
    }

    /// Start indices of `phrase` in this clause.
    func occurrences(of phrase: [String]) -> [Int] {
        guard !phrase.isEmpty, words.count >= phrase.count else { return [] }
        return (0...(words.count - phrase.count)).filter { words[$0..<$0 + phrase.count].elementsEqual(phrase) }
    }

    /// End indices (just past the phrase) of phrases used as a command.
    func imperativeMatches(of phrases: [[String]]) -> [Int] {
        phrases.flatMap { phrase in occurrences(of: phrase).filter(isImperative).map { $0 + phrase.count } }
    }

    /// "Fix…", "…and fix", "please fix", "can you fix", "we need to fix" — not "the fix", "how to fix", "why…".
    func isImperative(at i: Int) -> Bool {
        if opensQuestion { return false }
        guard i > 0 else { return true }
        let prev = words[i - 1], before = i > 1 ? words[i - 2] : ""
        switch prev {
        case "to": return CloudPRLexicon.toLeadIns.contains(before)
        case "you", "we": return CloudPRLexicon.requestModals.contains(before)
        case "should", "must": return before == "you" || before == "we"
        case "us": return before == "let"
        default: return CloudPRLexicon.leadIns.contains(prev)
        }
    }

    /// "Why…", "How does…", "Is there…", "Does this…", "Do we…" — but not "Do the migration".
    var opensQuestion: Bool {
        guard let first = words.first else { return false }
        if CloudPRLexicon.questionWords.contains(first) || CloudPRLexicon.questionAuxiliaries.contains(first) { return true }
        return first == "do" && words.count > 1 && CloudPRLexicon.subjects.contains(words[1])
    }

    /// "Can you make X configurable?" asks for work, not information.
    var isPoliteRequest: Bool {
        let rest = words.drop { $0 == "please" }
        guard let first = rest.first, rest.count > 1 else { return false }
        return CloudPRLexicon.requestModals.contains(first) && ["you", "we"].contains(rest[rest.startIndex + 1])
    }

    /// "read-only" about the task itself — not "make the field read-only" or "add a read-only flag".
    var declaresReadOnly: Bool {
        (occurrences(of: ["read", "only"]) + occurrences(of: ["readonly"])).contains { start in
            !words[..<start].indices.contains { k in
                CloudPRLexicon.readOnlyTargeters.contains(words[k]) && (k + 1 >= words.count || words[k + 1] != "sure")
            }
        }
    }

    /// "don't edit", "do not modify anything", "without changing any files", "no code changes" — not
    /// constraints on a code task like "don't change anything else" or "without changing behavior".
    var forbidsEdits: Bool {
        words.indices.contains { i in
            guard CloudPRLexicon.editNegations.contains(words[i]) || (words[i] == "not" && i > 0 && words[i - 1] == "do") else {
                return false
            }
            var j = i + 1
            while j < words.count, CloudPRLexicon.editFillers.contains(words[j]) { j += 1 }
            return j < words.count && CloudPRLexicon.editWords.contains(words[j]) && hasRepositoryObject(after: j + 1)
        }
    }

    /// Clause end, or an object meaning the whole repository ("anything", "the code") — not "anything else"
    /// or "any code paths".
    private func hasRepositoryObject(after start: Int) -> Bool {
        var j = start
        while j < words.count, CloudPRLexicon.objectFillers.contains(words[j]) { j += 1 }
        guard j < words.count else { return true }
        guard CloudPRLexicon.repositoryObjects.contains(words[j]) else { return false }
        return j + 1 == words.count || CloudPRLexicon.objectEnders.contains(words[j + 1])
    }

    /// Start indices of "PR", "PRs", "pull request(s)".
    var pullRequestMentions: [Int] {
        CloudPRLexicon.pullRequestNouns.flatMap(occurrences(of:))
    }

    /// "open a PR" / "as a PR" → requested; "no PR", "without a PR", "don't open a PR" → declined;
    /// a plain mention ("review PR 12") → nil.
    func pullRequestStance(at start: Int) -> Stance? {
        var j = start - 1
        while j >= 0, start - j <= 3, CloudPRLexicon.pullRequestFillers.contains(words[j]) { j -= 1 }
        guard j >= 0 else { return nil }
        if CloudPRLexicon.pullRequestNegations.contains(words[j]) { return .declined }
        guard CloudPRLexicon.pullRequestVerbs.contains(words[j]) else { return nil }
        return isNegated(before: j) ? .declined : .requested
    }

    /// "don't open", "do not open", "never open", "without opening", "no need to open" — not "don't forget to open".
    private func isNegated(before j: Int) -> Bool {
        let prev = j > 0 ? words[j - 1] : ""
        if CloudPRLexicon.verbNegations.contains(prev) { return true }
        guard prev == "to", j > 2, words[j - 2] == "need" || words[j - 2] == "needs" else { return false }
        return CloudPRLexicon.verbNegations.contains(words[j - 3]) || words[j - 3] == "no"
    }
}

private enum CloudPRLexicon {
    static let codeChangeVerbs: [[String]] = [
        "fix", "implement", "add", "refactor", "rename", "remove", "delete", "update", "migrate", "extract",
        "replace", "bump", "upgrade", "change", "modify", "revert", "optimize", "optimise",
    ].map { [$0] } + [
        ["wire", "up"], ["clean", "up"], ["hook", "up"], ["write", "tests"], ["write", "test"], ["write", "a", "test"],
        ["write", "unit", "tests"], ["write", "some", "tests"], ["write", "the", "tests"],
    ]
    static let readOnlyVerbs: [[String]] = [
        "explain", "summarize", "summarise", "audit", "review", "analyze", "analyse", "compare", "list", "describe",
        "investigate", "assess", "evaluate",
    ].map { [$0] } + [["tell", "me"], ["walk", "me", "through"], ["help", "me", "understand"]]
    /// Objects that make an edit verb a writing request ("add a paragraph", "fix the typos").
    static let proseNouns: Set<String> = [
        "sentence", "sentences", "paragraph", "paragraphs", "section", "sections", "example", "examples",
        "heading", "headings", "intro", "introduction", "conclusion", "summary", "caption", "captions",
        "citation", "citations", "quote", "quotes", "footnote", "footnotes", "bullet", "bullets", "wording",
        "phrasing", "tone", "prose", "typo", "typos", "grammar", "spelling", "punctuation", "transition",
        "transitions", "passage",
    ]
    /// Words before a verb that keep it a command: "…and fix", "please fix", "then add".
    static let leadIns: Set<String> = ["please", "pls", "and", "then", "also", "just", "now", "lets", "first"]
    /// Words before "to" that make the next verb a request: "need to fix", "want you to add".
    static let toLeadIns: Set<String> = [
        "need", "needs", "want", "wants", "have", "has", "like", "going", "try", "you", "me", "us", "time",
    ]
    static let requestModals: Set<String> = ["can", "could", "would", "will"]
    static let questionWords: Set<String> = ["why", "how", "what", "whats", "where", "wheres", "which", "who", "whose"]
    static let questionAuxiliaries: Set<String> = [
        "does", "did", "is", "are", "was", "were", "should", "doesnt", "didnt", "isnt", "arent",
    ]
    static let subjects: Set<String> = ["we", "you", "i", "they"]
    /// Words that make "read-only" describe something to build rather than the task.
    static let readOnlyTargeters: Set<String> = Set(codeChangeVerbs.compactMap { $0.count == 1 ? $0[0] : nil })
        .union(["make", "makes", "making", "made", "mark", "marks", "marked", "set", "sets"])
    static let editNegations: Set<String> = ["dont", "never", "without", "no"]
    static let editFillers: Set<String> = ["make", "making", "any", "code", "file", "repo", "need", "to", "want", "you"]
    static let editWords: Set<String> = [
        "edit", "edits", "editing", "modify", "modifying", "modifications", "change", "changes", "changing",
        "touch", "touching", "commit", "commits", "committing",
    ]
    static let objectFillers: Set<String> = ["the", "any", "to", "in", "of"]
    static let repositoryObjects: Set<String> = [
        "anything", "files", "code", "it", "them", "repo", "repository", "codebase", "source", "project",
    ]
    /// Words that may follow a repository object without narrowing it ("anything yet", "the code in…").
    static let objectEnders: Set<String> = ["and", "or", "just", "only", "please", "yet", "at", "in", "here", "for", "now", "whatsoever"]
    static let pullRequestNouns: [[String]] = [["pr"], ["prs"], ["pull", "request"], ["pull", "requests"]]
    static let pullRequestFillers: Set<String> = ["a", "an", "the", "any", "new", "draft", "separate", "single", "up", "me", "us"]
    static let pullRequestNegations: Set<String> = ["no", "without", "not"]
    static let pullRequestVerbs: Set<String> = [
        "open", "opening", "create", "creating", "make", "making", "submit", "submitting", "raise", "raising",
        "file", "filing", "send", "sending", "put", "putting", "prepare", "preparing", "as", "via",
    ]
    static let verbNegations: Set<String> = ["dont", "not", "never", "without", "avoid", "avoiding", "cannot", "cant"]
}
