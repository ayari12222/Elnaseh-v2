import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:path_provider/path_provider.dart';
import 'models/user_account.dart';
import 'screens/contacts_screen.dart';
import 'screens/create_account_screen.dart';
import 'services/friend_requests_service.dart';
import 'services/trusted_chat_service.dart';

late final MeshNetwork meshNetwork;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp();
    debugPrint('✅ Firebase initialized successfully');
  } catch (e) {
    debugPrint('❌ Firebase initialization error: $e');
  }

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
    _loadSavedAccount();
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
            if (userId.isNotEmpty) {
              final loaded = UserAccount(
                userId: userId,
                displayName:
                    displayName.isNotEmpty ? displayName : 'مستخدم الناصح',
                pinHash: 'local-account-created',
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
        debugPrint('❌ Mesh start error: $e');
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

    return ElnasehHomeScreen(account: _account!);
  }
}

class ElnasehHomeScreen extends StatefulWidget {
  final UserAccount account;

  const ElnasehHomeScreen({
    super.key,
    required this.account,
  });

  @override
  State<ElnasehHomeScreen> createState() => _ElnasehHomeScreenState();
}

class _ElnasehHomeScreenState extends State<ElnasehHomeScreen> {
  final List<String> _incomingLogs = [];
  StreamSubscription? _meshSub;

  @override
  void initState() {
    super.initState();
    _meshSub = meshNetwork.onMessage.listen((msg) {
      if (!mounted) return;
      setState(() {
        _incomingLogs.insert(0, '📩 من ${msg.senderName}: ${msg.payload}');
      });
    });
  }

  Future<void> _copyUserId() async {
    await Clipboard.setData(ClipboardData(text: widget.account.userId));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        backgroundColor: Color(0xFF1E1E1E),
        content: Text(
          'تم نسخ المعرّف بنجاح',
          style: TextStyle(color: Colors.white),
        ),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  void dispose() {
    _meshSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isOwner = widget.account.userId == 'NS-OWNER-01';

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E1E1E),
          foregroundColor: Colors.white,
          elevation: 0,
          title: Row(
            children: const [
              Icon(Icons.shield_rounded, color: Color(0xFF1E88E5), size: 22),
              SizedBox(width: 8),
              Text(
                'الناصح',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
              ),
            ],
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: const Color(0xFF1E88E5).withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E88E5).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.verified_user_rounded,
                            color: Color(0xFF1E88E5),
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isOwner
                                    ? 'صاحب التطبيق • دخول مباشر'
                                    : 'حسابك الشخصي في الناصح',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.account.displayName,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 19,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121212),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: SelectableText(
                              widget.account.userId,
                              style: const TextStyle(
                                color: Color(0xFF1E88E5),
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: _copyUserId,
                            tooltip: 'نسخ المعرّف',
                            icon: const Icon(
                              Icons.copy_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Material(
                color: const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            ContactsScreen(currentAccount: widget.account),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E88E5),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.people_alt_rounded,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(width: 14),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'الأصدقاء الموثوقون',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              SizedBox(height: 3),
                              Text(
                                'إدارة المعرّفات الموثوقة ومتابعة الرادار المحلي',
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.arrow_forward_ios_rounded,
                          color: Colors.white54,
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'الرسائل الواردة عبر الشبكة المحلية',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_incomingLogs.isEmpty)
                      const Text(
                        'الشبكة تعمل وتستمع لأي رسائل أو نداءات قريبة.',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      )
                    else
                      ..._incomingLogs.take(8).map(
                            (item) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Text(
                                item,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
