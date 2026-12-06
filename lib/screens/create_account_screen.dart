import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../models/user_account.dart';

class CreateAccountScreen extends StatefulWidget {
  final ValueChanged<UserAccount> onAccountCreated;

  const CreateAccountScreen({
    super.key,
    required this.onAccountCreated,
  });

  @override
  State<CreateAccountScreen> createState() => _CreateAccountScreenState();
}

class _CreateAccountScreenState extends State<CreateAccountScreen> {
  final TextEditingController _nameController = TextEditingController();
  bool _saving = false;

  String _generateUserId() {
    final random = Random.secure();
    final digits = List.generate(4, (_) => random.nextInt(10)).join();
    return 'NS-$digits';
  }

  Future<void> _createAccount() async {
    if (_saving) return;
    setState(() => _saving = true);

    final rawName = _nameController.text.trim();
    final displayName = rawName.isNotEmpty ? rawName : 'مستخدم الناصح';
    final userId = _generateUserId();
    final now = DateTime.now();

    final account = UserAccount(
      userId: userId,
      displayName: displayName,
      pinHash: 'local-account-created',
      pinSalt: 'local-salt',
      deviceLockId: 'local-device',
      createdAt: now,
      updatedAt: now,
    );

    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/elnaseh_audience_identity.json');
      await file.writeAsString(
        jsonEncode({
          'userId': account.userId,
          'displayName': account.displayName,
          'createdAt': now.toIso8601String(),
        }),
        flush: true,
      );
    } catch (_) {}

    if (!mounted) return;
    setState(() => _saving = false);
    widget.onAccountCreated(account);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(
                  Icons.person_add_alt_1_rounded,
                  size: 56,
                  color: Color(0xFF1E88E5),
                ),
                const SizedBox(height: 16),
                const Text(
                  'إنشاء حساب في الناصح',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'أدخل اسمك لإنشاء حسابك وحفظ معرّفك وبياناتك على جهازك.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _nameController,
                  style: const TextStyle(color: Colors.white),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _createAccount(),
                  decoration: InputDecoration(
                    hintText: 'الاسم (مثال: أحمد)',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF1E1E1E),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton(
                  onPressed: _saving ? null : _createAccount,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1E88E5),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'إنشاء الحساب والمتابعة',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
