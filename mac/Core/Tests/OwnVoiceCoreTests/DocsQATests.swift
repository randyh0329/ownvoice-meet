import XCTest
@testable import OwnVoiceCore

final class DocsFileTypeTests: XCTestCase {
    func testOnlyMarkdownAndPDFAreTaken() {
        XCTAssertEqual(DocKind(fileName: "notes.md"), .markdown)
        XCTAssertEqual(DocKind(fileName: "Notes.MARKDOWN"), .markdown)
        XCTAssertEqual(DocKind(fileName: "handbook.v2.PDF"), .pdf)
        XCTAssertNil(DocKind(fileName: "notes.txt"))
        XCTAssertNil(DocKind(fileName: "slides.docx"))
        XCTAssertNil(DocKind(fileName: "README"))
        XCTAssertNil(DocKind(fileName: "archive.md.zip"))
        XCTAssertEqual(DocKind.markdown.badge, "MD")
        XCTAssertEqual(DocKind.pdf.badge, "PDF")
    }

    func testADocumentIsKeptAsJSON() throws {
        let file = DocFile(name: "a.pdf", kind: .pdf, active: false, chunks: [DocChunk(text: "Hello", page: 2)])
        let back = try JSONDecoder().decode(DocFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(back, file)
    }
}

final class DocsChunkingTests: XCTestCase {
    func testMarkdownPassagesKeepTheirHeadingPath() {
        let chunks = DocChunker.markdown("""
        Intro before any heading.

        # Product
        What it is.
        ## Pricing
        ### Starter
        Twelve dollars.
        ### Enterprise ###
        Contact sales.
        ## Support
        Email us.
        # FAQ
        Questions.
        """)
        XCTAssertEqual(chunks.map(\.text), ["Intro before any heading.", "What it is.", "Twelve dollars.", "Contact sales.", "Email us.", "Questions."])
        XCTAssertEqual(chunks.map(\.headings), [[], ["Product"], ["Product", "Pricing", "Starter"], ["Product", "Pricing", "Enterprise"], ["Product", "Support"], ["FAQ"]])
        XCTAssertEqual(chunks[2].section, "Product › Pricing › Starter")
        XCTAssertNil(chunks[2].page)
    }

    func testCodeBlocksFrontMatterAndCRLF() {
        let chunks = DocChunker.markdown("---\r\ntitle: x\r\n---\r\n# Setup\r\n```\r\n# not a heading\r\nrun\r\n```\r\n#hashtag is text\r\n")
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].headings, ["Setup"])
        XCTAssertTrue(chunks[0].text.contains("# not a heading"))
        XCTAssertTrue(chunks[0].text.contains("#hashtag is text"))
        XCTAssertFalse(chunks[0].text.contains("title"))
    }

    func testLongSectionsArePackedIntoPassagesOfLimitedSize() {
        let paragraph = Array(repeating: "This sentence is about the product.", count: 10).joined(separator: " ")
        let text = "# Long\n" + Array(repeating: paragraph, count: 6).joined(separator: "\n\n")
        let chunks = DocChunker.markdown(text, maxChars: 800)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.text.count <= 800 && $0.headings == ["Long"] })
        // A single sentence longer than a passage is cut where it must.
        let cut = DocChunker.text(String(repeating: "x", count: 2000), maxChars: 800)
        XCTAssertEqual(cut.map(\.text.count), [800, 800, 400])
    }

    func testPDFPagesKeepTheirNumbersAndUnwrapLines() {
        let chunks = DocChunker.pdf(pages: [
            "Our refund policy is gener-\nous and simple.\nRefunds take five days.\n\nSecond paragraph.",
            "   \n",
            "客戶資料存放在\n法蘭克福。",
        ])
        XCTAssertEqual(chunks.map(\.page), [1, 3])
        XCTAssertEqual(chunks[0].text, "Our refund policy is generous and simple. Refunds take five days.\n\nSecond paragraph.")
        XCTAssertEqual(chunks[1].text, "客戶資料存放在法蘭克福。")
        XCTAssertTrue(chunks.allSatisfy(\.headings.isEmpty))
    }

    func testAScannedPDFHasNoText() {
        XCTAssertFalse(DocChunker.hasText(["", " \n ", "\u{0C}"]))
        XCTAssertTrue(DocChunker.hasText(["", "Page two"]))
        XCTAssertTrue(DocChunker.pdf(pages: ["", "  "]).isEmpty)
    }

    func testSentences() {
        XCTAssertEqual(DocChunker.sentences("Version 3.5 is out. Is it? Yes! 好的。下一個？"), ["Version 3.5 is out.", "Is it?", "Yes!", "好的。", "下一個？"])
    }
}

