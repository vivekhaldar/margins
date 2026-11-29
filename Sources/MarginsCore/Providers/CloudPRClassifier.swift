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
        let edits = editRequests(in: clauses)
        if let override = explicitOverride(in: clauses, editsCode: edits.code) { return override }
        if edits.code { return true }
        // A prose edit ("add a paragraph about…") may target the repo or the document: the context decides.
        if edits.prose { return nil }
        return clauses.contains(where: isReadOnlyRequest) ? false : nil
    }

    /// Read-only phrasing ("no PR", "read-only", "don't edit") wins over an explicit PR request ("open a PR").
    private static func explicitOverride(in clauses: [CloudInstructionClause], editsCode: Bool) -> Bool? {
        var requested = false
        for clause in clauses {
            if clause.declaresReadOnly { return false }
            switch clause.editBan {
            case .all?: return false
            // "Write tests but don't change the code" scopes the change rather than ruling it out.
            case .scoped?: if !editsCode { return false }
            case nil: break
            }
            for noun in clause.pullRequestMentions {
                switch clause.pullRequestStance(of: noun) {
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
    /// How much of the repository a "don't edit …" phrase rules out.
    enum EditBan { case all, scoped }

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

    /// "Fix…", "…and fix", "please fix", "can you fix", "we need to fix" — not "the fix", "how to fix", "why…",
    /// or an embedded question like "tell me what we should fix" / "whether we need to migrate".
    func isImperative(at i: Int) -> Bool {
        if opensQuestion { return false }
        guard i > 0 else { return true }
        let prev = words[i - 1], before = i > 1 ? words[i - 2] : ""
        let requested: Bool
        switch prev {
        case "to": requested = CloudPRLexicon.toLeadIns.contains(before)
        case "you", "we": requested = CloudPRLexicon.requestModals.contains(before) || before == "sure"
        case "should", "must": requested = before == "you" || before == "we"
        case "us": return before == "let"
        default: return CloudPRLexicon.leadIns.contains(prev)
        }
        return requested && !words[max(0, i - 4)..<i].contains(where: CloudPRLexicon.embeddedQuestionWords.contains)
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

    /// "Read-only", "read-only please", "stay read-only", "keep it read-only", "work in read-only mode", "do a
    /// read-only pass over…" — not a code term like "a read-only folder", "read-only task cards", "make the field
    /// read-only", or "in read-only mode, …".
    var declaresReadOnly: Bool {
        let spans = occurrences(of: ["read", "only"]).map { $0..<$0 + 2 } + occurrences(of: ["readonly"]).map { $0..<$0 + 1 }
        return spans.contains(where: isTaskLevelReadOnly)
    }

    private func isTaskLevelReadOnly(_ span: Range<Int>) -> Bool {
        var p = span.lowerBound - 1, prepositional = false
        while p >= 0, CloudPRLexicon.readOnlyModifiers.contains(words[p]) {
            prepositional = prepositional || words[p] == "in"
            p -= 1
        }
        let q = span.upperBound
        guard p >= 0 else { return !prepositional && endsReadOnlyDeclaration(at: q) }
        if CloudPRLexicon.readOnlyActivityLeads.contains(words[p]), q < words.count, CloudPRLexicon.readOnlyActivities.contains(words[q]) {
            return isImperative(at: p) && (q + 1 == words.count || CloudPRLexicon.readOnlyActivityFollowers.contains(words[q + 1]))
        }
        guard isReadOnlyLead(at: p) else { return false }
        let r = q < words.count && words[q] == "mode" ? q + 1 : q
        return r == words.count || CloudPRLexicon.readOnlyTails.contains(words[r])
    }

    /// "Read-only", "Read-only please", "Read-only for now", "Read-only this time" — not "Read-only task cards…".
    private func endsReadOnlyDeclaration(at q: Int) -> Bool {
        let rest = words[q...]
        return rest.isEmpty || ["please", "pls"].contains(rest[q]) || rest.starts(with: ["for", "now"]) || rest.starts(with: ["this", "time"])
    }

    /// "stay", "work (in)", "keep it", or "treat this as" used as a command.
    private func isReadOnlyLead(at p: Int) -> Bool {
        if CloudPRLexicon.readOnlyLeadVerbs.contains(words[p]) { return isImperative(at: p) }
        guard p > 0, CloudPRLexicon.readOnlyLeadPronouns.contains(words[p]), ["keep", "treat"].contains(words[p - 1]) else {
            return false
        }
        return isImperative(at: p - 1)
    }

    /// `.all` for "don't edit", "do not modify anything", "without changing any files", "no code changes";
    /// `.scoped` for "don't change the code", "without touching anything in Sources", or "don't fix it (yet)", which
    /// may just scope a test-writing task. Constraints like "don't change anything else" or "without changing
    /// behavior" are nil.
    var editBan: EditBan? {
        var result: EditBan?
        for i in words.indices where CloudPRLexicon.editNegations.contains(words[i]) || (words[i] == "not" && i > 0 && words[i - 1] == "do") {
            var j = i + 1
            while j < words.count, CloudPRLexicon.editFillers.contains(words[j]) { j += 1 }
            guard j < words.count, let ban = banScope(ofNegatedWordAt: j) else { continue }
            if ban == .all { return .all }
            result = ban
        }
        return result
    }

    private func banScope(ofNegatedWordAt j: Int) -> EditBan? {
        if CloudPRLexicon.editWords.contains(words[j]) { return banScope(after: j + 1) }
        guard CloudPRLexicon.workVerbs.contains(words[j]) else { return nil }
        var k = j + 1
        if k < words.count, ["it", "them", "anything", "this", "that"].contains(words[k]) { k += 1 }
        return k == words.count || CloudPRLexicon.objectEnders.contains(words[k]) ? .scoped : nil
    }

    /// Clause end or a whole-repository object ("anything", "any files") → `.all`; "the code", "the source", or an
    /// object narrowed by "in…"/"under…" → `.scoped`; anything else ("anything else", "behavior") → nil.
    private func banScope(after start: Int) -> EditBan? {
        var j = start
        while j < words.count, CloudPRLexicon.objectFillers.contains(words[j]) { j += 1 }
        guard j < words.count else { return .all }
        let ban: EditBan
        if CloudPRLexicon.repositoryObjects.contains(words[j]) {
            ban = .all
        } else if CloudPRLexicon.scopedObjects.contains(words[j]) {
            ban = .scoped
        } else {
            return nil
        }
        guard j + 1 < words.count else { return ban }
        if CloudPRLexicon.narrowingWords.contains(words[j + 1]) { return .scoped }
        return CloudPRLexicon.objectEnders.contains(words[j + 1]) ? ban : nil
    }

    /// Word ranges of "PR", "PRs", "pull request(s)".
    var pullRequestMentions: [Range<Int>] {
        CloudPRLexicon.pullRequestNouns.flatMap { noun in occurrences(of: noun).map { $0..<$0 + noun.count } }
    }

    /// "open a PR", "send it as a PR" → requested; "no PR", "skip the PR", "don't open/want a PR", "no need for a
    /// PR", "PR not needed" → declined; mentions like "the open PR", "a PR reviewer", "via PR 42", "tasks that
    /// have no PR" → nil.
    func pullRequestStance(of noun: Range<Int>) -> Stance? {
        let tail = words[noun.upperBound..<min(noun.upperBound + 3, words.count)]
        if tail.contains(where: CloudPRLexicon.dismissals.contains)
            || (tail.contains(where: ["not", "isnt", "arent"].contains) && tail.contains(where: CloudPRLexicon.necessities.contains)) {
            return .declined
        }
        if let next = tail.first, CloudPRLexicon.pullRequestCompounds.contains(next) { return nil }
        var j = noun.lowerBound - 1
        while j >= 0, noun.lowerBound - j <= 3, CloudPRLexicon.pullRequestFillers.contains(words[j]) { j -= 1 }
        return j >= 0 ? stance(ofWordAt: j, before: noun.lowerBound) : nil
    }

    private func stance(ofWordAt j: Int, before noun: Int) -> Stance? {
        switch words[j] {
        case "no", "without", "not": return describesSituation(before: j) ? nil : .declined
        case "skip", "skipping": return isNegated(before: j) ? .requested : .declined
        case "need", "needs", "want", "wants", "require", "requires": return isNegated(before: j) ? .declined : nil
        case "for": return j > 1 && words[j - 1] == "need" && (words[j - 2] == "no" || isNegated(before: j - 1)) ? .declined : nil
        case "as", "via": return j + 1 < noun && ["a", "an"].contains(words[j + 1]) ? .requested : nil
        case let verb where CloudPRLexicon.pullRequestVerbs.contains(verb):
            if isNegated(before: j) { return .declined }
            return isImperative(at: j) ? .requested : nil
        default: return nil
        }
    }

    /// "a task has no PR", "for tasks without a PR" — but a clause-initial "with no PR" still declines.
    private func describesSituation(before j: Int) -> Bool {
        (max(0, j - 2)..<j).contains { k in CloudPRLexicon.situationalWords.contains(words[k]) && !(k == 0 && words[k] == "with") }
    }

    /// "don't open", "do not open", "never open", "without opening", "no need to open" — not "don't forget to
    /// open" or "there's no open PR".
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
    /// Verbs for doing the work itself: "diagnose it but don't fix it" rules out the change, while "don't remove
    /// it" only limits one.
    static let workVerbs: Set<String> = ["fix", "implement", "refactor", "patch", "resolve", "solve"]
    static let readOnlyVerbs: [[String]] = [
        "explain", "summarize", "summarise", "audit", "review", "analyze", "analyse", "compare", "list", "describe",
        "investigate", "assess", "evaluate",
    ].map { [$0] } + [
        ["tell", "me"], ["walk", "me", "through"], ["help", "me", "understand"], ["check", "whether"], ["check", "if"],
    ]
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
        "need", "needs", "want", "wants", "have", "has", "like", "going", "try", "you", "me", "us", "time", "sure",
        "forget", "remember",
    ]
    static let requestModals: Set<String> = ["can", "could", "would", "will"]
    /// Words that turn a following "we should…" / "need to…" into an embedded question.
    static let embeddedQuestionWords: Set<String> = [
        "what", "whats", "whether", "if", "which", "where", "how", "why", "when", "anything", "something", "things",
        "whatever",
    ]
    static let questionWords: Set<String> = ["why", "how", "what", "whats", "where", "wheres", "which", "who", "whose"]
    static let questionAuxiliaries: Set<String> = [
        "does", "did", "is", "are", "was", "were", "should", "doesnt", "didnt", "isnt", "arent",
    ]
    static let subjects: Set<String> = ["we", "you", "i", "they"]
    static let readOnlyModifiers: Set<String> = [
        "strictly", "purely", "fully", "completely", "totally", "entirely", "just", "please", "a", "an", "as", "in",
    ]
    static let readOnlyLeadVerbs: Set<String> = ["stay", "be", "remain", "work", "operate", "run", "act", "go", "keep"]
    static let readOnlyLeadPronouns: Set<String> = ["it", "this", "things", "everything"]
    /// Words after "stay read-only" that keep it about the task: "stay read-only and…", "keep it read-only here".
    static let readOnlyTails: Set<String> = ["and", "but", "then", "please", "pls", "for", "here", "while", "until", "so", "again"]
    /// "Do a read-only pass over…", "run a read-only audit of…".
    static let readOnlyActivityLeads: Set<String> = ["do", "run", "perform", "take", "make", "give", "start"]
    static let readOnlyActivities: Set<String> = [
        "pass", "review", "run", "analysis", "investigation", "audit", "look", "session", "exploration", "check",
    ]
    static let readOnlyActivityFollowers: Set<String> = [
        "over", "of", "on", "at", "into", "through", "across", "and", "for", "please", "first", "to", "here",
    ]
    static let editNegations: Set<String> = ["dont", "never", "without", "no"]
    static let editFillers: Set<String> = ["make", "making", "any", "code", "file", "repo", "need", "to", "want", "you"]
    static let editWords: Set<String> = [
        "edit", "edits", "editing", "modify", "modifying", "modifications", "change", "changes", "changing",
        "touch", "touching", "commit", "commits", "committing",
    ]
    static let objectFillers: Set<String> = ["the", "any", "to", "in", "of"]
    static let repositoryObjects: Set<String> = ["anything", "files", "it", "them", "repo", "repository", "codebase", "project"]
    static let scopedObjects: Set<String> = ["code", "source", "sources", "implementation"]
    /// Words that may follow a repository object without narrowing it ("anything yet", "the code in…").
    static let objectEnders: Set<String> = ["and", "or", "just", "only", "please", "yet", "here", "for", "now", "whatsoever"]
    /// Words that narrow a repository object to part of it: "anything in Sources", "any files under Tests".
    static let narrowingWords: Set<String> = ["in", "at", "under", "inside", "within", "outside", "from"]
    static let pullRequestNouns: [[String]] = [["pr"], ["prs"], ["pull", "request"], ["pull", "requests"]]
    static let pullRequestFillers: Set<String> = ["a", "an", "the", "any", "new", "draft", "separate", "single", "up", "me", "us"]
    /// Nouns that make "PR" a modifier rather than the thing to create: "a PR reviewer", "the PR description".
    static let pullRequestCompounds: Set<String> = [
        "reviewer", "reviewers", "review", "reviews", "description", "descriptions", "comment", "comments", "title",
        "number", "body", "author", "template", "link", "url", "branch", "checks", "status", "feedback", "thread", "threads",
        "queue",
    ]
    static let dismissals: Set<String> = ["unnecessary", "unneeded"]
    /// Words before "no"/"without" that describe a situation rather than decline a PR: "a task has no PR",
    /// "when there's no PR", "for tasks without a PR".
    static let situationalWords: Set<String> = [
        "theres", "there", "is", "are", "was", "were", "isnt", "arent", "has", "have", "had", "having", "hasnt", "with",
        "when", "if", "whether", "where", "that", "which", "for", "on", "in", "of", "from", "by", "at",
    ]
    static let necessities: Set<String> = ["needed", "necessary", "required", "wanted"]
    static let pullRequestVerbs: Set<String> = [
        "open", "opening", "create", "creating", "make", "making", "submit", "submitting", "raise", "raising",
        "file", "filing", "send", "sending", "put", "putting", "prepare", "preparing",
    ]
    static let verbNegations: Set<String> = ["dont", "not", "never", "without", "avoid", "avoiding", "cannot", "cant"]
}
