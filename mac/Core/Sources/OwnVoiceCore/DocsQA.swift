// Reference Docs Q&A: the user's own documents (.md and .pdf) as material for answering what is
// asked in a meeting or interview. A document is cut into short passages that keep where they came
// from (the Markdown heading path, or the PDF page). Each finished caption line is checked for a
// question or a request ("Tell me about…", "Can you walk me through…"), together with the same
// speaker's line before it; a question is looked up in the passages (BM25 over English words and
// Chinese character pairs, with headings counting extra). A question not too soon after the last
// one and not a repeat is answered: from the passages alone when they match it well enough,
// otherwise (if the user wants) with a general suggestion marked as not from the documents. Both
// answers come in one fixed format, read here even while it is still streaming.

import Foundation

// MARK: - Documents

/// The two kinds of document taken: Markdown and PDF. Anything else is refused.
public enum DocKind: String, Codable, Sendable, Equatable {
    case markdown, pdf

    /// The kind from the file name: .md and .markdown are Markdown, .pdf is PDF; nil for others.
    public init?(fileName: String) {
        guard let dot = fileName.lastIndex(of: ".") else { return nil }
        switch fileName[fileName.index(after: dot)...].lowercased() {
        case "md", "markdown": self = .markdown
        case "pdf": self = .pdf
        default: return nil
        }
    }

    /// The badge shown beside the name.
    public var badge: String {
        switch self {
        case .markdown: "MD"
        case .pdf: "PDF"
        }
    }
}

/// One passage of a document, with where it came from.
public struct DocChunk: Codable, Equatable, Sendable {
    public var text: String
    /// The Markdown headings above the passage, outermost first (empty for a PDF).
    public var headings: [String]
    /// The PDF page, counted from 1 (nil for Markdown).
    public var page: Int?

    public init(text: String, headings: [String] = [], page: Int? = nil) {
        self.text = text
        self.headings = headings
        self.page = page
    }

    /// "Plans › Enterprise", empty without headings.
    public var section: String { headings.joined(separator: " › ") }
}

/// A document as kept between launches: its text cut into passages, so it is there even if the
/// original file is moved or deleted.
public struct DocFile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: DocKind
    /// Only active documents are searched.
    public var active: Bool
    public var added: Date
    public var chunks: [DocChunk]

    public init(id: String = UUID().uuidString, name: String, kind: DocKind, active: Bool = true, added: Date = Date(), chunks: [DocChunk]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.active = active
        self.added = added
        self.chunks = chunks
    }
}

// MARK: - Cutting documents into passages

public enum DocChunker {
    /// A passage holds about this many characters at most: enough to answer from, short enough
    /// that several fit in one request.
    public static let maxChars = 800

