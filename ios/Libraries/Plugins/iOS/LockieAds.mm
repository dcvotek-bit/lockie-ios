// Lockie ödüllü reklam köprüsü: Google Mobile Ads (AdMob) + UMP rıza formu + App Tracking Transparency.
// Pod'lar (Google-Mobile-Ads-SDK, GoogleUserMessagingPlatform) IosBuild'in yazdığı Podfile ile CI'da kurulur.
// Unity tarafı: Lockie.Platform.AdMobRewarded. Sonuçlar UnitySendMessage ile "LockieNative" nesnesine gelir.
#import <UIKit/UIKit.h>
#import <GoogleMobileAds/GoogleMobileAds.h>
#import <UserMessagingPlatform/UserMessagingPlatform.h>
#import <AppTrackingTransparency/AppTrackingTransparency.h>
#include <time.h>

extern "C" void UnitySendMessage(const char *obj, const char *method, const char *msg);
extern "C" UIViewController *UnityGetGLViewController(void);
extern "C" void ZorbiqAnalytics_Consent();

static NSString *const kLockieReceiver = @"LockieNative";

static void LockieAdsSend(NSString *method, NSString *msg)
{
    UnitySendMessage([kLockieReceiver UTF8String], [method UTF8String], [(msg ?: @"") UTF8String]);
}

// Google yüklenen reklamı bir saat sonra geçersiz sayar; 55 dakikada yenisi yüklenir.
static const double kAdMaxAge = 55 * 60;
// Saniye sayacı: telefon uyurken de ilerler, saat ayarından etkilenmez.
static double LockieNow(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9; }

@interface LockieAdsBridge : NSObject <GADFullScreenContentDelegate>
@property (nonatomic, copy) NSString *rewardedId;
@property (nonatomic, strong) GADRewardedAd *rewarded;
@property (nonatomic, assign) double rewardedAt;   // yüklendiği an
@property (nonatomic, strong) id showing;   // ekrandaki reklam: yenilenirken silinmesin
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL loadingRewarded;
@property (nonatomic, assign) BOOL earned;
@property (nonatomic, assign) BOOL retryPending;
@property (nonatomic, assign) int rewardedRetry;
@property (nonatomic, assign) BOOL sdkReady;
@property (nonatomic, assign) BOOL wanted;   // oyuncu reklam düğmesi olan bir ekran açtı mı
@end

@implementation LockieAdsBridge

+ (instancetype)shared
{
    static LockieAdsBridge *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [LockieAdsBridge new]; });
    return s;
}

- (void)begin
{
    // 1) AB/İngiltere kullanıcıları için Google rıza formu (gerekmiyorsa hiçbir şey göstermez)
    UMPRequestParameters *params = [[UMPRequestParameters alloc] init];
    [UMPConsentInformation.sharedInstance requestConsentInfoUpdateWithParameters:params completionHandler:^(NSError *_Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [UMPConsentForm loadAndPresentIfRequiredFromViewController:UnityGetGLViewController() completionHandler:^(NSError *_Nullable formError) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self afterConsent]; });
            }];
        });
    }];
    // Önceki oturumdan rıza varsa beklemeden başla
    if (UMPConsentInformation.sharedInstance.canRequestAds) [self afterConsent];
}

/// Yalnız "bu oyuncuya rıza formu gerekiyor mu" diye sorar; form açmaz, reklam başlatmaz. Gerekmiyorsa (AB dışı) kılavuz sırasındaki
/// oyun olayları (ZorbiqAnalytics.mm kuyruğu) kılavuzun bitmesini beklemeden gider; gerekiyorsa form yanıtlanana kadar bekler.
- (void)checkConsent
{
    [UMPConsentInformation.sharedInstance requestConsentInfoUpdateWithParameters:[[UMPRequestParameters alloc] init] completionHandler:^(NSError *_Nullable error) {}];
}

- (void)afterConsent
{
    ZorbiqAnalytics_Consent();   // form kapandı: ölçüm ve çökme kaydı kararı hemen
    LockieAdsSend(@"OnAdsPrivacy", UMPConsentInformation.sharedInstance.privacyOptionsRequirementStatus == UMPPrivacyOptionsRequirementStatusRequired ? @"1" : @"0");
    if (self.started) return;
    if (!UMPConsentInformation.sharedInstance.canRequestAds) {
        // Açılışta internet yoksa rıza bilgisi alınamaz: 30 sn sonra yeniden dene (aynı anda tek deneme)
        if (!self.retryPending) {
            self.retryPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ self.retryPending = NO; [self begin]; });
        }
        return;
    }
    self.started = YES;

    // 2) iOS izleme izni (yalnızca bir kez sorulur), ardından SDK
    void (^startSdk)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            // Sevimli, genel kitleye uygun oyun: en fazla PG içerikli reklam
            GADMobileAds.sharedInstance.requestConfiguration.maxAdContentRating = GADMaxAdContentRatingParentalGuidance;
            [GADMobileAds.sharedInstance startWithCompletionHandler:^(GADInitializationStatus *status) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.sdkReady = YES;
                    LockieAdsSend(@"OnAdsStarted", @"");
                    [self watchAge];
                    if (self.wanted) [self loadRewarded];   // reklam boşuna indirilmez: yalnız ekranı açılınca
                });
            }];
        });
    };
    if (@available(iOS 14.5, *)) {
        if (ATTrackingManager.trackingAuthorizationStatus == ATTrackingManagerAuthorizationStatusNotDetermined) {
            // ATT isteği uygulama etkinken yapılmalı; rıza formu kapanır kapanmaz kısa bir gecikme veriyoruz
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [ATTrackingManager requestTrackingAuthorizationWithCompletionHandler:^(ATTrackingManagerAuthorizationStatus st) { startSdk(); }];
            });
            return;
        }
    }
    startSdk();
}

