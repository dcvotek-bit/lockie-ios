// Live Activity veri modeli. Bu dosya hem UnityFramework'e (Unity otomatik ekler) hem de
// LockieWidget eklentisine (IosBuild post-process ekler) derlenir; iki tarafta birebir aynı olmalı.
import Foundation
#if canImport(ActivityKit)
import ActivityKit

@available(iOS 16.1, *)
public struct LockieActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var mood: String
        public var imageKey: String
        public var endsAt: Date
        public var startedAt: Date
        /// Yalnız "pet" türünde: renkli dost kartı.
        public var card: Card? = nil
        public init(mood: String, imageKey: String, endsAt: Date, startedAt: Date) {
            self.mood = mood; self.imageKey = imageKey; self.endsAt = endsAt; self.startedAt = startedAt
        }
    }
    /// Kart kendiliğinden yenilenmez: çubuklar zaman aralığıyla akar, `isStale` olunca ikinci poz ve yazı gösterilir.
    public struct Card: Codable, Hashable {
        public var pose: String
        public var text: String
        public var nextPose: String?
        public var nextText: String?
        public var fullFrom: Date
        public var fullTo: Date
        public var joyFrom: Date
        public var joyTo: Date
        public var feed: String
        public var love: String
        public var shared: Bool
        public init(pose: String, text: String, nextPose: String?, nextText: String?, fullFrom: Date, fullTo: Date, joyFrom: Date, joyTo: Date, feed: String, love: String, shared: Bool) {
            self.pose = pose; self.text = text; self.nextPose = nextPose; self.nextText = nextText
            self.fullFrom = fullFrom; self.fullTo = fullTo; self.joyFrom = joyFrom; self.joyTo = joyTo
            self.feed = feed; self.love = love; self.shared = shared
        }
    }
    /// "focus" | "sleep" | "pet"
    public var kind: String
    public var petName: String
    public init(kind: String, petName: String) { self.kind = kind; self.petName = petName }
}
#endif
