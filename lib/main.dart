// lib/main.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:path_provider/path_provider.dart';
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

// ═══════════════════════════════════════════════════════════════
// الحالة العامة
// ═══════════════════════════════════════════════════════════════

MeshNetwork? meshNetwork;
bool _meshActiveForShield = false;
bool _firebaseReady = false;
bool _dmsReady = false;
bool _accountReady = true;
bool _syncReady = true;
bool _publishingProfile = false;
String? _permissionWarning;

int _fatalUiErrorCount = 0;
DateTime? _lastFatalUiErrorAt;

final ValueNotifier<String?> _serviceWarningNotifier =
    ValueNotifier<String?>(null);
final Map<String, DateTime> _lastLogByKey = <String, DateTime>{};

/// [تحسين] نوع مخصص للملف الشخصي المعلق بدل dynamic
class _PendingProfile {
  final String userId;
  final String displayName;
  final String avatarBase64;

  const _PendingProfile({
    required this.userId,
    required this.displayName,
    required this.avatarBase64,
  });

  static _PendingProfile? fromAccount(dynamic account) {
    if (account == null) return null;
    final userId = (account.userId ?? '').toString().trim().toUpperCase();
    final displayName = (account.displayName ?? '').toString().trim();
    final avatarBase64 = (account.avatarBase64 ?? '').toString().trim();
    if (userId.isEmpty || displayName.isEmpty) return null;
    return _PendingProfile(
      userId: userId,
      displayName: displayName,
      avatarBase64: avatarBase64,
    );
  }
}

_PendingProfile? _pendingProfile;

// ═══════════════════════════════════════════════════════════════
// تحديث تحذير الخدمات
// ═══════════════════════════════════════════════════════════════

void _refreshServiceWarning() {
  final issues = <String>[];
  if (!_firebaseReady) issues.add('المزامنة السحابية');
  if (!_dmsReady) issues.add('خدمة الخلفية');
  if (!_accountReady) issues.add('بيانات الحساب');
  if (!_syncReady) issues.add('مزامنة الأصدقاء');
  if (!_meshActiveForShield) issues.add('الشبكة المحلية');
  if (_permissionWarning != null && _permissionWarning!.isNotEmpty) {
    issues.add(_permissionWarning!);
  }

  if (issues.isEmpty) {
    _serviceWarningNotifier.value = null;
  } else {
    _serviceWarningNotifier.value =
        'بعض الخدمات محدودة (${issues.join('، ')})؛ العمل المحلي مستمر.';
  }
}

// ═══════════════════════════════════════════════════════════════
// تسجيل الأخطاء مع fallback
// ═══════════════════════════════════════════════════════════════

Future<bool> _writeFallbackLog(String entry) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/elnaseh_crash_log.txt');
    await file.writeAsString(
      '[${DateTime.now().toIso8601String()}] $entry\n',
      mode: FileMode.append,
      flush: true,
    );
    return true;
  } catch (_) {
    return false;
  }
}

int _cleanupCounter = 0;
void _maybeCleanupOldLogKeys(DateTime now) {
  _cleanupCounter++;
  if (_cleanupCounter < 10) return;
  _cleanupCounter = 0;
  _lastLogByKey.removeWhere(
    (_, time) => now.difference(time) > const Duration(seconds: 60),
  );
}

Future<bool> _recordDiagnosticError(
  String source,
  Object error,
  StackTrace? stack, {
  bool fatal = false,
}) async {
  final now = DateTime.now();
  _maybeCleanupOldLogKeys(now);

  final key = '$source:${error.runtimeType}:$error';
  final prev = _lastLogByKey[key];
  if (prev != null && now.difference(prev) < const Duration(seconds: 5)) {
    return true;
  }
  _lastLogByKey[key] = now;

  debugPrint('[$source] $error');
  if (stack != null) {
    debugPrint('[$source:stack] $stack');
  }

  var recorded = false;
  if (_firebaseReady) {
    try {
      final future = FirebaseCrashlytics.instance.recordError(
        error,
        stack,
        reason: source,
        fatal: fatal,
      );
      if (fatal) {
        await future;
      } else {
        unawaited(future);
      }
      recorded = true;
    } catch (_) {}
  }

  if (!recorded) {
    recorded = await _writeFallbackLog(
      '[$source] fatal=$fatal error=$error stack=$stack',
    );
  }
  return recorded;
}

// ═══════════════════════════════════════════════════════════════
// نشر الملف الشخصي (مع منع التداخل)
// ═══════════════════════════════════════════════════════════════

