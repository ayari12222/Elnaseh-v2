import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'; // ✅ ضروري لحل مشكلة WidgetsFlutterBinding
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class DmsPrefsKeys {
  static const String enabled = 'dms_is_enabled';
  static const String deadlineMs = 'dms_cycle_deadline_ms';
  static const String timeoutMinutes = 'dms_timeout_minutes';
  static const String broadcastCount = 'dms_broadcast_count';
  static const String lastBroadcastAt = 'dms_last_broadcast_at';
  static const String lastLat = 'dms_last_lat';
  static const String lastLng = 'dms_last_lng';
  static const String lastAddress = 'dms_last_address';
  static const String lastError = 'dms_last_error';
  static const String pendingMeshQueue = 'dms_pending_mesh_queue';
  static const String lastTrace = 'dms_last_trace_v1';
  // ✅ مفتاح قفل SOS عبر كل الـ isolates
  static const String sosLockUntilMs = 'dms_sos_lock_until_ms';
}

class DmsStatusSnapshot {
  final bool enabled;
  final int timeoutMinutes;
  final int? deadlineMs;
  final int broadcastCount;
  final String? lastBroadcastAt;
  final double? lastLat;
  final double? lastLng;
  final String? lastAddress;
  final String? lastError;
  final String? lastTrace;
  final int pendingMeshCount;

  const DmsStatusSnapshot({
    required this.enabled,
    required this.timeoutMinutes,
    required this.deadlineMs,
    required this.broadcastCount,
    required this.lastBroadcastAt,
    required this.lastLat,
    required this.lastLng,
    required this.lastAddress,
    required this.lastError,
    required this.lastTrace,
    required this.pendingMeshCount,
  });

  int get remainingSeconds {
    if (!enabled || deadlineMs == null) return 0;
    final diffMs = deadlineMs! - DateTime.now().millisecondsSinceEpoch;
    if (diffMs <= 0) return 0;
    return (diffMs / 1000).ceil();
  }

  factory DmsStatusSnapshot.fromPrefs(SharedPreferences prefs) {
    final queueRaw = prefs.getString(DmsPrefsKeys.pendingMeshQueue);
    int pendingCount = 0;
    if (queueRaw != null && queueRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(queueRaw);
        if (decoded is List) {
          pendingCount = decoded.length;
        }
      } catch (_) {}
    }

    return DmsStatusSnapshot(
      enabled: prefs.getBool(DmsPrefsKeys.enabled) ?? false,
      timeoutMinutes: prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15,
      deadlineMs: prefs.getInt(DmsPrefsKeys.deadlineMs),
      broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
      lastBroadcastAt: prefs.getString(DmsPrefsKeys.lastBroadcastAt),
      lastLat: prefs.getDouble(DmsPrefsKeys.lastLat),
      lastLng: prefs.getDouble(DmsPrefsKeys.lastLng),
      lastAddress: prefs.getString(DmsPrefsKeys.lastAddress),
      lastError: prefs.getString(DmsPrefsKeys.lastError),
      lastTrace: prefs.getString(DmsPrefsKeys.lastTrace),
      pendingMeshCount: pendingCount,
    );
  }
}

const String _kDmsNotificationChannelId = 'elnaseh_dms_channel';
const String _kDmsNotificationChannelName = 'مراقبة عدم التفاعل (DMS)';
const int _kDmsForegroundNotificationId = 8841;
const int _kDmsAlertNotificationId = 8842;
const int _kDmsExactAlarmId = 9041;
const Duration _kWatchdogTickInterval = Duration(seconds: 5);

// ✅ قفل SOS عبر كل الـ isolates (بديل عن bool المحلي)
const int _kSosLockTtlMs = 25000; // 25 ثانية
// ✅ سقف لطول طابور mesh لمنع التضخم
const int _kMaxPendingMeshItems = 50;

final FlutterLocalNotificationsPlugin _dmsLocalNotifications =
    FlutterLocalNotificationsPlugin();