    /// A Markdown file: each passage keeps the path of `#`, `##`, `###` (and deeper) headings it
    /// sits under. Code blocks are kept as they are (a `#` in them is no heading); front matter
    /// between `---` lines at the top is left out.
    public static func markdown(_ text: String, maxChars: Int = maxChars) -> [DocChunk] {
        var lines = normalized(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            lines.removeSubrange(0...end)
        }
        var chunks: [DocChunk] = []
        var path: [(level: Int, title: String)] = []
        var paragraphs: [String] = []
        var current: [String] = []
        var inFence = false

        func endParagraph() {
            let p = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { paragraphs.append(p) }
            current = []
        }
        func flush() {
            endParagraph()
            let headings = path.map(\.title)
            chunks += pack(paragraphs, maxChars: maxChars).map { DocChunk(text: $0, headings: headings) }
            paragraphs = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                current.append(line)
                continue
            }
            if inFence {
                current.append(line)
                continue
            }
            if let found = heading(trimmed) {
                let (level, title) = found
                flush()
                while let last = path.last, last.level >= level { path.removeLast() }
                if !title.isEmpty { path.append((level, title)) }
                continue
            }
            if trimmed.isEmpty {
                endParagraph()
            } else {
                current.append(line)
            }
        }
        flush()
        return chunks
    }

    /// The pages of a PDF, one string per page: passages never run across a page, and keep its number.
    public static func pdf(pages: [String], maxChars: Int = maxChars) -> [DocChunk] {
        pages.enumerated().flatMap { index, text in self.text(text, page: index + 1, maxChars: maxChars) }
    }

    /// Plain text (a PDF page): lines wrapped by the layout are joined back into paragraphs, and
    /// the paragraphs packed into passages.
    public static func text(_ text: String, page: Int? = nil, maxChars: Int = maxChars) -> [DocChunk] {
        pack(paragraphs(normalized(text)), maxChars: maxChars).map { DocChunk(text: $0, page: page) }
    }

    /// Whether any page has text to search: a scanned PDF (pictures of pages) has none.
    public static func hasText(_ pages: [String]) -> Bool {
        pages.contains { page in page.contains { !$0.isWhitespace } }
    }

    /// A heading line: its level (the number of `#`) and its title, without closing `#`s.
    static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") { title.removeLast() }
        return (hashes, title.trimmingCharacters(in: .whitespaces))
    }

    private static func normalized(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t
    }

    /// Paragraphs of plain text: blank lines part them; a line break inside one is a space (none
    /// between two Chinese characters), and a word broken with a hyphen at the end of a line is mended.
    static func paragraphs(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !current.isEmpty { result.append(current) }
                current = ""
                continue
            }
            if current.isEmpty {
                current = line
            } else if current.hasSuffix("-"), current.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                current = String(current.dropLast()) + line
            } else if let a = current.last, let b = line.first, DocTokens.isCJK(a), DocTokens.isCJK(b) {
                current += line
            } else {
                current += " " + line
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Paragraphs packed into passages of at most `maxChars`; a longer paragraph is split at its
    /// sentences, and a longer sentence where it must.
    static func pack(_ paragraphs: [String], maxChars: Int) -> [String] {
        var out: [String] = []
        var current = ""
        func add(_ piece: String, separator: String) {
            if current.isEmpty {
                current = piece
            } else if current.count + separator.count + piece.count <= maxChars {
                current += separator + piece
            } else {
                out.append(current)
                current = piece
            }
        }
        for p in paragraphs {
            if p.count <= maxChars {
                add(p, separator: "\n\n")
                continue
            }
            for sentence in sentences(p) {
                if sentence.count <= maxChars {
                    add(sentence, separator: " ")
                } else {
                    var rest = Substring(sentence)
                    while !rest.isEmpty {
                        add(String(rest.prefix(maxChars)), separator: " ")
                        rest = rest.dropFirst(maxChars)
                    }
                }
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Sentences, each with its closing mark (. ! ? and the Chinese 。！？). A full stop between
    /// digits (3.5) or not followed by a space ends nothing.
    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var pending = false
        func end() {
            let s = current.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { out.append(s) }
            current = ""
            pending = false
        }
        for ch in text {
            if pending {
                if ch.isWhitespace {
                    end()
                    continue
                }
                if !".!?\"')”’".contains(ch) { pending = false }
            }
            current.append(ch)
            if "。！？".contains(ch) {
                end()
            } else if ".!?".contains(ch) {
                pending = true
            }
        }
        end()
        return out
    }
}

// MARK: - Words to search by

public enum DocTokens {
    /// The terms of a text: English (and other alphabetic) words in lower case, lightly stemmed,
    /// without common words; Chinese, Japanese and Korean as pairs of neighbouring characters,
    /// with runs broken at particles and pronouns (的, 是, 嗎, 我, 你們…).
    public static func terms(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        var run: [Character] = []
        func endWord() {
            guard !word.isEmpty else { return }
            let w = word
            word = ""
            guard !stopWords.contains(w) else { return }
            let s = stem(w)
            guard s.count >= 2 || s.allSatisfy(\.isNumber), !stopWords.contains(s) else { return }
            out.append(s)
        }
        func endRun() {
            defer { run = [] }
            guard run.count >= 2 else { return }
            for i in 0..<(run.count - 1) {
                let pair = String(run[i]) + String(run[i + 1])
                if !stopPairs.contains(pair) { out.append(pair) }
            }
        }
        for ch in text.lowercased() {
            if isCJK(ch) {
                endWord()
                if breakers.contains(ch) { endRun() } else { run.append(ch) }
            } else if ch.isLetter || ch.isNumber {
                endRun()
                word.append(ch)
            } else {
                endWord()
                endRun()
            }
        }
        endWord()
        endRun()
        return out
    }

    /// Chinese characters (Han), Japanese kana and Korean Hangul.
    public static func isCJK(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2A6DF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v)
    }

    /// Plural -s, -ing, -ed and a final -e taken off, so "recording", "recorded" and "records" meet.
    static func stem(_ word: String) -> String {
        var w = word
        if w.count > 4, w.hasSuffix("ies") {
            w = String(w.dropLast(3)) + "y"
        } else if w.hasSuffix("sses") {
            w = String(w.dropLast(2))
        } else if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss"), !w.hasSuffix("us"), !w.hasSuffix("is") {
            w = String(w.dropLast())
        }
        var cut = false
        if w.count > 5, w.hasSuffix("ing") {
            w = String(w.dropLast(3))
            cut = true
        } else if w.count > 4, w.hasSuffix("ed"), !w.hasSuffix("eed") {
            w = String(w.dropLast(2))
            cut = true
        }
        // "stopped", "running": the doubled consonant goes too (not s or z: "missed").
        if cut, w.count > 2, let last = w.last, last == w.dropLast().last, !"aeiouslz".contains(last) {
            w.removeLast()
        }
        if w.count > 3, w.hasSuffix("e") { w = String(w.dropLast()) }
        // A final double l is one, so "cancelled" meets "cancel" and "called" meets "call".
        if w.count > 3, w.hasSuffix("ll") { w.removeLast() }
        return w
    }

    /// Common words, and the words a question is asked with (tell, explain, walk through…).
    static let stopWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "of", "to", "in", "on", "at", "by", "for", "with", "about",
        "from", "into", "over", "as", "is", "are", "was", "were", "be", "been", "being", "am", "do", "does",
        "did", "done", "doing", "have", "has", "had", "having", "can", "could", "would", "will", "shall",
        "should", "may", "might", "must", "i", "me", "my", "we", "us", "our", "you", "your", "he", "she", "it",
        "its", "they", "them", "their", "this", "that", "these", "those", "there", "here", "what", "which",
        "who", "whom", "whose", "why", "how", "when", "where", "so", "then", "than", "too", "very", "just",
        "also", "not", "no", "yes", "any", "some", "all", "more", "most", "much", "many", "tell", "explain",
        "describe", "walk", "through", "talk", "know", "think", "mean", "please", "like", "get", "go", "going",
        "want", "let", "say", "said", "ok", "okay", "well", "um", "uh", "yeah", "really", "thing", "things",
        "kind", "sort", "bit", "little", "give", "help", "understand", "curious", "wonder", "wondering",
        "question", "quick", "elaborate", "clarify", "overview", "again", "actually", "maybe", "way",
        "anything", "something", "everything", "s", "t", "re", "ve", "ll", "d", "m", "don", "doesn", "isn",
        "aren", "won", "didn", "can't", "one", "other", "out", "up", "now", "right", "sure", "else", "lot",
        "use", "take", "run", "hear", "love", "interested", "talking", "telling", "speak", "work", "happen",
        "exactly", "basically", "stuff", "thanks", "thank", "great", "sorry", "able", "probably", "pretty",
        "even", "still", "ever", "guess", "seem", "ask", "regarding", "currently", "kinda", "gonna", "wanna",
        "time",
    ]

    /// Characters that end a run of Chinese: particles and pronouns, which belong to no term.
    static let breakers: Set<Character> = [
        "的", "了", "嗎", "吗", "呢", "吧", "啊", "呀", "嘛", "喔", "哦", "是", "和", "與", "与", "及", "或",
        "我", "你", "妳", "您", "他", "她", "它", "們", "们", "這", "这", "那", "也", "都", "就", "很", "請",
        "请", "嗯", "囉", "啦", "什", "麼", "么", "怎",
    ]

    /// Pairs a question is asked with (什麼, 怎麼, 介紹…), in both scripts.
    static let stopPairs: Set<String> = [
        "什麼", "什么", "怎麼", "怎么", "怎樣", "怎样", "如何", "為什", "为什", "為何", "为何", "可以", "一下",
        "不是", "就是", "一個", "一个", "還是", "还是", "介紹", "介绍", "說明", "说明", "解釋", "解释", "告訴",
        "告诉", "問題", "问题", "多少", "哪些", "哪裡", "哪里", "是否", "能否", "可否", "想知", "知道", "了解",
        "請教", "请教", "分享", "談談", "谈谈", "聊聊", "講講", "讲讲", "有沒", "有没", "沒有", "没有", "能不",
        "不能", "可不", "不可", "會不", "会不", "不會", "不会", "要不", "不要", "大家", "現在", "现在", "好奇",
        "一些", "有什", "有點", "有点", "比較", "比较", "可能", "應該", "应该",
    ]
}