final class DocsSearchTests: XCTestCase {
    private let pricing = DocFile(id: "p", name: "pricing.md", kind: .markdown, chunks: DocChunker.markdown("""
    # Pricing
    ## Plans
    ### Starter
    The Starter plan costs $12 per user per month, billed annually. It includes 5 projects.
    ### Enterprise
    Enterprise plans include single sign-on (SSO), audit logs and a dedicated support manager. Contact sales for a quote.
    ## Refunds
    We offer a full refund within 30 days of purchase. Annual plans can be cancelled at any time; the unused months are refunded.
    # Security
    ## Data storage
    Customer data is stored in Frankfurt and encrypted at rest with AES-256. Backups run every night.
    """))
    private let chinese = DocFile(id: "z", name: "公司簡介.md", kind: .markdown, chunks: DocChunker.markdown("""
    # 公司簡介
    ## 退款政策
    購買後三十天內可申請全額退款，年繳方案可隨時取消。
    ## 資料安全
    客戶資料存放在法蘭克福，並以 AES-256 加密。每天晚上備份。
    ## 上班時間
    客服時間為週一至週五上午九點到下午六點。
    """))
    private let manual = DocFile(id: "m", name: "manual.pdf", kind: .pdf, chunks: DocChunker.pdf(pages: [
        "Getting started. Plug in the device and hold the power button.",
        "Battery. The battery lasts about ten hours and charges over USB-C in two hours.",
    ]))

    private var index: DocIndex { DocIndex([pricing, chinese, manual]) }

    func testEnglishTermsAreStemmedWithoutCommonWords() {
        XCTAssertEqual(DocTokens.terms("Can you walk me through the recording?"), ["record"])
        XCTAssertEqual(DocTokens.terms("Recorded records, recording"), ["record", "record", "record"])
        XCTAssertEqual(DocTokens.terms("What's the price of 5 policies?"), ["pric", "5", "policy"])
        XCTAssertEqual(DocTokens.terms("cancelled canceled cancel"), ["cancel", "cancel", "cancel"])
        XCTAssertEqual(DocTokens.stem("stopped"), "stop")
        XCTAssertEqual(DocTokens.stem("running"), "run")
        XCTAssertEqual(DocTokens.stem("called"), DocTokens.stem("call"))
    }

    func testChineseBecomesCharacterPairsBrokenAtParticles() {
        XCTAssertEqual(DocTokens.terms("請問你們的退款政策是什麼？"), ["退款", "款政", "政策"])
        XCTAssertEqual(DocTokens.terms("退款政策 refund"), ["退款", "款政", "政策", "refund"])
        XCTAssertEqual(DocTokens.terms("你好"), [])
        XCTAssertEqual(DocTokens.terms("简体中文的退款"), ["简体", "体中", "中文", "退款"])
    }

    func testTheBestPassageComesFirst() {
        let hits = index.search("How does the refund policy work for annual plans?")
        XCTAssertEqual(hits.first?.passage.chunk.headings, ["Pricing", "Refunds"])
        XCTAssertEqual(hits.first?.passage.docName, "pricing.md")
        XCTAssertGreaterThanOrEqual(DocIndex.relevance(hits), SuggestGuard.defaultThreshold)
        XCTAssertLessThanOrEqual(hits.count, 4)
        XCTAssertEqual(hits.map(\.score), hits.map(\.score).sorted(by: >))
    }

