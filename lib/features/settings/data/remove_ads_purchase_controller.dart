import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/ads/ad_service.dart';
import '../../../core/constants/app_constants.dart';

bool _supportsStorePurchases() {
  if (kIsWeb) return false;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };
}

@immutable
class RemoveAdsProduct {
  const RemoveAdsProduct({required this.id, required this.priceLabel});

  final String id;
  final String priceLabel;
}

class RemoveAdsCatalogException implements Exception {
  const RemoveAdsCatalogException({required this.message, this.code});

  final String message;
  final String? code;

  @override
  String toString() =>
      'RemoveAdsCatalogException(code: $code, message: $message)';
}

class RemoveAdsStoreException implements Exception {
  const RemoveAdsStoreException({
    required this.message,
    this.code,
    this.details,
  });

  final String message;
  final String? code;
  final Object? details;

  @override
  String toString() =>
      'RemoveAdsStoreException(code: $code, message: $message, details: $details)';
}

enum RemoveAdsPurchaseEventStatus {
  pending,
  purchased,
  restored,
  canceled,
  error,
}

@immutable
class RemoveAdsPurchaseEvent {
  const RemoveAdsPurchaseEvent._({
    required this.status,
    required this.productId,
    this.message,
  });

  const RemoveAdsPurchaseEvent.pending({required String productId})
    : this._(
        status: RemoveAdsPurchaseEventStatus.pending,
        productId: productId,
      );

  const RemoveAdsPurchaseEvent.purchased({required String productId})
    : this._(
        status: RemoveAdsPurchaseEventStatus.purchased,
        productId: productId,
      );

  const RemoveAdsPurchaseEvent.restored({required String productId})
    : this._(
        status: RemoveAdsPurchaseEventStatus.restored,
        productId: productId,
      );

  const RemoveAdsPurchaseEvent.canceled({required String productId})
    : this._(
        status: RemoveAdsPurchaseEventStatus.canceled,
        productId: productId,
      );

  const RemoveAdsPurchaseEvent.error({
    required String productId,
    required String message,
  }) : this._(
         status: RemoveAdsPurchaseEventStatus.error,
         productId: productId,
         message: message,
       );

  final RemoveAdsPurchaseEventStatus status;
  final String productId;
  final String? message;
}

abstract class RemoveAdsBillingClient {
  bool get supportsPurchases;
  Stream<RemoveAdsPurchaseEvent> get purchaseEvents;
  Future<bool> isStoreAvailable();
  Future<RemoveAdsProduct?> loadRemoveAdsProduct();
  Future<void> buyRemoveAds();
  Future<void> restorePurchases();
}

class UnsupportedRemoveAdsBillingClient implements RemoveAdsBillingClient {
  const UnsupportedRemoveAdsBillingClient();

  @override
  bool get supportsPurchases => false;

  @override
  Stream<RemoveAdsPurchaseEvent> get purchaseEvents =>
      const Stream<RemoveAdsPurchaseEvent>.empty();

  @override
  Future<void> buyRemoveAds() {
    throw UnsupportedError(
      'In-app purchases are only available on Android and iOS.',
    );
  }

  @override
  Future<RemoveAdsProduct?> loadRemoveAdsProduct() async => null;

  @override
  Future<void> restorePurchases() {
    throw UnsupportedError(
      'In-app purchases are only available on Android and iOS.',
    );
  }

  @override
  Future<bool> isStoreAvailable() async => false;
}

// Used in debug builds only — simulates a successful purchase without
// requiring a real Play Store connection or configured product.
class DebugRemoveAdsBillingClient implements RemoveAdsBillingClient {
  final _controller = StreamController<RemoveAdsPurchaseEvent>.broadcast();

  @override
  bool get supportsPurchases => true;

  @override
  Stream<RemoveAdsPurchaseEvent> get purchaseEvents => _controller.stream;

  @override
  Future<bool> isStoreAvailable() async => true;

  @override
  Future<RemoveAdsProduct?> loadRemoveAdsProduct() async {
    return const RemoveAdsProduct(
      id: AppConstants.removeAdsProductId,
      priceLabel: r'$1.99 (debug)',
    );
  }

  @override
  Future<void> buyRemoveAds() async {
    await Future<void>.delayed(const Duration(milliseconds: 800));
    _controller.add(
      const RemoveAdsPurchaseEvent.purchased(
        productId: AppConstants.removeAdsProductId,
      ),
    );
  }