bool _dmsInitialized = false;
bool _notifInitialized = false; // ✅ تهيئة الإشعارات مرة واحدة فقط

Future<void> _recordDmsTrace(String step) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final nowIso = DateTime.now().toIso8601String();
    await prefs.setString(DmsPrefsKeys.lastTrace, '$nowIso | $step');
    debugPrint('[DMS TRACE] $nowIso | $step');
  } catch (_) {}
}

// ✅ إصلاح #10: تهيئة الإشعارات مرة واحدة فقط
Future<void> _ensureDmsNotificationChannel() async {
  if (!Platform.isAndroid) return;
  try {
    if (!_notifInitialized) {
      const androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const initSettings = InitializationSettings(android: androidSettings);
      await _dmsLocalNotifications.initialize(initSettings);
      _notifInitialized = true;
    }

    final androidPlugin =
        _dmsLocalNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin != null) {
      const channel = AndroidNotificationChannel(
        _kDmsNotificationChannelId,
        _kDmsNotificationChannelName,
        description:
            'خدمة مراقبة عدم التفاعل وإطلاق نداء الطوارئ عند انتهاء المهلة',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      );
      await androidPlugin.createNotificationChannel(channel);
    }
  } catch (e) {
    debugPrint('[DMS] notification channel error: $e');
  }
}

Future<void> _showDmsAlertNotification({
  required String title,
  required String body,
}) async {
  if (!Platform.isAndroid) return;
  try {
    await _ensureDmsNotificationChannel();
    const androidDetails = AndroidNotificationDetails(
      _kDmsNotificationChannelId,
      _kDmsNotificationChannelName,
      channelDescription:
          'خدمة مراقبة عدم التفاعل وإطلاق نداء الطوارئ عند انتهاء المهلة',
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      category: AndroidNotificationCategory.alarm,
      visibility: NotificationVisibility.public,
    );
    const details = NotificationDetails(android: androidDetails);
    await _dmsLocalNotifications.show(
      _kDmsAlertNotificationId,
      title,
      body,
      details,
    );
  } catch (e) {
    debugPrint('[DMS] alert notification error: $e');
  }
}

Future<void> _reviveBackgroundServiceIfStopped() async {
  if (!Platform.isAndroid) return;
  try {
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (!isRunning) {
      await _recordDmsTrace('revive_background_service');
      await service.startService();
      // ✅ تحقق بعد محاولة التشغيل
      await Future.delayed(const Duration(milliseconds: 400));
      if (!await service.isRunning()) {
        await _recordDmsTrace('revive_failed_retry');
        await service.startService();
      }
    }
  } catch (e) {
    debugPrint('[DMS] revive background service error: $e');
  }
}

// ✅ دالة جديدة لطلب إذن المنبهات الدقيقة (Exact Alarms)
Future<void> checkAndRequestExactAlarmPermission() async {
  if (!Platform.isAndroid) return;
  try {
    final hasPermission = await AndroidAlarmManager.canScheduleExactAlarms();
    if (!hasPermission) {
      await _recordDmsTrace('requesting_exact_alarm_permission');
      await AndroidAlarmManager.requestExactAlarmsPermission();
    } else {
      await _recordDmsTrace('exact_alarm_permission_already_granted');
    }
  } catch (e) {
    debugPrint('[DMS] request exact alarm permission error: $e');
    await _recordDmsTrace('exact_alarm_permission_error:$e');
  }
}

// ✅ إصلاح #1 + #7: قفل SOS عبر SharedPreferences
Future<bool> _tryAcquireSosLock(SharedPreferences prefs) async {
  await prefs.reload();
  final now = DateTime.now().millisecondsSinceEpoch;
  final held = prefs.getInt(DmsPrefsKeys.sosLockUntilMs) ?? 0;
  if (now < held) {
    await _recordDmsTrace('sos_lock_held_rem_${held - now}ms');
    return false;
  }
  await prefs.setInt(DmsPrefsKeys.sosLockUntilMs, now + _kSosLockTtlMs);
  return true;
}

