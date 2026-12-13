import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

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
  static const String sosLockUntilMs = 'dms_sos_lock_until_ms';
  static const String alarmRinging = 'dms_alarm_ringing_v1';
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
  final bool alarmRinging;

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
    this.alarmRinging = false,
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
      alarmRinging: prefs.getBool(DmsPrefsKeys.alarmRinging) ?? false,
    );
  }
}

const String _kDmsSilentChannelId = 'elnaseh_dms_silent_channel';
const String _kDmsAlertChannelId = 'elnaseh_dms_alert_channel';
const String _kDmsSilentChannelName = 'خدمة المراقبة (صامت)';
const String _kDmsAlertChannelName = 'نداء الاستغاثة (طارئ)';
const String _kDmsSosSoundAsset = 'war-alarm-sound-long.mp3';

const String _kDmsActionIamOk = 'dms_action_iam_ok';

const int _kDmsForegroundNotificationId = 8841;
const int _kDmsAlertNotificationId = 8842;
const int _kDmsControlNotificationId = 8843;
const int _kDmsExactAlarmId = 9041;
const int _kSosLockTtlMs = 25000;
const int _kMaxPendingMeshItems = 50;

final FlutterLocalNotificationsPlugin _dmsLocalNotifications =
    FlutterLocalNotificationsPlugin();

AudioPlayer? _dmsAlertPlayer;
StreamSubscription<PlayerState>? _dmsPlayerStateSub;
Timer? _dmsVibrationTimer;
Timer? _dmsFlashTimer;
bool _dmsFlashState = false;
bool _dmsTorchBusy = false;
int _dmsFlashFailures = 0;

bool _dmsInitialized = false;
bool _notifInitialized = false;

Future<void> _recordDmsTrace(String step) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final nowIso = DateTime.now().toIso8601String();
    await prefs.setString(DmsPrefsKeys.lastTrace, '$nowIso | $step');
    debugPrint('[DMS TRACE] $nowIso | $step');
  } catch (_) {}
}

@pragma('vm:entry-point')
void onDmsNotificationResponse(NotificationResponse details) {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  unawaited(_handleDmsNotificationAction(details.actionId));
}

Future<void> _handleDmsNotificationAction(String? actionId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (actionId == _kDmsActionIamOk || actionId == null) {
      await _recordDmsTrace('notif_iam_ok_reset_and_keep_bg');
      await confirmAliveAndResetDeadMansSwitch();
      try {
        await _dmsLocalNotifications.cancel(_kDmsAlertNotificationId);
      } catch (_) {}
      await _reviveBackgroundServiceIfStopped();
      await scheduleDeadMansSwitchSystemAlarm();
    }
  } catch (e) {
    debugPrint('[DMS] notification action error: $e');
  }
}

Future<void> stopDeadMansSwitchAndExitApp() async {
  await disableDeadMansSwitch();
  try {
    final service = FlutterBackgroundService();
    if (await service.isRunning()) {
      service.invoke('stopService');
    }
  } catch (_) {}
  try {
    await _dmsLocalNotifications.cancelAll();
  } catch (_) {}
  await Future.delayed(const Duration(milliseconds: 200));
  exit(0);
}

Future<void> _ensureDmsNotificationChannel() async {
  if (!Platform.isAndroid) return;
  try {
    if (!_notifInitialized) {
      const androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const initSettings = InitializationSettings(android: androidSettings);
      await _dmsLocalNotifications.initialize(
        initSettings,
        onDidReceiveNotificationResponse: onDmsNotificationResponse,
        onDidReceiveBackgroundNotificationResponse: onDmsNotificationResponse,
      );
      _notifInitialized = true;
    }

    final androidPlugin =
        _dmsLocalNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin != null) {
      const silentChannel = AndroidNotificationChannel(
        _kDmsSilentChannelId,
        _kDmsSilentChannelName,
        description: 'إشعار ثابت لبقاء الخدمة نشطة دون إزعاج',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
        showBadge: false,
      );
      await androidPlugin.createNotificationChannel(silentChannel);

      const alertChannel = AndroidNotificationChannel(
        _kDmsAlertChannelId,
        _kDmsAlertChannelName,
        description: 'تنبيه بصوت عالٍ واهتزاز عند انتهاء المهلة',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      );
      await androidPlugin.createNotificationChannel(alertChannel);
    }
  } catch (e) {
    debugPrint('[DMS] notification channel error: $e');
  }
}

