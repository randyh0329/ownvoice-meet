// Reference Docs Q&A, the app's side. Documents come from a file picker or are dropped on the
// Docs Q&A window: Markdown is read as UTF-8 text, a PDF page by page with PDFKit. Both are cut
// into passages (DocsQA.swift in OwnVoiceCore) and kept in Application Support/OwnVoice Meet/docs,
// so they are still there next launch even if the originals are moved. Each finished caption line
// (listening, Live Translate, or the demo) is checked for a question; one the active documents
// answer well enough goes to the text model with the best passages, and its answer streams into a
// card. "Answer from Docs" on a caption line, and a question typed in the window, skip the checks.

import AppKit
import Foundation
import Observation
import OwnVoiceCore
import PDFKit
import UniformTypeIdentifiers

// MARK: - The documents

@MainActor
@Observable
final class DocsLibrary {
    /// Oldest first.
    private(set) var files: [DocFile] = []
    /// Files still being read (a long PDF takes a moment).
    private(set) var reading = 0
    /// What the last files added came to: a file refused, a PDF with no text.
    private(set) var message = ""
    private(set) var messageIsError = false
    /// The Manage Docs popover, and the question before Clear All.
    var managing = false
    var clearPrompt = false
    /// A file is being dragged over the window.
    var dropTargeted = false
    /// The active documents, ready to search; built again when they change.
    @ObservationIgnored private var cachedIndex: DocIndex?

    init() {
        files = DocsStore.loadAll()
    }

    var activeCount: Int { files.filter(\.active).count }

    /// The passages of the active documents.
    var index: DocIndex {
        if let cachedIndex { return cachedIndex }
        let built = DocIndex(files.filter(\.active))
        cachedIndex = built
        return built
    }

    /// Reads the files and keeps the ones that can be used. A file with the name of one already
    /// added replaces it (an updated version), keeping whether it is active.
    func add(_ urls: [URL]) {
        message = ""
        messageIsError = false
        for url in urls {
            let name = url.lastPathComponent
            guard let kind = DocKind(fileName: name) else {
                note(String(localized: "\(name) was not added: only Markdown (.md) and PDF (.pdf) files can be used."), error: true)
                continue
            }
            reading += 1
            Task {
                let result = await Task.detached { DocsReader.read(url, kind: kind) }.value
                reading -= 1
                switch result {
                case .success(var file):
                    if let i = files.firstIndex(where: { $0.name == file.name }) {
                        file.active = files[i].active
                        DocsStore.remove(files[i].id)
                        files[i] = file
                    } else {
                        files.append(file)
                    }
                    DocsStore.save(file)
                    cachedIndex = nil
                    note(String(localized: "Added \(file.name)."), error: false)
                case .failure(let failure):
                    note(failure.message, error: true)
                }
            }
        }
    }

    /// The file picker: Markdown and PDF files, several at once.
    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md"), UTType(filenameExtension: "markdown"), UTType.pdf].compactMap { $0 }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = String(localized: "Choose Markdown (.md) or PDF files to answer questions from.")
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    func setActive(_ id: String, _ active: Bool) {
        guard let i = files.firstIndex(where: { $0.id == id }), files[i].active != active else { return }
        files[i].active = active
        DocsStore.save(files[i])
        cachedIndex = nil
    }

    func remove(_ id: String) {
        files.removeAll { $0.id == id }
        DocsStore.remove(id)
        cachedIndex = nil
    }

    func clearAll() {
        for file in files { DocsStore.remove(file.id) }
        files = []
        cachedIndex = nil
        message = ""
    }

    /// Several files dropped at once each add their line.
    private func note(_ text: String, error: Bool) {
        message = message.isEmpty ? text : message + "\n" + text
        if error { messageIsError = true }
    }
}

/// Reading a document into passages, off the main thread.
enum DocsReader {
    struct Failure: Error, Sendable {
        let message: String
    }

    static func read(_ url: URL, kind: DocKind) -> Result<DocFile, Failure> {
        let name = url.lastPathComponent
        let chunks: [DocChunk]
        switch kind {
        case .markdown:
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                return .failure(Failure(message: String(localized: "\(name) could not be read: a Markdown file must be UTF-8 text.")))
            }
            chunks = DocChunker.markdown(text)
        case .pdf:
            guard let pdf = PDFDocument(url: url) else {
                return .failure(Failure(message: String(localized: "\(name) could not be opened as a PDF.")))
            }
            guard !pdf.isLocked else {
                return .failure(Failure(message: String(localized: "\(name) is protected with a password: open it, save a copy without one, and add that.")))
            }
            let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
            guard DocChunker.hasText(pages) else {
                return .failure(Failure(message: String(localized: "\(name) has no text to search: it looks like a scanned PDF (pictures of the pages). Use a PDF with selectable text, or run text recognition on it first.")))
            }
            chunks = DocChunker.pdf(pages: pages)
        }
        guard !chunks.isEmpty else {
            return .failure(Failure(message: String(localized: "\(name) has no text to search.")))
        }
        return .success(DocFile(name: name, kind: kind, chunks: chunks))
    }
}

