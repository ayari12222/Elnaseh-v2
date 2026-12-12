import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:path_provider/path_provider.dart';

// ✨ إضافات لطلب صلاحيات الخلفية
import 'package:flutter_battery_optimization/flutter_battery_optimization.dart';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'models/user_account.dart';
import 'screens/create_account_screen.dart';
import 'screens/home_screen_v9.dart';
import 'services/friend_requests_service.dart';
import 'services/trusted_chat_service.dart';
import 'dead_mans_switch_service.dart';

late final MeshNetwork meshNetwork;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 1) Firebase أولاً (ضروري لأنه قد تُستخدم في الإشعارات أو الـ isolate)
  try {
    await Firebase.initializeApp();
    debugPrint('Firebase initialized successfully');
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }

  // 2) خدمة DMS في الخلفية
  try {
    await initializeDeadMansSwitchService();
    debugPrint('DMS Background Service initialized');
  } catch (e) {
    debugPrint('DMS initialization error: $e');
  }

  // 3) شبكة MESH
  meshNetwork = MeshNetwork(
    config: const MeshConfig(serviceName: 'elnaseh-sos'),
  );

  runApp(const ElnasehApp());
}

class ElnasehApp extends StatelessWidget {
  const ElnasehApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'الناصح',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        primaryColor: const Color(0xFF1E88E5),
        scaffoldBackgroundColor: const Color(0xFF121212),
        fontFamily: 'Cairo',
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF1E88E5),
          secondary: Color(0xFFD32F2F),
          surface: Color(0xFF1E1E1E),
        ),
        useMaterial3: true,
      ),
      home: const ElnasehEntryGate(),
    );
  }
}

class ElnasehEntryGate extends StatefulWidget {
  const ElnasehEntryGate({super.key});

  @override
  State<ElnasehEntryGate> createState() => _ElnasehEntryGateState();
}

class _ElnasehEntryGateState extends State<ElnasehEntryGate> {
  UserAccount? _account;
  bool _loading = true;
  bool _meshStarted = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    // ✨ طلب صلاحيات الخلفية قبل تحميل الحساب
    await _requestBackgroundPermissions();
    await _loadSavedAccount();
  }

  /// ✨ يطلب:
  /// - استثناء تحسين البطارية
  /// - صلاحية المنبهات الدقيقة (أندرويد 12+)
  /// - صلاحية الإشعارات (أندرويد 13+)
  Future<void> _requestBackgroundPermissions() async {
    try {
      // (أ) استثناء تحسين البطارية
      final isIgnoring =
          await FlutterBatteryOptimization.isIgnoringBatteryOptimizations;
      if (!isIgnoring) {
        await FlutterBatteryOptimization.openBatteryOptimizationSettings();
      }

      // (ب) صلاحية المنبهات الدقيقة
      await AndroidAlarmManager.requestExactAlarmsPermission();

      // (ج) صلاحية الإشعارات (أندرويد 13+)
      if (Platform.isAndroid) {
        await Permission.notification.request();
      }
    } catch (e) {
      debugPrint('Background permission error: $e');
    }
  }

  Future<void> _loadSavedAccount() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/elnaseh_audience_identity.json');
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            final userId =
                (decoded['userId'] ?? '').toString().trim().toUpperCase();
            final displayName = (decoded['displayName'] ?? '').toString().trim();
            final pinCode = (decoded['pinCode'] ?? '').toString().trim();
            if (userId.isNotEmpty) {
              final loaded = UserAccount(
                userId: userId,
                displayName:
                    displayName.isNotEmpty ? displayName : 'مستخدم الناصح',
                pinHash: pinCode.isNotEmpty ? pinCode : 'local-account-created',
                pinSalt: 'local-salt',
                deviceLockId: 'local-device',
                createdAt:
                    DateTime.tryParse((decoded['createdAt'] ?? '').toString()) ??
                        DateTime.now(),
                updatedAt: DateTime.now(),
              );
              await _activateAccount(loaded);
              return;
            }
          }
        }
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _account = null;
      _loading = false;
    });
  }

  Future<void> _activateAccount(UserAccount account) async {
    if (!_meshStarted) {
      _meshStarted = true;
      try {
        await meshNetwork.start(
          userId: account.userId,
          userName: account.displayName,
        );
      } catch (e) {
        debugPrint('Mesh start error: $e');
      }
    }

    FriendRequestsService.instance.attachToMesh(account);
    TrustedChatService.instance.attachToMesh(account);

    if (!mounted) return;
    setState(() {
      _account = account;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: Color(0xFF121212),
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF1E88E5)),
        ),
      );
    }

    if (_account == null) {
      return CreateAccountScreen(
        onAccountCreated: _activateAccount,
      );
    }

    return const HomeScreenV9();
  }
}
