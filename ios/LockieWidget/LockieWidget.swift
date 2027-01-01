// Lockie widget'ları: ana ekran (küçük, orta), kilit ekranı (dairesel, dikdörtgen, satır), StandBy (küçük)
// ve Live Activity. iOS 17+: düğmeler App Intents ile uygulama açılmadan çalışır.
import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Zaman çizelgesi

struct PetEntry: TimelineEntry {
    let date: Date
    let snap: LockieSnapshot?
    let needs: NeedTriple
    let mood: String
    let bubble: String?
}

struct PetProvider: TimelineProvider {
    static let empty = PetEntry(date: Date(), snap: nil, needs: NeedTriple(fullness: 80, happiness: 80, energy: 80), mood: "happy", bubble: nil)

    func placeholder(in context: Context) -> PetEntry { PetProvider.empty }

    func getSnapshot(in context: Context, completion: @escaping (PetEntry) -> Void) {
        completion(entry(at: Date(), snap: LockieStore.load(), bubble: nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PetEntry>) -> Void) {
        let stored = LockieStore.load()
        SharedPetFetcher.latest(snap: stored) { update in
            let now = Date()
            let snap = update?.snap ?? stored
            let remoteBubble = update?.bubble
            // Ortak hayvanda 20 dakikada bir arkadaşa bakılır (iOS pil durumuna göre seyreltebilir); yoksa ağ hiç kullanılmaz.
            // Önümüzdeki 6 saat için yarım saatlik tahminler (açlık barı uygulama açılmadan da azalır)
            var dates = (0...12).map { now.addingTimeInterval(Double($0) * 1800) }
            // Bekleme süresi bittiği an düğme yeniden açılsın
            for action in ["feed", "pet"] {
                if let until = snap?.coolingUntil(action, at: now) { dates.append(until.addingTimeInterval(1)) }
            }
            let entries = dates.sorted().map { entry(at: $0, snap: snap, bubble: remoteBubble) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(snap?.isShared == true ? 20 * 60 : 6 * 3600))))
        }
    }

    private func entry(at date: Date, snap: LockieSnapshot?, bubble: String?) -> PetEntry {
        guard let s = snap else { return PetProvider.empty }
        let n = s.needs(at: date)
        var b = bubble
        if b == nil, let text = s.bubble, let until = s.bubbleUntilUtc.flatMap(LockieDate.parse), until > date { b = text }
        return PetEntry(date: date, snap: s, needs: n, mood: s.mood(at: date, needs: n), bubble: b)
    }
}

// MARK: - App Intents (Besle / Sev)

struct FeedPetIntent: AppIntent {
    static var title: LocalizedStringResource = "Feed"
    static var description = IntentDescription("Feed your Lockie pet")
    static var isDiscoverable: Bool { false }   // yalnız widget düğmesi; Kestirmeler'de görünmez
    func perform() async throws -> some IntentResult {
        LockieStore.perform("feed")
        return .result()
    }
}

struct LovePetIntent: AppIntent {
    static var title: LocalizedStringResource = "Pet"
    static var description = IntentDescription("Pet your Lockie pet")
    static var isDiscoverable: Bool { false }   // yalnız widget düğmesi; Kestirmeler'de görünmez
    func perform() async throws -> some IntentResult {
        LockieStore.perform("pet")
        return .result()
    }
}

// MARK: - Görünümler

private let ink = Color(red: 0.23, green: 0.16, blue: 0.29)
private let cream = Color(red: 1.0, green: 0.94, blue: 0.89)
private let coral = Color(red: 1.0, green: 0.48, blue: 0.42)
private let coralTop = Color(red: 1.0, green: 0.66, blue: 0.56)
private let pink = Color(red: 1.0, green: 0.50, blue: 0.66)
private let pinkTop = Color(red: 1.0, green: 0.74, blue: 0.82)
private let sky = Color(red: 0.36, green: 0.66, blue: 1.0)
private let mint = Color(red: 0.38, green: 0.83, blue: 0.70)

