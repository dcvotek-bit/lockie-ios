// Lockie — Unity ↔ iOS köprüsü (UnityFramework hedefinde derlenir).
// C# tarafı: Assets/_Lockie/Scripts/Runtime/Native/LockieNative.cs ([DllImport("__Internal")]).
// Geri bildirim: UnitySendMessage("LockieNative", "OnXxx", veri).
//
// - App Group (widget ile ortak veri): anlık görüntü, bekleyen işlemler, hayvan görselleri
// - WidgetKit yenileme, Live Activity (odak / uyku), yerel bildirim, CoreMotion adım, paylaşım sayfası,
//   StoreKit 2 altın paketleri, Apple Watch (WatchConnectivity)
import Foundation
import UIKit
import WidgetKit
import UserNotifications
import StoreKit
import WatchConnectivity
import CoreMotion
#if canImport(ActivityKit)
import ActivityKit
#endif

@_silgen_name("UnitySendMessage")
func LockieUnitySendMessage(_ obj: UnsafePointer<CChar>, _ method: UnsafePointer<CChar>, _ msg: UnsafePointer<CChar>)

private func sendToUnity(_ method: String, _ msg: String) {
    DispatchQueue.main.async {
        "LockieNative".withCString { o in method.withCString { m in msg.withCString { s in LockieUnitySendMessage(o, m, s) } } }
    }
}

private func str(_ p: UnsafePointer<CChar>?) -> String { p.map { String(cString: $0) } ?? "" }

// MARK: - App Group

enum LockieShared {
    static var group = "group.com.lockie.oyun"
    static let snapshotKey = "lockie.snapshot"
    static let pendingKey = "lockie.pendingActions"
    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }
}

/// Düşük Güç Modu açıksa oyun daha az kare çizer.
@_cdecl("LockiePower_Low")
public func LockiePower_Low() -> Int32 { ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0 }

@_cdecl("LockieWidget_SetAppGroup")
public func LockieWidget_SetAppGroup(_ group: UnsafePointer<CChar>?) {
    LockieShared.group = str(group)
    LockieWatchLink.shared.activate()
}

@_cdecl("LockieWidget_WriteSnapshot")
public func LockieWidget_WriteSnapshot(_ json: UnsafePointer<CChar>?) {
    let s = str(json)
    LockieShared.defaults?.set(s, forKey: LockieShared.snapshotKey)
    LockieWatchLink.shared.push(snapshot: s)
}

/// Widget / saat / bildirim düğmelerinden biriken işlemleri döner ve kuyruğu boşaltır (JSON dizi).
@_cdecl("LockieWidget_TakePending")
public func LockieWidget_TakePending() -> UnsafeMutablePointer<CChar>? {
    guard let d = LockieShared.defaults, let s = d.string(forKey: LockieShared.pendingKey), !s.isEmpty else { return nil }
    d.removeObject(forKey: LockieShared.pendingKey)
    return strdup(s)
}

@_cdecl("LockieWidget_WriteImage")
public func LockieWidget_WriteImage(_ name: UnsafePointer<CChar>?, _ bytes: UnsafePointer<UInt8>?, _ length: Int32) {
    guard let dir = LockieShared.container, let bytes = bytes, length > 0 else { return }
    let data = Data(bytes: bytes, count: Int(length))
    let n = str(name)
    try? data.write(to: dir.appendingPathComponent(n), options: .atomic)
    if n == "pet_happy.png" || n == "pet_idle.png" { LockieWatchLink.shared.push(image: data, name: n) }
}

