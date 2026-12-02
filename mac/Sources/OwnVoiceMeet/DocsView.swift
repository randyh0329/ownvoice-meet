// The Docs Q&A window: suggested answers to questions asked in the meeting, from the user's own
// documents when they cover them. The newest answer on top in large text (what to say, its
// Chinese gist, the passages it came from, or a note that it is not from the documents), this
// session's earlier ones under it, and a field to type a question. Its bar pauses the automatic
// suggestions, chooses the model and manages the documents (add, turn on or off, remove; files
// can also be dropped on the window); under it, the last question heard and what came of it.
// Like Reply, Script and Summary it has its own text size and background, and is kept out of
// screen sharing if asked.

import AppKit
import OwnVoiceCore
import SwiftUI

struct DocsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var library = model.docs
        @Bindable var qa = model.docsQA
        let style = CaptionStyle.of(model.settings)
        let auto = model.settings.docsAutoSuggest
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(auto ? LocalizedStringKey("Pause") : LocalizedStringKey("Resume"), systemImage: auto ? "pause.circle" : "play.circle") {
                    model.settings.docsAutoSuggest.toggle()
                }
                .help(auto
                    ? LocalizedStringKey("Suggesting answers to questions heard in the captions. Click to pause; Answer from Docs on a caption line still works.")
                    : LocalizedStringKey("Paused: questions in the captions are not answered on their own. Click to resume."))
                Button {
                    library.managing = true
                } label: {
                    Label(manageTitle, systemImage: "books.vertical")
                }
                .help("Add, turn on or off, and remove the documents answers come from")
                .popover(isPresented: $library.managing, arrowEdge: .bottom) {
                    DocsManager().environment(model)
                }
                DocsModelMenu()
                if qa.working || library.reading > 0 { ProgressView().controlSize(.small) }
                Spacer()
                if !qa.cards.isEmpty {
                    Button("Clear History", systemImage: "trash") { qa.clearHistory() }
                        .labelStyle(.iconOnly)
                        .help("Clear this session's answers")
                }
                LookControls(size: $model.settings.docsFontSize, opacity: $model.settings.docsOpacity)
            }
            if let heard = qa.lastHeard {
                HeardLine(heard: heard)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let latest = qa.cards.first {
                        DocsCardView(card: latest, prominent: true)
                        if qa.cards.count > 1 {
                            Text("Earlier in this session")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                            ForEach(qa.cards.dropFirst()) { card in
                                DocsCardView(card: card, prominent: false)
                            }
                        }
                    } else {
                        placeholder(style)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background((style.background ?? .clear).opacity(model.settings.docsOpacity), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                TextField("Type a question to answer from your documents", text: $qa.input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.askDocsTyped() }
                Button("Ask") { model.askDocsTyped() }
                    .disabled(qa.input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 460, minHeight: 360)
        .overlay {
            if library.dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.docs.add(urls)
            return !urls.isEmpty
        } isTargeted: { targeted in
            model.docs.dropTargeted = targeted
        }
        .fadedBackground(model.settings.docsOpacity)
        .windowTraits("docs", hiddenFromCapture: model.settings.hideFromCapture)
    }

    /// "Manage Docs (2)": how many documents answers come from.
    private var manageTitle: String {
        let active = model.docs.activeCount
        return active == 0 ? String(localized: "Manage Docs") : String(localized: "Manage Docs (\(String(active)))")
    }

    @ViewBuilder
    private func placeholder(_ style: CaptionStyle) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("When someone asks a question, a suggested answer appears here in large text: from your documents, with the passages it came from, when they cover it. Right-click a caption line and choose Answer from Docs to ask about any line, or type a question below.")
                .font(style.font(size: 14))
                .foregroundStyle(style.partial)
            if model.docs.files.isEmpty {
                Text("Add Markdown (.md) or PDF files first, or drop them on this window.")
                    .font(style.font(size: 14))
                    .foregroundStyle(style.partial)
                Button("Add Documents…", systemImage: "plus") { model.docs.choose() }
            }
        }
    }
}

/// One question and its answer.
private struct DocsCardView: View {
    @Environment(AppModel.self) private var model
    let card: DocsCard
    /// The newest answer: larger text.
    let prominent: Bool

    var body: some View {
        if card.heardOnly { heardOnly } else { full }
    }