Future<void> _releaseSosLock(SharedPreferences prefs) async {
  try {
    await prefs.reload();
    await prefs.remove(DmsPrefsKeys.sosLockUntilMs);
  } catch (_) {}
}

Future<void> scheduleDeadMansSwitchSystemAlarm() async {
  if (!Platform.isAndroid) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);

    await AndroidAlarmManager.cancel(_kDmsExactAlarmId);

    if (!enabled || deadlineMs == null) {
      await _recordDmsTrace('alarm_cancelled_or_disabled');
      return;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final scheduledAt = DateTime.fromMillisecondsSinceEpoch(
      deadlineMs <= nowMs ? nowMs + 1000 : deadlineMs,
    );

    // ✅ إصلاح #2: إزالة alarmClock لتجنب تعارض setAlarmClock
    await AndroidAlarmManager.oneShotAt(
      scheduledAt,
      _kDmsExactAlarmId,
      onDeadMansSwitchExactAlarmCallback,
      exact: true,
      wakeup: true,
      rescheduleOnReboot: true,
    );
    await _recordDmsTrace(
      'alarm_scheduled_for_${scheduledAt.toIso8601String()}',
    );
  } catch (e) {
    debugPrint('[DMS] schedule exact alarm error: $e');
    await _recordDmsTrace('alarm_schedule_error:$e');
  }
}

@pragma('vm:entry-point')
Future<void> onDeadMansSwitchExactAlarmCallback() async {
  // ✅ إصلاح #16: ضمان تهيئة Flutter bindings
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    await _ensureDmsNotificationChannel();
    await _recordDmsTrace('exact_alarm_fired');

    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);
    if (!enabled || deadlineMs == null) {
      await _recordDmsTrace('alarm_ignored_not_enabled');
      return;
    }

    await _reviveBackgroundServiceIfStopped();

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs < deadlineMs) {
      final remMs = deadlineMs - nowMs;
      await _recordDmsTrace('alarm_too_early_rem_${remMs}ms');
      await scheduleDeadMansSwitchSystemAlarm();
      return;
    }

    await _recordDmsTrace('executing_deadline_sos_from_alarm');
    final client = http.Client();
    try {
      await _executeDeadlineSos(prefs, client, null);
    } finally {
      client.close();
    }
    await scheduleDeadMansSwitchSystemAlarm();
  } catch (e) {
    debugPrint('[DMS] exact alarm callback error: $e');
    await _recordDmsTrace('exact_alarm_error:$e');
  }
}

Future<void> initializeDeadMansSwitchService() async {
  if (_dmsInitialized) return;
  _dmsInitialized = true;

  await _ensureDmsNotificationChannel();
  await _recordDmsTrace('service_init_start');

  if (Platform.isAndroid) {
    try {
      await AndroidAlarmManager.initialize();
      // ✅ استدعاء دالة طلب الإذن بعد تهيئة المكتبة
      await checkAndRequestExactAlarmPermission();
    } catch (e) {
      debugPrint('[DMS] AndroidAlarmManager initialize error: $e');
    }
  }

  final service = FlutterBackgroundService();

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onDeadMansSwitchServiceStart,
      autoStart: true,
      autoStartOnBoot: true,
      isForegroundMode: true,
      // ✅ تم حذف stopWithTask: false لحل خطأ البناء
      foregroundServiceTypes: [
        AndroidForegroundType.location,
        AndroidForegroundType.dataSync,
      ],
      notificationChannelId: _kDmsNotificationChannelId,
      initialNotificationTitle: 'الناصح - مراقبة عدم التفاعل',
      initialNotificationContent: 'الخدمة تعمل في الخلفية لمتابعة المؤقت',
      foregroundServiceNotificationId: _kDmsForegroundNotificationId,
    ),
    iosConfiguration: IosConfiguration(
      autoStart: true,
      onForeground: onDeadMansSwitchServiceStart,
      onBackground: onIosBackgroundFetch,
    ),
  );

  await _reviveBackgroundServiceIfStopped();
  await scheduleDeadMansSwitchSystemAlarm();
  await _recordDmsTrace('service_init_complete');
}