- (BOOL)rewardedReady { return self.rewarded != nil && LockieNow() - self.rewardedAt < kAdMaxAge; }

/// Eskiyen reklamı bırakır, yenisini yükler. Ekrandaki reklama dokunmaz.
- (void)renewOld
{
    if (self.rewarded != nil && self.rewarded != self.showing && ![self rewardedReady]) { self.rewarded = nil; [self loadRewarded]; }
}

/// Oyuncu düğmeye basmadan yenilensin: dakikada bir ve uygulama öne gelince bakılır (SDK başlayınca bir kez kurulur).
- (void)watchAge
{
    [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *t) { [self renewOld]; }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { [self renewOld]; }];
}

- (void)loadRewarded
{
    if (!self.sdkReady || self.rewarded != nil || self.loadingRewarded || self.rewardedId.length == 0) return;
    self.loadingRewarded = YES;
    [GADRewardedAd loadWithAdUnitID:self.rewardedId request:[GADRequest request] completionHandler:^(GADRewardedAd *ad, NSError *error) {
        self.loadingRewarded = NO;
        if (error != nil || ad == nil) {
            // En fazla 3 yeniden deneme: çevrimdışıyken şarj ve veri harcamaz. Ekran yeniden açılınca baştan denenir.
            if (self.rewardedRetry >= 3) { self.wanted = NO; return; }
            int delay = 8 << self.rewardedRetry;
            self.rewardedRetry++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self loadRewarded]; });
            return;
        }
        self.rewardedRetry = 0;
        ad.fullScreenContentDelegate = self;
        self.rewardedAt = LockieNow();
        self.rewarded = ad;
        LockieAdsSend(@"OnRewardedLoaded", @"");
    }];
}

- (BOOL)showRewarded
{
    GADRewardedAd *ad = self.rewarded;
    if (ad == nil) return NO;
    self.earned = NO;
    self.showing = ad;
    [ad presentFromRootViewController:UnityGetGLViewController() userDidEarnRewardHandler:^{ self.earned = YES; }];
    return YES;
}

- (void)finished:(id<GADFullScreenPresentingAd>)ad
{
    if (ad == self.showing) self.showing = nil;
    if (ad == self.rewarded) {
        self.rewarded = nil;
        LockieAdsSend(@"OnRewardedClosed", self.earned ? @"1" : @"0");
        self.earned = NO;
        [self loadRewarded];
    }
}

- (void)adDidDismissFullScreenContent:(id<GADFullScreenPresentingAd>)ad { [self finished:ad]; }
- (void)ad:(id<GADFullScreenPresentingAd>)ad didFailToPresentFullScreenContentWithError:(NSError *)error { [self finished:ad]; }

@end

extern "C" {

void LockieAds_Init(const char *rewardedId)
{
    NSString *r = [NSString stringWithUTF8String:rewardedId ?: ""];
    dispatch_async(dispatch_get_main_queue(), ^{
        LockieAdsBridge *b = [LockieAdsBridge shared];
        b.rewardedId = r;
        [b begin];
    });
}

void LockieAds_CheckConsent(void) { dispatch_async(dispatch_get_main_queue(), ^{ [[LockieAdsBridge shared] checkConsent]; }); }

void LockieAds_LoadRewarded(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        LockieAdsBridge *b = [LockieAdsBridge shared];
        b.wanted = YES;
        b.rewardedRetry = 0;
        [b loadRewarded];
    });
}

bool LockieAds_RewardedReady(void) { return [[LockieAdsBridge shared] rewardedReady]; }

void LockieAds_ShowRewarded(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![[LockieAdsBridge shared] showRewarded]) LockieAdsSend(@"OnRewardedClosed", @"0");
    });
}

void LockieAds_ShowPrivacyOptions(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [UMPConsentForm presentPrivacyOptionsFormFromViewController:UnityGetGLViewController() completionHandler:^(NSError *_Nullable formError) {
            dispatch_async(dispatch_get_main_queue(), ^{ [[LockieAdsBridge shared] afterConsent]; });
        }];
    });
}

}
