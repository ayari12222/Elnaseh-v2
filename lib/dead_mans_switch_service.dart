import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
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
const String _dmsChannelName = 'مراقبة عدم التفاعل';
const String _dmsChannelDescription = 'اشعار خدمة مراقبة عدم التفاعل في الخلفية';
const int _dmsNotificationId = 8841;

Future<void> _ensureDmsNotificationChannel() async {
  try {
    final plugin = FlutterLocalNotificationsPlugin();
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);
    await plugin.initialize(initSettings);

    const channel = AndroidNotificationChannel(
      _dmsChannelId,
      _dmsChannelName,
      description: _dmsChannelDescription,
      importance: Importance.low,
      playSound: false,
      enableVibration: false,
    );

    final androidPlugin = plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(channel);
    await androidPlugin?.requestNotificationsPermission();
  } catch (e) {
    debugPrint('[DMS] notification channel error: $e');
  }
}

Future<void> _updateCachedCoordsIfPossible(SharedPreferences prefs) async {
  try {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    final permission = await Geolocator.checkPermission();
    final allowed = permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;

    if (serviceEnabled && allowed) {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 8),
      );
      await prefs.setDouble(DmsPrefsKeys.lastLat, pos.latitude);
      await prefs.setDouble(DmsPrefsKeys.lastLng, pos.longitude);
      await prefs.setDouble(DmsPrefsKeys.lastAcc, pos.accuracy);
      await prefs.setString(
        DmsPrefsKeys.lastTs,
        DateTime.now().toIso8601String(),
      );
    }
  } catch (e) {
    debugPrint('[DMS] live position fallback to cached: $e');
  }
}

Future<void> _queuePendingSos(
  SharedPreferences prefs,
  Map<String, dynamic> item,
) async {
  try {
    final raw = prefs.getString(DmsPrefsKeys.pendingMeshQueue);
    final items = <dynamic>[];
    if (raw != null && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        items.addAll(decoded);
      }
    }
    items.add(item);
    await prefs.setString(DmsPrefsKeys.pendingMeshQueue, jsonEncode(items));
  } catch (e) {
    debugPrint('[DMS] queue pending sos error: $e');
  }
}

Future<void> initializeDeadMansSwitchService() async {
  try {
    await _ensureDmsNotificationChannel();

    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onDeadMansSwitchBackgroundStart,
        autoStart: true,
        autoStartOnBoot: true,
        isForegroundMode: true,
        notificationChannelId: _dmsChannelId,
        initialNotificationTitle: 'الناصح - مراقبة عدم التفاعل',
        initialNotificationContent: 'الخدمة تعمل حتى والشاشة مغلقة',
        foregroundServiceNotificationId: _dmsNotificationId,
        foregroundServiceTypes: [
          AndroidForegroundType.location,
          AndroidForegroundType.dataSync,
        ],
      ),
      iosConfiguration: IosConfiguration(
        autoStart: true,
        onForeground: onDeadMansSwitchBackgroundStart,
        onBackground: onIosBackgroundFetch,
      ),
    );

    final isRunning = await service.isRunning();
    if (!isRunning) {
      await service.startService();
    }
  } catch (e) {
    debugPrint('[DMS] initialize error: $e');
  }
}

@pragma('vm:entry-point')
Future<bool> onIosBackgroundFetch(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  return true;
}