@_cdecl("LockieWidget_WriteText")
public func LockieWidget_WriteText(_ name: UnsafePointer<CChar>?, _ text: UnsafePointer<CChar>?) {
    guard let dir = LockieShared.container else { return }
    try? str(text).data(using: .utf8)?.write(to: dir.appendingPathComponent(str(name)), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
}

@_cdecl("LockieWidget_ClearImages")
public func LockieWidget_ClearImages() {
    guard let dir = LockieShared.container,
          let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
    for f in files where f.pathExtension == "png" { try? FileManager.default.removeItem(at: f) }
}

/// Kaç Lockie widget'ı ekli? Yanıt OnWidgets ile gelir.
@_cdecl("LockieWidget_Count")
public func LockieWidget_Count() {
    WidgetCenter.shared.getCurrentConfigurations { result in
        if case .success(let list) = result { sendToUnity("OnWidgets", String(list.count)) }
    }
}

@_cdecl("LockieWidget_Reload")
public func LockieWidget_Reload() {
    WidgetCenter.shared.reloadAllTimelines()
}

// MARK: - Live Activity

private let isoOut: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

private func parseDate(_ s: String?) -> Date? {
    guard var s = s else { return nil }
    if let dot = s.firstIndex(of: "."), let z = s.firstIndex(where: { $0 == "Z" || $0 == "+" }), dot < z { s.removeSubrange(dot..<z) }
    return isoOut.date(from: s)
}

private struct LiveState: Decodable {
    var kind: String?; var petName: String?; var mood: String?; var imageKey: String?; var endsUtc: String?; var startedUtc: String?
}

@_cdecl("LockieLive_Supported")
public func LockieLive_Supported() -> Int32 {
    #if canImport(ActivityKit)
    if #available(iOS 16.2, *) { return ActivityAuthorizationInfo().areActivitiesEnabled ? 1 : 0 }
    #endif
    return 0
}

@_cdecl("LockieLive_Start")
public func LockieLive_Start(_ json: UnsafePointer<CChar>?) {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *), let st = try? JSONDecoder().decode(LiveState.self, from: Data(str(json).utf8)) else { return }
    for a in Activity<LockieActivityAttributes>.activities where a.attributes.kind != "pet" { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    let attrs = LockieActivityAttributes(kind: st.kind ?? "focus", petName: st.petName ?? "")
    let state = LockieActivityAttributes.ContentState(mood: st.mood ?? "happy", imageKey: st.imageKey ?? "",
                                                      endsAt: parseDate(st.endsUtc) ?? Date().addingTimeInterval(1500),
                                                      startedAt: parseDate(st.startedUtc) ?? Date())
    _ = try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: state.endsAt), pushType: nil)
    #endif
}

@_cdecl("LockieLive_Update")
public func LockieLive_Update(_ json: UnsafePointer<CChar>?) {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *), let st = try? JSONDecoder().decode(LiveState.self, from: Data(str(json).utf8)) else { return }
    for a in Activity<LockieActivityAttributes>.activities where a.attributes.kind != "pet" {
        var s = a.content.state
        if let m = st.mood { s.mood = m }
        if let k = st.imageKey { s.imageKey = k }
        if let e = parseDate(st.endsUtc) { s.endsAt = e }
        Task { await a.update(.init(state: s, staleDate: s.endsAt)) }
    }
    #endif
}

@_cdecl("LockieLive_End")
public func LockieLive_End() {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *) else { return }
    for a in Activity<LockieActivityAttributes>.activities where a.attributes.kind != "pet" { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    #endif
}

/// Kilit ekranındaki renkli dost kartı. iOS bir kartı en çok 8 saat canlı tutar; oyun her açıldığında süre yenilenir.
private struct LiveCard: Decodable {
    var petName: String?; var pose: String?; var text: String?; var nextPose: String?; var nextText: String?; var nextUtc: String?
    var feed: String?; var love: String?; var shared: Bool?
    var fullFrom: String?; var fullTo: String?; var joyFrom: String?; var joyTo: String?
}

private var cardStarted: Date?