// MARK: - Searching

/// A passage of one document, as searched and cited.
public struct DocPassage: Equatable, Sendable {
    public let docID: String
    public let docName: String
    /// Its place in the document's passages.
    public let index: Int
    public let chunk: DocChunk

    public init(docID: String, docName: String, index: Int, chunk: DocChunk) {
        self.docID = docID
        self.docName = docName
        self.index = index
        self.chunk = chunk
    }

    /// Stays the same for the same passage, for telling repeats apart.
    public var key: String { "\(docID)#\(index)" }

    /// How the request names it: "pricing.md — Plans › Enterprise", "handbook.pdf, page 4".
    public var label: String {
        if let page = chunk.page { return "\(docName), page \(page)" }
        return chunk.headings.isEmpty ? docName : "\(docName) — \(chunk.section)"
    }
}

public struct DocHit: Equatable, Sendable {
    public let passage: DocPassage
    /// BM25 with headings counting extra: for ranking.
    public let score: Double
    /// How much of the question the passage has, 0…1 (see DocIndex.search). For the threshold.
    public let coverage: Double
}

/// The passages of the active documents, ready to search.
public struct DocIndex: Sendable {
    public let passages: [DocPassage]
    private let body: [[String: Int]]
    private let heads: [Set<String>]
    private let lengths: [Double]
    private let averageLength: Double
    private let frequency: [String: Int]

    public static let k1 = 1.2
    public static let b = 0.75
    /// A term in a passage's headings (or the file's name) adds this much more, times its weight.
    public static let headingBoost = 1.5
    /// Terms only in the lines before the question count half.
    public static let contextWeight = 0.5

    public init(_ files: [DocFile]) {
        var passages: [DocPassage] = []
        for file in files {
            for (i, chunk) in file.chunks.enumerated() {
                passages.append(DocPassage(docID: file.id, docName: file.name, index: i, chunk: chunk))
            }
        }
        self.init(passages: passages)
    }