/// iOS 18 "renklendirilmiş" ana ekranda da hayvan kendi renginde kalsın.
struct FullColorImage: View {
    let ui: UIImage
    var body: some View {
        if #available(iOS 18.0, *) {
            Image(uiImage: ui).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFit()
        } else {
            Image(uiImage: ui).resizable().scaledToFit()
        }
    }
}

/// Kilit ekranındaki hayvan: ruh hâline göre değişir, tek renkte okunur.
struct LockPet: View {
    let entry: PetEntry
    let part: String
    var body: some View {
        if let s = entry.snap, let url = LockieStore.lockImage(part, s.pose(for: entry.mood)), let ui = UIImage(contentsOfFile: url.path) {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image(systemName: "pawprint.fill").resizable().scaledToFit().padding(8)
        }
    }
}

extension PetEntry {
    var moodText: String {
        guard let s = snap else { return LockieL10n.openApp }
        return bubble ?? s.t("mood_" + mood, "")
    }
    var moodIcon: String {
        switch mood {
        case "happy": return "sparkles"
        case "sleeping": return "moon.zzz.fill"
        case "sad": return "cloud.drizzle.fill"
        case "sulking": return "exclamationmark.bubble.fill"
        case "sick": return "bandage.fill"
        default: return "heart.fill"
        }
    }
    func part(_ v: Double) -> Double { Swift.max(0, Swift.min(1, v / Swift.max(1, snap?.max ?? 100))) }
}

/// Oyundaki hayvanın birebir görseli (Unity'nin dışa aktardığı, kırpılmış portre).
struct PetImage: View {
    let entry: PetEntry
    var size: LockieStore.Size = .full
    var body: some View {
        if let s = entry.snap, let url = LockieStore.image(s.pose(for: entry.mood), size: size), let ui = UIImage(contentsOfFile: url.path) {
            FullColorImage(ui: ui)
        } else {
            Image(systemName: "pawprint.fill").resizable().scaledToFit().foregroundStyle(pink).padding(18)
        }
    }
}

/// Ruh hâline göre oda ışığı: gündüz sıcak, küs/üzgün soluk, uykuda gece.
struct MoodPalette {
    let top: Color, bottom: Color, floor: Color, glow: Color
    static func of(_ mood: String) -> MoodPalette {
        switch mood {
        case "sleeping":
            return MoodPalette(top: Color(red: 0.20, green: 0.22, blue: 0.44), bottom: Color(red: 0.37, green: 0.33, blue: 0.60),
                               floor: Color(red: 0.27, green: 0.24, blue: 0.47), glow: Color(red: 0.75, green: 0.78, blue: 1.0).opacity(0.35))
        case "sad", "sulking", "sick":
            return MoodPalette(top: Color(red: 0.80, green: 0.81, blue: 0.95), bottom: Color(red: 0.93, green: 0.91, blue: 0.98),
                               floor: Color(red: 0.76, green: 0.73, blue: 0.90), glow: .white.opacity(0.55))
        default:
            return MoodPalette(top: Color(red: 1.0, green: 0.82, blue: 0.73), bottom: Color(red: 1.0, green: 0.94, blue: 0.87),
                               floor: Color(red: 0.99, green: 0.76, blue: 0.62), glow: .white.opacity(0.75))
        }
    }
}

/// Hayvanın odası: pencere ışığı, yumuşak zemin; gece yıldızlar, gündüz küçük ışıltılar.
struct RoomBackground: View {
    var mood: String = "happy"
    var body: some View {
        let p = MoodPalette.of(mood)
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: [p.top, p.bottom], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [p.glow, .clear], center: UnitPoint(x: 0.2, y: 0.1), startRadius: 0, endRadius: Swift.max(g.size.width, g.size.height) * 0.8)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(colors: [p.floor.opacity(0), p.floor.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                        .frame(height: g.size.height * 0.42)
                }
                ForEach(0..<7, id: \.self) { i in
                    let pt = Self.dots[i]
                    Image(systemName: mood == "sleeping" ? "star.fill" : "circle.fill")
                        .font(.system(size: mood == "sleeping" ? CGFloat(5 + (i % 3) * 2) : CGFloat(3 + (i % 3))))
                        .foregroundStyle(.white.opacity(mood == "sleeping" ? 0.75 : 0.55))
                        .position(x: g.size.width * pt.x, y: g.size.height * pt.y)
                }
            }
        }
    }
    private static let dots: [CGPoint] = [CGPoint(x: 0.12, y: 0.30), CGPoint(x: 0.88, y: 0.18), CGPoint(x: 0.70, y: 0.08),
                                         CGPoint(x: 0.30, y: 0.12), CGPoint(x: 0.92, y: 0.44), CGPoint(x: 0.06, y: 0.55), CGPoint(x: 0.50, y: 0.05)]
}

