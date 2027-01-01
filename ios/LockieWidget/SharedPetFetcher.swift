// Ortak (grup) hayvan: widget, uygulama açılmadan arkadaşın son bakımını Firestore'dan okur:
// "Ayşe besledi" baloncuğu ve ihtiyaçların güncel hâli. firebase.json yoksa (hayvan paylaşılmamışsa) ağa hiç çıkmaz.
// Unity, App Group klasörüne firebase.json yazar: projectId, apiKey, refreshToken, shareId, uid, bubbleHours.
import Foundation

enum SharedPetFetcher {
    struct Update {
        var snap: LockieSnapshot
        var bubble: String?
    }

    static func latest(snap: LockieSnapshot?, completion: @escaping (Update?) -> Void) {
        guard let snap = snap, snap.isShared == true, let cfg = LockieStore.readText("firebase.json"),
              let project = cfg["projectId"], let key = cfg["apiKey"], let refresh = cfg["refreshToken"],
              let share = cfg["shareId"], !project.isEmpty, !key.isEmpty, !refresh.isEmpty, !share.isEmpty,
              let tokenUrl = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(key)"),
              let docUrl = URL(string: "https://firestore.googleapis.com/v1/projects/\(project)/databases/(default)/documents/sharedPets/\(share)")
        else { completion(nil); return }
        let hours = Double(cfg["bubbleHours"] ?? "") ?? 6
        let myUid = cfg["uid"] ?? ""

        let lock = NSLock()
        var done = false
        func finish(_ u: Update?) {
            lock.lock(); let first = !done; done = true; lock.unlock()
            if first { completion(u) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { finish(nil) }   // widget süresi sınırlı

        var tokenReq = URLRequest(url: tokenUrl)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = Data("grant_type=refresh_token&refresh_token=\(refresh)".utf8)
        URLSession.shared.dataTask(with: tokenReq) { data, _, _ in
            guard let j = object(data), let token = j["id_token"] as? String else { finish(nil); return }
            var req = URLRequest(url: docUrl)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { data, _, _ in
                guard let fields = object(data)?["fields"] as? [String: Any] else { finish(nil); return }
                func s(_ k: String) -> String? { (fields[k] as? [String: Any])?["stringValue"] as? String }
                var fresh = snap
                let shared = object(s("json").map { Data($0.utf8) })
                if let pet = shared?["pet"] as? [String: Any] { apply(pet, to: &fresh) }
                var bubble = greeting(shared?["feed"] as? [[String: Any]], cfg: cfg, myUid: myUid, hours: hours, snap: snap)
                if bubble == nil, let actor = s("lastActorId"), actor != myUid, let name = cfg["name_" + actor] ?? cfg["friend"], let action = s("lastAction"),
                   let at = s("lastActionUtc").flatMap(LockieDate.parse), Date().timeIntervalSince(at) < hours * 3600,
                   let text = snap.texts?["bubble_" + action] {
                    bubble = text.replacingOccurrences(of: "{0}", with: name).replacingOccurrences(of: "{1}", with: snap.petName ?? "")
                }
                finish(Update(snap: fresh, bubble: bubble))
            }.resume()
        }.resume()
    }

    /// Arkadaşın hazır selamı ("Ayşe: Günaydın!"): oyunda görülmediyse, ardından gelen bakım onu örtmez.
    private static func greeting(_ feed: [[String: Any]]?, cfg: [String: String], myUid: String, hours: Double, snap: LockieSnapshot) -> String? {
        var last: [String: (action: String, at: Date)] = [:]   // kişi başına akıştaki son selam
        for item in feed ?? [] {
            guard let id = item["id"] as? String, id != myUid, let action = item["action"] as? String, action.hasPrefix("hi_"),
                  let at = (item["atUtc"] as? String).flatMap(LockieDate.parse) else { continue }
            last[id] = (action, at)
        }
        var best: (id: String, action: String, at: Date)?
        for (id, hi) in last {
            if let seen = cfg["hi_" + id].flatMap(LockieDate.parse), abs(seen.timeIntervalSince(hi.at)) < 0.01 { continue }
            if Date().timeIntervalSince(hi.at) >= hours * 3600 { continue }
            if best == nil || hi.at > best!.at { best = (id, hi.action, hi.at) }
        }
        guard let b = best, let name = cfg["name_" + b.id] ?? cfg["friend"], let text = snap.texts?["bubble_" + b.action] else { return nil }
        return text.replacingOccurrences(of: "{0}", with: name).replacingOccurrences(of: "{1}", with: snap.petName ?? "")
    }

    private static func object(_ data: Data?) -> [String: Any]? {
        guard let data = data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Sunucudaki ihtiyaçlar yalnız widget'taki bilgiden yeniyse alınır (widget'tan az önce beslendiyse çubuk geri düşmesin).
    private static func apply(_ pet: [String: Any], to snap: inout LockieSnapshot) {
        guard let needs = pet["needs"] as? [String: Any], let at = pet["lastSimulatedUtc"] as? String,
              let date = LockieDate.parse(at), date > snap.updated,
              let f = needs["fullness"] as? Double, let h = needs["happiness"] as? Double, let e = needs["energy"] as? Double else { return }
        snap.fullness = f
        snap.happiness = h
        snap.energy = e
        snap.updatedUtc = at
        guard let last = pet["lastActionUtc"] as? [String: Any], let minutes = snap.cooldownMinutes else { return }
        for (action, wait) in minutes {
            if let t = (last[action] as? String).flatMap(LockieDate.parse) {
                var until = snap.cooldownUntilUtc ?? [:]
                until[action] = LockieDate.format(t.addingTimeInterval(wait * 60))
                snap.cooldownUntilUtc = until
            }
        }
    }
}