Future<void> _publishProfile(_PendingProfile profile) async {
  if (!_firebaseReady) {
    _pendingProfile = profile;
    return;
  }
  if (_publishingProfile) return;

  _publishingProfile = true;
  try {
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        await FirebaseFirestore.instance
            .collection('accounts')
            .doc(profile.userId)
            .set(
          {
            'userId': profile.userId,
            'displayName': profile.displayName,
            'avatarBase64': profile.avatarBase64,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
        _pendingProfile = null;
        return;
      } catch (e, st) {
        unawaited(_recordDiagnosticError('PublishProfile#$attempt', e, st));
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
        }
      }
    }
    _pendingProfile = profile;
  } finally {
    _publishingProfile = false;
  }
}

Future<void> _publishPublicProfileToFirebase(dynamic account) async {
  final profile = _PendingProfile.fromAccount(account);
  if (profile == null) return;
  await _publishProfile(profile);
}

// ═══════════════════════════════════════════════════════════════
// ربط دليل الدردشة بـ Firebase
// ═══════════════════════════════════════════════════════════════

void _bindFriendsChatToFirebase({
  String collectionName = 'accounts',
}) {
  if (!_firebaseReady) {
    debugPrint('Skipping Firestore chat binding: Firebase not ready');
    return;
  }

  final firestore = FirebaseFirestore.instance;

  FriendsChatService.instance.configureRemoteDirectory(
    lookup: (String query, {bool strict = false}) async {
      try {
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
      } catch (e, st) {
        unawaited(_recordDiagnosticError('DirectoryLookup', e, st));
      }
      return null;
    },
    sync: () async {
      try {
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
      } catch (e, st) {
        unawaited(_recordDiagnosticError('DirectorySync', e, st));
        return const <RegisteredAccountEntry>[];
      }
    },
  );
}

// ═══════════════════════════════════════════════════════════════
// درع الانهيار
// ═══════════════════════════════════════════════════════════════

void _installCrashShield() {
  FlutterError.onError = (FlutterErrorDetails details) {
    final now = DateTime.now();
    if (_lastFatalUiErrorAt == null ||
        now.difference(_lastFatalUiErrorAt!) > const Duration(seconds: 5)) {
      _fatalUiErrorCount = 0;
    }
    _lastFatalUiErrorAt = now;
    _fatalUiErrorCount++;

    unawaited(
      _recordDiagnosticError(
        'FlutterError',
        details.exception,
        details.stack,
        fatal: false,
      ),
    );

    if (_fatalUiErrorCount <= 3) {
      try {
        FlutterError.presentError(details);
      } catch (_) {}
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    unawaited(
      _recordDiagnosticError('PlatformDispatcher', error, stack, fatal: true),
    );
    return true;
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    unawaited(
      _recordDiagnosticError(
        'ErrorWidget',
        details.exception,
        details.stack,
        fatal: false,
      ),
    );

    return KeyedSubtree(
      key: ValueKey('err_${details.exceptionAsString().hashCode}'),
      child: RepaintBoundary(
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Material(
            color: const Color(0xFF121212),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1E1E),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFFD32F2F).withValues(alpha: 0.5),
                    ),
                  ),
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.shield_outlined,
                        color: Color(0xFFD32F2F),
                        size: 38,
                      ),
                      SizedBox(height: 12),
                      Text(
                        'حدث خلل مؤقت في العرض',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'بياناتك المحلية محفوظة. ارجع للخلف أو أعد فتح التطبيق.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  };
}

// ═══════════════════════════════════════════════════════════════
// main
// ═══════════════════════════════════════════════════════════════

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _installCrashShield();

  await runZonedGuarded(
    () async {
      try {
        await Firebase.initializeApp();
        _firebaseReady = true;
        try {
          await FirebaseCrashlytics.instance
              .setCrashlyticsCollectionEnabled(true);
        } catch (_) {}
        _bindFriendsChatToFirebase();
        debugPrint('Firebase and Crashlytics initialized successfully');
      } catch (e, st) {
        _firebaseReady = false;
        await _recordDiagnosticError('FirebaseInit', e, st, fatal: true);
      }

      try {
        await initializeDeadMansSwitchService();
        _dmsReady = true;
        debugPrint('DMS Background Service initialized');
      } catch (e, st) {
        _dmsReady = false;
        await _recordDiagnosticError('DMSInit', e, st);
      }

      try {
        final instance = MeshNetwork(
          config: const MeshConfig(serviceName: 'elnaseh-sos'),
        );
        meshNetwork = instance;
        FamilyPulseService.instance.bindMeshNetwork(instance);
        FamilyPulseService.instance.startHealthMonitor();
      } catch (e, st) {
        meshNetwork = null;
        _meshActiveForShield = false;
        await _recordDiagnosticError('MeshInit', e, st);
      }

      try {
        await AccountService.instance.loadExistingAccount();
        _accountReady = true;
      } catch (e, st) {
        _accountReady = false;
        await _recordDiagnosticError('AccountBootstrap', e, st);
      }

      _syncReady = false;
      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          await FriendsChatService.instance.syncFromAccountService();
          _syncReady = true;
          break;
        } catch (e, st) {
          await _recordDiagnosticError('BootstrapSync#$attempt', e, st);
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        }
      }

      _refreshServiceWarning();
      runApp(const ElnasehApp());
    },
    (error, stack) {
      unawaited(
        _recordDiagnosticError('ZonedGuarded', error, stack, fatal: true),
      );
    },
  );
}