/// Halı (Live Activity kartı kullanır).
struct Rug: View {
    var body: some View {
        ZStack {
            Ellipse().fill(.white.opacity(0.9))
            Ellipse().fill(Color(red: 0.49, green: 0.81, blue: 0.76)).padding(3)
        }
    }
}

/// Sahne: hayvan, altında yumuşak gölge.
struct PetStage: View {
    let entry: PetEntry
    var size: LockieStore.Size = .full
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Ellipse().fill(Color.black.opacity(entry.mood == "sleeping" ? 0.25 : 0.14))
                    .frame(width: g.size.width * 0.62, height: Swift.max(6, g.size.height * 0.09))
                    .blur(radius: 3)
                PetImage(entry: entry, size: size)
                    .frame(width: g.size.width, height: g.size.height * 0.97, alignment: .bottom)
                    .padding(.bottom, g.size.height * 0.025)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
        }
    }
}

/// İhtiyaç halkası: simge ortada, halka doluluk kadar.
struct NeedRing: View {
    let value: Double   // 0...1
    let color: Color
    let icon: String
    var size: CGFloat = 22
    var body: some View {
        let lw = Swift.max(2.5, size * 0.13)
        let low = value < 0.3
        ZStack {
            Circle().fill(.white.opacity(0.9))
            Circle().stroke(color.opacity(0.18), lineWidth: lw).padding(lw / 2)
            Circle().trim(from: 0, to: CGFloat(Swift.max(0.03, value)))
                .stroke(low ? Color(red: 0.93, green: 0.30, blue: 0.30) : color, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(lw / 2)
            Image(systemName: icon).font(.system(size: size * 0.40, weight: .heavy)).foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.10), radius: 1.5, y: 1)
    }
}

struct NeedRings: View {
    let entry: PetEntry
    var size: CGFloat = 22
    var spacing: CGFloat = 4
    var vertical = false
    var body: some View {
        let rings = Group {
            NeedRing(value: entry.part(entry.needs.fullness), color: coral, icon: "fork.knife", size: size)
            NeedRing(value: entry.part(entry.needs.happiness), color: pink, icon: "heart.fill", size: size)
            NeedRing(value: entry.part(entry.needs.energy), color: sky, icon: "bolt.fill", size: size)
        }
        if vertical { VStack(spacing: spacing) { rings } } else { HStack(spacing: spacing) { rings } }
    }
}

/// Ad etiketi (arkadaş haberi varsa onu gösterir).
struct NamePill: View {
    let entry: PetEntry
    var fontSize: CGFloat = 12
    var showNews = true
    var body: some View {
        let s = entry.snap
        HStack(spacing: 4) {
            if showNews, entry.bubble != nil { Image(systemName: "person.2.fill").font(.system(size: fontSize * 0.8, weight: .bold)).foregroundStyle(pink) }
            Text(showNews ? (entry.bubble ?? s?.petName ?? "Lockie") : (s?.petName ?? "Lockie"))
                .font(.system(size: fontSize, weight: .heavy, design: .rounded)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.6)
            if !showNews || entry.bubble == nil, s?.isShared == true { Image(systemName: "person.2.fill").font(.system(size: fontSize * 0.75)).foregroundStyle(pink) }
            if s?.umbrella == true { Image(systemName: "umbrella.fill").font(.system(size: fontSize * 0.75)).foregroundStyle(sky) }
        }
        .padding(.horizontal, fontSize * 0.75).padding(.vertical, fontSize * 0.33)
        .background(Capsule().fill(.white.opacity(0.9)))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

/// Ruh hâli balonu.
struct MoodBubble: View {
    let entry: PetEntry
    var fontSize: CGFloat = 11
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: entry.moodIcon).font(.system(size: fontSize * 0.9, weight: .bold)).foregroundStyle(pink)
            Text(entry.moodText).font(.system(size: fontSize, weight: .bold, design: .rounded)).foregroundStyle(ink.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, fontSize * 0.7).padding(.vertical, fontSize * 0.3)
        .background(Capsule().fill(.white.opacity(0.75)))
    }
}

