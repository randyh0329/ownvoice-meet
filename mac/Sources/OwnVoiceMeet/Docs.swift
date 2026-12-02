// Reference Docs Q&A, the app's side. Documents come from a file picker or are dropped on the
// Docs Q&A window: Markdown is read as UTF-8 text, a PDF page by page with PDFKit. Both are cut
// into passages (DocsQA.swift in OwnVoiceCore) and kept in Application Support/OwnVoice Meet/docs,
// so they are still there next launch even if the originals are moved. Each finished caption line
// (listening, Live Translate, or the demo) is checked for a question; one not too soon after the
// last and not a repeat is answered by the Docs Q&A model: from the best passages when the active
// documents match it well enough, else with a general suggestion marked as not from them. The
// answer streams into a card. "Answer from Docs" on a caption line, and a question typed in the
// window, skip the checks.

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
    /// A general suggestion, not from the documents.
    var general = false
    /// Only noted as heard: nothing was sent (general suggestions are off).
    var heardOnly = false
    var answer = DocsAnswer()
    var working = true
    /// A failed request, or why nothing was asked (no documents, nothing matching).
    var note = ""
    var failed = false

    /// The passages the answer names; when it names none (and does not say the documents miss
    /// the question), all that were sent. None for a general suggestion.
    var cited: [DocPassage] {
        guard !general else { return [] }
        let named = answer.sources.compactMap { n in passages.indices.contains(n - 1) ? passages[n - 1] : nil }
        if !named.isEmpty || working || answer.coverage == .no { return named }
        return passages
    }

    /// The answer and its Chinese, for the clipboard.
    var copyText: String {
        answer.chinese.isEmpty ? answer.answer : answer.answer + "\n\n" + answer.chinese
    }
}

/// The last question heard in the captions and what came of it, shown under the window's bar so
/// it is plain that questions are being heard.
struct DocsHeard: Equatable {
    enum Outcome: Equatable {
        case fromDocuments
        case general
        /// Noted only, with the reason (how well the documents matched).
        case notSent(String)
        case waiting
        case repeated
        case tooSoon
        case paused
        case nothingToAnswer
        /// The demo answers only its own sample questions.
        case demoOnly
    }

    let question: String
    let outcome: Outcome
}

/// The Docs Q&A window's own state: this session's cards (newest first), the question being
/// typed, the passages opened under a card, the last question heard, and what decides when to
/// answer on its own.
@MainActor
@Observable
final class DocsAssistant {
    private(set) var cards: [DocsCard] = []
    var input = ""
    private(set) var lastHeard: DocsHeard?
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

    func card(_ id: Int) -> DocsCard? {
        cards.first { $0.id == id }
    }

    func open(question: String, automatic: Bool, passages: [DocPassage], general: Bool = false) -> Int {
        let id = nextID
        nextID += 1
        var card = DocsCard(id: id, question: question, asked: Date(), automatic: automatic, passages: passages)
        card.general = general
        cards.insert(card, at: 0)
        if cards.count > Self.maxCards { cards.removeLast(cards.count - Self.maxCards) }
        return id
    }

    /// A question only noted, with why nothing was sent.
    func noteHeard(_ question: String, automatic: Bool, note: String) {
        let id = open(question: question, automatic: automatic, passages: [])
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].heardOnly = true
        cards[i].working = false
        cards[i].note = note
    }

    func heard(_ question: String, _ outcome: DocsHeard.Outcome) {
        lastHeard = DocsHeard(question: question, outcome: outcome)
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

    /// The documents turned out not to cover the question: the card waits for a general suggestion.
    func becomeGeneral(_ id: Int) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].general = true
        cards[i].working = true
        cards[i].answer = DocsAnswer()
        cards[i].note = ""
        cards[i].failed = false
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

    /// Whether a question found in the captions is answered (SuggestGuard); if so it is counted
    /// as answered.
    func admit(terms: Set<String>, topPassage: String?, demo: Bool) -> SuggestGuard.Decision {
        var rules = demo ? demoGuardrail : guardrail
        let now = Date()
        let decision = rules.check(terms: terms, topPassage: topPassage, now: now)
        guard decision == .answer else { return decision }
        rules.answered(terms: terms, topPassage: topPassage, at: now)
        if demo { demoGuardrail = rules } else { guardrail = rules }
        return decision
    }
}