Future<void> _showDmsControlNotification({
  required int timeoutMinutes,
  required int broadcastCount,
}) async {
  if (!Platform.isAndroid) return;
  try {
    await _ensureDmsNotificationChannel();
    const androidDetails = AndroidNotificationDetails(
      _kDmsSilentChannelId,
      _kDmsSilentChannelName,
      channelDescription: 'إشعار التحكم السريع في مراقبة عدم التفاعل',
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.public,
      ongoing: true,
      autoCancel: false,
      playSound: false,
      enableVibration: false,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          _kDmsActionIamOk,
          'أنا بخير',
          cancelNotification: false,
          showsUserInterface: false,
        ),
      ],
    );
    const details = NotificationDetails(android: androidDetails);
    await _dmsLocalNotifications.show(
      _kDmsControlNotificationId,
      'الناصح - مراقبة عدم التفاعل نشطة',
      'أنا بخير • المهلة: $timeoutMinutes د • عدد البث: $broadcastCount',
      details,
    );
  } catch (e) {
    debugPrint('[DMS] control notification error: $e');
  }
}

Future<void> _dismissDmsControlNotification() async {
  if (!Platform.isAndroid) return;
  try {
    await _dmsLocalNotifications.cancel(_kDmsControlNotificationId);
  } catch (_) {}
}

Future<void> _startSosAudioLoop() async {
  _dmsAlertPlayer ??= AudioPlayer();
  _dmsPlayerStateSub ??=
      _dmsAlertPlayer!.onPlayerStateChanged.listen((state) async {
    if (state == PlayerState.stopped || state == PlayerState.completed) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final shouldRing = prefs.getBool(DmsPrefsKeys.alarmRinging) ?? false;
        if (shouldRing && _dmsAlertPlayer != null) {
          await _dmsAlertPlayer!.setReleaseMode(ReleaseMode.loop);
          await _dmsAlertPlayer!.setVolume(1.0);
          await _dmsAlertPlayer!.play(AssetSource(_kDmsSosSoundAsset));
        }
      } catch (_) {}
    }
  });

  await _dmsAlertPlayer!.stop();
  await _dmsAlertPlayer!.setAudioContext(
    AudioContext(
      android: AudioContextAndroid(
        isSpeakerphoneOn: true,
        stayAwake: true,
        contentType: AndroidContentType.sonification,
        usageType: AndroidUsageType.alarm,
        audioFocus: AndroidAudioFocus.gainTransientMayDuck,
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: {
          AVAudioSessionOptions.duckOthers,
        },
      ),
    ),
  );
  await _dmsAlertPlayer!.setReleaseMode(ReleaseMode.loop);
  await _dmsAlertPlayer!.setVolume(1.0);
  await _dmsAlertPlayer!.play(AssetSource(_kDmsSosSoundAsset));
}

Future<void> _showDmsAlertNotification({
  required String title,
  required String body,
}) async {
  if (!Platform.isAndroid) return;
  try {
    await _ensureDmsNotificationChannel();
    const androidDetails = AndroidNotificationDetails(
      _kDmsAlertChannelId,
      _kDmsAlertChannelName,
      channelDescription: 'تنبيه بصوت عالٍ واهتزاز عند انتهاء المهلة',
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      category: AndroidNotificationCategory.alarm,
      visibility: NotificationVisibility.public,
      fullScreenIntent: true,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          _kDmsActionIamOk,
          'أنا بخير',
          cancelNotification: true,
          showsUserInterface: false,
        ),
      ],
    );
    const details = NotificationDetails(android: androidDetails);
    await _dmsLocalNotifications.show(
      _kDmsAlertNotificationId,
      title,
      'أنا بخير • $body',
      details,
    );
  } catch (e) {
    debugPrint('[DMS] alert notification error: $e');
  }
}

Future<void> _triggerDmsSoundVibrationFlash(SharedPreferences prefs) async {
  await prefs.setBool(DmsPrefsKeys.alarmRinging, true);

  try {
    await _startSosAudioLoop();
    await _recordDmsTrace('dms_sound_started_alarm_ctx');
  } catch (e) {
    debugPrint('[DMS] sound play error: $e');
    await _recordDmsTrace('dms_sound_error:$e');
  }

  _dmsVibrationTimer?.cancel();
  try {
    await Vibration.vibrate(duration: 950);
  } catch (e) {
    debugPrint('[DMS] vibrate initial error: $e');
  }
  _dmsVibrationTimer =
      Timer.periodic(const Duration(milliseconds: 1200), (_) async {
    try {
      await Vibration.vibrate(duration: 950);
    } catch (_) {}
  });

  if (Platform.isAndroid) {
    _dmsFlashTimer?.cancel();
    _dmsFlashFailures = 0;
    _dmsFlashState = false;
    _dmsFlashTimer =
        Timer.periodic(const Duration(milliseconds: 450), (_) async {
      if (_dmsTorchBusy) return;
      _dmsTorchBusy = true;
      try {
        if (_dmsFlashState) {
          await TorchLight.disableTorch();
          _dmsFlashState = false;
        } else {
          await TorchLight.enableTorch();
          _dmsFlashState = true;
        }
        _dmsFlashFailures = 0;
      } catch (e) {
        _dmsFlashFailures++;
        if (_dmsFlashFailures >= 3) {
          _dmsFlashTimer?.cancel();
          _dmsFlashTimer = null;
          _dmsFlashState = false;
        }
      } finally {
        _dmsTorchBusy = false;
      }
    });
  }
}