  @override
  Future<void> restorePurchases() async {
    await Future<void>.delayed(const Duration(milliseconds: 800));
    _controller.add(
      const RemoveAdsPurchaseEvent.restored(
        productId: AppConstants.removeAdsProductId,
      ),
    );
  }
}

class InAppPurchaseBillingClient implements RemoveAdsBillingClient {
  InAppPurchaseBillingClient(this._inAppPurchase);

  final InAppPurchase _inAppPurchase;
  ProductDetails? _cachedProduct;

  @override
  bool get supportsPurchases => true;

  @override
  Stream<RemoveAdsPurchaseEvent> get purchaseEvents async* {
    await for (final batch in _inAppPurchase.purchaseStream) {
      for (final purchase in batch) {
        if (purchase.productID != AppConstants.removeAdsProductId) continue;

        final event = _mapPurchase(purchase);
        if (event != null) yield event;

        if (purchase.pendingCompletePurchase &&
            purchase.status != PurchaseStatus.pending) {
          await _inAppPurchase.completePurchase(purchase);
        }
      }
    }
  }

  @override
  Future<bool> isStoreAvailable() => _inAppPurchase.isAvailable();

  @override
  Future<RemoveAdsProduct?> loadRemoveAdsProduct() async {
    final response = await _inAppPurchase.queryProductDetails({
      AppConstants.removeAdsProductId,
    });

    if (response.error != null) {
      throw RemoveAdsCatalogException(
        message: response.error!.message,
        code: response.error!.code,
      );
    }

    if (response.notFoundIDs.contains(AppConstants.removeAdsProductId) ||
        response.productDetails.isEmpty) {
      return null;
    }

    _cachedProduct = response.productDetails.firstWhere(
      (product) => product.id == AppConstants.removeAdsProductId,
      orElse: () => response.productDetails.first,
    );

    return RemoveAdsProduct(
      id: _cachedProduct!.id,
      priceLabel: _cachedProduct!.price,
    );
  }

  @override
  Future<void> buyRemoveAds() async {
    final product = _cachedProduct;
    if (product == null) {
      throw StateError('Remove Ads product has not been loaded yet.');
    }

    await _inAppPurchase.buyNonConsumable(
      purchaseParam: PurchaseParam(productDetails: product),
    );
  }

  @override
  Future<void> restorePurchases() => _inAppPurchase.restorePurchases();

  RemoveAdsPurchaseEvent? _mapPurchase(PurchaseDetails purchase) {
    return switch (purchase.status) {
      PurchaseStatus.pending => RemoveAdsPurchaseEvent.pending(
        productId: purchase.productID,
      ),
      PurchaseStatus.purchased => RemoveAdsPurchaseEvent.purchased(
        productId: purchase.productID,
      ),
      PurchaseStatus.restored => RemoveAdsPurchaseEvent.restored(
        productId: purchase.productID,
      ),
      PurchaseStatus.error => RemoveAdsPurchaseEvent.error(
        productId: purchase.productID,
        message: purchase.error?.message ?? 'Purchase failed.',
      ),
      PurchaseStatus.canceled => RemoveAdsPurchaseEvent.canceled(
        productId: purchase.productID,
      ),
    };
  }
}

final removeAdsBillingClientProvider = Provider<RemoveAdsBillingClient>((ref) {
  if (kDebugMode) return DebugRemoveAdsBillingClient();
  if (!_supportsStorePurchases()) {
    return const UnsupportedRemoveAdsBillingClient();
  }
  return InAppPurchaseBillingClient(InAppPurchase.instance);
});

@immutable
class RemoveAdsPurchaseFeedback {
  const RemoveAdsPurchaseFeedback({required this.id, required this.message});

  final int id;
  final String message;
}

@immutable
class RemoveAdsPurchaseState {
  const RemoveAdsPurchaseState({
    required this.isSupportedPlatform,
    required this.storeAvailable,
    required this.isLoadingStore,
    required this.isProcessingPurchase,
    required this.isRestoring,
    this.product,
    this.availabilityMessage,
    this.feedback,
  });

  factory RemoveAdsPurchaseState.initial({required bool isSupportedPlatform}) {
    return RemoveAdsPurchaseState(
      isSupportedPlatform: isSupportedPlatform,
      storeAvailable: false,
      isLoadingStore: isSupportedPlatform,
      isProcessingPurchase: false,
      isRestoring: false,
    );
  }

