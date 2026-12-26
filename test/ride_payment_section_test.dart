import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ridenovo_rider_mobile_app/core/network/api_service.dart';
import 'package:ridenovo_rider_mobile_app/core/services/socket_service.dart';
import 'package:ridenovo_rider_mobile_app/features/rides/models/ride_request_model.dart';
import 'package:ridenovo_rider_mobile_app/features/rides/ride_provider.dart';
import 'package:ridenovo_rider_mobile_app/features/rides/widgets/ride_payment_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeApi extends ApiService {
  final calls = <String>[];
  Map<String, dynamic> completeData = {'fare': 234};
  ApiResponse? answer;

  @override
  Future<ApiResponse> post(String endpoint, {dynamic data, Map<String, dynamic>? queryParameters, Map<String, String>? headers, String? token}) async {
    calls.add(endpoint);
    if (endpoint.endsWith('/complete')) return ApiResponse.success({'success': true, 'data': completeData});
    return answer ?? ApiResponse.success({'success': true, 'message': 'ok', 'data': {'rideId': 'r1'}});
  }
}

class _FakeSocket implements SocketService {
  final paid = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get paymentConfirmedStream => paid.stream;
  @override
  Stream<Map<String, dynamic>> get rideRequestStream => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> get rideStatusStream => const Stream.empty();
  @override
  Stream<bool> get connectionStream => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Notifier extends RideNotifier {
  _Notifier(_FakeApi api, _FakeSocket socket) : super(apiService: api, socketService: socket) {
    state = state.copyWith(activeRide: RideRequestModel(id: 'r1', fare: 234), rideStep: RideStep.started);
  }
  Object? get outcome => state.completedFareSummary?['paymentOutcome'];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    for (final name in ['xyz.luan/audioplayers.global', 'xyz.luan/audioplayers']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(name), (_) async => 1);
    }
  });

  group('payment answer', () {
    late _FakeApi api;
    late _FakeSocket socket;
    late _Notifier notifier;
    setUp(() async {
      api = _FakeApi();
      socket = _FakeSocket();
      notifier = _Notifier(api, socket);
      await notifier.completeRide('r1');
    });

    test('not received, then the rider gives cash', () async {
      expect(notifier.outcome, isNull);
      expect((await notifier.confirmPayment('r1', received: false)).success, isTrue);
      expect(api.calls.last, '/driver/rides/r1/payment-not-received');
      expect(notifier.outcome, PaymentOutcome.notReceived);
      await notifier.confirmPayment('r1', received: true);
      expect(api.calls.last, '/driver/rides/r1/collect-cash');
      expect(notifier.outcome, PaymentOutcome.cash);
    });

    test('online payment of this ride shows live; another ride is ignored', () async {
      socket.paid.add({'rideId': 'other'});
      await Future<void>.delayed(Duration.zero);
      expect(notifier.outcome, isNull);
      socket.paid.add({'rideId': 'r1'});
      await Future<void>.delayed(Duration.zero);
      expect(notifier.outcome, PaymentOutcome.online);
    });

    test('server says already paid online: never shown as cash or not received', () async {
      api.answer = ApiResponse.success({'success': true, 'message': 'paid', 'data': {'paidOnline': true}});
      await notifier.confirmPayment('r1', received: false);
      expect(notifier.outcome, PaymentOutcome.online);
    });

    test('failed save changes nothing', () async {
      api.answer = ApiResponse.failure('No internet');
      final result = await notifier.confirmPayment('r1', received: true);
      expect(result.success, isFalse);
      expect(result.message, 'No internet');
      expect(notifier.outcome, isNull);
    });

    test('wallet ride paid at completion', () async {
      final paidApi = _FakeApi()..completeData = {'fare': 234, 'paidOnline': true};
      final n = _Notifier(paidApi, socket);
      await n.completeRide('r1');
      expect(n.outcome, PaymentOutcome.online);
    });
  });

  testWidgets('buttons: cash answers at once, not received asks first', (tester) async {
    final answers = <bool>[];
    Future<void> show(PaymentOutcome? outcome) => tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SizedBox(width: 320, child: RidePaymentSection(amount: 234, outcome: outcome, isBusy: false, onAnswer: answers.add)))),
    );
    await show(null);
    expect(find.text('Did you receive ₹234?'), findsOneWidget);
    await tester.tap(find.text('Cash received'));
    expect(answers, [true]);

    await tester.tap(find.text('Not received'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go back'));
    await tester.pumpAndSettle();
    expect(answers, [true]);
    await tester.tap(find.text('Not received'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes, not received'));
    await tester.pumpAndSettle();
    expect(answers, [true, false]);

    await show(PaymentOutcome.online);
    expect(find.text('Paid online. Do not collect cash.'), findsOneWidget);
    expect(find.text('Cash received'), findsNothing);
    await show(PaymentOutcome.notReceived);
    await tester.tap(find.text('Rider paid cash now'));
    expect(answers, [true, false, true]);
  });
}
