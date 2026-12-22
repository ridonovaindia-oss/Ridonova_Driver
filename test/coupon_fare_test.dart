import 'package:flutter_test/flutter_test.dart';
import 'package:ridenovo_rider_mobile_app/features/rides/models/ride_request_model.dart';

void main() {
  test('refund coupon ride shows full trip fare and nothing to collect', () {
    final ride = RideRequestModel.tryParse({
      'id': 'r1',
      'fare': 120,
      'couponCredit': 120,
      'amountToCollect': 0,
    })!;
    expect(ride.fare, 120);
    expect(ride.couponCredit, 120);
    expect(ride.amountToCollect, 0);

    // Later updates without coupon fields must not lose the coupon info
    final merged = ride.mergeWith(RideRequestModel(id: 'r1', status: 'accepted'));
    expect(merged.fare, 120);
    expect(merged.couponCredit, 120);
    expect(merged.amountToCollect, 0);
    expect(merged.copyWith(status: 'started').couponCredit, 120);
  });

  test('normal ride has no coupon info', () {
    final ride = RideRequestModel.tryParse({'id': 'r2', 'fare': 90})!;
    expect(ride.fare, 90);
    expect(ride.couponCredit, 0);
    expect(ride.amountToCollect, isNull);
  });

  test('placeholder name never replaces the real rider name', () {
    final real = RideRequestModel(id: 'r3', riderName: 'KAUSAR');
    final placeholder = RideRequestModel(id: 'r3', riderName: 'Customer');
    expect(real.mergeWith(placeholder).riderName, 'KAUSAR');
    expect(placeholder.mergeWith(real).riderName, 'KAUSAR');
    expect(real.mergeWith(RideRequestModel(id: 'r3')).riderName, 'KAUSAR');
    expect(RideRequestModel(id: 'r3').mergeWith(placeholder).riderName, 'Customer');
  });

  test('rider name is read from the accept response', () {
    final ride = RideRequestModel.tryParse({
      'id': 'r4',
      'ride': {
        'id': 'r4',
        'rider': {'fullName': 'KAUSAR'},
        'driver': {'fullName': 'Captain'},
      },
    })!;
    expect(ride.riderName, 'KAUSAR');
  });
}