    func testHeadingsCountExtra() {
        // "Enterprise" is in the heading and the text of one passage, and only the text of another.
        let a = DocFile(id: "a", name: "a.md", kind: .markdown, chunks: DocChunker.markdown("# Overview\nWe sell to enterprise teams.\n# Enterprise\nWe sell to enterprise teams."))
        let hits = DocIndex([a]).search("Tell me about enterprise.")
        XCTAssertEqual(hits.first?.passage.chunk.headings, ["Enterprise"])
        XCTAssertGreaterThan(hits[0].score, hits[1].score)
    }

    func testChineseQuestionsFindChinesePassages() {
        let hits = index.search("請問你們的退款政策是什麼？")
        XCTAssertEqual(hits.first?.passage.chunk.headings, ["公司簡介", "退款政策"])
        XCTAssertGreaterThanOrEqual(DocIndex.relevance(hits), SuggestGuard.defaultThreshold)
        let storage = index.search("客戶資料存放在哪裡？")
        XCTAssertEqual(storage.first?.passage.chunk.headings, ["公司簡介", "資料安全"])
        XCTAssertGreaterThanOrEqual(DocIndex.relevance(storage), SuggestGuard.defaultThreshold)
    }

    func testPDFPassagesAreFoundByPage() {
        let hits = index.search("How long does the battery last?")
        XCTAssertEqual(hits.first?.passage.chunk.page, 2)
        XCTAssertEqual(hits.first?.passage.label, "manual.pdf, page 2")
        XCTAssertEqual(index.search("Where is customer data stored?").first?.passage.label, "pricing.md — Security › Data storage")
    }

    func testSpokenQuestionsTheDocumentsAnswerPass() {
        // As people ask in a meeting: long, with filler and words the documents do not have.
        let spoken: [(String, [String]?, Int?)] = [
            ("So I was reading through your website the other day and I was wondering, how does the refund work if we're on the annual plan and want to cancel halfway through?", ["Pricing", "Refunds"], nil),
            ("Okay, great, thanks for that. Um, can you tell me a bit more about what the enterprise package includes, like single sign-on and that kind of thing?", ["Pricing", "Plans", "Enterprise"], nil),
            ("And where exactly is our customer data stored, is it in Europe or the US?", ["Security", "Data storage"], nil),
            ("Sorry, quick question, how long does the battery actually last on a full charge?", nil, 2),
            ("Do you guys do backups, and how often do they run?", ["Security", "Data storage"], nil),
            ("Tell me about your enterprise offering.", ["Pricing", "Plans", "Enterprise"], nil),
            ("請問一下，如果我們買了年繳方案，中途想取消的話可以退款嗎？", ["公司簡介", "退款政策"], nil),
            ("客戶資料是放在哪個國家？有加密嗎？", ["公司簡介", "資料安全"], nil),
        ]
        for (q, headings, page) in spoken {
            let hits = index.search(q)
            XCTAssertGreaterThanOrEqual(DocIndex.relevance(hits), SuggestGuard.defaultThreshold, q)
            if let headings { XCTAssertEqual(hits.first?.passage.chunk.headings, headings, q) }
            if let page { XCTAssertEqual(hits.first?.passage.chunk.page, page, q) }
        }
    }

    func testUnrelatedQuestionsStayBelowTheThreshold() {
        let offTopic = [
            "What do you think about the weather this weekend?", "What is your favorite movie?", "你們週末有什麼計畫嗎？",
            "Can you tell me a little bit about yourself and your background?", "What time is it over there?",
            "So how did you two meet, and what made you start the company together?",
            "How was your trip to Frankfurt last month?", "Did you see the game last night?",
        ]
        for q in offTopic {
            XCTAssertLessThan(DocIndex.relevance(index.search(q)), SuggestGuard.defaultThreshold, q)
        }
        XCTAssertTrue(index.search("Can you tell me more?").isEmpty)
        XCTAssertTrue(DocIndex([]).search("refund").isEmpty)
    }

