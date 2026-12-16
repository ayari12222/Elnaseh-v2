import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dead_mans_switch_service.dart';
import 'models/user_account.dart' as model_acc;
import 'screens/account_gate_screen.dart';
import 'screens/home_screen_v9.dart';
import 'services/account_service.dart' hide UserAccount;
import 'services/friend_requests_service.dart';
import 'services/trusted_chat_service.dart';

late final MeshNetwork meshNetwork;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp();
    debugPrint('Firebase initialized successfully');
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }

  try {
    await initializeDeadMansSwitchService();
    debugPrint('DMS Background Service initialized');
  } catch (e) {
    debugPrint('DMS initialization error: $e');
  }

  meshNetwork = MeshNetwork(
    config: const MeshConfig(serviceName: 'elnaseh-sos'),
  );

  await AccountService.instance.loadExistingAccount();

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
  bool _meshStarted = false;

  @override
  void initState() {
    super.initState();
    _requestBackgroundPermissions();
  }

  Future<void> _requestBackgroundPermissions() async {
    try {
      if (Platform.isAndroid) {
        await Permission.notification.request();
        final exactAlarmStatus = await Permission.scheduleExactAlarm.status;
        if (!exactAlarmStatus.isGranted) {
          await Permission.scheduleExactAlarm.request();
        }
      }
    } catch (e) {
      debugPrint('Background permission error: $e');
    }
  }

  model_acc.UserAccount _toModelAccount(dynamic account) {
    final map = <String, dynamic>{
      'id': account.userId,
      'userId': account.userId,
      'name': account.displayName,
      'displayName': account.displayName,
      'avatar': account.avatarBase64,
      'avatarBase64': account.avatarBase64,
      'deviceLockId': account.deviceLockId,
      'pinHash': account.pinHash,
      'pinSalt': account.pinSalt,
      'createdAt': account.createdAt.toIso8601String(),
      'updatedAt': account.updatedAt.toIso8601String(),
    };
    return model_acc.UserAccount.fromJson(jsonEncode(map));
  }

  Future<void> _activateAccount(dynamic account) async {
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

    final legacyAccount = _toModelAccount(account);
    FriendRequestsService.instance.attachToMesh(legacyAccount);
    TrustedChatService.instance.attachToMesh(legacyAccount);

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const HomeScreenV9()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AccountGateScreen(
      onAuthenticatedBuilder: (account) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_activateAccount(account));
        });
        return const Scaffold(
          backgroundColor: Color(0xFF121212),
          body: Center(
            child: CircularProgressIndicator(color: Color(0xFF1E88E5)),
          ),
        );
      },
    );
  }
}