struct CareButtons: View {
    let entry: PetEntry
    var compact = false
    var height: CGFloat = 32
    var body: some View {
        HStack(spacing: 6) {
            care("feed", FeedPetIntent(), entry.snap?.t("feed", "Feed") ?? "Feed", "fork.knife", coralTop, coral)
            care("pet", LovePetIntent(), entry.snap?.t("pet", "Pet") ?? "Pet", "heart.fill", pinkTop, pink)
        }
    }

    /// Hazırsa simge (+ ad); bekliyorsa kum saati ve geri sayım.
    private func care(_ action: String, _ intent: some AppIntent, _ title: String, _ icon: String, _ top: Color, _ bottom: Color) -> some View {
        let until = entry.snap?.coolingUntil(action, at: entry.date)
        let ready = until == nil
        return Button(intent: intent) {
            HStack(spacing: 4) {
                if let until {
                    Image(systemName: "hourglass")
                    Text(timerInterval: entry.date...until, countsDown: true).monospacedDigit()
                } else {
                    Image(systemName: icon)
                    if !compact { Text(title) }
                }
            }
            .font(.system(size: compact ? 14 : 13, weight: .heavy, design: .rounded))
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity).frame(height: height)
            .background(Capsule().fill(LinearGradient(colors: ready ? [top, bottom] : [Color(white: 0.78), Color(white: 0.64)], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.65), lineWidth: 1.5))
            .shadow(color: (ready ? bottom : .black).opacity(0.28), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .accessibilityLabel(title)
    }
}

struct SmallView: View {
    let entry: PetEntry
    var body: some View {
        ZStack {
            PetStage(entry: entry).padding(.top, 24).padding(.bottom, 40).padding(.horizontal, 10)
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 4) {
                    NamePill(entry: entry, fontSize: 11)
                    Spacer(minLength: 0)
                    NeedRings(entry: entry, size: 21, spacing: 4, vertical: true)
                }
                Spacer(minLength: 0)
                CareButtons(entry: entry, compact: true, height: 30)
            }
            .padding(10)
        }
        .widgetURL(URL(string: "lockie://open"))
    }
}

struct MediumView: View {
    let entry: PetEntry
    var body: some View {
        let s = entry.snap
        HStack(spacing: 8) {
            PetStage(entry: entry).frame(width: 132).padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 7) {
                NamePill(entry: entry, fontSize: 14, showNews: false)
                MoodBubble(entry: entry, fontSize: 11)
                HStack(spacing: 10) {
                    labeled(s?.t("hunger", "Fullness") ?? "", NeedRing(value: entry.part(entry.needs.fullness), color: coral, icon: "fork.knife", size: 30))
                    labeled(s?.t("happiness", "Happiness") ?? "", NeedRing(value: entry.part(entry.needs.happiness), color: pink, icon: "heart.fill", size: 30))
                    labeled(s?.t("energy", "Energy") ?? "", NeedRing(value: entry.part(entry.needs.energy), color: sky, icon: "bolt.fill", size: 30))
                }
                CareButtons(entry: entry, height: 30)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .widgetURL(URL(string: "lockie://open"))
    }

    private func labeled(_ label: String, _ ring: NeedRing) -> some View {
        VStack(spacing: 2) {
            ring
            Text(label).font(.system(size: 8, weight: .bold, design: .rounded)).foregroundStyle(ink.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Büyük boy: hayvan sahnenin ortasında, altta bakım kartı.
struct LargeView: View {
    let entry: PetEntry
    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center) {
                NamePill(entry: entry, fontSize: 17, showNews: false)
                Spacer(minLength: 4)
                MoodBubble(entry: entry, fontSize: 12)
            }
            PetStage(entry: entry, size: .big).frame(maxHeight: .infinity).padding(.horizontal, 20)
            VStack(spacing: 10) {
                NeedRings(entry: entry, size: 40, spacing: 22)
                CareButtons(entry: entry, height: 38)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white.opacity(0.55)))
        }
        .padding(14)
        .widgetURL(URL(string: "lockie://open"))
    }
}

struct CircularView: View {
    let entry: PetEntry
    var body: some View {
        let n = entry.needs
        let low = Swift.min(n.fullness, n.happiness, n.energy) / Swift.max(1, entry.snap?.max ?? 100)
        ZStack {
            AccessoryWidgetBackground()
            LockPet(entry: entry, part: "face").padding(9)
            Circle().stroke(.primary.opacity(0.25), lineWidth: 4).padding(2)
            Circle().trim(from: 0, to: CGFloat(Swift.max(0.03, low))).stroke(.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90)).padding(2).widgetAccentable()
        }
        .widgetURL(URL(string: "lockie://open"))
        .accessibilityLabel("\(entry.snap?.petName ?? "Lockie") \(entry.moodText)")
    }
}