    func testTheContextHelpsAQuestionWithoutTermsOfItsOwn() {
        let hits = index.search("Can you tell me more about that?", context: ["You mentioned the refund policy."])
        XCTAssertEqual(hits.first?.passage.chunk.headings, ["Pricing", "Refunds"])
        XCTAssertGreaterThan(DocIndex.relevance(hits), 0)
        // The question's own terms decide the coverage: context does not lift an unrelated question.
        let off = index.search("What is your favorite movie?", context: ["The refund policy is great."])
        XCTAssertLessThan(DocIndex.relevance(off), SuggestGuard.defaultThreshold)
    }

    func testTheDemoQuestionsMatchTheDemoDocument() {
        let demo = DocIndex([Demo.docsFile])
        for question in Demo.docsReplies.keys {
            XCTAssertTrue(Demo.lines.contains { $0.english == question }, question)
            XCTAssertNotNil(QuestionDetector.detect(question), question)
            XCTAssertGreaterThanOrEqual(DocIndex.relevance(demo.search(question)), SuggestGuard.defaultThreshold, question)
        }
        XCTAssertEqual(Demo.docsFile.chunks.first?.headings, ["OwnVoice Meet FAQ", "Privacy", "Screen sharing"])
    }
}

final class QuestionDetectionTests: XCTestCase {
    func testEnglishQuestionsAndRequests() {
        let questions = [
            "What is the price?", "how does billing work", "So, why did you choose Swift", "Do you support SSO",
            "Can you walk me through the onboarding?", "Is the data encrypted", "Okay and where is it hosted",
        ]
        for q in questions { XCTAssertEqual(QuestionDetector.detect(q), .question, q) }
        let requests = [
            "Tell me about your pricing.", "Walk us through the setup.", "Explain how the sync works.",
            "Please describe the architecture.", "I'd like to know how refunds are handled.", "I was wondering about the roadmap.",
            "Thanks. Tell us more about the team.",
        ]
        for r in requests { XCTAssertEqual(QuestionDetector.detect(r), .request, r) }
    }

    func testStatementsAndFillerAreNot() {
        let none = [
            "We launched last year.", "Let me explain our approach.", "I think we should share the deck.",
            "Right?", "You know?", "Can you hear me?", "Does that make sense?", "Any questions?", "OK.", "",
            "Isn't it?", "對吧？", "聽得到嗎？", "好的，我們開始。", "Can you see my screen?",
        ]
        for s in none { XCTAssertNil(QuestionDetector.detect(s), s) }
    }

    func testChineseInBothScripts() {
        for q in ["你們的退款政策是什麼", "资料存放在哪里", "這個功能可以離線使用嗎", "支持单点登录吗", "價格是否包含稅"] {
            XCTAssertEqual(QuestionDetector.detect(q), .question, q)
        }
        for r in ["請介紹你們的產品", "介绍一下你们的团队", "想了解一下備份機制", "跟我們說明一下資安架構"] {
            XCTAssertNotNil(QuestionDetector.detect(r), r)
        }
    }

    func testTheWindowJoinsAQuestionCutInTwo() {
        var window = QuestionWindow()
        let t = Date()
        XCTAssertNil(window.add("We just moved offices.", speaker: 1, at: t))
        let first = window.add("Can you walk me through", speaker: 1, at: t.addingTimeInterval(2))
        XCTAssertEqual(first?.question, "Can you walk me through")
        let asked = window.add("the onboarding for new clients.", speaker: 1, at: t.addingTimeInterval(4))
        XCTAssertEqual(asked?.question, "Can you walk me through the onboarding for new clients.")
        XCTAssertEqual(asked?.context, ["We just moved offices."])
    }