// ═══════════════════════════════════════════════════════════════
// التطبيق
// ═══════════════════════════════════════════════════════════════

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

// ═══════════════════════════════════════════════════════════════
// بوابة الدخول
// ═══════════════════════════════════════════════════════════════

class ElnasehEntryGate extends StatefulWidget {
  const ElnasehEntryGate({super.key});

  @override
  State<ElnasehEntryGate> createState() => _ElnasehEntryGateState();
}

class _ElnasehEntryGateState extends State<ElnasehEntryGate>
    with WidgetsBindingObserver {
  bool _meshStarted = false;
  bool _activationStarted = false;
  bool _navigatedToHome = false;
  dynamic _lastAccount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_requestBackgroundPermissions());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_navigatedToHome &&
        _lastAccount != null &&
        !_activationStarted &&
        mounted) {
      _activationStarted = true;
      unawaited(_activateAccount(_lastAccount));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _requestBackgroundPermissions() async {
    try {
      if (Platform.isAndroid) {
        final notifStatus = await Permission.notification.request();
        final exactAlarmStatus = await Permission.scheduleExactAlarm.status;
        var exactAlarmGranted = exactAlarmStatus.isGranted;
        if (!exactAlarmGranted) {
          final requested = await Permission.scheduleExactAlarm.request();
          exactAlarmGranted = requested.isGranted;
        }
        if (!notifStatus.isGranted || !exactAlarmGranted) {
          _permissionWarning = 'صلاحيات التنبيهات غير مفعلة';
        } else {
          _permissionWarning = null;
        }
        _refreshServiceWarning();
      }
    } catch (e, st) {
      unawaited(_recordDiagnosticError('BackgroundPermission', e, st));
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
      'createdAt': (account.createdAt ?? DateTime.now()).toIso8601String(),
      'updatedAt': (account.updatedAt ?? DateTime.now()).toIso8601String(),
    };
    return model_acc.UserAccount.fromJson(jsonEncode(map));
  }

  void _attachMeshServices(dynamic account) {
    try {
      final legacyAccount = _toModelAccount(account);
      FriendRequestsService.instance.attachToMesh(legacyAccount);
      TrustedChatService.instance.attachToMesh(legacyAccount);
    } catch (e, st) {
      unawaited(_recordDiagnosticError('MeshAttach', e, st));
    }
  }

  Future<bool> _startMeshWithRetry(dynamic account) async {
    final net = meshNetwork;
    if (net == null) {
      _meshActiveForShield = false;
      _refreshServiceWarning();
      return false;
    }
    if (_meshStarted) {
      _meshActiveForShield = true;
      _refreshServiceWarning();
      return true;
    }

    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        await net.start(
          userId: account.userId,
          userName: account.displayName,
        );
        _meshStarted = true;
        _meshActiveForShield = true;
        _refreshServiceWarning();
        debugPrint('[Mesh] started successfully on attempt $attempt');
        return true;
      } catch (e, st) {
        _meshActiveForShield = false;
        unawaited(_recordDiagnosticError('MeshStart#$attempt', e, st));
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
        }
      }
    }
    _refreshServiceWarning();
    return false;
  }

  Future<void> _activateAccount(dynamic account) async {
    if (_navigatedToHome) return;
    _lastAccount = account;
    _navigatedToHome = true;

    _syncReady = false;
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        await FriendsChatService.instance.syncFromAccountService();
        _syncReady = true;
        break;
      } catch (e, st) {
        unawaited(_recordDiagnosticError('SyncAccount#$attempt', e, st));
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }
    }
    _refreshServiceWarning();

    unawaited(_publishPublicProfileToFirebase(account));
    unawaited(FamilyPulseService.instance.flushPendingOps());

    final meshReadyCompleter = Completer<bool>();
    unawaited(
      _startMeshWithRetry(account).then((ready) {
        if (!meshReadyCompleter.isCompleted) {
          meshReadyCompleter.complete(ready);
        }
      }),
    );

    final meshReady = await Future.any<bool>([
      meshReadyCompleter.future,
      Future<bool>.delayed(const Duration(seconds: 4), () => false),
    ]);
    debugPrint('[Mesh] ready within 4s: $meshReady');

    _attachMeshServices(account);

    if (!mounted) return;
    try {
      await Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(
          builder: (_) => const _HomeWithFamilyPulse(),
        ),
        (route) => false,
      );
    } catch (e, st) {
      await _recordDiagnosticError('PushAndRemoveUntil', e, st);
      if (!mounted) return;
      _navigatedToHome = false;
      _activationStarted = false;
      setState(() {});
    }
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
        _lastAccount = account;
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