/// Each document as a JSON file in Application Support/OwnVoice Meet/docs.
enum DocsStore {
    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OwnVoice Meet")
            .appendingPathComponent("docs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func url(_ id: String) -> URL {
        folder.appendingPathComponent(id).appendingPathExtension("json")
    }

    static func loadAll() -> [DocFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DocFile.self, from: $0) } }
            .sorted { $0.added < $1.added }
    }

    static func save(_ file: DocFile) {
        if let data = try? JSONEncoder().encode(file) { try? data.write(to: url(file.id), options: .atomic) }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: url(id))
    }
}

// MARK: - Questions and answers

/// One question and its answer, a card in the Docs Q&A window.
struct DocsCard: Identifiable, Equatable {
    let id: Int
    let question: String
    let asked: Date
    /// Found in the captions (else asked by hand).
    let automatic: Bool
    /// The passages sent with the question, numbered from 1 in the request.
    let passages: [DocPassage]
    var answer = DocsAnswer()
    var working = true
    /// A failed request, or why nothing was asked (no documents, nothing matching).
    var note = ""
    var failed = false

    /// The passages the answer names; when it names none (and does not say the documents miss
    /// the question), all that were sent.
    var cited: [DocPassage] {
        let named = answer.sources.compactMap { n in passages.indices.contains(n - 1) ? passages[n - 1] : nil }
        if !named.isEmpty || working || answer.coverage == .no { return named }
        return passages
    }

    /// The answer and its Chinese, for the clipboard.
    var copyText: String {
        answer.chinese.isEmpty ? answer.answer : answer.answer + "\n\n" + answer.chinese
    }
}

/// The Docs Q&A window's own state: this session's cards (newest first), the question being
/// typed, the passages opened under a card, and what decides when to answer on its own.
@MainActor
@Observable
final class DocsAssistant {
    private(set) var cards: [DocsCard] = []
    var input = ""
    /// "card-passage" keys of the excerpts shown under their citation.
    private(set) var expanded: Set<String> = []
    @ObservationIgnored var window = QuestionWindow()
    @ObservationIgnored var guardrail = SuggestGuard()
    /// The demo's lines come every few seconds: no cooldown there, only repeats are held back.
    @ObservationIgnored var demoGuardrail = SuggestGuard(cooldown: 0)
    @ObservationIgnored private var nextID = 1

    /// The window keeps this many cards.
    static let maxCards = 50

    var working: Bool { cards.contains(where: \.working) }

    func open(question: String, automatic: Bool, passages: [DocPassage]) -> Int {
        let id = nextID
        nextID += 1
        cards.insert(DocsCard(id: id, question: question, asked: Date(), automatic: automatic, passages: passages), at: 0)
        if cards.count > Self.maxCards { cards.removeLast(cards.count - Self.maxCards) }
        return id
    }

    /// The answer so far, while it streams.
    func streamed(_ id: Int, _ text: String) {
        guard let i = cards.firstIndex(where: { $0.id == id }), cards[i].working else { return }
        cards[i].answer = DocsAnswer.parse(text, final: false)
    }

    func finished(_ id: Int, _ text: String, variant: ChineseVariant) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        var answer = DocsAnswer.parse(text)
        answer.chinese = variant.fix(answer.chinese)
        cards[i].answer = answer
        cards[i].working = false
        if answer.answer.isEmpty {
            cards[i].note = String(localized: "The model returned nothing.")
            cards[i].failed = true
        }
    }

    func stopped(_ id: Int, note: String, failed: Bool) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].working = false
        cards[i].note = note
        cards[i].failed = failed
    }

    func isExpanded(_ card: Int, _ passage: DocPassage) -> Bool {
        expanded.contains("\(card)-\(passage.key)")
    }

    func toggleExcerpt(_ card: Int, _ passage: DocPassage) {
        let key = "\(card)-\(passage.key)"
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
    }

    /// Cards still streaming stay; the rest go.
    func clearHistory() {
        cards.removeAll { !$0.working }
        expanded.removeAll()
    }

    /// Whether a question found in the captions should be answered (SuggestGuard), and if so it
    /// is counted as answered.
    func admit(terms: Set<String>, hits: [DocHit], threshold: Double, demo: Bool) -> Bool {
        var rules = demo ? demoGuardrail : guardrail
        rules.threshold = threshold
        let now = Date()
        let top = hits.first?.passage.key
        guard rules.check(terms: terms, relevance: DocIndex.relevance(hits), topPassage: top, now: now) == .answer else { return false }
        rules.answered(terms: terms, topPassage: top, at: now)
        if demo { demoGuardrail = rules } else { guardrail = rules }
        return true
    }
}