@pragma('vm:entry-point')
Future<bool> onIosBackgroundFetch(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  return true;
}

@pragma('vm:entry-point')
void onDeadMansSwitchServiceStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await _ensureDmsNotificationChannel();
  await _recordDmsTrace('foreground_service_started');

  final httpClient = http.Client();
  Timer? watchdogTimer;
  int? lastShownNotificationSecond; // ✅ إصلاح #6

  service.on('stopService').listen((event) async {
    await _recordDmsTrace('explicit_stop_requested');
    watchdogTimer?.cancel();
    httpClient.close();
    await service.stopSelf();
  });

  service.on('updateConfig').listen((event) async {
    await _recordDmsTrace('update_config_received');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await scheduleDeadMansSwitchSystemAlarm();
    lastShownNotificationSecond = null; // ✅ اسمح بتحديث فوري
    await _updateForegroundNotification(service, prefs);
  });

  service.on('confirmAlive').listen((event) async {
    await _recordDmsTrace('confirm_alive_received');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await scheduleDeadMansSwitchSystemAlarm();
    lastShownNotificationSecond = null; // ✅
    await _updateForegroundNotification(service, prefs);
  });

  Future<void> tick() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();

      final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
      final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);

      // ✅ إصلاح #6: تحديث الإشعار فقط عند تغيّر الثواني المعروضة
      if (!enabled || deadlineMs == null) {
        if (lastShownNotificationSecond != -1) {
          lastShownNotificationSecond = -1;
          await _updateForegroundNotification(service, prefs);
        }
      } else {
        final remSec =
            ((deadlineMs - DateTime.now().millisecondsSinceEpoch) / 1000)
                .ceil();
        // اعرض فقط دقة الدقيقة عند تبقّي أكثر من دقيقة، وإلا دقة الثانية
        final displaySecond =
            remSec > 60 ? (remSec ~/ 60) * 60 : remSec;
        if (lastShownNotificationSecond != displaySecond) {
          lastShownNotificationSecond = displaySecond;
          await _updateForegroundNotification(service, prefs);
        }
      }

      if (!enabled || deadlineMs == null) {
        return;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs >= deadlineMs) {
        await _recordDmsTrace('watchdog_deadline_reached');
        await _executeDeadlineSos(prefs, httpClient, service);
        await scheduleDeadMansSwitchSystemAlarm();
      }
    } catch (e) {
      debugPrint('[DMS] watchdog tick error: $e');
      await _recordDmsTrace('watchdog_tick_error:$e');
    }
  }

  await tick();
  watchdogTimer = Timer.periodic(_kWatchdogTickInterval, (_) async {
    await tick();
  });
}