    func testLinesWithoutASpeakerAreHeardToo() {
        // Most lines have no speaker (none set, or voices not told apart): they still count.
        var window = QuestionWindow()
        let t = Date()
        XCTAssertNil(window.add("We rolled out the new pricing.", speaker: nil, at: t))
        let asked = window.add("How does that affect annual plans?", speaker: nil, at: t.addingTimeInterval(2))
        XCTAssertEqual(asked?.question, "How does that affect annual plans?")
        XCTAssertEqual(asked?.context, ["We rolled out the new pricing."])
        XCTAssertEqual(window.add("Tell me about the refund policy.", speaker: 4, at: t.addingTimeInterval(3))?.kind, .request)
    }

    func testTheWindowKeepsOnlyTheSameSpeakersRecentLines() {
        var window = QuestionWindow(span: 45, maxLines: 3)
        let t = Date()
        _ = window.add("Our refund policy changed.", speaker: 2, at: t)
        _ = window.add("We added annual plans.", speaker: 1, at: t.addingTimeInterval(1))
        let asked = window.add("What does that mean for us?", speaker: 1, at: t.addingTimeInterval(2))
        XCTAssertEqual(asked?.context, ["We added annual plans."])
        // Long ago: not part of the question.
        let later = window.add("And what about refunds?", speaker: 1, at: t.addingTimeInterval(100))
        XCTAssertEqual(later?.context, [])
        // Someone else's request cut in two is not joined to this speaker's line.
        _ = window.add("Tell me about", speaker: 3, at: t.addingTimeInterval(101))
        XCTAssertNil(window.add("the weather here.", speaker: 1, at: t.addingTimeInterval(102)))
        window.reset()
        XCTAssertNil(window.add("the onboarding.", speaker: 1, at: t.addingTimeInterval(103)))
    }
}

final class SuggestGuardTests: XCTestCase {
    func testCooldownAndRepeats() {
        var guardrail = SuggestGuard(cooldown: 15, similarity: 0.6, repeatSpan: 180, samePassageSpan: 60)
        let t = Date()
        let refund: Set<String> = ["refund", "policy", "annual"]
        XCTAssertEqual(guardrail.check(terms: [], topPassage: "p#1", now: t), .noTerms)
        XCTAssertEqual(guardrail.check(terms: refund, topPassage: "p#1", now: t), .answer)
        guardrail.answered(terms: refund, topPassage: "p#1", at: t)
        XCTAssertEqual(guardrail.check(terms: ["sso"], topPassage: "p#2", now: t.addingTimeInterval(5)), .coolingDown)
        XCTAssertEqual(guardrail.check(terms: ["refund", "policy"], topPassage: "p#3", now: t.addingTimeInterval(30)), .repeated)
        XCTAssertEqual(guardrail.check(terms: ["cancel"], topPassage: "p#1", now: t.addingTimeInterval(30)), .repeated)
        XCTAssertEqual(guardrail.check(terms: ["cancel"], topPassage: "p#1", now: t.addingTimeInterval(90)), .answer)
        // A general question (no passage) is held back only by its words.
        XCTAssertEqual(guardrail.check(terms: ["holiday"], topPassage: nil, now: t.addingTimeInterval(30)), .answer)
        XCTAssertEqual(guardrail.check(terms: refund, topPassage: "p#1", now: t.addingTimeInterval(200)), .answer)
        guardrail.reset()
        XCTAssertEqual(guardrail.check(terms: refund, topPassage: "p#1", now: t.addingTimeInterval(1)), .answer)
    }