  final bool isSupportedPlatform;
  final bool storeAvailable;
  final bool isLoadingStore;
  final bool isProcessingPurchase;
  final bool isRestoring;
  final RemoveAdsProduct? product;
  final String? availabilityMessage;
  final RemoveAdsPurchaseFeedback? feedback;

  bool get canPurchase =>
      isSupportedPlatform &&
      storeAvailable &&
      product != null &&
      !isLoadingStore &&
      !isProcessingPurchase &&
      !isRestoring;

  bool get canRestore =>
      isSupportedPlatform &&
      storeAvailable &&
      !isLoadingStore &&
      !isProcessingPurchase &&
      !isRestoring;

  String get purchaseButtonLabel {
    if (isLoadingStore) return '...';
    return product?.priceLabel ?? 'Unavailable';
  }

  RemoveAdsPurchaseState copyWith({
    bool? isSupportedPlatform,
    bool? storeAvailable,
    bool? isLoadingStore,
    bool? isProcessingPurchase,
    bool? isRestoring,
    RemoveAdsProduct? product,
    String? availabilityMessage,
    RemoveAdsPurchaseFeedback? feedback,
    bool clearProduct = false,
    bool clearAvailabilityMessage = false,
    bool clearFeedback = false,
  }) {
    return RemoveAdsPurchaseState(
      isSupportedPlatform: isSupportedPlatform ?? this.isSupportedPlatform,
      storeAvailable: storeAvailable ?? this.storeAvailable,
      isLoadingStore: isLoadingStore ?? this.isLoadingStore,
      isProcessingPurchase: isProcessingPurchase ?? this.isProcessingPurchase,
      isRestoring: isRestoring ?? this.isRestoring,
      product: clearProduct ? null : (product ?? this.product),
      availabilityMessage: clearAvailabilityMessage
          ? null
          : (availabilityMessage ?? this.availabilityMessage),
      feedback: clearFeedback ? null : (feedback ?? this.feedback),
    );
  }
}

class RemoveAdsPurchaseController extends Notifier<RemoveAdsPurchaseState> {
  StreamSubscription<RemoveAdsPurchaseEvent>? _purchaseSubscription;
  bool _initialized = false;
  int _feedbackId = 0;

  @override
  RemoveAdsPurchaseState build() {
    ref.onDispose(() => _purchaseSubscription?.cancel());

    final client = ref.read(removeAdsBillingClientProvider);

    _purchaseSubscription ??= client.purchaseEvents.listen(
      (event) => unawaited(_handlePurchaseEvent(event)),
      onError: (Object error, StackTrace stackTrace) {
        _publishFeedback(
          'Purchase updates are unavailable right now. Please try again.',
        );
      },
    );

    if (!_initialized) {
      _initialized = true;
      Future<void>.microtask(_loadStoreState);
    }

    return RemoveAdsPurchaseState.initial(
      isSupportedPlatform: client.supportsPurchases,
    );
  }

  Future<void> buy() async {
    if (ref.read(adsRemovedProvider)) {
      _publishFeedback('Ads are already removed.');
      return;
    }

    if (!state.isSupportedPlatform) {
      _publishFeedback(
        'In-app purchases are only available on Android and iPhone builds.',
      );
      return;
    }

    if (!state.storeAvailable) {
      _publishFeedback('The app store is unavailable right now.');
      return;
    }

    if (state.product == null) {
      _publishFeedback('Remove Ads is not configured in the store yet.');
      return;
    }

    state = state.copyWith(isProcessingPurchase: true);

    try {
      await ref.read(removeAdsBillingClientProvider).buyRemoveAds();
    } catch (_) {
      state = state.copyWith(isProcessingPurchase: false);
      _publishFeedback('Could not start the purchase. Please try again.');
    }
  }

  Future<void> restore() async {
    if (!state.canRestore) return;

    state = state.copyWith(isRestoring: true);

    try {
      await ref.read(removeAdsBillingClientProvider).restorePurchases();
      state = state.copyWith(isRestoring: false);
      _publishFeedback(
        'Restore started. The store will re-apply eligible purchases shortly.',
      );
    } catch (_) {
      state = state.copyWith(isRestoring: false);
      _publishFeedback('Could not restore purchases. Please try again.');
    }
  }

  Future<void> refreshStore() async {
    state = state.copyWith(
      isLoadingStore: true,
      clearAvailabilityMessage: true,
      clearFeedback: true,
    );
    await _loadStoreState();
  }