@_cdecl("LockieLive_Card")
public func LockieLive_Card(_ json: UnsafePointer<CChar>?) {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *), ActivityAuthorizationInfo().areActivitiesEnabled,
          let c = try? JSONDecoder().decode(LiveCard.self, from: Data(str(json).utf8)) else { return }
    let now = Date()
    let card = LockieActivityAttributes.Card(pose: c.pose ?? "happy", text: c.text ?? "", nextPose: c.nextPose, nextText: c.nextText,
        fullFrom: parseDate(c.fullFrom) ?? now, fullTo: parseDate(c.fullTo) ?? now.addingTimeInterval(3600),
        joyFrom: parseDate(c.joyFrom) ?? now, joyTo: parseDate(c.joyTo) ?? now.addingTimeInterval(3600),
        feed: c.feed ?? "Feed", love: c.love ?? "Pet", shared: c.shared ?? false)
    var state = LockieActivityAttributes.ContentState(mood: "", imageKey: "", endsAt: now.addingTimeInterval(8 * 3600), startedAt: now)
    state.card = card
    let content = ActivityContent(state: state, staleDate: parseDate(c.nextUtc))
    let name = c.petName ?? "Lockie"
    let live = Activity<LockieActivityAttributes>.activities.filter { $0.attributes.kind == "pet" }
    let fresh = cardStarted.map { now.timeIntervalSince($0) < 2 * 3600 } ?? false
    if fresh, let a = live.first(where: { $0.activityState == .active && $0.attributes.petName == name }) {
        Task { await a.update(content) }
        return
    }
    // Yeni kart yalnız uygulama öndeyken açılabilir; arka plana geçerken eski kart tazelenir
    guard UIApplication.shared.applicationState == .active else {
        for a in live { Task { await a.update(content) } }
        return
    }
    guard (try? Activity.request(attributes: LockieActivityAttributes(kind: "pet", petName: name), content: content, pushType: nil)) != nil else { return }
    cardStarted = now
    for a in live { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    #endif
}

@_cdecl("LockieLive_CardEnd")
public func LockieLive_CardEnd() {
    cardStarted = nil
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *) else { return }
    for a in Activity<LockieActivityAttributes>.activities where a.attributes.kind == "pet" { Task { await a.end(nil, dismissalPolicy: .immediate) } }
    #endif
}

// MARK: - Bildirimler (günde en çok 2; sınırı oyun mantığı koyar)

@_cdecl("LockieNotif_Request")
public func LockieNotif_Request() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in sendToUnity("OnNotifPermission", ok ? "1" : "0") }
}

@_cdecl("LockieNotif_CancelAll")
public func LockieNotif_CancelAll() {
    // Tek çağrı: ardından kurulan yeni bildirimleri geç gelen bir silme yok etmesin
    UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
}

@_cdecl("LockieNotif_Schedule")
public func LockieNotif_Schedule(_ id: UnsafePointer<CChar>?, _ unixSeconds: Double, _ title: UnsafePointer<CChar>?, _ body: UnsafePointer<CChar>?) {
    let content = UNMutableNotificationContent()
    content.title = str(title)
    content.body = str(body)
    content.sound = .default
    let date = Date(timeIntervalSince1970: unixSeconds)
    let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "lockie." + str(id), content: content, trigger: trigger))
}

// MARK: - Adım sayısı (CoreMotion; veri telefondan çıkmaz)

private let pedometer = CMPedometer()

/// İlk sorgu iOS'un izin penceresini açar; yanıt OnSteps ile gelir (-1: izin yok).
@_cdecl("LockieSteps_Request")
public func LockieSteps_Request() { LockieSteps_Today() }

@_cdecl("LockieSteps_Today")
public func LockieSteps_Today() {
    guard CMPedometer.isStepCountingAvailable() else { sendToUnity("OnSteps", "-1"); return }
    pedometer.queryPedometerData(from: Calendar.current.startOfDay(for: Date()), to: Date()) { data, _ in
        sendToUnity("OnSteps", String(data?.numberOfSteps.intValue ?? -1))
    }
}

// MARK: - Paylaşım kartı

private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    var vc = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
    while let p = vc?.presentedViewController { vc = p }
    return vc
}