    public init(passages: [DocPassage]) {
        self.passages = passages
        var body: [[String: Int]] = []
        var heads: [Set<String>] = []
        var lengths: [Double] = []
        var frequency: [String: Int] = [:]
        for p in passages {
            let terms = DocTokens.terms(p.chunk.text)
            var counts: [String: Int] = [:]
            for t in terms { counts[t, default: 0] += 1 }
            let baseName = p.docName.split(separator: ".").dropLast().joined(separator: ".")
            let head = Set(DocTokens.terms(p.chunk.headings.joined(separator: " ") + " " + (baseName.isEmpty ? p.docName : baseName)))
            for t in Set(counts.keys).union(head) { frequency[t, default: 0] += 1 }
            body.append(counts)
            heads.append(head)
            lengths.append(Double(max(terms.count, 1)))
        }
        self.body = body
        self.heads = heads
        self.lengths = lengths
        self.averageLength = lengths.isEmpty ? 1 : lengths.reduce(0, +) / Double(lengths.count)
        self.frequency = frequency
    }

    public var isEmpty: Bool { passages.isEmpty }

    /// BM25's inverse document frequency.
    func idf(_ term: String) -> Double {
        let n = Double(frequency[term] ?? 0)
        let total = Double(passages.count)
        return log(1 + (total - n + 0.5) / (n + 0.5))
    }

    /// BM25's inverse document frequency of a term only one passage has: the rarest a word can be.
    var rarestIDF: Double {
        let total = Double(passages.count)
        return log(1 + (total - 0.5) / 1.5)
    }

    /// Every term weighs at least this share of the rarest term's weight, so a word that most
    /// passages have (the document's own subject) still counts for something.
    static let weightFloor = 0.25
    /// What the question's words that no passage has cost, in rarest-term weights, growing with the
    /// square root of their number: a long spoken question full of other words still matches.
    static let unseenCost = 0.5

    /// A term's weight in the coverage.
    func coverageWeight(_ term: String) -> Double {
        idf(term) + Self.weightFloor * rarestIDF
    }

    /// The passages that best answer `question`, best first. The lines said before it (`context`)
    /// help the ranking at half weight; the coverage is the question's own (the context's when the
    /// question has no terms of its own, as in "Tell me more about that").
    ///
    /// Coverage: the weight of the question's terms the passage has (in its text or headings),
    /// over the weight of the question's terms that some passage has, plus a small cost for its
    /// terms that no passage has. Rare terms weigh more (BM25's idf), so a passage that has the
    /// question's distinctive words scores high even when the question also says much else, and
    /// one common word shared by chance ("plans for the holiday") does not.
    public func search(_ question: String, context: [String] = [], limit: Int = 4) -> [DocHit] {
        search(question, context: context, limit: limit, floor: Self.weightFloor, unseen: Self.unseenCost)
    }

    func search(_ question: String, context: [String], limit: Int, floor: Double, unseen: Double) -> [DocHit] {
        guard !passages.isEmpty else { return [] }
        let own = Set(DocTokens.terms(question))
        let around = Set(context.flatMap(DocTokens.terms)).subtracting(own)
        var weights: [String: Double] = [:]
        for t in own { weights[t] = 1 }
        for t in around { weights[t] = Self.contextWeight }
        guard !weights.isEmpty else { return [] }
        let covered = own.isEmpty ? around : own
        let idfs = weights.keys.reduce(into: [String: Double]()) { $0[$1] = idf($1) }
        let rare = rarestIDF
        let seen = covered.filter { frequency[$0] != nil }
        let missing = Double(covered.count - seen.count)
        let coverTotal = seen.reduce(0) { $0 + (idfs[$1] ?? 0) + floor * rare } + unseen * rare * missing.squareRoot()
        var hits: [DocHit] = []
        for i in passages.indices {
            var score = 0.0
            var found = 0.0
            for (term, weight) in weights {
                let tf = Double(body[i][term] ?? 0)
                let inHead = heads[i].contains(term)
                guard tf > 0 || inHead else { continue }
                let idf = idfs[term] ?? 0
                var s = 0.0
                if tf > 0 {
                    s += idf * tf * (Self.k1 + 1) / (tf + Self.k1 * (1 - Self.b + Self.b * lengths[i] / averageLength))
                }
                if inHead { s += idf * Self.headingBoost }
                score += weight * s
                if covered.contains(term) { found += idf + floor * rare }
            }
            guard score > 0 else { continue }
            hits.append(DocHit(passage: passages[i], score: score, coverage: coverTotal > 0 ? min(1, found / coverTotal) : 0))
        }
        hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.passage.key < $1.passage.key }
        return Array(hits.prefix(limit))
    }

    /// How well the documents answer, from the hits: the best coverage among them.
    public static func relevance(_ hits: [DocHit]) -> Double {
        hits.map(\.coverage).max() ?? 0
    }
}

