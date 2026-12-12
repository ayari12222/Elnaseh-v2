import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// ─────────────────────────────────────────────────────────────
// مفاتيح التخزين المشتركة
// ─────────────────────────────────────────────────────────────
class DmsPrefsKeys {
  static const String enabled = 'dms_is_enabled';
  static const String timeoutSec = 'dms_timeout_seconds';
  static const String deadlineMs = 'dms_cycle_deadline_ms';
  static const String broadcastSent = 'dms_cycle_broadcast_sent';
  static const String broadcastCount = 'dms_broadcast_count';
  static const String lastLat = 'dms_last_lat';
  static const String lastLng = 'dms_last_lng';
  static const String lastAcc = 'dms_last_acc';
  static const String lastTs = 'dms_last_ts';
  static const String lastPlace = 'dms_last_place';
  static const String lastSuccess = 'dms_last_sos_success';
  static const String lastTriggerMs = 'dms_last_trigger_ms';
  static const String enableSound = 'dms_enable_sound';
  static const String enableVibration = 'dms_enable_vibration';
  static const String enableFlash = 'dms_enable_flash';
  static const String authToken = 'dms_auth_token';
  static const String sosEndpoint = 'dms_sos_endpoint';
  static const String logs = 'dms_logs';
}

// ─────────────────────────────────────────────────────────────
// تهيئة الخدمة
// ─────────────────────────────────────────────────────────────
Future<void> initializeDeadMansSwitchService() async {
  final service = FlutterBackgroundService();

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onDeadMansSwitchBackgroundStart,
      autoStart: false,
      isForegroundMode: true,
      notificationChannelId: 'elnaseh_dms_channel',
      initialNotificationTitle: 'الناصح - مراقبة عدم التفاعل',
      initialNotificationContent: 'الخدمة تعمل لمراقبة الموعد المحدد',
      foregroundServiceNotificationId: 8841,
      // ✨ الإصلاح: إضافة نوع الخدمة الأمامية المتوافق مع AndroidManifest.xml
      foregroundServiceTypes: [
        AndroidForegroundType.location,
        AndroidForegroundType.dataSync,
      ],
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: onDeadMansSwitchBackgroundStart,
      onBackground: onIosBackgroundFetch,
    ),
  );
}

@pragma('vm:entry-point')
Future<bool> onIosBackgroundFetch(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  return true;
}

// ─────────────────────────────────────────────────────────────
// نقطة الدخول الرئيسية للخدمة
// ─────────────────────────────────────────────────────────────
@pragma('vm:entry-point')
void onDeadMansSwitchBackgroundStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  bool isProcessing = false;
  Timer? deadlineTimer;
  final httpClient = http.Client();

  // دالة جدولة الفحص
  Future<void> scheduleNextCheck() async {
    deadlineTimer?.cancel();
    try {
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
      final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);

      if (!enabled || deadlineMs == null) {
        if (service is AndroidServiceInstance) {
          await service.setForegroundNotificationInfo(
            title: 'الناصح - الخدمة متوقفة',
            content: 'تم إيقاف المراقبة',
          );
        }
        return;
      }

      final deadline = DateTime.fromMillisecondsSinceEpoch(deadlineMs);
      final diff = deadline.difference(DateTime.now());

      if (diff.isNegative) {
        await _handleDeadlineReached(service, prefs, httpClient);
        await scheduleNextCheck();
      } else {
        deadlineTimer = Timer(diff, () async {
          if (isProcessing) return;
          isProcessing = true;
          try {
            final prefs2 = await SharedPreferences.getInstance();
            await _handleDeadlineReached(service, prefs2, httpClient);
          } finally {
            isProcessing = false;
          }
          await scheduleNextCheck();
        });
      }
    } catch (e) {
      debugPrint('[DMS] scheduleNextCheck error: $e');
    }
  }

  // الاستماع لأوامر UI
  service.on('stopService').listen((event) async {
    deadlineTimer?.cancel();
    httpClient.close();
    await service.stopSelf();
  });

  service.on('updateConfig').listen((_) => scheduleNextCheck());
  service.on('imOkay').listen((_) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(DmsPrefsKeys.broadcastSent, false);
    await scheduleNextCheck();
  });

  // بدء الجدولة
  await scheduleNextCheck();
}

// ─────────────────────────────────────────────────────────────
// الدوال المساعدة
// ─────────────────────────────────────────────────────────────
Future<void> _handleDeadlineReached(
    ServiceInstance service, SharedPreferences prefs, http.Client client) async {
  final alreadySent = prefs.getBool(DmsPrefsKeys.broadcastSent) ?? false;
  if (alreadySent) return;

  await prefs.setBool(DmsPrefsKeys.broadcastSent, true);
  final count = (prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0) + 1;
  await prefs.setInt(DmsPrefsKeys.broadcastCount, count);

  // قراءة الموقع
  final lat = prefs.getDouble(DmsPrefsKeys.lastLat);
  final lng = prefs.getDouble(DmsPrefsKeys.lastLng);

  // تجهيز الرسالة
  final mapLink = (lat != null && lng != null)
      ? 'https://maps.google.com/?q=$lat,$lng'
      : 'غير متوفر';

  final payload = 'نداء استغاثة تلقائي\n'
      'الاحداثيات: ${lat?.toStringAsFixed(6) ?? "غير متوفرة"}, ${lng?.toStringAsFixed(6) ?? "غير متوفرة"}\n'
      'الرابط: $mapLink\n'
      'رقم المحاولة: $count';

  // إرسال HTTP (اختياري إذا كان هناك Endpoint)
  bool success = false;
  final endpoint = prefs.getString(DmsPrefsKeys.sosEndpoint);
  if (endpoint != null && endpoint.isNotEmpty) {
    try {
      final res = await client
          .post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'message': payload, 'lat': lat, 'lng': lng}),
          )
          .timeout(const Duration(seconds: 15));
      success = res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      debugPrint('[DMS] SOS HTTP error: $e');
    }
  }

  await prefs.setBool(DmsPrefsKeys.lastSuccess, success);

  // تحديث الإشعار
  if (service is AndroidServiceInstance) {
    await service.setForegroundNotificationInfo(
      title: success
          ? '✅ تم بث نداء الاستغاثة (#$count)'
          : '⚠️ فشل البث (#$count)',
      content: 'يرجى التحقق من التطبيق',
    );
  }

  // إخطار التطبيق إذا كان مفتوحاً
  service.invoke('deadlineReached', {
    'broadcastCount': count,
    'success': success,
    'payload': payload,
  });

  // إعادة جدولة الدورة التالية
  final timeoutSec = prefs.getInt(DmsPrefsKeys.timeoutSec) ?? 300;
  await prefs.setInt(
    DmsPrefsKeys.deadlineMs,
    DateTime.now().add(Duration(seconds: timeoutSec)).millisecondsSinceEpoch,
  );
  await prefs.setBool(DmsPrefsKeys.broadcastSent, false);
}
