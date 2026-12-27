// lib/main.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dead_mans_switch_service.dart';
import 'family_pulse_all.dart';
import 'models/user_account.dart' as model_acc;
import 'screens/account_gate_screen.dart';
import 'screens/home_screen_v9.dart';
import 'services/account_service.dart' hide UserAccount;
import 'services/friend_requests_service.dart';
import 'services/friends_chat_service.dart';
import 'services/trusted_chat_service.dart';

late final MeshNetwork meshNetwork;
bool _meshActiveForShield = false;

Future<void> _publishPublicProfileToFirebase(dynamic account) async {
  try {
    final userId = (account.userId ?? '').toString().trim().toUpperCase();
    final displayName = (account.displayName ?? '').toString().trim();
    if (userId.isEmpty || displayName.isEmpty) return;

    final avatarBase64 = (account.avatarBase64 ?? '').toString().trim();
    await FirebaseFirestore.instance
        .collection('accounts')
        .doc(userId)
        .set(
      {
        'userId': userId,
        'displayName': displayName,
        'avatarBase64': avatarBase64,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  } catch (e) {
    debugPrint('Firebase publish profile error: $e');
  }
}

void _bindFriendsChatToFirebase({
  String collectionName = 'accounts',
}) {
  final firestore = FirebaseFirestore.instance;

  FriendsChatService.instance.configureRemoteDirectory(
    lookup: (String query, {bool strict = false}) async {
      final clean = query.trim();
      if (clean.isEmpty) return null;

      final upperId = clean.toUpperCase();
      final docSnap =
          await firestore.collection(collectionName).doc(upperId).get();
      if (docSnap.exists && docSnap.data() != null) {
        final data = Map<String, dynamic>.from(docSnap.data()!);
        data['userId'] =
            (data['userId'] ?? docSnap.id).toString().trim().toUpperCase();
        final entry = RegisteredAccountEntry.fromJson(data);
        if (entry != null) return entry;
      }

      final byIdQuery = await firestore
          .collection(collectionName)
          .where('userId', isEqualTo: upperId)
          .limit(1)
          .get();
      if (byIdQuery.docs.isNotEmpty) {
        final doc = byIdQuery.docs.first;
        final data = Map<String, dynamic>.from(doc.data());
        data['userId'] =
            (data['userId'] ?? doc.id).toString().trim().toUpperCase();
        final entry = RegisteredAccountEntry.fromJson(data);
        if (entry != null) return entry;
      }

      final byNameQuery = await firestore
          .collection(collectionName)
          .where('displayName', isEqualTo: clean)
          .limit(1)
          .get();
      if (byNameQuery.docs.isNotEmpty) {
        final doc = byNameQuery.docs.first;
        final data = Map<String, dynamic>.from(doc.data());
        data['userId'] =
            (data['userId'] ?? doc.id).toString().trim().toUpperCase();
        final entry = RegisteredAccountEntry.fromJson(data);
        if (entry != null) return entry;
      }

      return null;
    },
    sync: () async {
      final snap = await firestore.collection(collectionName).get();
      final result = <RegisteredAccountEntry>[];
      for (final doc in snap.docs) {
        final data = Map<String, dynamic>.from(doc.data());
        data['userId'] =
            (data['userId'] ?? doc.id).toString().trim().toUpperCase();
        final entry = RegisteredAccountEntry.fromJson(data);
        if (entry != null) {
          result.add(entry);
        }
      }
      return result;
    },
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp();
    _bindFriendsChatToFirebase();
    debugPrint('Firebase initialized and bound successfully');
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
  FamilyPulseService.instance.bindMeshNetwork(meshNetwork);
  FamilyPulseService.instance.startHealthMonitor();

  await AccountService.instance.loadExistingAccount();
  await FriendsChatService.instance.syncFromAccountService();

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
  bool _activationStarted = false;
  bool _navigatedToHome = false;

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
      'createdAt':
          (account.createdAt ?? DateTime.now()).toIso8601String(),
      'updatedAt':
          (account.updatedAt ?? DateTime.now()).toIso8601String(),
    };
    return model_acc.UserAccount.fromJson(jsonEncode(map));
  }

  Future<void> _activateAccount(dynamic account) async {
    if (_navigatedToHome) return;
    _navigatedToHome = true;

    await FriendsChatService.instance.syncFromAccountService();
    unawaited(_publishPublicProfileToFirebase(account));
    unawaited(FamilyPulseService.instance.flushPendingOps());

    if (!_meshStarted) {
      try {
        await meshNetwork.start(
          userId: account.userId,
          userName: account.displayName,
        );
        _meshStarted = true;
        _meshActiveForShield = true;
        debugPrint('[Mesh] started successfully');
      } catch (e) {
        debugPrint('Mesh start error: $e');
      }
    }

    final legacyAccount = _toModelAccount(account);
    FriendRequestsService.instance.attachToMesh(legacyAccount);
    TrustedChatService.instance.attachToMesh(legacyAccount);

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const _HomeWithFamilyPulse()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_navigatedToHome) {
      return const Scaffold(
        backgroundColor: Color(0xFF121212),
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF1E88E5)),
        ),
      );
    }

    return AccountGateScreen(
      onAuthenticatedBuilder: (account) {
        if (!_activationStarted) {
          _activationStarted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(_activateAccount(account));
            }
          });
        }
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

class _HomeWithFamilyPulse extends StatefulWidget {
  const _HomeWithFamilyPulse();

  @override
  State<_HomeWithFamilyPulse> createState() => _HomeWithFamilyPulseState();
}

class _HomeWithFamilyPulseState extends State<_HomeWithFamilyPulse>
    with SingleTickerProviderStateMixin {
  static const _cyan = Color(0xFF22D3EE);
  static const _card = Color(0xFF1E1E1E);

  late final AnimationController _waveCtrl;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          const HomeScreenV9(),
          Positioned(
            left: 16,
            bottom: bottomInset + 325,
            child: AnimatedBuilder(
              animation: _waveCtrl,
              builder: (context, child) {
                final t = _waveCtrl.value;
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    IgnorePointer(
                      child: Container(
                        width: 56 + (t * 24),
                        height: 44 + (t * 14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(
                            color: _cyan.withValues(alpha: (1 - t) * 0.45),
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                    child!,
                  ],
                );
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0E1B2E), _card],
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                  ),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: _cyan.withValues(alpha: 0.8),
                    width: 1.4,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: _cyan.withValues(alpha: 0.28),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.65),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(28),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const FamilyPulseScreen(),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: _cyan.withValues(alpha: 0.18),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.hub,
                              color: _cyan,
                              size: 17,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'نبض العائلة',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
