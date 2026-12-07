import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/network/api_constants.dart';
import '../../core/network/api_service.dart';
import 'subscription_model.dart';

class SubscriptionState {
  final List<SubscriptionPlanModel> plans;
  final ActiveSubscriptionModel? currentSubscription;
  final double defaultCommissionPercent;
  final bool razorpayConfigured;
  final String razorpayKeyId;
  final bool isLoading;
  final bool isPurchasing;
  final String? purchasingPlanId;
  final String? errorMessage;

  const SubscriptionState({
    this.plans = const [],
    this.currentSubscription,
    this.defaultCommissionPercent = 15.0,
    this.razorpayConfigured = false,
    this.razorpayKeyId = '',
    this.isLoading = false,
    this.isPurchasing = false,
    this.purchasingPlanId,
    this.errorMessage,
  });

  bool get hasActiveSubscription => currentSubscription?.isCurrentlyActive == true;

  SubscriptionState copyWith({
    List<SubscriptionPlanModel>? plans,
    ActiveSubscriptionModel? currentSubscription,
    bool clearCurrentSubscription = false,
    double? defaultCommissionPercent,
    bool? razorpayConfigured,
    String? razorpayKeyId,
    bool? isLoading,
    bool? isPurchasing,
    String? purchasingPlanId,
    bool clearPurchasingPlanId = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SubscriptionState(
      plans: plans ?? this.plans,
      currentSubscription: clearCurrentSubscription
          ? null
          : (currentSubscription ?? this.currentSubscription),
      defaultCommissionPercent: defaultCommissionPercent ?? this.defaultCommissionPercent,
      razorpayConfigured: razorpayConfigured ?? this.razorpayConfigured,
      razorpayKeyId: razorpayKeyId ?? this.razorpayKeyId,
      isLoading: isLoading ?? this.isLoading,
      isPurchasing: isPurchasing ?? this.isPurchasing,
      purchasingPlanId: clearPurchasingPlanId ? null : (purchasingPlanId ?? this.purchasingPlanId),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class SubscriptionNotifier extends StateNotifier<SubscriptionState> {
  final ApiService _apiService;

  SubscriptionNotifier(this._apiService) : super(const SubscriptionState());

  Future<void> fetchPlans({String? token}) async {
    state = state.copyWith(isLoading: true, clearError: true);
    final response = await _apiService.get(
      ApiConstants.driverSubscriptionPlans,
      token: token,
    );

    if (response.isSuccess && response.data != null) {
      try {
        final raw = response.data is String ? jsonDecode(response.data) : response.data;
        final data = raw is Map ? (raw['data'] ?? raw) : null;
        if (data is Map) {
          final rawPlans = data['plans'] is List ? data['plans'] as List : const [];
          final parsedPlans = rawPlans
              .whereType<Map>()
              .map((m) => SubscriptionPlanModel.fromJson(Map<String, dynamic>.from(m)))
              .where((p) => p.isActive)
              .toList();

          final rawSub = data['currentSubscription'];
          final parsedSub = rawSub is Map
              ? ActiveSubscriptionModel.fromJson(Map<String, dynamic>.from(rawSub))
              : null;

          state = state.copyWith(
            plans: parsedPlans,
            currentSubscription: parsedSub,
            clearCurrentSubscription: parsedSub == null,
            defaultCommissionPercent: (data['defaultCommissionPercent'] as num?)?.toDouble() ??
                state.defaultCommissionPercent,
            razorpayConfigured: data['razorpayConfigured'] == true,
            razorpayKeyId: (data['razorpayKeyId'] ?? '').toString(),
            isLoading: false,
            clearError: true,
          );
          return;
        }
      } catch (e) {
        state = state.copyWith(
          isLoading: false,
          errorMessage: 'Failed to parse subscription plans.',
        );
        return;
      }
    }

    state = state.copyWith(
      isLoading: false,
      errorMessage: response.errorMessage ?? 'Could not load subscription plans.',
    );
  }

  Future<void> fetchCurrentSubscription({String? token}) async {
    final response = await _apiService.get(
      ApiConstants.driverSubscriptionCurrent,
      token: token,
    );
    if (response.isSuccess && response.data != null) {
      try {
        final raw = response.data is String ? jsonDecode(response.data) : response.data;
        final data = raw is Map ? (raw['data'] ?? raw) : null;
        if (data is Map) {
          final rawSub = data['subscription'];
          final parsedSub = rawSub is Map
              ? ActiveSubscriptionModel.fromJson(Map<String, dynamic>.from(rawSub))
              : null;
          state = state.copyWith(
            currentSubscription: parsedSub,
            clearCurrentSubscription: parsedSub == null,
          );
        }
      } catch (_) {}
    }
  }

  /// Creates a Razorpay order for the selected subscription plan (or activates directly if ₹0 free trial).
  /// Wallet balance is NEVER used for subscription purchases.
  Future<Map<String, dynamic>?> createSubscriptionOrder({
    required String planId,
    String? token,
  }) async {
    state = state.copyWith(
      isPurchasing: true,
      purchasingPlanId: planId,
      clearError: true,
    );

    final response = await _apiService.post(
      ApiConstants.driverSubscriptionCreateOrder,
      data: {
        'planId': planId,
        'purpose': 'subscription_plan',
        'paymentMethod': 'razorpay',
      },
      token: token,
    );

    if (response.isSuccess && response.data != null) {
      try {
        final raw = response.data is String ? jsonDecode(response.data) : response.data;
        final data = raw is Map ? (raw['data'] ?? raw) : null;
        if (data is Map) {
          final map = Map<String, dynamic>.from(data);
          // Handle ₹0 direct free trial activation
          if (map['activatedDirectly'] == true && map['subscription'] is Map) {
            final sub = ActiveSubscriptionModel.fromJson(
              Map<String, dynamic>.from(map['subscription'] as Map),
            );
            state = state.copyWith(
              currentSubscription: sub,
              isPurchasing: false,
              clearPurchasingPlanId: true,
            );
          } else {
            state = state.copyWith(isPurchasing: false);
          }
          return map;
        }
      } catch (_) {}
    }

    state = state.copyWith(
      isPurchasing: false,
      clearPurchasingPlanId: true,
      errorMessage: response.errorMessage ?? 'Failed to initialize Razorpay payment.',
    );
    return null;
  }

  Future<bool> verifySubscriptionPayment({
    required String orderId,
    required String paymentId,
    required String signature,
    required String planId,
    String? token,
  }) async {
    state = state.copyWith(isPurchasing: true, clearError: true);

    final response = await _apiService.post(
      ApiConstants.driverSubscriptionVerify,
      data: {
        'planId': planId,
        'razorpay_order_id': orderId,
        'razorpay_payment_id': paymentId,
        'razorpay_signature': signature,
        'razorpayOrderId': orderId,
        'razorpayPaymentId': paymentId,
        'razorpaySignature': signature,
        'orderId': orderId,
        'paymentId': paymentId,
        'signature': signature,
      },
      token: token,
    );

    if (response.isSuccess) {
      try {
        final raw = response.data is String ? jsonDecode(response.data) : response.data;
        final data = raw is Map ? (raw['data'] ?? raw) : null;
        if (data is Map && data['subscription'] is Map) {
          final sub = ActiveSubscriptionModel.fromJson(
            Map<String, dynamic>.from(data['subscription'] as Map),
          );
          state = state.copyWith(
            currentSubscription: sub,
            isPurchasing: false,
            clearPurchasingPlanId: true,
            clearError: true,
          );
          return true;
        }
      } catch (_) {}
      await fetchPlans(token: token);
      state = state.copyWith(isPurchasing: false, clearPurchasingPlanId: true);
      return true;
    }

    state = state.copyWith(
      isPurchasing: false,
      clearPurchasingPlanId: true,
      errorMessage: response.errorMessage ?? 'Payment verification failed. Contact support if money was deducted.',
    );
    return false;
  }

  void applyLiveActivation(Map<String, dynamic> data) {
    try {
      final sub = ActiveSubscriptionModel.fromJson(data);
      state = state.copyWith(currentSubscription: sub);
    } catch (_) {}
  }

  void applyLivePlansUpdate(Map<String, dynamic> data) {
    try {
      final rawPlans = data['plans'];
      if (rawPlans is List) {
        final parsed = rawPlans
            .whereType<Map>()
            .map((m) => SubscriptionPlanModel.fromJson(Map<String, dynamic>.from(m)))
            .where((p) => p.isActive)
            .toList();
        state = state.copyWith(plans: parsed);
      }
    } catch (_) {}
  }

  void cancelCheckoutState() {
    state = state.copyWith(isPurchasing: false, clearPurchasingPlanId: true);
  }
}

final subscriptionProvider =
    StateNotifierProvider<SubscriptionNotifier, SubscriptionState>((ref) {
  return SubscriptionNotifier(ApiService());
});