Future<void> _updateForegroundNotification(
  ServiceInstance service,
  SharedPreferences prefs,
) async {
  if (service is! AndroidServiceInstance) return;
  try {
    final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);
    final count = prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0;

    String content;
    if (!enabled || deadlineMs == null) {
      content = 'الخدمة في وضع الانتظار وتعمل في الخلفية';
    } else {
      final remSec =
          ((deadlineMs - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
      if (remSec > 0) {
        final mins = remSec ~/ 60;
        final secs = remSec % 60;
        final formatted =
            '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
        content = 'المراقبة نشطة • المتبقي: $formatted • البث: $count';
      } else {
        content = 'تم بلوغ الموعد • البث: $count';
      }
    }

    await service.setForegroundNotificationInfo(
      title: 'الناصح - مراقبة عدم التفاعل',
      content: content,
    );
  } catch (_) {}
}

Future<void> _executeDeadlineSos(
  SharedPreferences prefs,
  http.Client client,
  ServiceInstance? service,
) async {
  // ✅ إصلاح #1 + #7: قفل عبر prefs بدل bool محلي
  if (!await _tryAcquireSosLock(prefs)) {
    return;
  }

  try {
    await prefs.reload();
    final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;

    // حارس صارم يمنع الإطلاق المبكر
    if (!enabled || deadlineMs == null || nowMs < deadlineMs) {
      await _recordDmsTrace(
        'sos_blocked_early_or_disabled_rem_${deadlineMs != null ? (deadlineMs - nowMs) : -1}ms',
      );
      return;
    }

    final timeoutMinutes = prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15;
    final safeMinutes = timeoutMinutes < 1 ? 1 : timeoutMinutes;
    final nextDeadlineMs =
        nowMs + Duration(minutes: safeMinutes).inMilliseconds;

    // ✅ إصلاح #3: اقفل الـ deadline فوراً قبل أي عمل بطيء
    await prefs.setInt(DmsPrefsKeys.deadlineMs, nextDeadlineMs);
    await _recordDmsTrace('sos_deadline_locked_to_$nextDeadlineMs');

    double? lat = prefs.getDouble(DmsPrefsKeys.lastLat);
    double? lng = prefs.getDouble(DmsPrefsKeys.lastLng);
    final address = prefs.getString(DmsPrefsKeys.lastAddress) ?? '';

    // ✅ إصلاح #9: استخدم آخر موقع معروف كـ fallback سريع
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse) {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) {
          lat = last.latitude;
          lng = last.longitude;
          await prefs.setDouble(DmsPrefsKeys.lastLat, lat);
          await prefs.setDouble(DmsPrefsKeys.lastLng, lng);
        }
        try {
          final pos = await Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.medium,
            timeLimit: const Duration(seconds: 6),
          );
          lat = pos.latitude;
          lng = pos.longitude;
          await prefs.setDouble(DmsPrefsKeys.lastLat, lat);
          await prefs.setDouble(DmsPrefsKeys.lastLng, lng);
        } catch (_) {
          // نكتفي بآخر موقع معروف
        }
      }
    } catch (e) {
      debugPrint('[DMS] location fallback used: $e');
    }

    final payload = <String, dynamic>{
      'type': 'DEAD_MANS_SWITCH_SOS',
      'triggeredAt': now.toIso8601String(),
      'lat': lat,
      'lng': lng,
      'address': address,
    };

    // ✅ إصلاح #5: reload قبل قراءة queue لتجنب الكتابة فوق تعديلات أخرى
    await prefs.reload();
    final existingRaw = prefs.getString(DmsPrefsKeys.pendingMeshQueue);
    final List<dynamic> queue = [];
    if (existingRaw != null && existingRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existingRaw);
        if (decoded is List) {
          queue.addAll(decoded);
        }
      } catch (_) {}
    }
    queue.add(payload);
    // ✅ إصلاح #8: سقف على طول الطابور
    if (queue.length > _kMaxPendingMeshItems) {
      queue.removeRange(0, queue.length - _kMaxPendingMeshItems);
    }
    await prefs.setString(DmsPrefsKeys.pendingMeshQueue, jsonEncode(queue));

    final prevCount = prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0;
    final newCount = prevCount + 1;
    await prefs.setInt(DmsPrefsKeys.broadcastCount, newCount);
    await prefs.setString(DmsPrefsKeys.lastBroadcastAt, now.toIso8601String());
    // ✅ إصلاح #14: لا تمسح الخطأ إذا ما زالت عناصر معلّقة
    if (queue.isEmpty) {
      await prefs.remove(DmsPrefsKeys.lastError);
    } else {
      await prefs.setString(
        DmsPrefsKeys.lastError,
        'mesh_pending_${queue.length}',
      );
    }

    await _recordDmsTrace('sos_executed_count_$newCount');

    await _showDmsAlertNotification(
      title: 'نداء استغاثة DMS (#$newCount)',
      body: lat != null && lng != null
          ? 'تم تسجيل النداء وإحداثيات الموقع ($lat, $lng)'
          : 'تم تسجيل النداء في قائمة البث دون إنترنت',
    );

    if (service != null) {
      await _updateForegroundNotification(service, prefs);
      service.invoke('dmsBroadcastTriggered', {
        'broadcastCount': newCount,
        'triggeredAt': now.toIso8601String(),
        'lat': lat,
        'lng': lng,
      });
    }
  } finally {
    await _releaseSosLock(prefs);
  }
}

