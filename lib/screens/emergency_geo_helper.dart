import 'dart:math' as math;
import 'package:geolocator/geolocator.dart';

class EmergencyLocationPacket {
  final double latitude;
  final double longitude;
  final double? accuracyMeters;
  final double? distanceMetersToTarget;
  final double? bearingDegreesToTarget;
  final String compassDirectionToTarget;
  final DateTime capturedAt;
  final bool isFallbackLastKnown;

  EmergencyLocationPacket({
    required this.latitude,
    required this.longitude,
    this.accuracyMeters,
    this.distanceMetersToTarget,
    this.bearingDegreesToTarget,
    required this.compassDirectionToTarget,
    required this.capturedAt,
    this.isFallbackLastKnown = false,
  });

  Map<String, dynamic> toMap() => {
        'type': 'SOS_INACTIVITY_FULL',
        'lat': latitude,
        'lng': longitude,
        'accuracy_m': accuracyMeters,
        'distance_m': distanceMetersToTarget,
        'bearing_deg': bearingDegreesToTarget,
        'direction': compassDirectionToTarget,
        'captured_at': capturedAt.toIso8601String(),
        'is_fallback': isFallbackLastKnown,
      };
}

class EmergencyGeoHelper {
  static EmergencyLocationPacket? _lastKnownPacket;

  /// جلب الإحداثيات الحالية أو الرجوع لآخر إحداثيات محفوظة في الطوارئ
  static Future<EmergencyLocationPacket?> buildFullPacket({
    double? targetLat,
    double? targetLng,
  }) async {
    Position? position;

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (serviceEnabled) {
        var permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.denied) {
          permission = await Geolocator.requestPermission();
        }
        if (permission == LocationPermission.whileInUse ||
            permission == LocationPermission.always) {
          position = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 8),
            ),
          );
        }
      }
    } catch (_) {
      // في حال ضعف الإشارة نعتمد على آخر إحداثيات معروفة
    }

    if (position != null) {
      final packet = _assemblePacket(
        lat: position.latitude,
        lng: position.longitude,
        accuracy: position.accuracy,
        targetLat: targetLat,
        targetLng: targetLng,
        isFallback: false,
      );
      _lastKnownPacket = packet;
      return packet;
    }

    if (_lastKnownPacket != null) {
      return _assemblePacket(
        lat: _lastKnownPacket!.latitude,
        lng: _lastKnownPacket!.longitude,
        accuracy: _lastKnownPacket!.accuracyMeters,
        targetLat: targetLat,
        targetLng: targetLng,
        isFallback: true,
      );
    }

    return null;
  }

  static EmergencyLocationPacket _assemblePacket({
    required double lat,
    required double lng,
    double? accuracy,
    double? targetLat,
    double? targetLng,
    required bool isFallback,
  }) {
    double? distanceMeters;
    double? bearing;
    String direction = 'غير محدد';

    if (targetLat != null && targetLng != null) {
      distanceMeters = Geolocator.distanceBetween(lat, lng, targetLat, targetLng);
      bearing = _calculateBearing(lat, lng, targetLat, targetLng);
      direction = _bearingToArabicDirection(bearing);
    }

    return EmergencyLocationPacket(
      latitude: lat,
      longitude: lng,
      accuracyMeters: accuracy,
      distanceMetersToTarget: distanceMeters,
      bearingDegreesToTarget: bearing,
      compassDirectionToTarget: direction,
      capturedAt: DateTime.now(),
      isFallbackLastKnown: isFallback,
    );
  }

  static double _calculateBearing(
    double startLat,
    double startLng,
    double endLat,
    double endLng,
  ) {
    final lat1 = _degToRad(startLat);
    final lon1 = _degToRad(startLng);
    final lat2 = _degToRad(endLat);
    final lon2 = _degToRad(endLng);

    final dLon = lon2 - lon1;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);

    return (_radToDeg(math.atan2(y, x)) + 360) % 360;
  }

  static String _bearingToArabicDirection(double bearing) {
    const dirs = [
      'الشمال',
      'الشمال الشرقي',
      'الشرق',
      'الجنوب الشرقي',
      'الجنوب',
      'الجنوب الغربي',
      'الغرب',
      'الشمال الغربي',
    ];
    final index = ((bearing + 22.5) % 360) ~/ 45;
    return dirs[index];
  }

  static double _degToRad(double deg) => deg * (math.pi / 180.0);
  static double _radToDeg(double rad) => rad * (180.0 / math.pi);
}
