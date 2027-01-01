// Lockie widget — ortak veri modeli ve App Group deposu.
// Unity (LockieBridge.swift) anlık görüntüyü "lockie.snapshot" anahtarına JSON olarak yazar.
// Widget bu görüntüden ihtiyaçları şimdiki zamana kadar tahmin eder (Unity'deki NeedsSimulator ile aynı formül),
// düğmeye basılınca "lockie.pendingActions" kuyruğuna ekler; Unity açılınca kuyruğu kesinleştirir.
import Foundation
import WidgetKit

enum LockieStore {
    static let group = "group.com.lockie.oyun"
    static let snapshotKey = "lockie.snapshot"
    static let pendingKey = "lockie.pendingActions"
    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

    static func load() -> LockieSnapshot? {
        guard let s = defaults?.string(forKey: snapshotKey), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LockieSnapshot.self, from: d)
    }

    /// Live Activity görselleri sunuldukları boyuttan büyük olmamalı (büyük görsel etkinliği engelleyebilir):
    /// .mini 80 px (Dynamic Island küçük alan), .mid 160 px (genişletilmiş alan), .card 324 px (kilit ekranı kartı).
    /// Ana ekran: .full 420 px (küçük/orta widget), .big 720 px (büyük widget). Yoksa pet_ kullanılır.
    enum Size: String { case full = "pet_", big = "big_", mini = "mini_", mid = "mid_", card = "card_" }

    static func image(_ pose: String, small: Bool = false) -> URL? { image(pose, size: small ? .mini : .full) }

    static func image(_ pose: String, size: Size) -> URL? {
        guard let dir = container else { return nil }
        if size != .full {
            let m = dir.appendingPathComponent("\(size.rawValue)\(pose).png")
            if FileManager.default.fileExists(atPath: m.path) { return m }
            if size != .card && size != .big { return nil }   // küçük alana büyük görsel verilmez; düz simge gösterilir
        }
        let u = dir.appendingPathComponent("pet_\(pose).png")
        if FileManager.default.fileExists(atPath: u.path) { return u }
        let idle = dir.appendingPathComponent("pet_idle.png")
        return FileManager.default.fileExists(atPath: idle.path) ? idle : nil
    }

    /// Kilit ekranı için tek renkte okunan küçük görsel ("face" = yalnız yüz, "body" = tüm gövde).
    static func lockImage(_ part: String, _ pose: String) -> URL? {
        guard let dir = container else { return nil }
        for name in [pose, "idle"] {
            let u = dir.appendingPathComponent("lock_\(part)_\(name).png")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    static func readText(_ name: String) -> [String: String]? {
        guard let u = container?.appendingPathComponent(name), let d = try? Data(contentsOf: u) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: String]
    }

    /// Widget / kilit ekranı düğmesi: işlemi kuyruğa ekler ve görüntüyü iyimser olarak günceller.
    /// Bakım her zaman ücretsizdir; bekleme süresi dolmadıysa hiçbir şey yapmaz.
    @discardableResult
    static func perform(_ action: String, source: String = "widget") -> Bool {
        guard let d = defaults, let raw = d.string(forKey: snapshotKey),
              var dict = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let snap = try? JSONDecoder().decode(LockieSnapshot.self, from: Data(raw.utf8)) else { return false }
        let now = Date()
        if let until = snap.cooldownUntilUtc?[action].flatMap(LockieDate.parse), until > now { return false }

        var list = (try? JSONSerialization.jsonObject(with: Data((d.string(forKey: pendingKey) ?? "[]").utf8))) as? [[String: Any]] ?? []
        list.append(["id": UUID().uuidString, "petId": snap.petId ?? "", "action": action,
                     "atUtc": LockieDate.format(now), "source": source])
        if let data = try? JSONSerialization.data(withJSONObject: list) { d.set(String(decoding: data, as: UTF8.self), forKey: pendingKey) }

        // İyimser güncelleme: şimdiki değerlere düğme etkisini ekle
        var n = snap.needs(at: now)
        if let e = snap.buttonEffects?[action] {
            n.fullness = min(snap.max, max(0, n.fullness + e.fullness))
            n.happiness = min(snap.max, max(0, n.happiness + e.happiness))
            n.energy = min(snap.max, max(0, n.energy + e.energy))
        }
        dict["fullness"] = n.fullness
        dict["happiness"] = n.happiness
        dict["energy"] = n.energy
        dict["updatedUtc"] = LockieDate.format(now)
        dict["lastWidgetAction"] = action
        // Bekleme süresi hemen başlasın: art arda basınca çubuk boş yere dolmasın
        if let minutes = snap.cooldownMinutes?[action] {
            var until = dict["cooldownUntilUtc"] as? [String: Any] ?? [:]
            until[action] = LockieDate.format(now.addingTimeInterval(minutes * 60))
            dict["cooldownUntilUtc"] = until
        }
        if let data = try? JSONSerialization.data(withJSONObject: dict) { d.set(String(decoding: data, as: UTF8.self), forKey: snapshotKey) }
        return true
    }
}

