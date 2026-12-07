class SubscriptionPlanModel {
  final String id;
  final String name;
  final String description;
  final double price;
  final int durationDays;
  final List<String> perks;
  final bool isActive;
  final int sortOrder;

  const SubscriptionPlanModel({
    required this.id,
    required this.name,
    this.description = '',
    required this.price,
    required this.durationDays,
    this.perks = const [],
    this.isActive = true,
    this.sortOrder = 0,
  });

  double get pricePerDay => durationDays > 0 ? price / durationDays : price;

  bool get isFree => price <= 0;

  factory SubscriptionPlanModel.fromJson(Map<String, dynamic> json) {
    final rawPerks = json['perks'];
    final perksList = rawPerks is List
        ? rawPerks.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    return SubscriptionPlanModel(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? 'Subscription Pass').toString(),
      description: (json['description'] ?? '').toString(),
      price: (json['price'] as num?)?.toDouble() ??
          double.tryParse((json['price'] ?? '0').toString()) ??
          0.0,
      durationDays: (json['durationDays'] as num?)?.toInt() ??
          int.tryParse((json['durationDays'] ?? '30').toString()) ??
          30,
      perks: perksList,
      isActive: json['isActive'] != false,
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
    );
  }
}

class ActiveSubscriptionModel {
  final String planId;
  final String planName;
  final double price;
  final int durationDays;
  final List<String> perks;
  final String status;
  final String? paymentId;
  final String? orderId;
  final DateTime? activatedAt;
  final DateTime? expiresAt;

  const ActiveSubscriptionModel({
    required this.planId,
    required this.planName,
    required this.price,
    required this.durationDays,
    this.perks = const [],
    required this.status,
    this.paymentId,
    this.orderId,
    this.activatedAt,
    this.expiresAt,
  });

  bool get isCurrentlyActive {
    if (status.toLowerCase() == 'cancelled' || status.toLowerCase() == 'expired') {
      return false;
    }
    if (expiresAt == null) return false;
    return expiresAt!.isAfter(DateTime.now());
  }

  int get remainingDays {
    if (!isCurrentlyActive || expiresAt == null) return 0;
    final diffHours = expiresAt!.difference(DateTime.now()).inHours;
    if (diffHours <= 0) return 1;
    return (diffHours / 24).ceil();
  }

  factory ActiveSubscriptionModel.fromJson(Map<String, dynamic> json) {
    final rawPerks = json['perks'];
    final perksList = rawPerks is List
        ? rawPerks.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    return ActiveSubscriptionModel(
      planId: (json['planId'] ?? json['plan_id'] ?? '').toString(),
      planName: (json['planName'] ?? json['plan_name'] ?? 'Zero Commission Pass').toString(),
      price: (json['price'] as num?)?.toDouble() ??
          double.tryParse((json['price'] ?? '0').toString()) ??
          0.0,
      durationDays: (json['durationDays'] as num?)?.toInt() ?? 30,
      perks: perksList,
      status: (json['status'] ?? 'active').toString(),
      paymentId: json['paymentId']?.toString(),
      orderId: json['orderId']?.toString(),
      activatedAt: json['activatedAt'] != null ? DateTime.tryParse(json['activatedAt'].toString()) : null,
      expiresAt: json['expiresAt'] != null ? DateTime.tryParse(json['expiresAt'].toString()) : null,
    );
  }
}
