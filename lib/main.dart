import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'models/user_account.dart';
import 'screens/contacts_screen.dart';

late final MeshNetwork meshNetwork;

final UserAccount ownerAccount = UserAccount(
  userId: 'NS-OWNER-01',
  displayName: 'أحمد',
  pinHash: 'local-owner-direct',
  pinSalt: 'local-salt-ahmed',
  deviceLockId: 'local-device-ahmed',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
);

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

  try {
    await meshNetwork.start(
      userId: ownerAccount.userId,
      userName: ownerAccount.displayName,
    );
  } catch (e) {
    debugPrint('❌ Mesh start error: $e');
  }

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
      home: ElnasehHomeScreen(account: ownerAccount),
    );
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
  final TextEditingController _messageController = TextEditingController();
  final List<String> _activityLogs = [];
  StreamSubscription? _meshSub;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _meshSub = meshNetwork.onMessage.listen((msg) {
      if (!mounted) return;
      setState(() {
        _activityLogs.insert(0, '📩 من ${msg.senderName}: ${msg.payload}');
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

  Future<void> _sendMeshPayload(String text, {bool isEmergency = false}) async {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return;

    setState(() => _isSending = true);
    final payload = isEmergency ? '[SOS] $cleaned' : cleaned;

    try {
      final dynamic net = meshNetwork;
      await net.sendMessage(payload);
      if (!mounted) return;
      _messageController.clear();
      setState(() {
        _activityLogs.insert(
          0,
          isEmergency ? '🚨 نداء طوارئ: $cleaned' : '📤 أرسلت: $cleaned',
        );
        _isSending = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _activityLogs.insert(0, '⚠️ تعذّر الإرسال: $e');
        _isSending = false;
      });
    }
  }

  @override
  void dispose() {
    _meshSub?.cancel();
    _messageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
                              const Text(
                                'صاحب التطبيق • دخول مباشر',
                                style: TextStyle(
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
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'بث محلي ونداء الطوارئ',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _messageController,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'اكتب رسالة أو موقعك للأجهزة القريبة...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: const Color(0xFF121212),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _isSending
                                ? null
                                : () => _sendMeshPayload(_messageController.text),
                            icon: const Icon(Icons.send_rounded, size: 18),
                            label: const Text(
                              'إرسال',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF1E88E5),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: _isSending
                                ? null
                                : () => _sendMeshPayload(
                                      _messageController.text.trim().isEmpty
                                          ? 'نداء طوارئ عاجل من ${widget.account.displayName}'
                                          : _messageController.text,
                                      isEmergency: true,
                                    ),
                            icon: const Icon(Icons.sos_rounded, size: 20),
                            label: const Text(
                              'طوارئ SOS',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFD32F2F),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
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
                      'سجل الشبكة المباشر',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_activityLogs.isEmpty)
                      const Text(
                        'لا يوجد نشاط مسجل بعد على الشبكة المحلية.',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      )
                    else
                      ..._activityLogs.take(8).map(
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