// ═══════════════════════════════════════════════════════════════
// الشاشة الرئيسية مع نبض العائلة
// ═══════════════════════════════════════════════════════════════

class _HomeWithFamilyPulse extends StatefulWidget {
  const _HomeWithFamilyPulse();

  @override
  State<_HomeWithFamilyPulse> createState() => _HomeWithFamilyPulseState();
}

class _HomeWithFamilyPulseState extends State<_HomeWithFamilyPulse>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _cyan = Color(0xFF22D3EE);
  static const _card = Color(0xFF1E1E1E);

  AnimationController? _waveCtrl;
  Timer? _healthTimer;
  String? _dismissedWarningText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _serviceWarningNotifier.addListener(_onWarningChanged);

    // [تحسين] فصل إنشاء Timer عن AnimationController
    _startHealthTimer();

    try {
      _waveCtrl = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 2200),
      )..repeat();
    } catch (e, st) {
      unawaited(_recordDiagnosticError('WaveCtrlInit', e, st));
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _fatalUiErrorCount = 0;
      }
    });
  }

  /// [تحسين] تصفير _dismissedWarningText عند اختفاء التحذير
  /// أو تغييره لنص جديد
  void _onWarningChanged() {
    if (!mounted) return;
    final warning = _serviceWarningNotifier.value;
    if (warning == null) {
      if (_dismissedWarningText != null) {
        setState(() => _dismissedWarningText = null);
      }
      return;
    }
    if (warning != _dismissedWarningText) {
      setState(() => _dismissedWarningText = null);
    }
  }

  void _startHealthTimer() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      if (_firebaseReady && _pendingProfile != null) {
        unawaited(_publishProfile(_pendingProfile!));
      }
      _refreshServiceWarning();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final ctrl = _waveCtrl;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      if (ctrl != null && ctrl.isAnimating) ctrl.stop();
      _healthTimer?.cancel();
      _healthTimer = null;
    } else if (state == AppLifecycleState.resumed && mounted) {
      if (ctrl != null && !ctrl.isAnimating) ctrl.repeat();
      _startHealthTimer();
      _refreshServiceWarning();
    }
  }

  @override
  void dispose() {
    _serviceWarningNotifier.removeListener(_onWarningChanged);
    _healthTimer?.cancel();
    _healthTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    _waveCtrl?.dispose();
    _waveCtrl = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final topInset = MediaQuery.of(context).padding.top;
    final ctrl = _waveCtrl;
    if (ctrl == null) {
      unawaited(
        _recordDiagnosticError(
          'WaveCtrlNull',
          StateError('AnimationController is null in build'),
          null,
        ),
      );
    }
    final waveAnimation = ctrl ?? kAlwaysDismissedAnimation;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          const HomeScreenV9(),
          Positioned(
            top: topInset + 8,
            left: 12,
            right: 12,
            child: ValueListenableBuilder<String?>(
              valueListenable: _serviceWarningNotifier,
              builder: (context, warningText, _) {
                final show =
                    warningText != null && warningText != _dismissedWarningText;
                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: show
                      ? Material(
                          key: const ValueKey('service_banner'),
                          color: const Color(0xFF1E1E1E),
                          borderRadius: BorderRadius.circular(10),
                          elevation: 6,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.info_outline,
                                  color: Color(0xFF1E88E5),
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    warningText,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.close,
                                    color: Colors.white54,
                                    size: 16,
                                  ),
                                  onPressed: () {
                                    if (!mounted) return;
                                    setState(() =>
                                        _dismissedWarningText = warningText);
                                  },
                                ),
                              ],
                            ),
                          ),
                        )
                      : const SizedBox.shrink(
                          key: ValueKey('service_banner_hidden'),
                        ),
                );
              },
            ),
          ),
          Positioned(
            left: 16,
            bottom: bottomInset + 325,
            child: AnimatedBuilder(
              animation: waveAnimation,
              builder: (context, child) {
                final t = waveAnimation.value;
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
                      if (!mounted) return;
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