struct RectangularView: View {
    let entry: PetEntry
    var body: some View {
        HStack(spacing: 6) {
            LockPet(entry: entry, part: "body").frame(width: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.snap?.petName ?? "Lockie").font(.headline).lineLimit(1).widgetAccentable()
                Text(entry.moodText).font(.caption2).lineLimit(1)
                HStack(spacing: 4) {
                    need("fork.knife", entry.needs.fullness)
                    need("heart.fill", entry.needs.happiness)
                    need("bolt.fill", entry.needs.energy)
                }
            }
            Spacer(minLength: 0)
        }
        .widgetURL(URL(string: "lockie://open"))
    }

    private func need(_ icon: String, _ v: Double) -> some View {
        let part = CGFloat(Swift.max(0.06, Swift.min(1, v / Swift.max(1, entry.snap?.max ?? 100))))
        return VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.25)).frame(width: 22, height: 4)
                Capsule().fill(.primary).frame(width: 22 * part, height: 4)
            }
        }
    }
}

struct InlineView: View {
    let entry: PetEntry
    var body: some View {
        Text("\(entry.snap?.petName ?? "Lockie") · \(entry.moodText)")
    }
}

struct PetWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: PetEntry
    var body: some View {
        Group {
            switch family {
            case .systemMedium: MediumView(entry: entry)
            case .systemLarge: LargeView(entry: entry)
            case .accessoryCircular: CircularView(entry: entry)
            case .accessoryRectangular: RectangularView(entry: entry)
            case .accessoryInline: InlineView(entry: entry)
            default: SmallView(entry: entry)
            }
        }
        .containerBackground(for: .widget) { RoomBackground(mood: entry.mood) }
    }
}

struct LockiePetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LockiePet", provider: PetProvider()) { PetWidgetView(entry: $0) }
            .configurationDisplayName("Lockie")
            .description(LockieL10n.widgetDescription)
            .contentMarginsDisabled()   // kenar boşluğunu görünümler verir: oda zemini ve hayvan daha büyük
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

enum LockieL10n {
    static var isTurkish: Bool { Locale.preferredLanguages.first?.hasPrefix("tr") == true }
    static var widgetDescription: String { isTurkish ? "Dostun kilit ekranında ve ana ekranında yaşasın." : "Your pet lives on your Lock Screen and Home Screen." }
    static var openApp: String { isTurkish ? "Uygulamayı aç" : "Open the app" }
    static var focus: String { isTurkish ? "Odak" : "Focus" }
}

// MARK: - Live Activity (odak oturumu / uyku)