  Future<void> _loadStoreState() async {
    final client = ref.read(removeAdsBillingClientProvider);

    if (!client.supportsPurchases) {
      state = state.copyWith(
        isLoadingStore: false,
        storeAvailable: false,
        clearAvailabilityMessage: true,
      );
      return;
    }

    try {
      final isAvailable = await client.isStoreAvailable();
      if (!isAvailable) {
        state = state.copyWith(
          isLoadingStore: false,
          storeAvailable: false,
          clearProduct: true,
          availabilityMessage:
              'The store app is unavailable on this device right now. '
              'Install this build from the store, use your tester account, '
              'and make sure the store app is up to date.',
        );
        return;
      }

      final product = await client.loadRemoveAdsProduct();
      state = state.copyWith(
        isLoadingStore: false,
        storeAvailable: true,
        product: product,
        availabilityMessage: product == null
            ? 'Remove Ads is not visible to this build or account yet. '
                  'If you just created it in the store console, wait a few hours, '
                  'open the store-installed build, then tap Check Again.'
            : null,
      );
    } on RemoveAdsCatalogException catch (error) {
      debugPrint(
        'Remove Ads product lookup failed'
        '${error.code != null ? ' (${error.code})' : ''}: ${error.message}',
      );
      state = state.copyWith(
        isLoadingStore: false,
        storeAvailable: true,
        clearProduct: true,
        availabilityMessage:
            'The store responded, but Remove Ads could not be loaded yet. '
            'If you just created or edited the product, wait a few hours and try again.',
      );
    } on PlatformException catch (error) {
      final storeError = RemoveAdsStoreException(
        code: error.code,
        message: error.message ?? 'Unknown platform error.',
        details: error.details,
      );
      debugPrint('Remove Ads store connection failed: $storeError');
      state = state.copyWith(
        isLoadingStore: false,
        storeAvailable: false,
        clearProduct: true,
        availabilityMessage: _formatStoreConnectionMessage(storeError),
      );
    } catch (_) {
      state = state.copyWith(
        isLoadingStore: false,
        storeAvailable: false,
        clearProduct: true,
        availabilityMessage:
            'The store app could not be reached right now. '
            'Try again in a moment.',
      );
      _publishFeedback(
        'Could not load purchase options. Please try again later.',
      );
    }
  }

  String _formatStoreConnectionMessage(RemoveAdsStoreException error) {
    final suffix = error.code == null ? '' : ' (${error.code})';
    return 'Google Play Billing could not connect$suffix. '
        'This usually means the app was not installed from Google Play, '
        'the current account is not the tester account, or the Play Store app '
        'needs to refresh. ${error.message}';
  }

  Future<void> _handlePurchaseEvent(RemoveAdsPurchaseEvent event) async {
    if (event.productId != AppConstants.removeAdsProductId) return;

    switch (event.status) {
      case RemoveAdsPurchaseEventStatus.pending:
        state = state.copyWith(isProcessingPurchase: true);
        _publishFeedback(
          'Purchase pending. We will remove ads as soon as the store confirms it.',
        );
        break;
      case RemoveAdsPurchaseEventStatus.purchased:
        await _unlockAds();
        state = state.copyWith(isProcessingPurchase: false);
        _publishFeedback('Ads removed successfully.');
        break;
      case RemoveAdsPurchaseEventStatus.restored:
        await _unlockAds();
        state = state.copyWith(isProcessingPurchase: false, isRestoring: false);
        _publishFeedback('Purchase restored. Ads are now removed.');
        break;
      case RemoveAdsPurchaseEventStatus.canceled:
        state = state.copyWith(isProcessingPurchase: false);
        _publishFeedback('Purchase canceled.');
        break;
      case RemoveAdsPurchaseEventStatus.error:
        state = state.copyWith(isProcessingPurchase: false, isRestoring: false);
        _publishFeedback(event.message ?? 'Purchase failed.');
        break;
    }
  }

  Future<void> _unlockAds() async {
    ref.read(adsRemovedProvider.notifier).state = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.adsRemovedKey, true);
  }

  void _publishFeedback(String message) {
    _feedbackId += 1;
    state = state.copyWith(
      feedback: RemoveAdsPurchaseFeedback(id: _feedbackId, message: message),
    );
  }
}

final removeAdsPurchaseControllerProvider =
    NotifierProvider<RemoveAdsPurchaseController, RemoveAdsPurchaseState>(
      RemoveAdsPurchaseController.new,
    );
