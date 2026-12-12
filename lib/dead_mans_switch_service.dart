import 'dart:async';
import 'dart:ui';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kDmsEnabledKey = 'dms_is_enabled';
const String kDmsTimeoutSecKey = 'dms_timeout_seconds';
const String kDmsDeadlineMsKey = 'dms_cycle_deadline_ms';
const String kDmsBroadcastSentKey = 'dms_cycle_broadcast_sent';
const String kDmsBroadcastCountKey = 'dms_broadcast_count';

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

@pragma('vm:entry-point')
void onDeadMansSwitchBackgroundStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();

  Timer? bgTimer;
  bgTimer = Timer.periodic(const Duration(seconds: 15), (timer) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final enabled = prefs.getBool(kDmsEnabledKey) ?? false;
      final deadlineMs = prefs.getInt(kDmsDeadlineMsKey);
      final alreadySent = prefs.getBool(kDmsBroadcastSentKey) ?? false;

      if (!enabled || deadlineMs == null) {
        return;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs >= deadlineMs && !alreadySent) {
        final currentCount = prefs.getInt(kDmsBroadcastCountKey) ?? 0;
        await prefs.setBool(kDmsBroadcastSentKey, true);
        await prefs.setInt(kDmsBroadcastCountKey, currentCount + 1);

        if (service is AndroidServiceInstance) {
          await service.setForegroundNotificationInfo(
            title: 'الناصح - تنبيه عدم التفاعل',
            content: 'تم بلوغ الموعد المحدد وتسجيل حالة الاستغاثة',
          );
        }

        service.invoke('deadlineReached', {
          'triggeredAtMs': nowMs,
          'broadcastCount': currentCount + 1,
        });
      }
    } catch (_) {}
  });

  service.on('stopService').listen((event) async {
    bgTimer?.cancel();
    await service.stopSelf();
  });
}