enum LockieDate {
    private static let f: ISO8601DateFormatter = { let x = ISO8601DateFormatter(); x.formatOptions = [.withInternetDateTime]; return x }()
    /// .NET kesirli saniyeleri (7 hane) ISO8601DateFormatter'ın anlayacağı biçime indirger.
    static func parse(_ s: String) -> Date? {
        var t = s
        var frac = 0.0
        if let dot = t.firstIndex(of: "."), let end = t[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            frac = Double("0" + t[dot..<end]) ?? 0
            t.removeSubrange(dot..<end)
        }
        if !t.hasSuffix("Z") && !t.contains("+") && t.count == 19 { t += "Z" }
        return f.date(from: t)?.addingTimeInterval(frac)
    }
    static func format(_ d: Date) -> String { f.string(from: d) }
}

struct NeedTriple: Codable { var fullness: Double; var happiness: Double; var energy: Double }

struct LockieSnapshot: Codable {
    var petId: String?
    var petName: String?
    var species: String?
    var breed: String?
    var stage: String?
    var mood: String?
    var fullness: Double
    var happiness: Double
    var energy: Double
    var max: Double
    var decayPerHour: NeedTriple?
    var sleepDecayMultiplier: Double?
    var sleepEnergyRegenPerHour: Double?
    var sleepStartHour: Double?
    var sleepEndHour: Double?
    var utcOffsetMinutes: Int?
    var happyAbove: Double?
    var sadBelow: Double?
    var sulkBelow: Double?
    var sick: Bool?
    var updatedUtc: String?
    var buttonEffects: [String: NeedTriple]?
    var cooldownUntilUtc: [String: String]?
    var cooldownMinutes: [String: Double]?
    var isShared: Bool?
    var bubble: String?
    var bubbleUntilUtc: String?
    var umbrella: Bool?
    var birdsOnBack: Bool?
    var curled: Bool?
    var texts: [String: String]?
    var focusEndsInMinutes: Double?

    func t(_ key: String, _ fallback: String) -> String { texts?[key] ?? fallback }

    /// Düğme bekliyorsa bitiş zamanı, hazırsa nil.
    func coolingUntil(_ action: String, at date: Date) -> Date? {
        guard let d = cooldownUntilUtc?[action].flatMap(LockieDate.parse), d > date else { return nil }
        return d
    }

    var updated: Date { updatedUtc.flatMap(LockieDate.parse) ?? Date() }

    func isAsleep(at date: Date) -> Bool {
        guard let s = sleepStartHour, let e = sleepEndHour else { return false }
        let local = date.addingTimeInterval(Double(utcOffsetMinutes ?? 0) * 60)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = cal.dateComponents([.hour, .minute], from: local)
        let h = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
        return s > e ? (h >= s || h < e) : (h >= s && h < e)
    }

    /// Unity'deki NeedsSimulator.Advance ile aynı adım adım tahmin (15 dk adım).
    func needs(at date: Date) -> NeedTriple {
        var n = NeedTriple(fullness: fullness, happiness: happiness, energy: energy)
        guard let d = decayPerHour else { return n }
        var t = updated
        let step: TimeInterval = 15 * 60
        let limit = min(date.timeIntervalSince(t), 72 * 3600)
        var done: TimeInterval = 0
        while done < limit {
            let h = min(step, limit - done) / 3600
            let asleep = isAsleep(at: t)
            let mul = asleep ? (sleepDecayMultiplier ?? 1) : 1
            n.fullness -= d.fullness * mul * h
            n.happiness -= d.happiness * mul * h
            n.energy += asleep ? (sleepEnergyRegenPerHour ?? 0) * h : -d.energy * h
            n.fullness = Swift.min(max, Swift.max(0, n.fullness))
            n.happiness = Swift.min(max, Swift.max(0, n.happiness))
            n.energy = Swift.min(max, Swift.max(0, n.energy))
            done += h * 3600
            t = t.addingTimeInterval(h * 3600)
        }
        return n
    }

    /// Unity MoodEvaluator ile aynı sıra: hasta → uyku → küs → üzgün → mutlu → huzurlu.
    func mood(at date: Date, needs n: NeedTriple) -> String {
        if sick == true { return "sick" }
        if isAsleep(at: date) { return "sleeping" }
        let lowest = Swift.min(n.fullness, n.happiness, n.energy)
        let avg = (n.fullness + n.happiness + n.energy) / 3
        if lowest < (sulkBelow ?? 10) { return "sulking" }
        if avg < (sadBelow ?? 40) { return "sad" }
        if avg >= (happyAbove ?? 70) { return "happy" }
        return "content"
    }

    func pose(for mood: String) -> String {
        if curled == true { return "curl" }
        switch mood {
        case "happy": return "happy"
        case "sad": return "sad"
        case "sulking": return "sulk"
        case "sick": return "sick"
        case "sleeping": return "sleep"
        default: return "idle"
        }
    }
}