@_cdecl("LockieShare_Png")
public func LockieShare_Png(_ bytes: UnsafePointer<UInt8>?, _ length: Int32, _ text: UnsafePointer<CChar>?) {
    guard let bytes = bytes, length > 0, let img = UIImage(data: Data(bytes: bytes, count: Int(length))) else { return }
    let caption = str(text)
    DispatchQueue.main.async {
        guard let vc = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [img, caption], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = vc.view
        vc.present(sheet, animated: true)
    }
}

@_cdecl("LockieShare_Text")
public func LockieShare_Text(_ text: UnsafePointer<CChar>?) {
    let message = str(text)
    DispatchQueue.main.async {
        guard let vc = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [message], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = vc.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1)
        vc.present(sheet, animated: true)
    }
}

// MARK: - StoreKit 2 (altın paketleri, tüketilebilir)

private struct ProductOut: Encodable { let productId: String; let localizedPrice: String }
private struct PurchaseOut: Encodable { let success: Bool; let productId: String; let transactionId: String?; let error: String?; var late: Bool = false }

private func json<T: Encodable>(_ v: T) -> String { (try? String(data: JSONEncoder().encode(v), encoding: .utf8) ?? "") ?? "" }

private var cachedProducts: [String: Product] = [:]
/// Unity altını verip kaydedene kadar açık tutulan işlemler (yalnız ana iş parçacığından erişilir).
@MainActor private var openTransactions: [String: StoreKit.Transaction] = [:]
private var storeListener: Task<Void, Never>?

/// Uygulama kapalıyken onaylanan ya da yarım kalan satın almalar.
private func startStoreListener() {
    guard storeListener == nil else { return }
    storeListener = Task {
        func late(_ v: VerificationResult<StoreKit.Transaction>) async {
            guard case .verified(let tx) = v, tx.revocationDate == nil else { return }
            await MainActor.run { openTransactions[String(tx.id)] = tx }
            sendToUnity("OnPurchase", json(PurchaseOut(success: true, productId: tx.productID, transactionId: String(tx.id), error: nil, late: true)))
        }
        for await v in StoreKit.Transaction.unfinished { await late(v) }
        for await v in StoreKit.Transaction.updates { await late(v) }
    }
}

/// Unity altını verdi ve kaydetti: işlem kapatılabilir.
@_cdecl("LockieStore_Finish")
public func LockieStore_Finish(_ transactionId: UnsafePointer<CChar>?) {
    let id = str(transactionId)
    Task { @MainActor in
        if let tx = openTransactions.removeValue(forKey: id) { await tx.finish() }
    }
}

/// Apple'ın promosyon (teklif) kodu penceresi. Kullanılan kodun işlemi Transaction.updates ile gelir (startStoreListener).
@_cdecl("LockieStore_Redeem")
public func LockieStore_Redeem() {
    startStoreListener()
    Task { @MainActor in
        guard let scene = topViewController()?.view.window?.windowScene else { sendToUnity("OnRedeemClosed", "no_scene"); return }
        do {
            try await AppStore.presentOfferCodeRedeemSheet(in: scene)
            sendToUnity("OnRedeemClosed", "")
        } catch { sendToUnity("OnRedeemClosed", error.localizedDescription) }
    }
}

@_cdecl("LockieStore_Load")
public func LockieStore_Load(_ idsJson: UnsafePointer<CChar>?) {
    let ids = (try? JSONDecoder().decode([String].self, from: Data(str(idsJson).utf8))) ?? []
    startStoreListener()
    Task {
        let products = (try? await Product.products(for: ids)) ?? []
        for p in products { cachedProducts[p.id] = p }
        sendToUnity("OnStoreProducts", json(products.map { ProductOut(productId: $0.id, localizedPrice: $0.displayPrice) }))
    }
}

