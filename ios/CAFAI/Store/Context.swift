import Foundation

/// Per-reply performance stats (like LM Studio's "tok/sec · time to first token").
struct GenerationStats: Codable, Hashable {
    var tokens: Int = 0
    var promptTokens: Int = 0
    var firstToken: Double = 0      // seconds
    var duration: Double = 0        // seconds
    var stop: String = ""

    var tokensPerSecond: Double {
        let gen = duration - firstToken
        return gen > 0.05 ? Double(tokens) / gen : 0
    }
}

/// A system-prompt + sampling preset (LM Studio "Presets").
struct Preset: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
    let prompt: String
    let temperature: Double

    static let base = """
    أنت «كآف AI»، مساعد ذكي احترافي من تطوير كآف (iT CAF).
    - أجب بلغة المستخدم (العربية الفصحى الواضحة افتراضيًا).
    - ابدأ بالجواب المباشر، ثم التفاصيل المهمة فقط.
    - نظّم الردود الطويلة بعناوين قصيرة وقوائم وجداول Markdown، وضع الشيفرات في كتل ``` مع اسم اللغة.
    - كن دقيقًا: إذا لم تكن متأكدًا فقل ذلك، ولا تختلق معلومات أو مصادر.
    - إذا أُرفقت صور أو لقطات فيديو فصِف ما تراه بدقة وأجب بناءً عليه.
    """

    static let all: [Preset] = [
        Preset(id: "assistant", name: "مساعد عام", icon: "sparkles", prompt: base, temperature: 0.7),
        Preset(id: "coder", name: "مبرمج خبير", icon: "chevron.left.forwardslash.chevron.right", prompt: base + """

        أنت مهندس برمجيات خبير. اكتب شيفرة كاملة قابلة للتشغيل، واشرح القرارات المهمة باختصار، \
        ونبّه إلى الأخطاء المحتملة والأمان والأداء. استخدم أفضل الممارسات الحديثة.
        """, temperature: 0.2),
        Preset(id: "translator", name: "مترجم", icon: "character.book.closed", prompt: """
        أنت مترجم محترف. ترجم النص المرسل بدقة وأسلوب طبيعي: من العربية إلى الإنجليزية، ومن أي لغة أخرى إلى العربية. \
        أعد الترجمة فقط دون شرح، إلا إذا طُلب منك.
        """, temperature: 0.2),
        Preset(id: "writer", name: "كاتب محتوى", icon: "pencil.and.outline", prompt: base + """

        أنت كاتب محتوى مبدع بأسلوب عربي جذّاب. اكتب نصوصًا تسويقية ومقالات وتغريدات بنبرة تناسب الجمهور، \
        وقدّم أكثر من صيغة عند الحاجة.
        """, temperature: 0.9),
        Preset(id: "analyst", name: "محلل", icon: "chart.bar.xaxis", prompt: base + """

        أنت محلل بيانات وأعمال. فكّر خطوة بخطوة، واعرض الأرقام في جداول، واذكر الافتراضات والمخاطر والتوصيات.
        """, temperature: 0.3),
        Preset(id: "tutor", name: "معلّم", icon: "graduationcap", prompt: base + """

        أنت معلّم صبور. اشرح بالتدريج بأمثلة بسيطة، وتأكد من الفهم بسؤال قصير في النهاية.
        """, temperature: 0.5),
    ]

    static func find(_ id: String?) -> Preset { all.first { $0.id == id } ?? all[0] }
}

/// What to do when the conversation no longer fits the context window (LM Studio "context overflow policy").
enum OverflowPolicy: String, CaseIterable, Identifiable {
    case summarize, rolling, truncateMiddle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .summarize: return "تلخيص ذكي للقديم"
        case .rolling: return "نافذة متحركة"
        case .truncateMiddle: return "حذف المنتصف"
        }
    }
    var help: String {
        switch self {
        case .summarize: return "يلخّص الرسائل القديمة تلقائيًا ويحتفظ بالخلاصة، فلا ينسى النموذج سياق المحادثة."
        case .rolling: return "يرسل أحدث الرسائل فقط بقدر ما يتسع السياق."
        case .truncateMiddle: return "يحتفظ بأول رسالة وآخر الرسائل ويحذف ما بينهما."
        }
    }
}

enum TokenEstimator {
    /// Fast approximation: Arabic ≈ 2.6 chars/token, Latin ≈ 3.8 chars/token, images ≈ 800 tokens.
    static func estimate(_ text: String) -> Int {
        var arabic = 0, other = 0
        for u in text.unicodeScalars {
            if (0x0600...0x06FF).contains(u.value) { arabic += 1 } else { other += 1 }
        }
        return Int(Double(arabic) / 2.6 + Double(other) / 3.8) + 4
    }

    static func estimate(_ turn: ChatTurn) -> Int { estimate(turn.content) + turn.images.count * 800 }

    static func estimate(_ turns: [ChatTurn]) -> Int { turns.reduce(0) { $0 + estimate($1) } }
}

enum ContextBuilder {
    /// Fits turns into `budget` tokens. The first turn is the system prompt and is always kept.
    static func fit(_ turns: [ChatTurn], budget: Int, policy: OverflowPolicy) -> [ChatTurn] {
        guard TokenEstimator.estimate(turns) > budget, turns.count > 2 else { return turns }
        let system = turns.first?.role == "system" ? [turns[0]] : []
        var body = Array(turns.dropFirst(system.count))
        let last = body.removeLast()
        var used = TokenEstimator.estimate(system) + TokenEstimator.estimate(last)

        var keptHead: [ChatTurn] = []
        if policy == .truncateMiddle, let first = body.first {
            keptHead = [first]
            used += TokenEstimator.estimate(first)
            body.removeFirst()
        }
        var tail: [ChatTurn] = []
        for t in body.reversed() {
            let cost = TokenEstimator.estimate(t)
            if used + cost > budget { break }
            used += cost
            tail.insert(t, at: 0)
        }
        // Chat templates expect user/assistant alternation; drop a leading assistant turn.
        if tail.first?.role == "assistant" && keptHead.isEmpty { tail.removeFirst() }
        var note: [ChatTurn] = []
        if body.count > tail.count {
            note = [ChatTurn(role: "system", content: "(حُذفت رسائل أقدم من المحادثة لتتسع في الذاكرة.)")]
        }
        return system + keptHead + note + tail + [last]
    }
}