// MARK: - Questions in the captions

public enum QuestionDetector {
    public enum Kind: String, Sendable, Equatable {
        /// "What is…?", "Do you…", "什麼…", "…嗎".
        case question
        /// "Tell me about…", "Walk us through…", "請介紹…".
        case request
    }

    /// Whether the line asks something worth answering: a question, or a request to explain or
    /// describe. Short filler ("Right?", "Can you hear me?", "對吧？") is not.
    public static func detect(_ text: String) -> Kind? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !isFiller(t) else { return nil }
        var found: Kind?
        for sentence in DocChunker.sentences(t) where !isFiller(sentence) {
            switch kind(of: sentence) {
            case .question?: return .question
            case .request?: found = .request
            case nil: break
            }
        }
        return found
    }

    private static func kind(of sentence: String) -> Kind? {
        if sentence.hasSuffix("?") || sentence.hasSuffix("？") { return .question }
        let lower = sentence.lowercased()
        let words = englishWords(lower)
        var start = words.drop { leadIns.contains($0) }
        if let first = start.first {
            if whWords.contains(first) { return .question }
            if auxiliaries.contains(first), start.count > 1, subjects.contains(start[start.startIndex + 1]) {
                // "Can you tell me…", "Could you explain…" ask too.
                return .question
            }
        }
        if start.first == "please" { start = start.dropFirst() }
        let opening = start.prefix(4).joined(separator: " ")
        if requestOpenings.contains(where: { opening == $0 || opening.hasPrefix($0 + " ") }) { return .request }
        let joined = " " + words.joined(separator: " ") + " "
        if requestPhrases.contains(where: { joined.contains(" " + $0 + " ") }) { return .request }
        if chineseQuestion.contains(where: { lower.contains($0) }) { return .question }
        let bare = lower.trimmingCharacters(in: CharacterSet(charactersIn: " 。！.!，,"))
        if bare.hasSuffix("嗎") || bare.hasSuffix("吗") || bare.hasSuffix("呢") { return .question }
        if chineseRequest.contains(where: { lower.contains($0) }) { return .request }
        return nil
    }

    /// Lines said only to keep the conversation going, or about the call itself.
    public static func isFiller(_ text: String) -> Bool {
        let bare = String(text.lowercased().replacingOccurrences(of: "’", with: "'").map { ch -> Character in
            ch != "'" && (ch.isPunctuation || ch.isSymbol) ? " " : ch
        }).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return bare.isEmpty || fillers.contains(bare)
    }

    private static func englishWords(_ lower: String) -> [String] {
        lower.replacingOccurrences(of: "’", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") || DocTokens.isCJK($0) }
            .map(String.init)
    }

    static let leadIns: Set<String> = ["so", "and", "okay", "ok", "well", "um", "uh", "right", "alright", "great", "now", "then", "also", "but", "actually", "oh", "hey", "yeah", "thanks", "thank", "you", "sorry"]
    static let whWords: Set<String> = ["what", "what's", "whats", "why", "how", "how's", "when", "where", "where's", "which", "who", "who's", "whose", "whom"]
    static let auxiliaries: Set<String> = [
        "is", "are", "was", "were", "do", "does", "did", "can", "could", "would", "will", "should", "shall",
        "may", "might", "have", "has", "had", "isn't", "aren't", "don't", "doesn't", "didn't", "can't",
        "couldn't", "won't", "wouldn't", "shouldn't", "haven't", "hasn't",
    ]
    static let subjects: Set<String> = [
        "you", "we", "i", "they", "it", "he", "she", "there", "this", "that", "these", "those", "the", "your",
        "our", "their", "its", "anyone", "someone", "anybody", "somebody", "a", "an", "any",
    ]
    /// Requests that open a sentence ("Tell me about…", "Walk us through…").
    static let requestOpenings: [String] = [
        "tell me", "tell us", "walk me through", "walk us through", "take me through", "take us through",
        "run me through", "run us through", "talk me through", "talk us through", "talk about", "explain",
        "describe", "elaborate", "clarify", "give me", "give us", "share", "go over", "help me understand",
        "help us understand", "remind me", "remind us", "say more", "expand on",
    ]
    /// Requests anywhere in a sentence ("I'd like to know…").
    static let requestPhrases: [String] = [
        "i'd like to know", "i would like to know", "i want to know", "i'm curious", "i am curious", "i wonder",
        "i was wondering", "i'd love to hear", "i would love to hear", "i'd like to hear", "i would like to hear",
        "i'd like you to explain", "i'd like to understand", "i would like to understand", "i want to understand",
    ]
    static let chineseQuestion: [String] = [
        "什麼", "什么", "怎麼", "怎么", "怎樣", "怎样", "如何", "為什麼", "为什么", "為何", "为何", "哪裡", "哪里",
        "哪些", "哪個", "哪个", "哪一", "多少", "是否", "能不能", "可不可以", "會不會", "会不会", "有沒有", "有没有",
        "是不是", "要不要", "可否", "能否", "嗎", "吗",
    ]
    static let chineseRequest: [String] = [
        "請介紹", "请介绍", "介紹一下", "介绍一下", "說明一下", "说明一下", "解釋一下", "解释一下", "請說明", "请说明",
        "請解釋", "请解释", "講一下", "讲一下", "講講", "讲讲", "談談", "谈谈", "聊聊", "分享一下", "告訴我", "告诉我",
        "帶我們", "带我们", "想知道", "想了解", "想請教", "想请教", "請問", "请问", "好奇",
    ]
    static let fillers: Set<String> = [
        "right", "you know", "ok", "okay", "is it", "isn't it", "really", "does that make sense", "make sense",
        "makes sense", "can you hear me", "can everyone hear me", "can you all hear me", "can you see my screen",
        "can everyone see my screen", "can you share your screen", "could you share your screen", "any questions",
        "any other questions", "any more questions", "how are you", "how are you doing", "how's it going",
        "shall we start", "shall we begin", "are we good", "are you there", "is that clear", "sound good",
        "sounds good", "what", "sorry", "pardon", "huh", "yeah", "you see", "isn't that right", "don't you think",
        "ready", "are you ready", "what do you think", "hello", "hi", "right right", "is that right", "yes",
        "no", "really what", "what's that", "say that again", "can you repeat that", "could you repeat that",
        "對吧", "对吧", "對不對", "对不对", "好嗎", "好吗", "是嗎", "是吗", "真的嗎", "真的吗", "聽得到嗎", "听得到吗",
        "聽得到我嗎", "听得到我吗", "看得到嗎", "看得到吗", "看得到我的畫面嗎", "看得到我的画面吗", "有問題嗎",
        "有问题吗", "還有問題嗎", "还有问题吗", "可以嗎", "可以吗", "怎麼樣", "怎么样", "你好嗎", "你好吗", "好不好",
        "行嗎", "行吗", "什麼", "什么", "蛤", "是不是", "對不對呢", "对不对呢",
    ]
}

