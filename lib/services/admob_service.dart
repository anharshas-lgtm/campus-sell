import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Central manager for Google Mobile Ads (UMP consent, Native unit IDs, and
/// preloaded post-publish Interstitial ads).
class AdMobService {
  AdMobService._();
  static final AdMobService _instance = AdMobService._();
  factory AdMobService() => _instance;

  static const String appId = 'ca-app-pub-8778669316367362~6031906821';

  // Production Ad Unit IDs
  static const String _prodBoardNativeId =
      'ca-app-pub-8778669316367362/9715382413';
  static const String _prodConfessionReelNativeId =
      'ca-app-pub-8778669316367362/9603701776';
  static const String _prodPublishInterstitialId =
      'ca-app-pub-8778669316367362/9182571931';
  static const String _prodMediaAnalysisRewardedId =
      'ca-app-pub-8778669316367362/7536525766';

  // Google Official Android Test Ad Unit IDs (used automatically in debug mode
  // so development never triggers live invalid-traffic AdMob policy strikes).
  static const String _testNativeId = 'ca-app-pub-3940256099942544/2247696110';
  static const String _testInterstitialId =
      'ca-app-pub-3940256099942544/1033173712';
  static const String _testRewardedId =
      'ca-app-pub-3940256099942544/5224354917';

  static String get boardNativeAdUnitId =>
      kDebugMode ? _testNativeId : _prodBoardNativeId;

  static String get confessionReelNativeAdUnitId =>
      kDebugMode ? _testNativeId : _prodConfessionReelNativeId;

  static String get publishInterstitialAdUnitId =>
      kDebugMode ? _testInterstitialId : _prodPublishInterstitialId;

  static String get mediaAnalysisRewardedAdUnitId =>
      kDebugMode ? _testRewardedId : _prodMediaAnalysisRewardedId;

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool _initialized = false;
  InterstitialAd? _publishInterstitial;
  bool _loadingInterstitial = false;
  RewardedAd? _mediaAnalysisRewarded;
  bool _loadingRewarded = false;
  final List<Completer<RewardedAd?>> _rewardedLoadWaiters = [];

  bool get isRewardedMediaAdReady => _mediaAnalysisRewarded != null;
  bool get hasPublishInterstitial => isSupported && _publishInterstitial != null;

  Future<void> init() async {
    if (_initialized || !isSupported) return;
    _initialized = true;

    try {
      await _requestUmpConsentIfNeeded();
    } catch (e) {
      debugPrint('UMP consent warning: $e');
    }

    try {
      await MobileAds.instance.initialize();
      preloadPublishInterstitial();
      preloadRewardedMediaAd();
    } catch (e) {
      debugPrint('MobileAds init error: $e');
    }
  }

  Future<void> _requestUmpConsentIfNeeded() {
    final completer = Completer<void>();
    final params = ConsentRequestParameters();
    ConsentInformation.instance.requestConsentInfoUpdate(
      params,
      () async {
        try {
          if (await ConsentInformation.instance.isConsentFormAvailable()) {
            ConsentForm.loadAndShowConsentFormIfRequired((_) {
              if (!completer.isCompleted) completer.complete();
            });
            return;
          }
        } catch (_) {}
        if (!completer.isCompleted) completer.complete();
      },
      (_) {
        if (!completer.isCompleted) completer.complete();
      },
    );
    return completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () {},
    );
  }

  void preloadPublishInterstitial() {
    if (!isSupported || _loadingInterstitial || _publishInterstitial != null) {
      return;
    }
    _loadingInterstitial = true;
    InterstitialAd.load(
      adUnitId: publishInterstitialAdUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _loadingInterstitial = false;
          _publishInterstitial = ad;
        },
        onAdFailedToLoad: (error) {
          _loadingInterstitial = false;
          _publishInterstitial = null;
          debugPrint('Interstitial preload failed: $error');
        },
      ),
    );
  }

  /// Displays a posting-success dialog with a Continue button / close button.
  /// Pressing Continue or closing the dialog dismisses it and opens the
  /// publish interstitial ad when ready.
  Future<void> showPostSuccessWithInterstitial(
    BuildContext context, {
    required String title,
    String message = 'Your post is now live for your campus.',
  }) async {
    if (!context.mounted) return;
    if (isSupported && _publishInterstitial == null) {
      preloadPublishInterstitial();
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _PostSuccessDialog(
        title: title,
        message: message,
      ),
    );

    await showPublishInterstitialIfReady();
  }

  /// Displays the preloaded interstitial ad if available and awaits dismissal.
  /// Safe no-op on Web, failure, or if an ad isn't ready yet.
  Future<void> showPublishInterstitialIfReady() async {
    if (!isSupported) return;
    final ad = _publishInterstitial;
    if (ad == null) {
      preloadPublishInterstitial();
      return;
    }
    _publishInterstitial = null;

    final completer = Completer<void>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        preloadPublishInterstitial();
        if (!completer.isCompleted) completer.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        ad.dispose();
        preloadPublishInterstitial();
        if (!completer.isCompleted) completer.complete();
      },
    );

    try {
      await ad.show();
      await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {},
      );
    } catch (_) {
      ad.dispose();
      preloadPublishInterstitial();
      if (!completer.isCompleted) completer.complete();
    }
  }

  void _resolveRewardedWaiters(RewardedAd? ad) {
    if (_rewardedLoadWaiters.isEmpty) return;
    final waiters = List<Completer<RewardedAd?>>.from(_rewardedLoadWaiters);
    _rewardedLoadWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete(ad);
    }
  }

  void preloadRewardedMediaAd() {
    if (!isSupported) {
      _resolveRewardedWaiters(null);
      return;
    }
    if (_mediaAnalysisRewarded != null) {
      _resolveRewardedWaiters(_mediaAnalysisRewarded);
      return;
    }
    if (_loadingRewarded) return;

    _loadingRewarded = true;
    RewardedAd.load(
      adUnitId: mediaAnalysisRewardedAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _loadingRewarded = false;
          _mediaAnalysisRewarded = ad;
          _resolveRewardedWaiters(ad);
        },
        onAdFailedToLoad: (error) {
          _loadingRewarded = false;
          _mediaAnalysisRewarded = null;
          debugPrint('Rewarded media analysis ad preload failed: $error');
          _resolveRewardedWaiters(null);
        },
      ),
    );
  }

  /// Shows an opt-in rewarded video ad for AI image/PDF analysis and waits for
  /// reward grant + dismissal.
  Future<({bool rewardEarned, bool failedToLoad})>
      showRewardedMediaAnalysisAd() async {
    if (!isSupported) {
      return (rewardEarned: false, failedToLoad: true);
    }

    var ad = _mediaAnalysisRewarded;
    if (ad == null) {
      final loadCompleter = Completer<RewardedAd?>();
      _rewardedLoadWaiters.add(loadCompleter);
      preloadRewardedMediaAd();
      ad = await loadCompleter.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => _mediaAnalysisRewarded,
      );
      _rewardedLoadWaiters.remove(loadCompleter);
    }

    if (ad == null) {
      return (rewardEarned: false, failedToLoad: true);
    }
    _mediaAnalysisRewarded = null;

    var rewardEarned = false;
    var failedToShow = false;
    final dismissCompleter = Completer<void>();

    ad.fullScreenContentCallback = FullScreenContentCallback<RewardedAd>(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        preloadRewardedMediaAd();
        if (!dismissCompleter.isCompleted) dismissCompleter.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        debugPrint('Rewarded media analysis ad failed to show: $error');
        failedToShow = true;
        ad.dispose();
        preloadRewardedMediaAd();
        if (!dismissCompleter.isCompleted) dismissCompleter.complete();
      },
    );

    try {
      await ad.show(
        onUserEarnedReward: (ad, reward) {
          rewardEarned = true;
        },
      );
      await dismissCompleter.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {},
      );
    } catch (e) {
      debugPrint('Rewarded media analysis ad exception: $e');
      failedToShow = true;
      ad.dispose();
      preloadRewardedMediaAd();
      if (!dismissCompleter.isCompleted) dismissCompleter.complete();
    }

    if (!rewardEarned && failedToShow) {
      return (rewardEarned: false, failedToLoad: true);
    }
    return (rewardEarned: rewardEarned, failedToLoad: false);
  }
}

class _PostSuccessDialog extends StatelessWidget {
  final String title;
  final String message;

  const _PostSuccessDialog({
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 34),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            top: 6,
            right: 6,
            child: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(
                Icons.close_rounded,
                size: 20,
                color: Colors.black45,
              ),
              visualDensity: VisualDensity.compact,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 26, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: Colors.green.shade600,
                    size: 40,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.black87,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: Colors.grey.shade700,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'Continue',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