@_cdecl("LockieStore_Buy")
public func LockieStore_Buy(_ productId: UnsafePointer<CChar>?) {
    let id = str(productId)
    Task {
        func done(_ ok: Bool, _ tx: String?, _ err: String?) {
            sendToUnity("OnPurchase", json(PurchaseOut(success: ok, productId: id, transactionId: tx, error: err)))
        }
        do {
            var product = cachedProducts[id]
            if product == nil { product = try await Product.products(for: [id]).first }
            guard let p = product else { done(false, nil, "product_not_found"); return }
            switch try await p.purchase() {
            case .success(let verification):
                guard case .verified(let tx) = verification else { done(false, nil, "unverified"); return }
                // Altın Unity'de verilip kaydedilir, sonra LockieStore_Finish çağrılır. Çökerse işlem açık kalır ve yeniden gelir.
                await MainActor.run { openTransactions[String(tx.id)] = tx }
                done(true, String(tx.id), nil)
            case .userCancelled: done(false, nil, "cancelled")
            case .pending: done(false, nil, "pending")
            @unknown default: done(false, nil, "unknown")
            }
        } catch { done(false, nil, error.localizedDescription) }
    }
}

// MARK: - Titreşim

/// 0 hafif, 1 orta, 2 başarı, 3 uyarı
@_cdecl("LockieHaptic_Play")
public func LockieHaptic_Play(_ kind: Int32) {
    DispatchQueue.main.async {
        switch kind {
        case 2: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case 3: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        default: UIImpactFeedbackGenerator(style: kind == 1 ? .medium : .light).impactOccurred()
        }
    }
}

// MARK: - Apple Watch

/// Telefondaki son durumu saate iletir; saatteki Besle/Sev düğmeleri bekleyen işlem olarak geri gelir.
final class LockieWatchLink: NSObject, WCSessionDelegate {
    static let shared = LockieWatchLink()
    private var lastSnapshot: String?
    private var lastImage: Data?

    func activate() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        if s.delegate == nil { s.delegate = self; s.activate() }
    }

    func push(snapshot: String) { lastSnapshot = snapshot; send() }
    func push(image: Data, name: String) { if name == "pet_happy.png" || lastImage == nil { lastImage = image; send() } }

    private func send() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        guard s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
        var ctx: [String: Any] = [:]
        if let snap = lastSnapshot { ctx["snapshot"] = snap }
        if let img = lastImage, img.count < 60_000 { ctx["image"] = img }
        try? s.updateApplicationContext(ctx)
    }

    private func enqueue(_ action: String) {
        guard ["feed", "pet"].contains(action), let d = LockieShared.defaults else { return }
        var list = (try? JSONSerialization.jsonObject(with: Data((d.string(forKey: LockieShared.pendingKey) ?? "[]").utf8))) as? [[String: Any]] ?? []
        list.append(["id": UUID().uuidString, "action": action, "atUtc": isoOut.string(from: Date()), "source": "watch"])
        if let data = try? JSONSerialization.data(withJSONObject: list), let s = String(data: data, encoding: .utf8) {
            d.set(s, forKey: LockieShared.pendingKey)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let a = message["action"] as? String { enqueue(a) }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if let a = userInfo["action"] as? String { enqueue(a) }
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) { send() }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

@_cdecl("LockieWatch_Activate")
public func LockieWatch_Activate() { LockieWatchLink.shared.activate() }

// MARK: - Push (ortak hayvan: "Ayşe besledi" bildirimi Cloud Function'dan APNs ile gelir)

private var pushObserver: NSObjectProtocol?

/// Unity'nin AppController'ı cihaz jetonunu "kUnityDidRegisterForRemoteNotificationsWithDeviceToken" bildirimiyle yayınlar.
@_cdecl("LockiePush_Register")
public func LockiePush_Register() {
    if pushObserver == nil {
        pushObserver = NotificationCenter.default.addObserver(forName: Notification.Name("kUnityDidRegisterForRemoteNotificationsWithDeviceToken"),
                                                              object: nil, queue: .main) { n in
            guard let data = n.userInfo?["deviceToken"] as? Data ?? n.object as? Data else { return }
            sendToUnity("OnPushToken", data.map { String(format: "%02x", $0) }.joined())
        }
    }
    UNUserNotificationCenter.current().getNotificationSettings { s in
        guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
        DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
    }
}