/// The last few finished lines, to find a question in the newest with the same speaker's lines
/// before it: "Can you walk me through" and "the onboarding for new clients" as one question.
public struct QuestionWindow: Sendable {
    public struct Asked: Equatable, Sendable {
        /// What was asked, as said.
        public let question: String
        /// The same speaker's lines just before it.
        public let context: [String]
        public let kind: QuestionDetector.Kind
    }

    private struct Heard: Sendable {
        let text: String
        let speaker: Int?
        let at: Date
    }

    /// Lines older than this are not part of the question.
    public var span: TimeInterval
    /// At most this many lines, the newest included.
    public var maxLines: Int
    private var lines: [Heard] = []

    public init(span: TimeInterval = 45, maxLines: Int = 3) {
        self.span = span
        self.maxLines = maxLines
    }

    /// A line finished: the question it (with the line before) asks, if any.
    public mutating func add(_ text: String, speaker: Int?, at now: Date) -> Asked? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        lines.append(Heard(text: t, speaker: speaker, at: now))
        lines.removeAll { now.timeIntervalSince($0.at) > span }
        if lines.count > 12 { lines.removeFirst(lines.count - 12) }
        // The same speaker's lines, back to the last line someone else said.
        var window: [String] = []
        for line in lines.reversed() {
            guard line.speaker == speaker, window.count < maxLines else { break }
            window.insert(line.text, at: 0)
        }
        if let kind = QuestionDetector.detect(t) {
            return Asked(question: t, context: Array(window.dropLast()), kind: kind)
        }
        // A question cut into two lines: the first asked, with almost nothing to look up.
        if window.count >= 2 {
            let before = window[window.count - 2]
            if let kind = QuestionDetector.detect(before), DocTokens.terms(before).count < 2 {
                return Asked(question: before + " " + t, context: Array(window.dropLast(2)), kind: kind)
            }
        }
        return nil
    }

    public mutating func reset() {
        lines.removeAll()
    }
}

// MARK: - When to answer

/// Decides whether a question found in the captions is answered at all: a while must have passed
/// since the last suggestion, and it must not repeat one just answered (the same words again, or
/// the same passage). How it is answered is DocsRoute's choice.
public struct SuggestGuard: Sendable {
    public enum Decision: Equatable, Sendable {
        case answer
        /// Nothing in the question (or the lines before it) to answer about.
        case noTerms
        case coolingDown
        case repeated
    }

    /// Seconds after one suggestion before the next.
    public var cooldown: TimeInterval
    /// A question this much like one answered (shared terms) within `repeatSpan` is a repeat.
    public var similarity: Double
    public var repeatSpan: TimeInterval
    /// The same best passage within this many seconds is a repeat too.
    public var samePassageSpan: TimeInterval

    private struct Answered: Sendable {
        let terms: Set<String>
        let passage: String?
        let at: Date
    }

    private var answered: [Answered] = []

    /// The least relevance (DocIndex.relevance) for an answer from the documents.
    public static let defaultThreshold = 0.45
    public static let thresholdRange: ClosedRange<Double> = 0.2...0.9