extension AppModel {
    /// A caption line finished (listening, Live Translate or the demo): with the same speaker's
    /// line before it, does it ask something the active documents answer? Then the answer is
    /// suggested, unless auto-suggest is paused, another is still being written, or it is too soon
    /// after the last or repeats it. The demo looks in its own sample document and plays ready
    /// answers, with no network.
    func docsLineFinished(_ id: Int) {
        guard let line = book.line(id), let asked = docsQA.window.add(line.heard, speaker: line.speaker, at: Date()),
              settings.docsAutoSuggest else { return }
        let demo = demoRunning
        let demoReply = demo ? Demo.docsReplies[asked.question] ?? Demo.docsReplies[line.heard] : nil
        if demo, demoReply == nil { return }
        if !demo, docsQA.working { return }
        let index = demo ? DocIndex([Demo.docsFile]) : docs.index
        guard !index.isEmpty else { return }
        let hits = index.search(asked.question, context: asked.context)
        let own = Set(DocTokens.terms(asked.question))
        let terms = own.isEmpty ? Set(asked.context.flatMap(DocTokens.terms)) : own
        guard docsQA.admit(terms: terms, hits: hits, threshold: settings.docsThreshold, demo: demo) else { return }
        if let demoReply {
            playDemoAnswer(asked.question, demoReply, hits: hits)
        } else {
            askDocs(asked.question, context: asked.context, hits: hits, automatic: true)
        }
    }

    /// "Answer from Docs" on a caption line: answered whatever the checks say, even while
    /// auto-suggest is paused.
    func answerFromDocs(line id: Int) {
        guard let line = book.line(id) else { return }
        if demoRunning, let reply = Demo.docsReplies[line.heard] {
            playDemoAnswer(line.heard, reply, hits: DocIndex([Demo.docsFile]).search(line.heard))
            return
        }
        askManually(line.heard, context: book.context(before: id, count: 3))
    }

    /// The question typed in the Docs Q&A window.
    func askDocsTyped() {
        let question = docsQA.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        docsQA.input = ""
        askManually(question, context: Array(recentLines.suffix(3)))
    }

    private func askManually(_ question: String, context: [String]) {
        let index = docs.index
        guard !index.isEmpty else {
            let id = docsQA.open(question: question, automatic: false, passages: [])
            let note = docs.files.isEmpty
                ? String(localized: "Add a Markdown or PDF document first (Manage Docs).")
                : String(localized: "Every document is turned off: turn one on in Manage Docs.")
            docsQA.stopped(id, note: note, failed: false)
            return
        }
        let hits = index.search(question, context: context)
        // Asked by hand: the same question found in the captions a moment later is not answered again.
        let own = Set(DocTokens.terms(question))
        docsQA.guardrail.answered(terms: own.isEmpty ? Set(context.flatMap(DocTokens.terms)) : own, topPassage: hits.first?.passage.key, at: Date())
        askDocs(question, context: context, hits: hits, automatic: false)
    }

    /// The question and the best passages to the text model; the answer streams into a new card.
    private func askDocs(_ question: String, context: [String], hits: [DocHit], automatic: Bool) {
        let passages = hits.map(\.passage)
        let id = docsQA.open(question: question, automatic: automatic, passages: passages)
        guard !passages.isEmpty else {
            docsQA.stopped(id, note: String(localized: "Nothing in your documents matches this question."), failed: false)
            return
        }
        let s = settings
        let model: TextModel
        do { model = try makeTextModel(s) } catch {
            docsQA.stopped(id, note: error.localizedDescription, failed: true)
            return
        }
        let system = Prompts.withGlossary(DocsPrompt.system(speak: s.speakLanguage, variant: s.chinese), glossary: s.glossary)
        let user = DocsPrompt.user(question: question, context: context, passages: passages)
        Task {
            do {
                let reply = try await model.stream(system: system, user: user, script: "", maxTokens: 1200) { soFar in
                    Task { @MainActor in self.docsQA.streamed(id, soFar) }
                }
                addTokens(model.id, reply.tokens)
                docsQA.finished(id, reply.text, variant: s.chinese)
            } catch {
                docsQA.stopped(id, note: error.localizedDescription, failed: true)
            }
        }
    }

    /// The demo's ready answer, streamed in as a model's would be: no keys, network or usage.
    private func playDemoAnswer(_ question: String, _ reply: Demo.DocsReply, hits: [DocHit]) {
        let id = docsQA.open(question: question, automatic: true, passages: hits.prefix(1).map(\.passage))
        let variant = settings.chinese
        let text = reply.text(variant)
        Task {
            let chars = Array(text)
            for end in stride(from: 6, to: chars.count, by: 6) {
                docsQA.streamed(id, String(chars[..<end]))
                try? await Task.sleep(for: .milliseconds(30))
            }
            docsQA.finished(id, text, variant: variant)
        }
    }

    /// "Send to Reply": the answer goes into the Reply window's box, to change or send from there.
    func sendDocsAnswerToReply(_ card: DocsCard) {
        replyInput = card.answer.answer
        WindowControl.shared.showReply()
    }
}
