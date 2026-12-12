import 'dart:convert';
import 'package:elnaseh_app/services/emergency_geo_helper.dart';
import 'package:elnaseh_app/services/sos_local_database.dart';

class SosCoordinatorService {
  /// يبني حزمة الموقع الكاملة، يحفظها محلياً فوراً، ثم يحاول بثها عبر الاتصال القريب
  static Future> executeInactivitySos({
    double? targetLat,
    double? targetLng,
    Future<bool> Function(String encodedMessage)? broadcastTransport,
  }) async {
    final packet = await EmergencyGeoHelper.buildFullPacket(
      targetLat: targetLat,
      targetLng: targetLng,
    );

    final Map<String, dynamic> payload = packet?.toMap() ??
        {
          'type': 'SOS_INACTIVITY_NO_GPS',
          'captured_at': DateTime.now().toIso8601String(),
          'note': 'تعذر التقاط إحداثيات جديدة، تم إطلاق نداء الطوارئ',
        };

    // 1. حفظ محلي فوري في sqflite لضمان عدم ضياع النداء
    final logId = await SosLocalDatabase.saveSosPayload(payload);

    // 2. بث الحزمة عبر طبقة الاتصال القريب/Mesh إذا تم تمريرها
    if (broadcastTransport != null) {
      final sentSuccess = await broadcastTransport(jsonEncode(payload));
      if (sentSuccess) {
        await SosLocalDatabase.markAsSent(logId);
      }
    }

    return payload;
  }
}