struct LockieLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LockieActivityAttributes.self) { ctx in
            LiveFrame(ctx: ctx) {
            if let c = ctx.state.card { PetCard(name: ctx.attributes.petName, card: c, stale: ctx.isStale) } else {
            HStack(spacing: 12) {
                liveImage("happy", size: .mid).frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text(ctx.attributes.petName).font(.headline).foregroundStyle(ink)
                    Text(timerInterval: ctx.state.startedAt...ctx.state.endsAt, countsDown: true)
                        .font(.system(size: 26, weight: .heavy).monospacedDigit()).foregroundStyle(coral)
                }
                Spacer()
                ProgressView(timerInterval: ctx.state.startedAt...ctx.state.endsAt, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular).tint(pink).frame(width: 40)
            }
            .padding(14)
            }
            }
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { cardImage(ctx, size: .mid).frame(width: 52, height: 52) }
                DynamicIslandExpandedRegion(.center) { Text(ctx.attributes.petName).font(.headline) }
                DynamicIslandExpandedRegion(.trailing) {
                    if ctx.state.card == nil {
                        Text(timerInterval: ctx.state.startedAt...ctx.state.endsAt, countsDown: true).monospacedDigit().frame(width: 64)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let c = ctx.state.card { CardButtons(card: c) }
                }
            } compactLeading: {
                cardImage(ctx, size: .mini).frame(width: 24, height: 24)
            } compactTrailing: {
                if let c = ctx.state.card {
                    ProgressView(timerInterval: c.fullFrom...c.fullTo, countsDown: true) { EmptyView() } currentValueLabel: { Image(systemName: "fork.knife").font(.system(size: 9)) }
                        .progressViewStyle(.circular).tint(coral).frame(width: 22)
                } else {
                Text(timerInterval: ctx.state.startedAt...ctx.state.endsAt, countsDown: true).monospacedDigit().frame(width: 44)
                }
            } minimal: {
                cardImage(ctx, size: .mini).frame(width: 22, height: 22)
            }
        }
        .carAndWatch()
    }

    private func cardImage(_ ctx: ActivityViewContext<LockieActivityAttributes>, size: LockieStore.Size) -> some View {
        liveImage(ctx.state.card.map { ctx.isStale ? ($0.nextPose ?? $0.pose) : $0.pose } ?? "happy", size: size)
    }

    @ViewBuilder private func liveImage(_ pose: String, size: LockieStore.Size) -> some View {
        if let url = LockieStore.image(pose.isEmpty ? "happy" : pose, size: size), let ui = UIImage(contentsOfFile: url.path) {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image(systemName: "pawprint.fill").resizable().scaledToFit().foregroundStyle(pink)
        }
    }
}

extension WidgetConfiguration {
    /// iOS 18: kartın küçük boyu bizim çizimimizle gösterilir (CarPlay panosu, Apple Watch). Bildirilmezse sistem yalnız minik simgeleri gösterir.
    func carAndWatch() -> some WidgetConfiguration {
        if #available(iOS 18.0, *) { return self.supplementalActivityFamilies([.small]) } else { return self }
    }
}

/// Kilit ekranında geniş kart, araçta ve saatte küçük kart.
struct LiveFrame<Wide: View>: View {
    let ctx: ActivityViewContext<LockieActivityAttributes>
    @ViewBuilder let wide: () -> Wide
    var body: some View {
        if #available(iOS 18.0, *) { FamilyFrame(ctx: ctx, wide: wide) } else { wide().activityBackgroundTint(cream) }
    }
}

@available(iOS 18.0, *)
struct FamilyFrame<Wide: View>: View {
    @Environment(\.activityFamily) private var family
    let ctx: ActivityViewContext<LockieActivityAttributes>
    let wide: () -> Wide
    var body: some View {
        if family == .small { SmallCard(ctx: ctx).activityBackgroundTint(Color(red: 0.29, green: 0.15, blue: 0.47)) } else { wide().activityBackgroundTint(cream) }
    }
}