Future<void> silenceDeadMansSwitchAlert() async {
  _dmsVibrationTimer?.cancel();
  _dmsVibrationTimer = null;
  _dmsFlashTimer?.cancel();
  _dmsFlashTimer = null;
  _dmsFlashState = false;
  _dmsTorchBusy = false;
  _dmsFlashFailures = 0;

  try {
    await _dmsAlertPlayer?.stop();
  } catch (_) {}

  for (int i = 0; i < 3; i++) {
    try {
      await Vibration.cancel();
    } catch (_) {}
    if (i < 2) {
      await Future.delayed(const Duration(milliseconds: 140));
    }
  }

  if (Platform.isAndroid) {
    try {
      await TorchLight.disableTorch();
    } catch (_) {}
  }

  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(DmsPrefsKeys.alarmRinging, false);
    await _recordDmsTrace('dms_alert_silenced');
  } catch (_) {}

  try {
    if (Platform.isAndroid) {
      final service = FlutterBackgroundService();
      if (await service.isRunning()) {
        service.invoke('silenceAlertLocal');
      }
    }
  } catch (_) {}
}

Future<void> _reviveBackgroundServiceIfStopped() async {
  if (!Platform.isAndroid) return;
  try {
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (!isRunning) {
      await _recordDmsTrace('revive_background_service');
      await service.startService();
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

Future<void> checkAndRequestExactAlarmPermission() async {
  if (!Platform.isAndroid) return;
  try {
    var status = await Permission.scheduleExactAlarm.status;
    if (!status.isGranted) {
      await _recordDmsTrace('requesting_exact_alarm_permission');
      await Permission.scheduleExactAlarm.request();
    } else {
      await _recordDmsTrace('exact_alarm_permission_already_granted');
    }
  } catch (e) {
    debugPrint('[DMS] request exact alarm permission error: $e');
    await _recordDmsTrace('exact_alarm_permission_error:$e');
  }
}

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

    await AndroidAlarmManager.oneShotAt(
      scheduledAt,
      _kDmsExactAlarmId,
      onDeadMansSwitchExactAlarmCallback,
      exact: true,
      wakeup: true,
      allowWhileIdle: true,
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
    if (nowMs < deadlineMs - 1000) {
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
      await Permission.notification.request();
      await AndroidAlarmManager.initialize();
      await checkAndRequestExactAlarmPermission();
      await Permission.ignoreBatteryOptimizations.request();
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
      foregroundServiceTypes: [
        AndroidForegroundType.location,
        AndroidForegroundType.dataSync,
      ],
      notificationChannelId: _kDmsSilentChannelId,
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

  if (service is AndroidServiceInstance) {
    await service.setAsForegroundService();
  }

  await _ensureDmsNotificationChannel();
  await _recordDmsTrace('foreground_service_started');

  service.on('stopService').listen((event) async {
    await _recordDmsTrace('explicit_stop_requested');
    await _dismissDmsControlNotification();
    await service.stopSelf();
  });

  service.on('silenceAlert').listen((event) async {
    await silenceDeadMansSwitchAlert();
  });

  service.on('silenceAlertLocal').listen((event) async {
    _dmsVibrationTimer?.cancel();
    _dmsVibrationTimer = null;
    _dmsFlashTimer?.cancel();
    _dmsFlashTimer = null;
    try {
      await _dmsAlertPlayer?.stop();
    } catch (_) {}
    try {
      await Vibration.cancel();
    } catch (_) {}
  });

  service.on('updateConfig').listen((event) async {
    await _recordDmsTrace('update_config_received');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final isEnabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    if (isEnabled) {
      await _showDmsControlNotification(
        timeoutMinutes: prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15,
        broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
      );
    } else {
      await _dismissDmsControlNotification();
    }
    await scheduleDeadMansSwitchSystemAlarm();
  });

  service.on('confirmAlive').listen((event) async {
    await _recordDmsTrace('confirm_alive_received');
    await silenceDeadMansSwitchAlert();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await _showDmsControlNotification(
      timeoutMinutes: prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15,
      broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
    );
    await scheduleDeadMansSwitchSystemAlarm();
  });

  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
  final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);

  if (enabled) {
    await _showDmsControlNotification(
      timeoutMinutes: prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15,
      broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
    );
  }

  if (enabled && deadlineMs != null) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs >= deadlineMs) {
      await _recordDmsTrace('service_started_deadline_passed');
      final client = http.Client();
      try {
        await _executeDeadlineSos(prefs, client, service);
      } finally {
        client.close();
      }
    }
    await scheduleDeadMansSwitchSystemAlarm();
  }
}

Future<void> _executeDeadlineSos(
  SharedPreferences prefs,
  http.Client client,
  ServiceInstance? service,
) async {
  if (!await _tryAcquireSosLock(prefs)) {
    return;
  }

  try {
    await prefs.reload();
    final enabled = prefs.getBool(DmsPrefsKeys.enabled) ?? false;
    final deadlineMs = prefs.getInt(DmsPrefsKeys.deadlineMs);
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;

    if (!enabled || deadlineMs == null) {
      await _recordDmsTrace('sos_blocked_disabled');
      return;
    }

    if (nowMs < deadlineMs - 1000) {
      final remMs = deadlineMs - nowMs;
      await _recordDmsTrace('sos_blocked_early_rem_${remMs}ms');
      await scheduleDeadMansSwitchSystemAlarm();
      return;
    }

    final timeoutMinutes = prefs.getInt(DmsPrefsKeys.timeoutMinutes) ?? 15;
    final safeMinutes = timeoutMinutes < 1 ? 1 : timeoutMinutes;
    final nextDeadlineMs =
        nowMs + Duration(minutes: safeMinutes).inMilliseconds;

    await prefs.setInt(DmsPrefsKeys.deadlineMs, nextDeadlineMs);
    await _recordDmsTrace('sos_deadline_locked_to_$nextDeadlineMs');

    double? lat = prefs.getDouble(DmsPrefsKeys.lastLat);
    double? lng = prefs.getDouble(DmsPrefsKeys.lastLng);
    final address = prefs.getString(DmsPrefsKeys.lastAddress) ?? '';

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
        } catch (_) {}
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
    if (queue.length > _kMaxPendingMeshItems) {
      queue.removeRange(0, queue.length - _kMaxPendingMeshItems);
    }
    await prefs.setString(DmsPrefsKeys.pendingMeshQueue, jsonEncode(queue));

    final prevCount = prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0;
    final newCount = prevCount + 1;
    await prefs.setInt(DmsPrefsKeys.broadcastCount, newCount);
    await prefs.setString(DmsPrefsKeys.lastBroadcastAt, now.toIso8601String());
    if (queue.isEmpty) {
      await prefs.remove(DmsPrefsKeys.lastError);
    } else {
      await prefs.setString(
        DmsPrefsKeys.lastError,
        'mesh_pending_${queue.length}',
      );
    }

    await _recordDmsTrace('sos_executed_count_$newCount');

    await _triggerDmsSoundVibrationFlash(prefs);

    await _showDmsControlNotification(
      timeoutMinutes: safeMinutes,
      broadcastCount: newCount,
    );

    await _showDmsAlertNotification(
      title: 'نداء استغاثة DMS (#$newCount)',
      body: lat != null && lng != null
          ? 'تم تسجيل النداء وإحداثيات الموقع ($lat, $lng)'
          : 'تم تسجيل النداء في قائمة البث دون إنترنت',
    );

    if (service != null) {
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
  await prefs.reload();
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

  await _recordDmsTrace(
    'enabled_${safeMinutes}m_addr_${addrReused ? "reused" : "new"}',
  );
  await _showDmsControlNotification(
    timeoutMinutes: safeMinutes,
    broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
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
  await silenceDeadMansSwitchAlert();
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
  await _showDmsControlNotification(
    timeoutMinutes: safeMinutes,
    broadcastCount: prefs.getInt(DmsPrefsKeys.broadcastCount) ?? 0,
  );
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
  await silenceDeadMansSwitchAlert();
  await _dismissDmsControlNotification();
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  await prefs.setBool(DmsPrefsKeys.enabled, false);
  await prefs.remove(DmsPrefsKeys.deadlineMs);
  await _recordDmsTrace('disabled_by_user');
  await AndroidAlarmManager.cancel(_kDmsExactAlarmId);

  final service = FlutterBackgroundService();
  if (await service.isRunning()) {
    service.invoke('updateConfig');
    service.invoke('stopService');
  }

  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}

Future<DmsStatusSnapshot> getDeadMansSwitchSnapshot() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  return DmsStatusSnapshot.fromPrefs(prefs);
}