    /// A question only noted: the question and why it was not answered.
    private var heardOnly: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "ear")
                Text(verbatim: card.question)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
                Text(card.asked, style: .time)
            }
            Text(verbatim: card.note)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private var full: some View {
        let style = CaptionStyle.of(model.settings)
        let size = model.settings.docsFontSize
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: card.automatic ? "ear" : "hand.point.up.left")
                    .foregroundStyle(.secondary)
                    .help(card.automatic ? LocalizedStringKey("Found in the captions") : LocalizedStringKey("Asked by you"))
                Text(verbatim: card.question)
                    .font(style.font(size: size * (prominent ? 0.8 : 0.7), weight: .medium))
                    .foregroundStyle(style.translation)
                    .textSelection(.enabled)
                Spacer()
                Text(card.asked, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !card.note.isEmpty {
                Text(verbatim: card.note)
                    .font(.callout)
                    .foregroundStyle(card.failed ? Color.red : Color.secondary)
            } else {
                if card.general {
                    Label("Not from your documents", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("A general suggestion: your documents don't cover this question. Check it and fill in anything in square brackets before you say it.")
                }
                if let coverage = coverageNote {
                    Label(coverage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(verbatim: card.answer.answer.isEmpty ? "…" : card.answer.answer)
                    .font(style.font(size: size * (prominent ? 1.3 : 0.9), weight: prominent ? .semibold : .regular))
                    .foregroundStyle(style.heard)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !card.answer.chinese.isEmpty {
                    Text(verbatim: card.answer.chinese)
                        .font(style.font(size: size * (prominent ? 0.8 : 0.7)))
                        .foregroundStyle(style.translation)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                citations(style)
                if !card.working {
                    HStack {
                        Spacer()
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(card.copyText, forType: .string)
                        }
                        Button("Send to Reply", systemImage: "text.bubble") { model.sendDocsAnswerToReply(card) }
                            .help("Put the answer in the Reply window, to change it or turn it into words to read aloud")
                    }
                    .controlSize(.small)
                    .disabled(card.answer.answer.isEmpty)
                }
            }
        }
        .padding(prominent ? 12 : 10)
        .background(Color.secondary.opacity(prominent ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var coverageNote: String? {
        guard !card.working, !card.general else { return nil }
        switch card.answer.coverage {
        case .no?: return String(localized: "Your documents don't cover this.")
        case .partly?: return String(localized: "Your documents cover this only in part.")
        case .yes?, nil: return nil
        }
    }

    /// The passages the answer came from; a click shows or hides the passage itself.
    @ViewBuilder
    private func citations(_ style: CaptionStyle) -> some View {
        let cited = card.cited
        if !cited.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(cited, id: \.key) { passage in
                        Button {
                            model.docsQA.toggleExcerpt(card.id, passage)
                        } label: {
                            Label(Self.citation(passage), systemImage: model.docsQA.isExpanded(card.id, passage) ? "chevron.down" : "chevron.right")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Show or hide the passage")
                    }
                }
            }
            ForEach(cited.filter { model.docsQA.isExpanded(card.id, $0) }, id: \.key) { passage in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: Self.citation(passage))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: passage.chunk.text)
                        .font(style.font(size: 13))
                        .foregroundStyle(style.heard)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    /// "pricing.md › Plans › Enterprise", "handbook.pdf · p. 4".
    static func citation(_ passage: DocPassage) -> String {
        if let page = passage.chunk.page {
            return passage.docName + " · " + String(localized: "p. \(String(page))")
        }
        return passage.chunk.headings.isEmpty ? passage.docName : passage.docName + " › " + passage.chunk.section
    }
}

/// The model for Docs Q&A, chosen from the window's bar (the same setting as in Settings).
private struct DocsModelMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker("Model", selection: $model.settings.docsModel) {
                ForEach(SummaryModelChoice.allCases) { choice in
                    Text(verbatim: choice.docsLabel).tag(choice)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(model.settings.docsModel.docsShortName, systemImage: "cpu")
        }
        .fixedSize()
        .help("The model that answers questions in Docs Q&A")
    }
}

/// The last question heard in the captions and what came of it, so it is plain that questions
/// are being heard even when none is answered.
private struct HeardLine: View {
    let heard: DocsHeard

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "ear")
            Text(verbatim: "“" + heard.question + "”")
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: "·")
            Text(verbatim: outcome)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("The last question heard in the captions, and what came of it")
    }

    private var outcome: String {
        switch heard.outcome {
        case .fromDocuments: String(localized: "Answered from your documents")
        case .general: String(localized: "Answered without your documents")
        case .notSent(let why): String(localized: "Not answered: \(why)")
        case .waiting: String(localized: "Waiting: another answer is still coming")
        case .repeated: String(localized: "Skipped: asked again")
        case .tooSoon: String(localized: "Skipped: too soon after the last answer")
        case .paused: String(localized: "Paused")
        case .nothingToAnswer: String(localized: "Skipped: nothing to answer about")
        case .demoOnly: String(localized: "Heard (the demo answers only its sample questions)")
        }
    }
}

/// Manage Docs: the documents, each with its kind, its number of passages, a switch and Remove.
private struct DocsManager: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var library = model.docs
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Reference documents").font(.headline)
                Spacer()
                Button("Add…", systemImage: "plus") {
                    // The picker opens on its own; the popover would only sit in its way.
                    library.managing = false
                    library.choose()
                }
            }
            if library.files.isEmpty {
                Text("No documents yet. Add Markdown (.md) or PDF files, or drop them on the Docs Q&A window.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(library.files) { file in
                            DocRow(file: file)
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            if library.reading > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !library.message.isEmpty {
                Text(verbatim: library.message)
                    .font(.caption)
                    .foregroundStyle(library.messageIsError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(alignment: .top) {
                Text("Only Markdown and PDF. The text is kept on this Mac, so the originals can move. When a question is answered from them, it and the matching passages go to the Docs Q&A model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Clear All…", role: .destructive) { library.clearPrompt = true }
                    .disabled(library.files.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 440)
        .alert("Remove all documents?", isPresented: $library.clearPrompt) {
            Button("Remove All", role: .destructive) { model.docs.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every document is removed from OwnVoice Meet. The original files are not touched.")
        }
    }
}

private struct DocRow: View {
    @Environment(AppModel.self) private var model
    let file: DocFile

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Use for answers", isOn: Binding(get: { file.active }, set: { model.docs.setActive(file.id, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Use for answers")
            Text(verbatim: file.kind.badge)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(file.kind == .pdf ? Color.red.opacity(0.2) : Color.blue.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(file.active ? Color.primary : Color.secondary)
                Text(verbatim: file.chunks.count == 1 ? String(localized: "1 passage") : String(localized: "\(String(file.chunks.count)) passages"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", systemImage: "trash") { model.docs.remove(file.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove this document")
        }
    }
}
