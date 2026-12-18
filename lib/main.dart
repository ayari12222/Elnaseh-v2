import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dead_mans_switch_service.dart';
import 'models/user_account.dart' as model_acc;
import 'screens/account_gate_screen.dart';
import 'screens/home_screen_v9.dart';
import 'screens/widgets/hazard_shield_screen.dart';
import 'services/account_service.dart' hide UserAccount;
import 'services/friend_requests_service.dart';
import 'services/friends_chat_service.dart';
import 'services/trusted_chat_service.dart';

late final MeshNetwork meshNetwork;
bool _meshActiveForShield = false;

void _bindHazardMeshSender() {
  ShieldOfflineDispatcher.instance.offlineMeshSender =
      (ShieldDispatchRecord record) async {
    if (!_meshActiveForShield) return false;
    try {
      final payload = jsonEncode({
        'type': 'ELNASEH_HAZARD_SOS',
        'id': record.id,
        'classification': record.classificationName,
        'titleAr': record.titleAr,
        'intensity': record.intensity,
        'confidence': record.confidence,
        'recipients': record.recipients,
        'createdAt': record.createdAt.toIso8601String(),
        if (record.location != null) 'location': record.location!.toJson(),
      });

      final dynamic mesh = meshNetwork;
      await mesh.sendMessage(payload);
      return true;
    } catch (e) {
      debugPrint('Hazard Mesh send error: $e');
      return false;
    }
  };
}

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

  _bindHazardMeshSender();

  meshNetwork = MeshNetwork(
    config: const MeshConfig(serviceName: 'elnaseh-sos'),
  );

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
    await FriendsChatService.instance.syncFromAccountService();
    unawaited(_publishPublicProfileToFirebase(account));

    if (!_meshStarted) {
      _meshStarted = true;
      try {
        await meshNetwork.start(
          userId: account.userId,
          userName: account.displayName,
        );
        _meshActiveForShield = true;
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
