import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import '../../../core/services/socket_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/app_flushbar.dart';
import '../../auth/auth_provider.dart';
import '../subscription_model.dart';
import '../subscription_provider.dart';

class SubscriptionPlansScreen extends ConsumerStatefulWidget {
  const SubscriptionPlansScreen({super.key});

  @override
  ConsumerState<SubscriptionPlansScreen> createState() =>
      _SubscriptionPlansScreenState();
}

class _SubscriptionPlansScreenState
    extends ConsumerState<SubscriptionPlansScreen> {
  late final Razorpay _razorpay;
  StreamSubscription<Map<String, dynamic>>? _plansUpdateSub;
  StreamSubscription<Map<String, dynamic>>? _activatedSub;

  String? _activeOrderId;
  String? _activePlanId;
  String? _activePlanName;
  bool _verifyingPayment = false;

  @override
  void initState() {
    super.initState();
    _razorpay = Razorpay();
    _razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, _onPaymentSuccess);
    _razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, _onPaymentError);
    _razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, _onExternalWallet);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(subscriptionProvider.notifier).fetchPlans();
    });

    final socket = SocketService();
    _plansUpdateSub = socket.subscriptionPlansUpdatedStream.listen((data) {
      if (!mounted) return;
      ref.read(subscriptionProvider.notifier).applyLivePlansUpdate(data);
    });
    _activatedSub = socket.subscriptionActivatedStream.listen((data) {
      if (!mounted) return;
      ref.read(subscriptionProvider.notifier).applyLiveActivation(data);
    });
  }

  @override
  void dispose() {
    _plansUpdateSub?.cancel();
    _activatedSub?.cancel();
    _razorpay.clear();
    super.dispose();
  }

  Future<void> _buyPlan(SubscriptionPlanModel plan) async {
    final subState = ref.read(subscriptionProvider);
    if (subState.isPurchasing || _verifyingPayment) return;

    final auth = ref.read(authProvider);
    final orderData = await ref
        .read(subscriptionProvider.notifier)
        .createSubscriptionOrder(planId: plan.id);

    if (!mounted) return;

    if (orderData == null) {
      final err = ref.read(subscriptionProvider).errorMessage;
      AppFlushbar.error(
        context,
        title: 'Unable to Start Purchase',
        message: err ?? 'Could not create Razorpay order. Please try again.',
      );
      return;
    }

    // Admin configured a ₹0 Free Trial Pass -> already activated directly
    if (orderData['activatedDirectly'] == true) {
      AppFlushbar.success(
        context,
        title: 'Pass Activated!',
        message: '${plan.name} is now active with 0% commission.',
      );
      return;
    }

    final keyId = (orderData['keyId'] ??
            orderData['key_id'] ??
            orderData['razorpayKeyId'] ??
            subState.razorpayKeyId)
        .toString()
        .trim();
    final orderId = (orderData['orderId'] ??
            orderData['order_id'] ??
            orderData['id'] ??
            '')
        .toString()
        .trim();
    final amountPaise =
        (orderData['amount'] as num?)?.toInt() ?? (plan.price * 100).round();

    if (keyId.isEmpty || orderId.isEmpty || amountPaise <= 0) {
      ref.read(subscriptionProvider.notifier).cancelCheckoutState();
      AppFlushbar.error(
        context,
        title: 'Razorpay Not Configured',
        message: 'Payment gateway key or order ID is missing. Please contact support.',
      );
      return;
    }

    _activeOrderId = orderId;
    _activePlanId = plan.id;
    _activePlanName = plan.name;

    final user = auth.user;
    final serverPrefill = orderData['prefill'] is Map
        ? Map<String, dynamic>.from(orderData['prefill'] as Map)
        : const <String, dynamic>{};

    final prefillName =
        (serverPrefill['name']?.toString().trim().isNotEmpty == true)
            ? serverPrefill['name'].toString().trim()
            : ((user?.fullName ?? '').trim().isNotEmpty
                ? (user?.fullName ?? '').trim()
                : 'Captain');
    final prefillContact =
        (serverPrefill['contact']?.toString().trim().isNotEmpty == true)
            ? serverPrefill['contact'].toString().trim()
            : (user?.phone ?? '').trim();
    final prefillEmail =
        (serverPrefill['email']?.toString().trim().isNotEmpty == true)
            ? serverPrefill['email'].toString().trim()
            : (user?.email ?? '').trim();

    final options = <String, dynamic>{
      'key': keyId,
      'amount': amountPaise,
      'currency': (orderData['currency'] ?? 'INR').toString(),
      'order_id': orderId,
      'name': 'Ridonova Captain Pass',
      'description': '${plan.name} (${plan.durationDays} Days · 0% Commission)',
      'prefill': {
        'name': prefillName,
        if (prefillContact.isNotEmpty) 'contact': prefillContact,
        if (prefillEmail.isNotEmpty) 'email': prefillEmail,
      },
      'theme': {'color': '#0D3570'},
    };

    try {
      _razorpay.open(options);
    } catch (e) {
      ref.read(subscriptionProvider.notifier).cancelCheckoutState();
      AppFlushbar.error(
        context,
        title: 'Checkout Error',
        message: 'Could not open Razorpay checkout: $e',
      );
    }
  }

  Future<void> _onPaymentSuccess(PaymentSuccessResponse response) async {
    if (!mounted) return;
    final orderId = (response.orderId ?? _activeOrderId ?? '').trim();
    final paymentId = (response.paymentId ?? '').trim();
    final signature = (response.signature ?? '').trim();
    final planId = (_activePlanId ?? '').trim();
    final planName = _activePlanName ?? 'Subscription Pass';

    if (orderId.isEmpty || paymentId.isEmpty) {
      ref.read(subscriptionProvider.notifier).cancelCheckoutState();
      AppFlushbar.error(
        context,
        title: 'Verification Error',
        message: 'Incomplete payment response received from Razorpay.',
      );
      return;
    }

    setState(() => _verifyingPayment = true);
    final verified = await ref
        .read(subscriptionProvider.notifier)
        .verifySubscriptionPayment(
          orderId: orderId,
          paymentId: paymentId,
          signature: signature,
          planId: planId,
        );

    if (!mounted) return;
    setState(() => _verifyingPayment = false);

    if (verified) {
      AppFlushbar.success(
        context,
        title: 'Zero Commission Activated!',
        message: '$planName is now active. Enjoy 100% fare earnings on every ride!',
      );
    } else {
      final err = ref.read(subscriptionProvider).errorMessage;
      AppFlushbar.error(
        context,
        title: 'Payment Verification Failed',
        message: err ?? 'Could not verify payment. Please contact support.',
      );
    }
  }

  void _onPaymentError(PaymentFailureResponse response) {
    if (!mounted) return;
    ref.read(subscriptionProvider.notifier).cancelCheckoutState();
    final msg = (response.message ?? '').trim();
    final isCancelled = response.code == Razorpay.PAYMENT_CANCELLED ||
        msg.toLowerCase().contains('cancel');
    if (isCancelled) {
      AppFlushbar.info(
        context,
        title: 'Payment Cancelled',
        message: 'Razorpay checkout was cancelled. No amount was deducted.',
      );
    } else {
      AppFlushbar.error(
        context,
        title: 'Payment Failed',
        message: msg.isNotEmpty ? msg : 'Razorpay payment failed. Please try again.',
      );
    }
  }

  void _onExternalWallet(ExternalWalletResponse response) {
    if (!mounted) return;
    AppFlushbar.info(
      context,
      title: 'External Wallet Selected',
      message: 'Continuing with ${response.walletName ?? 'external wallet'}...',
    );
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '—';
    return DateFormat('dd MMM yyyy').format(dt.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    final subState = ref.watch(subscriptionProvider);
    final activeSub = subState.currentSubscription;
    final hasActive = subState.hasActiveSubscription;
    final commPct = subState.defaultCommissionPercent.toStringAsFixed(0);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.secondary,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Zero Commission Pass',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Plans',
            onPressed: () {
              ref.read(subscriptionProvider.notifier).fetchPlans();
            },
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Stack(
          children: [
            RefreshIndicator(
              color: AppColors.secondary,
              onRefresh: () async {
                await ref.read(subscriptionProvider.notifier).fetchPlans();
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                children: [
                  // Hero Banner
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [AppColors.secondary, Color(0xFF1A4D9B)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.secondary.withValues(alpha: 0.25),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primary,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.bolt_rounded, color: Colors.white, size: 14),
                                  SizedBox(width: 4),
                                  Text(
                                    'EARN MORE',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            const Icon(
                              Icons.workspace_premium_rounded,
                              color: Colors.amberAccent,
                              size: 28,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Keep 100% of Your Ride Fare',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Activate a Zero-Commission Pass to save $commPct% platform commission on every completed ride.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.88),
                            fontSize: 13.5,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Active Subscription Card
                  if (hasActive && activeSub != null) ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: const Color(0xFF10B981).withValues(alpha: 0.45),
                          width: 1.4,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.verified_rounded,
                                color: Color(0xFF059669),
                                size: 22,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  activeSub.planName,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF065F46),
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF059669),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  '${activeSub.remainingDays}d left',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '0% Commission Active · Valid until ${_formatDate(activeSub.expiresAt)}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF047857),
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Buying another pass extends your validity automatically — your remaining days stay safe.',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF065F46),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],

                  // Razorpay Only Info Notice
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.blue.shade100),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 18,
                          color: Colors.blue.shade800,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Secure online payment via Razorpay (UPI, Cards, Netbanking). Wallet balance is not deducted.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: Colors.blue.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  const Text(
                    'Available Plans',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),

                  if (subState.isLoading && subState.plans.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: CircularProgressIndicator(color: AppColors.secondary),
                      ),
                    )
                  else if (subState.errorMessage != null && subState.plans.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.red.shade100),
                      ),
                      child: Column(
                        children: [
                          Icon(Icons.error_outline_rounded,
                              size: 40, color: Colors.red.shade400),
                          const SizedBox(height: 10),
                          Text(
                            subState.errorMessage!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: () {
                              ref.read(subscriptionProvider.notifier).fetchPlans();
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.secondary,
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  else if (subState.plans.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(28),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Column(
                        children: [
                          Icon(
                            Icons.card_membership_rounded,
                            size: 46,
                            color: AppColors.textSecondary,
                          ),
                          SizedBox(height: 12),
                          Text(
                            'No Active Plans Available Right Now',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Pull down to refresh once new subscription passes are enabled.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    ...subState.plans.map((plan) {
                      final isThisActive =
                          hasActive && activeSub?.planId == plan.id;
                      final isBusy = subState.isPurchasing &&
                          subState.purchasingPlanId == plan.id;
                      final isPopular = plan.durationDays >= 28 && plan.durationDays <= 31;

                      return Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: isThisActive
                                ? const Color(0xFF10B981)
                                : isPopular
                                    ? AppColors.primary
                                    : Colors.grey.shade200,
                            width: isThisActive || isPopular ? 1.8 : 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.04),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                plan.name,
                                                style: const TextStyle(
                                                  fontSize: 17,
                                                  fontWeight: FontWeight.w800,
                                                  color: AppColors.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (isPopular && !isThisActive) ...[
                                              const SizedBox(width: 8),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: AppColors.primary
                                                      .withValues(alpha: 0.14),
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                ),
                                                child: const Text(
                                                  'POPULAR',
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w800,
                                                    color: AppColors.primaryDark,
                                                  ),
                                                ),
                                              ),
                                            ],
                                            if (isThisActive) ...[
                                              const SizedBox(width: 8),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFF10B981)
                                                      .withValues(alpha: 0.14),
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                ),
                                                child: const Text(
                                                  'ACTIVE',
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w800,
                                                    color: Color(0xFF047857),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${plan.durationDays} Days Validity${!plan.isFree ? ' · ₹${plan.pricePerDay.toStringAsFixed(1)}/day' : ''}',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w500,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        plan.isFree
                                            ? 'FREE'
                                            : '₹${plan.price.toStringAsFixed(0)}',
                                        style: TextStyle(
                                          fontSize: 24,
                                          fontWeight: FontWeight.w900,
                                          color: plan.isFree
                                              ? const Color(0xFF059669)
                                              : AppColors.secondary,
                                        ),
                                      ),
                                      if (!plan.isFree)
                                        const Text(
                                          'incl. taxes',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),

                              if (plan.perks.isNotEmpty) ...[
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 12),
                                  child: Divider(height: 1),
                                ),
                                ...plan.perks.map(
                                  (perk) => Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.check_circle_rounded,
                                          size: 16,
                                          color: Color(0xFF10B981),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            perk,
                                            style: const TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w500,
                                              color: AppColors.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 14),

                              SizedBox(
                                width: double.infinity,
                                height: 48,
                                child: ElevatedButton(
                                  onPressed: subState.isPurchasing || _verifyingPayment
                                      ? null
                                      : () => _buyPlan(plan),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: isThisActive
                                        ? const Color(0xFF059669)
                                        : AppColors.secondary,
                                    foregroundColor: Colors.white,
                                    disabledBackgroundColor: Colors.grey.shade300,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    elevation: 0,
                                  ),
                                  child: isBusy
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              plan.isFree
                                                  ? Icons.bolt_rounded
                                                  : Icons.payment_rounded,
                                              size: 18,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              plan.isFree
                                                  ? 'ACTIVATE FREE PASS'
                                                  : isThisActive
                                                      ? 'RENEW / EXTEND VIA RAZORPAY'
                                                      : 'PAY ₹${plan.price.toStringAsFixed(0)} VIA RAZORPAY',
                                              style: const TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),

            if (_verifyingPayment)
              Container(
                color: Colors.black.withValues(alpha: 0.45),
                child: const Center(
                  child: Card(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(16)),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: AppColors.secondary),
                          SizedBox(height: 16),
                          Text(
                            'Verifying Razorpay Payment...',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