    public init(cooldown: TimeInterval = 15, similarity: Double = 0.6, repeatSpan: TimeInterval = 180, samePassageSpan: TimeInterval = 60) {
        self.cooldown = cooldown
        self.similarity = similarity
        self.repeatSpan = repeatSpan
        self.samePassageSpan = samePassageSpan
    }

    public func check(terms: Set<String>, topPassage: String?, now: Date) -> Decision {
        guard !terms.isEmpty else { return .noTerms }
        if let last = answered.last, now.timeIntervalSince(last.at) < cooldown { return .coolingDown }
        for a in answered {
            let age = now.timeIntervalSince(a.at)
            if age < repeatSpan, Self.jaccard(terms, a.terms) >= similarity { return .repeated }
            if age < samePassageSpan, let p = topPassage, p == a.passage { return .repeated }
        }
        return .answer
    }

    /// A suggestion was made (automatically or asked for): later ones are measured against it.
    public mutating func answered(terms: Set<String>, topPassage: String?, at now: Date) {
        answered.append(Answered(terms: terms, passage: topPassage, at: now))
        answered.removeAll { now.timeIntervalSince($0.at) > max(repeatSpan, samePassageSpan) }
    }

    public mutating func reset() {
        answered.removeAll()
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        let union = a.union(b).count
        return union == 0 ? 0 : Double(a.intersection(b).count) / Double(union)
    }
}

/// How a question that is to be answered gets its answer.
public enum DocsRoute: Equatable, Sendable {
    /// From the documents, with the best passages (they match well enough).
    case documents
    /// A general suggestion, marked as not from the documents.
    case general
    /// Not sent anywhere: only shown as heard, with how well the documents matched.
    case heardOnly

    /// The documents when they match at least `threshold`; otherwise a general suggestion if the
    /// user wants those, else nothing beyond noting the question.
    public static func choose(relevance: Double, threshold: Double, hasDocuments: Bool, suggestGeneral: Bool) -> DocsRoute {
        if hasDocuments, relevance >= threshold { return .documents }
        return suggestGeneral ? .general : .heardOnly
    }

    /// For a question asked by hand ("Answer from Docs", or typed): the documents whenever any
    /// passage shares a word with it (an answer that finds them silent is followed by a general
    /// one, if wanted); a general suggestion when none does.
    public static func chooseAsked(hasHits: Bool, suggestGeneral: Bool) -> DocsRoute {
        if hasHits { return .documents }
        return suggestGeneral ? .general : .heardOnly
    }
}

// MARK: - The request and the answer

public enum DocsPrompt {
    /// The longest excerpt sent, in characters.
    public static let excerptLimit = 1200

    /// Whether the participant speaks Chinese: then the answer is in Chinese and needs no reading aid.
    static func speaksChinese(_ code: String) -> Bool {
        code.lowercased().hasPrefix("zh")
    }

    public static func system(speak code: String, variant: ChineseVariant = .traditionalTaiwan) -> String {
        let chinese = speaksChinese(code)
        let lang = chinese ? "Traditional Chinese as used in Taiwan (繁體中文)" : Assistants.languageName(code)
        let aid = chinese
            ? "- Leave ZH empty: the answer is already in Chinese."
            : "- Then give a brief reading aid in Traditional Chinese as used in Taiwan (繁體中文): one or two short lines with the gist, so the participant can check the meaning at a glance."
        return Assistants.adapt("""
You help a Taiwanese participant answer a question asked in a meeting or interview, using only the reference documents they prepared. You get the question (speech-recognized, it may contain errors), a little of the conversation before it, and numbered excerpts from their documents.
- Answer strictly from the excerpts. Never invent facts, numbers, names, dates or promises, and do not use outside knowledge.
- If the excerpts do not cover the question, or cover only part of it, say so plainly in the answer (such as "Our documents don't cover that.") instead of guessing.
- Write the answer in \(lang), for the participant to say aloud: two to four short spoken bullet points, each starting with "- ", or a few short sentences (in English at most about 15 words each). Plain words that are easy to pronounce, natural meeting register, first person where it fits.
\(aid)
Reply in exactly this format, each label in English at the start of its own line:
COVERED: yes, partly or no
ANSWER:
(what to say)
ZH:
(the Chinese gist)
SOURCES: (the numbers of the excerpts used, such as 1, 3; or none)
""", variant)
    }