@pragma('vm:entry-point')
void onDeadMansSwitchBackgroundStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await _ensureDmsNotificationChannel();

  bool isProcessing = false;
  Timer? deadlineTimer;
  final httpClient = http.Client();

  if (service is AndroidServiceInstance) {
    try {
      await service.setAsForegroundService();
      await service.setForegroundNotificationInfo(
        title: 'الناصح - مراقبة عدم التفاعل',
        content: 'الخدمة تعمل حتى والشاشة مغلقة',
      );
    } catch (e) {
      debugPrint('[DMS] setForegroundNotificationInfo init error: $e');
    }
  }

  // تم تعريف الدالة بشكل صريح كـ Future<void> لإصلاح خطأ return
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
        return null; // تم التعديل من return; إلى return null;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final remainingMs = deadlineMs - nowMs;

      if (remainingMs <= 0) {
        if (!isProcessing) {
          isProcessing = true;
          try {
            final prefs2 = await SharedPreferences.getInstance();
            await _handleDeadlineReached(service, prefs2, httpClient);
          } finally {
            isProcessing = false;
          }
        }
        deadlineTimer = Timer(const Duration(seconds: 2), () {
          unawaited(scheduleNextCheck());
        });
      } else {
        final stepMs = remainingMs > 45000 ? 45000 : remainingMs;
        deadlineTimer = Timer(Duration(milliseconds: stepMs), () {
          unawaited(scheduleNextCheck());
        });
      }
    } catch (e) {
      debugPrint('[DMS] scheduleNextCheck error: $e');
      deadlineTimer = Timer(const Duration(seconds: 30), () {
        unawaited(scheduleNextCheck());
      });
    }
    return null; // إضافة return null لضمان عدم وجود خطأ في نهاية الدالة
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

Future<void> _handleDeadlineReached(
  ServiceInstance service,
  SharedPreferences prefs,
  http.Client client,
) async {
  try {
    final alreadySent = prefs.getBool(DmsPrefsKeys.broadcastSent) ?? false;
    if (!alreadySent) {
      await prefs.setBool(DmsPrefsKeys.broadcastSent, true);
      final count = (prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0) + 1;
      await prefs.setInt(DmsPrefsKeys.broadcastCount, count);
      final now = DateTime.now();
      await prefs.setInt(
        DmsPrefsKeys.lastTriggerMs,
        now.millisecondsSinceEpoch,
      );

      await _updateCachedCoordsIfPossible(prefs);
      final lat = prefs.getDouble(DmsPrefsKeys.lastLat);
      final lng = prefs.getDouble(DmsPrefsKeys.lastLng);
      final place = prefs.getString(DmsPrefsKeys.lastPlace) ?? 'غير محدد';

      final mapLink = (lat != null && lng != null)
          ? 'https://maps.google.com/?q=$lat,$lng'
          : 'غير متوفر';

      final payload = 'نداء استغاثة تلقائي\n'
          'المكان: $place\n'
          'الوقت: $now\n'
          'الاحداثيات: ${lat?.toStringAsFixed(6) ?? "غير متوفرة"}, ${lng?.toStringAsFixed(6) ?? "غير متوفرة"}\n'
          'الرابط: $mapLink\n'
          'رقم المحاولة: $count';

      bool success = false;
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
                  'place': place,
                  'attempt': count,
                  'sentAtIso': now.toUtc().toIso8601String(),
                }),
              )
              .timeout(const Duration(seconds: 15));
          success = res.statusCode >= 200 && res.statusCode < 300;
        } catch (e) {
          debugPrint('[DMS] SOS HTTP error: $e');
        }
      }

      await _queuePendingSos(prefs, {
        'message': payload,
        'lat': lat,
        'lng': lng,
        'place': place,
        'attempt': count,
        'sentAtIso': now.toUtc().toIso8601String(),
        'httpSent': success,
      });

      await prefs.setBool(DmsPrefsKeys.lastSuccess, success);

      if (service is AndroidServiceInstance) {
        try {
          await service.setForegroundNotificationInfo(
            title: success
                ? 'تم بث نداء الاستغاثة رقم $count'
                : 'تنبيه بث نداء الاستغاثة رقم $count',
            content: 'تم تجهيز النداء حتى والشاشة مغلقة',
          );
        } catch (_) {}
      }

      try {
        service.invoke('deadlineReached', {
          'broadcastCount': count,
          'success': success,
          'payload': payload,
        });
      } catch (_) {}

      final timeoutSec = prefs.getInt(DmsPrefsKeys.timeoutSec) ?? 300;
      await prefs.setInt(
        DmsPrefsKeys.deadlineMs,
        DateTime.now().add(Duration(seconds: timeoutSec)).millisecondsSinceEpoch,
      );
      await prefs.setBool(DmsPrefsKeys.broadcastSent, false);
    }
    return null; // تم إضافة return null لإصلاح الخطأ
  } catch (e) {
    debugPrint('[DMS] _handleDeadlineReached error: $e');
    return null; // تم إضافة return null لإصلاح الخطأ
  }
}
