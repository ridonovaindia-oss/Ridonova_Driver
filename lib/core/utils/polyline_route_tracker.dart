import 'dart:math' as math;
import 'package:google_maps_flutter/google_maps_flutter.dart';

class PolylineSnapResult {
  final int segmentIndex;
  final LatLng snappedPoint;
  final double offRouteMeters;
  final double remainingDistanceKm;
  final List<LatLng> trimmedPoints;

  const PolylineSnapResult({
    required this.segmentIndex,
    required this.snappedPoint,
    required this.offRouteMeters,
    required this.remainingDistanceKm,
    required this.trimmedPoints,
  });
}

/// Evaluates a live GPS coordinate against a locked route polyline:
/// - Keeps the exact same polyline locked while the driver stays within [offRouteThresholdMeters]
/// - Progressively trims passed vertices behind the driver (zero flicker, zero API calls)
/// - Detects genuine off-route deviations when the driver chooses an alternate road
class PolylineRouteTracker {
  static const double offRouteThresholdMeters = 90.0;
  static const double immediateRerouteMeters = 175.0;
  static const int consecutiveOffRouteRequired = 2;
  static const int rerouteCooldownSeconds = 15;

  static const double _metersPerDegLat = 111320.0;

  static double distanceMeters(LatLng a, LatLng b) {
    final avgLatRad = ((a.latitude + b.latitude) * 0.5) * (math.pi / 180.0);
    final metersPerDegLng = _metersPerDegLat * math.cos(avgLatRad);
    final dy = (b.latitude - a.latitude) * _metersPerDegLat;
    final dx = (b.longitude - a.longitude) * metersPerDegLng;
    return math.sqrt(dx * dx + dy * dy);
  }

  static PolylineSnapResult? evaluate(
    List<LatLng> lockedPoints,
    LatLng currentPos, {
    int minSegmentIndex = 0,
  }) {
    if (lockedPoints.length < 2) return null;

    final int lastSeg = lockedPoints.length - 2;
    final int clampedMin = minSegmentIndex.clamp(0, lastSeg);
    final int forwardStart = math.max(0, clampedMin - 2);

    var best = _findClosestSegment(lockedPoints, currentPos, forwardStart, lastSeg);

    // If the forward window looks far away, check the full polyline in case the driver looped back
    if (forwardStart > 0 && best.distanceMeters > 120.0) {
      final fullScan = _findClosestSegment(lockedPoints, currentPos, 0, lastSeg);
      if (fullScan.distanceMeters + 25.0 < best.distanceMeters) {
        best = fullScan;
      }
    }

    // Build smoothly trimmed polyline ahead of the driver (never alters the upcoming road!)
    final List<LatLng> trimmed = <LatLng>[currentPos];
    final LatLng nextVertex = lockedPoints[best.segmentIndex + 1];
    if (distanceMeters(currentPos, best.snappedPoint) <= 35.0 &&
        distanceMeters(best.snappedPoint, nextVertex) > 5.0) {
      trimmed[0] = best.snappedPoint;
    }
    for (int i = best.segmentIndex + 1; i < lockedPoints.length; i++) {
      trimmed.add(lockedPoints[i]);
    }
    if (trimmed.length < 2) {
      trimmed.add(lockedPoints.last);
    }

    // Compute exact remaining road distance along the trimmed polyline
    double remainingMeters = 0.0;
    for (int i = 0; i < trimmed.length - 1; i++) {
      remainingMeters += distanceMeters(trimmed[i], trimmed[i + 1]);
    }

    return PolylineSnapResult(
      segmentIndex: best.segmentIndex,
      snappedPoint: best.snappedPoint,
      offRouteMeters: best.distanceMeters,
      remainingDistanceKm: remainingMeters / 1000.0,
      trimmedPoints: trimmed,
    );
  }

  static _SegmentMatch _findClosestSegment(
    List<LatLng> points,
    LatLng p,
    int startSeg,
    int endSeg,
  ) {
    final cosLat = math.cos(p.latitude * math.pi / 180.0);
    final metersPerDegLng = _metersPerDegLat * cosLat;

    int bestIdx = startSeg;
    double bestDistSq = double.infinity;
    LatLng bestSnap = points[startSeg];

    for (int i = startSeg; i <= endSeg; i++) {
      final a = points[i];
      final b = points[i + 1];

      final ax = (a.longitude - p.longitude) * metersPerDegLng;
      final ay = (a.latitude - p.latitude) * _metersPerDegLat;
      final bx = (b.longitude - p.longitude) * metersPerDegLng;
      final by = (b.latitude - p.latitude) * _metersPerDegLat;

      final dx = bx - ax;
      final dy = by - ay;
      final lenSq = dx * dx + dy * dy;

      double t = 0.0;
      if (lenSq > 1e-6) {
        t = (-(ax * dx + ay * dy) / lenSq).clamp(0.0, 1.0);
      }

      final projX = ax + t * dx;
      final projY = ay + t * dy;
      final distSq = projX * projX + projY * projY;

      if (distSq < bestDistSq) {
        bestDistSq = distSq;
        bestIdx = i;
        bestSnap = LatLng(
          a.latitude + t * (b.latitude - a.latitude),
          a.longitude + t * (b.longitude - a.longitude),
        );
      }
    }

    return _SegmentMatch(
      segmentIndex: bestIdx,
      snappedPoint: bestSnap,
      distanceMeters: math.sqrt(bestDistSq),
    );
  }
}

class _SegmentMatch {
  final int segmentIndex;
  final LatLng snappedPoint;
  final double distanceMeters;

  const _SegmentMatch({
    required this.segmentIndex,
    required this.snappedPoint,
    required this.distanceMeters,
  });
}
