import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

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
  static const String pendingMeshQueue = 'dms_pending_mesh_queue';
}

const String _dmsChannelId = 'elnaseh_dms_channel';
const int _dmsNotificationId = 8841;

Future<void> initializeDeadMansSwitchService() async {
  try {
    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onDeadMansSwitchBackgroundStart,
        autoStart: false,
        isForegroundMode: true,
        notificationChannelId: _dmsChannelId,
        initialNotificationTitle: 'الناصح - مراقبة عدم التفاعل',
        initialNotificationContent: 'الخدمة تعمل لمراقبة الموعد المحدد',
        foregroundServiceNotificationId: _dmsNotificationId,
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
  } catch (e) {
    debugPrint('[DMS] initialize error: $e');
  }
}

@pragma('vm:entry-point')
Future<bool> onIosBackgroundFetch(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  return true;
}

// تم تصحيح النوع هنا من Future> إلى Future<Map<String, dynamic>>
Future<Map<String, dynamic>> _resolveBestCoords(SharedPreferences prefs) async {
  double? lat = prefs.getDouble(DmsPrefsKeys.lastLat);
  double? lng = prefs.getDouble(DmsPrefsKeys.lastLng);
  double? acc = prefs.getDouble(DmsPrefsKeys.lastAcc);

  try {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    final permission = await Geolocator.checkPermission();
    final allowed = permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;

    if (serviceEnabled && allowed) {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      );
      lat = pos.latitude;
      lng = pos.longitude;
      acc = pos.accuracy;

      await prefs.setDouble(DmsPrefsKeys.lastLat, lat);
      await prefs.setDouble(DmsPrefsKeys.lastLng, lng);
      await prefs.setDouble(DmsPrefsKeys.lastAcc, acc);
      await prefs.setString(
        DmsPrefsKeys.lastTs,
        DateTime.now().toIso8601String(),
      );
    }
  } catch (e) {
    debugPrint('[DMS] live position fallback to cached: $e');
  }

  return {'lat': lat, 'lng': lng, 'acc': acc};
}

Future<void> _queueForMesh(
  SharedPreferences prefs,
  Map<String, dynamic> entry,
) async {
  try {
    final existingRaw = prefs.getString(DmsPrefsKeys.pendingMeshQueue);
    final list = <dynamic>[];
    if (existingRaw != null && existingRaw.trim().isNotEmpty) {
      final decoded = jsonDecode(existingRaw);
      if (decoded is List) {
        list.addAll(decoded);
      }
    }
    list.add(entry);
    await prefs.setString(DmsPrefsKeys.pendingMeshQueue, jsonEncode(list));
  } catch (e) {
    debugPrint('[DMS] queue mesh error: $e');
  }
}

Future<bool> _sendSosPayload(
  SharedPreferences prefs,
  http.Client client,
  String payload,
  double? lat,
  double? lng,
  double? acc,
  String place,
  int attempt,
  DateTime now,
) async {
  bool sent = false;
  final endpoint = prefs.getString(DmsPrefsKeys.sosEndpoint);

  if (endpoint != null && endpoint.isNotEmpty) {
    try {
      final res = await client
          .post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'message': payload,
              'lat': lat,
              'lng': lng,
              'accuracy': acc,
              'place': place,
              'attempt': attempt,
              'sentAtIso': now.toUtc().toIso8601String(),
            }),
          )
          .timeout(const Duration(seconds: 15));
      sent = res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      debugPrint('[DMS] SOS HTTP error: $e');
    }
  }

  await _queueForMesh(prefs, {
    'message': payload,
    'lat': lat,
    'lng': lng,
    'accuracy': acc,
    'place': place,
    'attempt': attempt,
    'sentAtIso': now.toUtc().toIso8601String(),
    'httpSent': sent,
  });

  return sent;
}