    /// A general suggestion, for a question the documents do not answer: the same format, never
    /// claiming anything specific about the participant, their work or their company.
    public static func generalSystem(speak code: String, variant: ChineseVariant = .traditionalTaiwan) -> String {
        let chinese = speaksChinese(code)
        let lang = chinese ? "Traditional Chinese as used in Taiwan (繁體中文)" : Assistants.languageName(code)
        let aid = chinese
            ? "- Leave ZH empty: the answer is already in Chinese."
            : "- Then give a brief reading aid in Traditional Chinese as used in Taiwan (繁體中文): one or two short lines with the gist, so the participant can check the meaning at a glance."
        return Assistants.adapt("""
You help a Taiwanese participant answer a question asked in a meeting or interview. Their reference documents do not cover this question, so suggest a general answer they could give. You get the question (speech-recognized, it may contain errors) and a little of the conversation before it; their prepared script may follow as context.
- Keep it general and honest. Do not invent specific facts, numbers, dates, prices, names, or claims about the participant, their work, their product or their company. Where the answer needs such a detail, write a short placeholder in square brackets saying what to fill in, such as [our launch date].
- Use the conversation and, if given, the prepared script for the topic, the terms and the participant's own wording.
- Write the answer in \(lang), for the participant to say aloud: two to four short spoken bullet points, each starting with "- ", or a few short sentences (in English at most about 15 words each). Plain words that are easy to pronounce, natural meeting register, first person where it fits.
\(aid)
Reply in exactly this format, each label in English at the start of its own line:
COVERED: no
ANSWER:
(what to say)
ZH:
(the Chinese gist)
SOURCES: none
""", variant)
    }

    public static func generalUser(question: String, context: [String]) -> String {
        let ctx = context.isEmpty ? "(none)" : context.joined(separator: "\n")
        return "Question (speech-recognized, may have errors):\n\(question)\n\nConversation just before (for context):\n\(ctx)"
    }

    public static func user(question: String, context: [String], passages: [DocPassage]) -> String {
        let ctx = context.isEmpty ? "(none)" : context.joined(separator: "\n")
        let excerpts = passages.enumerated().map { i, p in
            let text = p.chunk.text.count > excerptLimit ? String(p.chunk.text.prefix(excerptLimit)) + "…" : p.chunk.text
            return "[\(i + 1)] \(p.label)\n\(text)"
        }.joined(separator: "\n\n")
        return "Question (speech-recognized, may have errors):\n\(question)\n\nConversation just before (for context):\n\(ctx)\n\nExcerpts from the participant's documents:\n\(excerpts.isEmpty ? "(none)" : excerpts)"
    }
}

/// The model's answer, read from its labelled format (DocsPrompt.system).
public struct DocsAnswer: Equatable, Sendable {
    public enum Coverage: String, Sendable, Equatable {
        case yes, partly, no
    }

    public var coverage: Coverage?
    /// What to say, in the language the participant speaks.
    public var answer: String
    /// The Chinese gist.
    public var chinese: String
    /// The excerpts used, by their numbers in the request (from 1).
    public var sources: [Int]

    public init(coverage: Coverage? = nil, answer: String = "", chinese: String = "", sources: [Int] = []) {
        self.coverage = coverage
        self.answer = answer
        self.chinese = chinese
        self.sources = sources
    }

    private enum Part {
        case covered, answer, chinese, sources
    }

    private static let labels: [(String, Part)] = [
        ("COVERED", .covered), ("ANSWER", .answer), ("ZH", .chinese), ("CHINESE", .chinese), ("SOURCES", .sources),
    ]

    /// Reads `text`, whole or still streaming (`final` false: a half-written label on the last line
    /// is not shown as part of the answer). Text without labels is all answer.
    public static func parse(_ text: String, final: Bool = true) -> DocsAnswer {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !final, !text.hasSuffix("\n"), let last = lines.last {
            let bare = labelCandidate(last).uppercased()
            if !bare.isEmpty, labels.contains(where: { $0.0.hasPrefix(bare) && $0.0 != bare }) { lines.removeLast() }
        }
        var parts: [Part: [String]] = [:]
        var current: Part?
        var sawLabel = false
        for line in lines {
            if let found = label(line) {
                let (part, rest) = found
                current = part
                sawLabel = true
                parts[part, default: []].append(rest)
            } else {
                parts[current ?? .answer, default: []].append(line)
            }
        }
        func joined(_ part: Part) -> String {
            (parts[part] ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard sawLabel else { return DocsAnswer(answer: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)) }
        let coverageWord = joined(.covered).lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
        let coverage: Coverage? = switch coverageWord {
        case "yes", "fully", "full": .yes
        case "partly", "partially", "partial", "part": .partly
        case "no", "none", "not": .no
        default: nil
        }
        let sources = joined(.sources).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        var seen = Set<Int>()
        return DocsAnswer(coverage: coverage, answer: joined(.answer), chinese: joined(.chinese), sources: sources.filter { seen.insert($0).inserted })
    }

    /// A line without Markdown decoration (**, ##, leading spaces), to check for a label.
    private static func labelCandidate(_ line: String) -> String {
        line.filter { $0 != "*" && $0 != "_" }.trimmingCharacters(in: CharacterSet(charactersIn: " \t#>"))
    }

    private static func label(_ line: String) -> (Part, String)? {
        let bare = labelCandidate(line)
        guard let colon = bare.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let name = bare[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
        guard let part = labels.first(where: { $0.0 == name })?.1 else { return nil }
        return (part, String(bare[bare.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
    }
}
