import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../constants/app_constants.dart';

// ---------------------------------------------------------------------------
// Ad unit IDs
// ---------------------------------------------------------------------------

const String _kBannerAdUnitId = 'ca-app-pub-1266458447491961/3929380609';

// ---------------------------------------------------------------------------
// Providers
// ---------------------------------------------------------------------------

/// True once the user has purchased "Remove Ads".
/// Seeded from SharedPreferences in main() before the widget tree builds.
final adsRemovedProvider = StateProvider<bool>((ref) => false);

// ---------------------------------------------------------------------------
// SDK initialisation — call once from main() before runApp.
// ---------------------------------------------------------------------------

/// Initialises the Google Mobile Ads SDK.
Future<void> initializeAds() => MobileAds.instance.initialize();

// ---------------------------------------------------------------------------
// Banner widget
// ---------------------------------------------------------------------------

/// Anchored banner ad that reserves its height immediately so that the
/// surrounding layout never shifts when the ad finishes loading.
///
/// - When [adsRemovedProvider] is true the widget collapses to nothing.
/// - While the ad is loading a transparent placeholder of the correct height
///   keeps the layout stable.
/// - Uses the standard 320×50 banner size so the reserved height always
///   matches [AppConstants.adBannerHeight] exactly.
class AdBannerWidget extends ConsumerStatefulWidget {
  const AdBannerWidget({super.key});

  @override
  ConsumerState<AdBannerWidget> createState() => _AdBannerWidgetState();
}

class _AdBannerWidgetState extends ConsumerState<AdBannerWidget> {
  BannerAd? _bannerAd;
  bool _adLoaded = false;

  @override
  void initState() {
    super.initState();
    // Skip loading if the user already paid to remove ads.
    if (!ref.read(adsRemovedProvider)) _loadAd();
  }

  void _loadAd() {
    _bannerAd = BannerAd(
      // Standard 320×50 banner — height matches AppConstants.adBannerHeight,
      // guaranteeing zero layout shift when the creative appears.
      size: AdSize.banner,
      adUnitId: _kBannerAdUnitId,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          if (mounted) setState(() => _adLoaded = true);
        },
        onAdFailedToLoad: (ad, error) {
          // Dispose the failed ad object; the placeholder SizedBox stays
          // visible so the layout is unaffected.
          ad.dispose();
          _bannerAd = null;
        },
      ),
    )..load();
  }

  @override
  void dispose() {
    _bannerAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final adsRemoved = ref.watch(adsRemovedProvider);

    // When ads are removed collapse to nothing — no reserved space at all.
    if (adsRemoved) return const SizedBox.shrink();

    // Reserve the banner height immediately so the controls above never jump.
    // Replace the transparent placeholder with the real creative once loaded.
    return SizedBox(
      height: AppConstants.adBannerHeight,
      child: _adLoaded && _bannerAd != null
          ? AdWidget(ad: _bannerAd!)
          : const SizedBox.expand(), // transparent spacer, same height
    );
  }
}