    func testEveryAnsweredQuestionGetsARoute() {
        let threshold = SuggestGuard.defaultThreshold
        XCTAssertEqual(DocsRoute.choose(relevance: 0.8, threshold: threshold, hasDocuments: true, suggestGeneral: true), .documents)
        XCTAssertEqual(DocsRoute.choose(relevance: 0.8, threshold: threshold, hasDocuments: true, suggestGeneral: false), .documents)
        XCTAssertEqual(DocsRoute.choose(relevance: 0.2, threshold: threshold, hasDocuments: true, suggestGeneral: true), .general)
        XCTAssertEqual(DocsRoute.choose(relevance: 0.2, threshold: threshold, hasDocuments: true, suggestGeneral: false), .heardOnly)
        XCTAssertEqual(DocsRoute.choose(relevance: 0, threshold: threshold, hasDocuments: false, suggestGeneral: true), .general)
        XCTAssertEqual(DocsRoute.choose(relevance: 0, threshold: threshold, hasDocuments: false, suggestGeneral: false), .heardOnly)
        // Asked by hand: any passage to look at is looked at.
        XCTAssertEqual(DocsRoute.chooseAsked(hasHits: true, suggestGeneral: false), .documents)
        XCTAssertEqual(DocsRoute.chooseAsked(hasHits: true, suggestGeneral: true), .documents)
        XCTAssertEqual(DocsRoute.chooseAsked(hasHits: false, suggestGeneral: true), .general)
        XCTAssertEqual(DocsRoute.chooseAsked(hasHits: false, suggestGeneral: false), .heardOnly)
    }
}

final class DocsPromptTests: XCTestCase {
    private let passages = [
        DocPassage(docID: "p", docName: "pricing.md", index: 3, chunk: DocChunk(text: "Full refund within 30 days.", headings: ["Pricing", "Refunds"])),
        DocPassage(docID: "m", docName: "manual.pdf", index: 1, chunk: DocChunk(text: String(repeating: "b", count: 1300), page: 2)),
    ]

    func testTheSystemPromptFollowsTheLanguageAndTheChinese() {
        let en = DocsPrompt.system(speak: "en")
        XCTAssertTrue(en.contains("Write the answer in English"))
        XCTAssertTrue(en.contains("Traditional Chinese as used in Taiwan (繁體中文)"))
        XCTAssertTrue(en.contains("strictly from the excerpts"))
        XCTAssertTrue(en.contains("COVERED:") && en.contains("ANSWER:") && en.contains("ZH:") && en.contains("SOURCES:"))
        let ja = DocsPrompt.system(speak: "ja", variant: .simplified)
        XCTAssertTrue(ja.contains("Write the answer in Japanese"))
        XCTAssertTrue(ja.contains("Simplified Chinese as used in mainland China (简体中文)"))
        XCTAssertFalse(ja.contains("繁體中文"))
        XCTAssertFalse(ja.contains("Taiwanese"))
        XCTAssertTrue(DocsPrompt.system(speak: "zh-TW").contains("Leave ZH empty"))
    }

    func testTheGeneralPromptSuggestsWithoutInventing() {
        let en = DocsPrompt.generalSystem(speak: "en")
        XCTAssertTrue(en.contains("do not cover this question"))
        XCTAssertTrue(en.contains("Do not invent specific facts"))
        XCTAssertTrue(en.contains("[our launch date]"))
        XCTAssertTrue(en.contains("Write the answer in English"))
        XCTAssertTrue(en.contains("Traditional Chinese as used in Taiwan (繁體中文)"))
        XCTAssertTrue(en.contains("COVERED: no") && en.contains("SOURCES: none"))
        let ko = DocsPrompt.generalSystem(speak: "ko", variant: .simplified)
        XCTAssertTrue(ko.contains("Write the answer in Korean"))
        XCTAssertTrue(ko.contains("简体中文"))
        XCTAssertFalse(ko.contains("繁體中文"))
        XCTAssertTrue(DocsPrompt.generalSystem(speak: "zh").contains("Leave ZH empty"))
        let user = DocsPrompt.generalUser(question: "Where do you see the company in five years?", context: ["We just raised a round."])
        XCTAssertTrue(user.contains("Where do you see the company in five years?"))
        XCTAssertTrue(user.contains("We just raised a round."))
        XCTAssertFalse(user.contains("Excerpts"))
        XCTAssertTrue(DocsPrompt.generalUser(question: "Q", context: []).contains("(none)"))
        // Its answer reads like any other.
        let a = DocsAnswer.parse("COVERED: no\nANSWER:\n- We plan to grow in [region].\nZH:\n我們打算在[地區]成長。\nSOURCES: none")
        XCTAssertEqual(a.coverage, .no)
        XCTAssertEqual(a.answer, "- We plan to grow in [region].")
        XCTAssertEqual(a.sources, [])
    }