/// CarPlay panosu ve Apple Watch: tek bakışta dost, adı, hâli ve iki ihtiyacı. Araçta dikkat dağıtmasın diye düğme yok.
@available(iOS 18.0, *)
struct SmallCard: View {
    let ctx: ActivityViewContext<LockieActivityAttributes>
    private var pose: String {
        guard let c = ctx.state.card else { return "happy" }
        return ctx.isStale ? (c.nextPose ?? c.pose) : c.pose
    }
    var body: some View {
        GeometryReader { g in
            HStack(spacing: g.size.width * 0.05) {
                pet.frame(width: min(g.size.height, g.size.width * 0.42), height: g.size.height)
                VStack(alignment: .leading, spacing: g.size.height * 0.05) {
                    Text(ctx.attributes.petName).font(.system(size: min(24, g.size.height * 0.27), weight: .heavy, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    if let c = ctx.state.card {
                        Text(ctx.isStale ? (c.nextText ?? c.text) : c.text).font(.system(size: min(15, g.size.height * 0.17), weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.7)
                        bar("fork.knife", c.fullFrom, c.fullTo, Color(red: 1.0, green: 0.76, blue: 0.24), g.size.height)
                        bar("heart.fill", c.joyFrom, c.joyTo, Color(red: 1.0, green: 0.48, blue: 0.68), g.size.height)
                    } else {
                        Text(timerInterval: ctx.state.startedAt...ctx.state.endsAt, countsDown: true)
                            .font(.system(size: min(30, g.size.height * 0.36), weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.30)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(LinearGradient(colors: [Color(red: 0.36, green: 0.24, blue: 0.83), Color(red: 0.80, green: 0.36, blue: 0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .widgetURL(URL(string: "lockie://open"))
    }

    private var pet: some View {
        ZStack {
            Circle().fill(.white.opacity(0.20)).scaleEffect(0.94)
            if let url = LockieStore.image(pose.isEmpty ? "happy" : pose, size: .card), let ui = UIImage(contentsOfFile: url.path) {
                Image(uiImage: ui).resizable().scaledToFit()
            } else {
                Image(systemName: "pawprint.fill").resizable().scaledToFit().foregroundStyle(.white).padding(14)
            }
        }
    }

    private func bar(_ icon: String, _ from: Date, _ to: Date, _ color: Color, _ h: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: min(12, h * 0.13), weight: .bold)).foregroundStyle(color).frame(width: 14)
            ProgressView(timerInterval: from...to, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }.tint(color)
        }
    }
}

/// Kilit ekranındaki renkli dost: oyundaki görselin aynısı. Düğmeler oyunu açar, bakım odada hareketiyle yapılır.
struct PetCard: View {
    let name: String
    let card: LockieActivityAttributes.Card
    let stale: Bool
    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                Rug().frame(width: 112, height: 30)
                if let url = LockieStore.image(stale ? (card.nextPose ?? card.pose) : card.pose, size: .card), let ui = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: ui).resizable().scaledToFit().frame(width: 108, height: 108).padding(.bottom, 8)
                } else {
                    Image(systemName: "pawprint.fill").resizable().scaledToFit().foregroundStyle(pink).frame(width: 60, height: 60)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(name).font(.system(size: 18, weight: .heavy)).foregroundStyle(ink).lineLimit(1)
                    if card.shared { Image(systemName: "person.2.fill").font(.caption2).foregroundStyle(pink) }
                    Spacer(minLength: 0)
                    Text(stale ? (card.nextText ?? card.text) : card.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.opacity(0.75)).lineLimit(1)
                }
                flow("fork.knife", card.fullFrom, card.fullTo, coral)
                flow("heart.fill", card.joyFrom, card.joyTo, pink)
                CardButtons(card: card)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .widgetURL(URL(string: "lockie://open"))
    }

    /// Zamanla kendiliğinden azalan çubuk.
    private func flow(_ icon: String, _ from: Date, _ to: Date, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(color).frame(width: 14)
            ProgressView(timerInterval: from...to, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }.tint(color)
        }
    }
}

struct CardButtons: View {
    let card: LockieActivityAttributes.Card
    var body: some View {
        HStack(spacing: 8) {
            link("lockie://open?care=feed", card.feed, "fork.knife", coral)
            link("lockie://open?care=pet", card.love, "heart.fill", pink)
        }
    }

    private func link(_ url: String, _ title: String, _ icon: String, _ color: Color) -> some View {
        Link(destination: URL(string: url)!) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                .frame(maxWidth: .infinity).padding(.vertical, 6).background(Capsule().fill(color))
        }
    }
}

@main
struct LockieWidgetBundle: WidgetBundle {
    var body: some Widget {
        LockiePetWidget()
        LockieLiveActivity()
    }
}