Future<void> _handleDeadlineReached(
  ServiceInstance service,
  SharedPreferences prefs,
  http.Client client,
) async {
  try {
    final alreadySent = prefs.getBool(DmsPrefsKeys.broadcastSent) ?? false;
    if (alreadySent) return;

    await prefs.setBool(DmsPrefsKeys.broadcastSent, true);
    final count = (prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0) + 1;
    await prefs.setInt(DmsPrefsKeys.broadcastCount, count);
    final now = DateTime.now();
    await prefs.setInt(
      DmsPrefsKeys.lastTriggerMs,
      now.millisecondsSinceEpoch,
    );

    final coords = await _resolveBestCoords(prefs);
    final lat = coords['lat'] as double?;
    final lng = coords['lng'] as double?;
    final acc = coords['acc'] as double?;
    final place = prefs.getString(DmsPrefsKeys.lastPlace) ?? 'غير محدد';

    final mapLink = (lat != null && lng != null)
        ? 'https://maps.google.com/?q=$lat,$lng'
        : 'غير متوفر';

    final payload = 'نداء استغاثة تلقائي بسبب عدم التفاعل\n'
        'المكان: $place\n'
        'الوقت: $now\n'
        'الاحداثيات: ${lat?.toStringAsFixed(6) ?? "غير متوفرة"}, ${lng?.toStringAsFixed(6) ?? "غير متوفرة"}'
        '${acc != null ? " (دقة ${acc.toStringAsFixed(0)} متر)" : ""}\n'
        'رابط الوصول للخريطة: $mapLink\n'
        'رقم المحاولة: $count';

    final success = await _sendSosPayload(
      prefs,
      client,
      payload,
      lat,
      lng,
      acc,
      place,
      count,
      now,
    );

    await prefs.setBool(DmsPrefsKeys.lastSuccess, success);

    if (service is AndroidServiceInstance) {
      try {
        await service.setForegroundNotificationInfo(
          title: 'تنبيه عدم التفاعل رقم $count',
          content: 'تم تحديث الموقع وتجهيز البث والـ Mesh',
        );
      } catch (_) {}
    }

    try {
      service.invoke('deadlineReached', {
        'broadcastCount': count,
        'success': success,
        'payload': payload,
        'lat': lat,
        'lng': lng,
      });
    } catch (_) {}

    final timeoutSec = prefs.getInt(DmsPrefsKeys.timeoutSec) ?? 300;
    await prefs.setInt(
      DmsPrefsKeys.deadlineMs,
      DateTime.now().add(Duration(seconds: timeoutSec)).millisecondsSinceEpoch,
    );
    await prefs.setBool(DmsPrefsKeys.broadcastSent, false);
  } catch (e) {
    debugPrint('[DMS] _handleDeadlineReached error: $e');
  }
}

@pragma('vm:entry-point')
void onDeadMansSwitchBackgroundStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  bool isProcessing = false;
  Timer? deadlineTimer;
  final httpClient = http.Client();

  if (service is AndroidServiceInstance) {
    try {
      await service.setAsForegroundService();
      await service.setForegroundNotificationInfo(
        title: 'الناصح - مراقبة عدم التفاعل',
        content: 'الخدمة تعمل لمراقبة الموعد المحدد',
      );
    } catch (e) {
      debugPrint('[DMS] setForegroundNotificationInfo init error: $e');
    }
  }

  Future<void> scheduleNextCheck() async {
    deadlineTimer?.cancel();
    try {
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
      final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);

      if (!enabled || deadlineMs == null) {
        if (service is AndroidServiceInstance) {
          try {
            await service.setForegroundNotificationInfo(
              title: 'الناصح - الخدمة متوقفة',
              content: 'تم ايقاف المراقبة',
            );
          } catch (_) {}
        }
        return;
      }

      final deadline = DateTime.fromMillisecondsSinceEpoch(deadlineMs);
      final diff = deadline.difference(DateTime.now());

      if (diff.isNegative || diff == Duration.zero) {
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

  service.on('stopService').listen((event) async {
    try {
      deadlineTimer?.cancel();
      httpClient.close();
      await service.stopSelf();
    } catch (_) {}
  });

  service.on('updateConfig').listen((_) {
    unawaited(scheduleNextCheck());
  });

  service.on('imOkay').listen((_) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(DmsPrefsKeys.broadcastSent, false);
      await scheduleNextCheck();
    } catch (_) {}
  });

  await scheduleNextCheck();
}