extension AppModel {
    /// A caption line finished (listening, Live Translate or the demo), whoever said it: with the
    /// same speaker's line before it, does it ask something? Unless auto-suggest is paused, another
    /// answer is still coming, or it is too soon after the last or repeats it, the question gets a
    /// card: an answer from the documents when they match it well enough, else a general
    /// suggestion (or, with those turned off, a note of how well the documents matched). The demo
    /// answers its sample questions from its own document with ready answers, with no network.
    func docsLineFinished(_ id: Int) {
        guard let line = book.line(id), let asked = docsQA.window.add(line.heard, speaker: line.speaker, at: Date()) else { return }
        guard settings.docsAutoSuggest else {
            docsQA.heard(asked.question, .paused)
            return
        }
        if demoRunning {
            guard let reply = Demo.docsReplies[asked.question] ?? Demo.docsReplies[line.heard] else {
                docsQA.heard(asked.question, .demoOnly)
                return
            }
            let hits = DocIndex([Demo.docsFile]).search(asked.question, context: asked.context)
            guard admitted(asked, hits: hits, demo: true) else { return }
            docsQA.heard(asked.question, .fromDocuments)
            playDemoAnswer(asked.question, reply, hits: hits)
            return
        }
        guard !docsQA.working else {
            docsQA.heard(asked.question, .waiting)
            return
        }
        let index = docs.index
        let hits = index.search(asked.question, context: asked.context)
        guard admitted(asked, hits: hits, demo: false) else { return }
        let s = settings
        let relevance = DocIndex.relevance(hits)
        switch DocsRoute.choose(relevance: relevance, threshold: s.docsMatchNeeded, hasDocuments: !index.isEmpty, suggestGeneral: s.docsGeneralAnswers) {
        case .documents:
            docsQA.heard(asked.question, .fromDocuments)
            askFromDocuments(asked.question, context: asked.context, hits: hits, automatic: true)
        case .general:
            docsQA.heard(asked.question, .general)
            askGeneral(asked.question, context: asked.context, automatic: true)
        case .heardOnly:
            let why = index.isEmpty ? String(localized: "No documents are turned on.") : matchNote(relevance, s.docsMatchNeeded)
            docsQA.heard(asked.question, .notSent(why))
            docsQA.noteHeard(asked.question, automatic: true, note: why)
        }
    }

    /// "Your documents match 23% (needs 45%)."
    private func matchNote(_ relevance: Double, _ threshold: Double) -> String {
        let have = String(Int((relevance * 100).rounded())) + "%"
        let need = String(Int((threshold * 100).rounded())) + "%"
        return String(localized: "Your documents match \(have) (needs \(need)).")
    }

    /// The cooldown and repeat check; a question held back says why under the window's bar.
    private func admitted(_ asked: QuestionWindow.Asked, hits: [DocHit], demo: Bool) -> Bool {
        let own = Set(DocTokens.terms(asked.question))
        let terms = own.isEmpty ? Set(asked.context.flatMap(DocTokens.terms)) : own
        switch docsQA.admit(terms: terms, topPassage: hits.first?.passage.key, demo: demo) {
        case .answer: return true
        case .noTerms: docsQA.heard(asked.question, .nothingToAnswer)
        case .coolingDown: docsQA.heard(asked.question, .tooSoon)
        case .repeated: docsQA.heard(asked.question, .repeated)
        }
        return false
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
        let hits = index.search(question, context: context)
        // Asked by hand: the same question found in the captions a moment later is not answered again.
        let own = Set(DocTokens.terms(question))
        docsQA.guardrail.answered(terms: own.isEmpty ? Set(context.flatMap(DocTokens.terms)) : own, topPassage: hits.first?.passage.key, at: Date())
        switch DocsRoute.chooseAsked(hasHits: !hits.isEmpty, suggestGeneral: settings.docsGeneralAnswers) {
        case .documents:
            askFromDocuments(question, context: context, hits: hits, automatic: false)
        case .general:
            askGeneral(question, context: context, automatic: false)
        case .heardOnly:
            let note: String
            if docs.files.isEmpty {
                note = String(localized: "Add a Markdown or PDF document first (Manage Docs).")
            } else if index.isEmpty {
                note = String(localized: "Every document is turned off: turn one on in Manage Docs.")
            } else {
                note = String(localized: "Nothing in your documents matches this question.")
            }
            docsQA.noteHeard(question, automatic: false, note: note)
        }
    }

    /// The question and the best passages to the Docs Q&A model; the answer streams into a new
    /// card. When the documents turn out not to cover it, a general suggestion follows on the same
    /// card (if wanted).
    private func askFromDocuments(_ question: String, context: [String], hits: [DocHit], automatic: Bool) {
        let passages = hits.map(\.passage)
        let id = docsQA.open(question: question, automatic: automatic, passages: passages)
        let s = settings
        let model: TextModel
        do { model = try makeDocsModel(s) } catch {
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
                if docsQA.card(id)?.answer.coverage == .no, settings.docsGeneralAnswers {
                    docsQA.becomeGeneral(id)
                    if automatic, docsQA.lastHeard?.question == question { docsQA.heard(question, .general) }
                    suggestGenerally(id, question: question, context: context)
                }
            } catch {
                docsQA.stopped(id, note: error.localizedDescription, failed: true)
            }
        }
    }

    /// A general suggestion for a question the documents do not answer, in a new card.
    private func askGeneral(_ question: String, context: [String], automatic: Bool) {
        let id = docsQA.open(question: question, automatic: automatic, passages: [], general: true)
        suggestGenerally(id, question: question, context: context)
    }

    /// The question, the lines before it and the prepared script (as replies have it) to the Docs
    /// Q&A model, for a general answer that claims nothing specific; it streams into card `id`.
    private func suggestGenerally(_ id: Int, question: String, context: [String]) {
        let s = settings
        let model: TextModel
        do { model = try makeDocsModel(s) } catch {
            docsQA.stopped(id, note: error.localizedDescription, failed: true)
            return
        }
        let system = Prompts.withGlossary(DocsPrompt.generalSystem(speak: s.speakLanguage, variant: s.chinese), glossary: s.glossary)
        let user = DocsPrompt.generalUser(question: question, context: context)
        let script = self.script
        Task {
            do {
                let reply = try await model.stream(system: system, user: user, script: script, maxTokens: 1200) { soFar in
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