    func testTheRequestNumbersAndLabelsTheExcerpts() {
        let user = DocsPrompt.user(question: "What about refunds?", context: ["We bought the annual plan."], passages: passages)
        XCTAssertTrue(user.contains("Question (speech-recognized, may have errors):\nWhat about refunds?"))
        XCTAssertTrue(user.contains("We bought the annual plan."))
        XCTAssertTrue(user.contains("[1] pricing.md — Pricing › Refunds\nFull refund within 30 days."))
        XCTAssertTrue(user.contains("[2] manual.pdf, page 2\n" + String(repeating: "b", count: DocsPrompt.excerptLimit) + "…"))
        XCTAssertTrue(DocsPrompt.user(question: "Q", context: [], passages: []).contains("(none)"))
    }
}

final class DocsAnswerTests: XCTestCase {
    func testTheLabelledFormatIsRead() {
        let a = DocsAnswer.parse("""
        COVERED: partly
        ANSWER:
        - We refund within 30 days.
        - The docs don't cover partial months.
        ZH:
        三十天內可退款；文件沒提到不足一個月的情況。
        SOURCES: 1, 3, 1
        """)
        XCTAssertEqual(a.coverage, .partly)
        XCTAssertEqual(a.answer, "- We refund within 30 days.\n- The docs don't cover partial months.")
        XCTAssertEqual(a.chinese, "三十天內可退款；文件沒提到不足一個月的情況。")
        XCTAssertEqual(a.sources, [1, 3])
    }

    func testDecoratedLabelsAndTextOnTheLabelLine() {
        let a = DocsAnswer.parse("**Covered:** yes\n**ANSWER:** We use AES-256.\n## ZH：使用 AES-256 加密。\nSources: none")
        XCTAssertEqual(a.coverage, .yes)
        XCTAssertEqual(a.answer, "We use AES-256.")
        XCTAssertEqual(a.chinese, "使用 AES-256 加密。")
        XCTAssertEqual(a.sources, [])
    }

    func testTextWithoutLabelsIsAllAnswer() {
        XCTAssertEqual(DocsAnswer.parse("Our documents don't cover that."), DocsAnswer(answer: "Our documents don't cover that."))
    }

    func testAStreamingAnswerHidesAHalfWrittenLabel() {
        let partial = DocsAnswer.parse("COVERED: yes\nANSWER:\n- We refund within 30 days.\nZ", final: false)
        XCTAssertEqual(partial.answer, "- We refund within 30 days.")
        XCTAssertEqual(partial.chinese, "")
        let early = DocsAnswer.parse("COVER", final: false)
        XCTAssertEqual(early.answer, "")
        let growing = DocsAnswer.parse("COVERED: no\nANSWER:\n- Our docs don", final: false)
        XCTAssertEqual(growing.coverage, .no)
        XCTAssertEqual(growing.answer, "- Our docs don")
        // Once whole, a last line is what it is.
        XCTAssertEqual(DocsAnswer.parse("COVERED: yes\nANSWER:\nZ").answer, "Z")
    }

    func testTheDemoRepliesReadAsAnswers() {
        for reply in Demo.docsReplies.values {
            for variant in ChineseVariant.allCases {
                let a = DocsAnswer.parse(reply.text(variant))
                XCTAssertEqual(a.coverage, .yes)
                XCTAssertEqual(a.answer, reply.english)
                XCTAssertEqual(a.chinese, variant == .simplified ? reply.simplified : reply.traditional)
                XCTAssertEqual(a.sources, [1])
            }
            XCTAssertFalse(ChineseScript.isSimplified(reply.traditional), reply.traditional)
        }
    }
}