Future<DmsStatusSnapshot> enableDeadMansSwitch({
  required int timeoutMinutes,
  double? currentLat,
  double? currentLng,
  String? currentAddress,
}) async {
  await initializeDeadMansSwitchService();
  final prefs = await SharedPreferences.getInstance();
  final safeMinutes = timeoutMinutes < 1 ? 1 : timeoutMinutes;
  final deadlineMs = DateTime.now().millisecondsSinceEpoch +
      Duration(minutes: safeMinutes).inMilliseconds;

  await prefs.setBool(DmsPrefsKeys.enabled, true);
  await prefs.setInt(DmsPrefsKeys.timeoutMinutes, safeMinutes);
  await prefs.setInt(DmsPrefsKeys.deadlineMs, deadlineMs);
  await prefs.remove(DmsPrefsKeys.lastError);

  if (currentLat != null) {
    await prefs.setDouble(DmsPrefsKeys.lastLat, currentLat);
  }
  if (currentLng != null) {
    await prefs.setDouble(DmsPrefsKeys.lastLng, currentLng);
  }
  final addrReused = currentAddress == null || currentAddress.trim().isEmpty;
  if (!addrReused) {
    await prefs.setString(DmsPrefsKeys.lastAddress, currentAddress.trim());
  }

  // ✅ إصلاح #11: سجّل إن كان العنوان جديداً أم معاداً
  await _recordDmsTrace(
    'enabled_${safeMinutes}m_addr_${addrReused ? "reused" : "new"}',
  );
  await _reviveBackgroundServiceIfStopped();
  await scheduleDeadMansSwitchSystemAlarm();

  final service = FlutterBackgroundService();
  if (await service.isRunning()) {
    service.invoke('updateConfig');
  }

  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}

Future<DmsStatusSnapshot> confirmAliveAndResetDeadMansSwitch({
  double? currentLat,
  double? currentLng,
  String? currentAddress,
}) async {
  await initializeDeadMansSwitchService();
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();

  final rawMinutes = prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15;
  final safeMinutes = rawMinutes < 1 ? 1 : rawMinutes;
  final deadlineMs = DateTime.now().millisecondsSinceEpoch +
      Duration(minutes: safeMinutes).inMilliseconds;

  await prefs.setBool(DmsPrefsKeys.enabled, true);
  await prefs.setInt(DmsPrefsKeys.deadlineMs, deadlineMs);

  if (currentLat != null) {
    await prefs.setDouble(DmsPrefsKeys.lastLat, currentLat);
  }
  if (currentLng != null) {
    await prefs.setDouble(DmsPrefsKeys.lastLng, currentLng);
  }
  if (currentAddress != null && currentAddress.trim().isNotEmpty) {
    await prefs.setString(DmsPrefsKeys.lastAddress, currentAddress.trim());
  }

  await _recordDmsTrace('confirmed_alive_reset');
  await _reviveBackgroundServiceIfStopped();
  await scheduleDeadMansSwitchSystemAlarm();

  final service = FlutterBackgroundService();
  if (await service.isRunning()) {
    service.invoke('confirmAlive');
  }

  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}

Future<DmsStatusSnapshot> disableDeadMansSwitch() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(DmsPrefsKeys.enabled, false);
  await prefs.remove(DmsPrefsKeys.deadlineMs);
  await _recordDmsTrace('disabled_by_user');
  await AndroidAlarmManager.cancel(_kDmsExactAlarmId);

  final service = FlutterBackgroundService();
  if (await service.isRunning()) {
    service.invoke('updateConfig');
  }

  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}

Future<DmsStatusSnapshot> getDeadMansSwitchSnapshot() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}
