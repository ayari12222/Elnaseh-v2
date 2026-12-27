import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../models/user_account.dart';
import '../services/account_service.dart' as acc_svc;
import 'home_screen_v9.dart';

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
  final TextEditingController _pinController = TextEditingController();
  final FocusNode _pinFocusNode = FocusNode();
  final ImagePicker _picker = ImagePicker();

  Uint8List? _avatarBytes;
  String? _avatarBase64;
  bool _saving = false;
  bool _obscurePin = true;
  String? _errorMessage;

  static const Set<String> _weakPins = {
    '123456',
    '1234567',
    '12345678',
    '123456789',
    '1234567890',
    '000000',
    '111111',
    '222222',
    '333333',
    '444444',
    '555555',
    '666666',
    '777777',
    '888888',
    '999999',
    '654321',
    'abcdef',
    'qwerty',
    'password',
    'admin123',
  };

  String _generateUserId() {
    final random = Random.secure();
    final digits = List.generate(4, (_) => random.nextInt(10)).join();
    return 'NS-$digits';
  }

  String _normalizeName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _hashPin(String pin, String salt) {
    final bytes = utf8.encode('$salt:$pin');
    return sha256.convert(bytes).toString();
  }

  String? _validateStrongPin(String pin) {
    if (pin.length < 6) {
      return 'الرمز السري ضعيف: يجب أن يكون 6 خانات على الأقل';
    }

    final lower = pin.toLowerCase();
    if (_weakPins.contains(lower)) {
      return 'الرمز السري شائع وسهل التخمين، اختر رمزاً أقوى';
    }

    final hasLetter = RegExp(r'[A-Za-z\u0600-\u06FF]').hasMatch(pin);
    final hasDigit = RegExp(r'[0-9]').hasMatch(pin);

    if (!hasLetter || !hasDigit) {
      return 'الرمز السري يجب أن يجمع بين حروف وأرقام معاً (مثال: Ns2026)';
    }

    if (RegExp(r'^(.)\1+$').hasMatch(pin)) {
      return 'الرمز السري ضعيف لأنه مكرر بنفس الخانة';
    }

    return null;
  }

  Future<void> _pickImageFromDevice() async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 65,
        maxWidth: 512,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      setState(() {
        _avatarBytes = bytes;
        _avatarBase64 = base64Encode(bytes);
        if (_errorMessage != null) _errorMessage = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'تعذر تحميل الصورة من الجهاز، حاول مرة أخرى';
      });
    }
  }

  Future<bool> _isNameTaken(String normalizedName) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(normalizedName)
          .get()
          .timeout(const Duration(seconds: 6));
      return doc.exists;
    } catch (_) {
      return false;
    }
  }

  Future<void> _reserveNameInCloud({
    required String normalizedName,
    required String displayName,
    required String userId,
    required String pinHash,
    required String avatarBase64,
  }) async {
    try {
      await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(normalizedName)
          .set({
        'userId': userId,
        'displayName': displayName,
        'normalizedName': normalizedName,
        'pinHash': pinHash,
        'avatarBase64': avatarBase64,
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  Future<void> _submitAccount() async {
    if (_saving) return;

    final rawName = _nameController.text.trim();
    final rawPin = _pinController.text.trim();

    if (rawName.length < 2) {
      setState(() => _errorMessage = 'اكتب اسماً لا يقل عن حرفين');
      return;
    }

    if (_avatarBase64 == null || _avatarBase64!.isEmpty) {
      setState(() => _errorMessage = 'اختر صورة من جهازك أولاً');
      return;
    }

    final pinError = _validateStrongPin(rawPin);
    if (pinError != null) {
      setState(() => _errorMessage = pinError);
      return;
    }

    setState(() {
      _saving = true;
      _errorMessage = null;
    });

    final normalized = _normalizeName(rawName);
    final taken = await _isNameTaken(normalized);

    if (taken) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorMessage = 'هذا الاسم محجوز مسبقاً، اختر اسماً آخر';
      });
      return;
    }

    final userId = _generateUserId();
    final salt = DateTime.now().microsecondsSinceEpoch.toString();
    final pinHash = _hashPin(rawPin, salt);
    final now = DateTime.now();

    final account = UserAccount(
      userId: userId,
      displayName: rawName,
      pinHash: pinHash,
      pinSalt: salt,
      deviceLockId: 'local-device',
      createdAt: now,
      updatedAt: now,
    );

    await _reserveNameInCloud(
      normalizedName: normalized,
      displayName: rawName,
      userId: userId,
      pinHash: pinHash,
      avatarBase64: _avatarBase64!,
    );

    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/elnaseh_audience_identity.json');
      await file.writeAsString(
        jsonEncode({
          'userId': account.userId,
          'displayName': account.displayName,
          'normalizedName': normalized,
          'pinHash': pinHash,
          'pinSalt': salt,
          'secretPin': rawPin,
          'avatarBase64': _avatarBase64!,
          'createdAt': now.toIso8601String(),
        }),
        flush: true,
      );
    } catch (_) {}

    // مزامنة الحساب الموحّد حتى لا تعيد البوابة فتح شاشة إنشاء الحساب
    try {
      await acc_svc.AccountService.instance.createAccountOnce(
        displayName: rawName,
        pin: rawPin,
        avatarBase64: _avatarBase64!,
      );
    } catch (_) {}

    if (!mounted) return;
    setState(() => _saving = false);
    widget.onAccountCreated(account);

    if (!mounted) return;
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const HomeScreenV9()),
      (route) => false,
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _pinController.dispose();
    _pinFocusNode.dispose();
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
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 16),
                const Text(
                  'إنشاء حساب',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 28),
                Center(
                  child: GestureDetector(
                    onTap: _saving ? null : _pickImageFromDevice,
                    child: Container(
                      width: 104,
                      height: 104,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: const Color(0xFF1E1E1E),
                        border: Border.all(
                          color: _avatarBytes != null
                              ? const Color(0xFF1E88E5)
                              : const Color(0xFFFE2C55),
                          width: 2,
                        ),
                        image: _avatarBytes != null
                            ? DecorationImage(
                                image: MemoryImage(_avatarBytes!),
                                fit: BoxFit.cover,
                              )
                            : null,
                      ),
                      child: _avatarBytes == null
                          ? const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.add_a_photo_rounded,
                                  color: Colors.white70,
                                  size: 30,
                                ),
                                SizedBox(height: 4),
                                Text(
                                  'صورة',
                                  style: TextStyle(
                                    color: Colors.white60,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            )
                          : null,
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                TextField(
                  controller: _nameController,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                  textInputAction: TextInputAction.next,
                  onChanged: (_) {
                    if (_errorMessage != null) {
                      setState(() => _errorMessage = null);
                    }
                  },
                  onSubmitted: (_) => _pinFocusNode.requestFocus(),
                  decoration: InputDecoration(
                    hintText: 'الاسم',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF1E1E1E),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 16,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _pinController,
                  focusNode: _pinFocusNode,
                  obscureText: _obscurePin,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                  textInputAction: TextInputAction.done,
                  onChanged: (_) {
                    if (_errorMessage != null) {
                      setState(() => _errorMessage = null);
                    }
                  },
                  onSubmitted: (_) => _submitAccount(),
                  decoration: InputDecoration(
                    hintText: 'الرمز السري (حروف + أرقام، 6 خانات فأكثر)',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF1E1E1E),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 16,
                    ),
                    suffixIcon: IconButton(
                      onPressed: () {
                        setState(() => _obscurePin = !_obscurePin);
                      },
                      icon: Icon(
                        _obscurePin ? Icons.visibility_off : Icons.visibility,
                        color: Colors.white54,
                      ),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD32F2F).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: const Color(0xFFD32F2F).withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      _errorMessage!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                SizedBox(
                  height: 50,
                  child: ElevatedButton(
                    onPressed: _saving ? null : _submitAccount,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFE2C55),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: _saving
                        ? const SizedBox(
                            height: 22,
                            width: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            'دخول',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
