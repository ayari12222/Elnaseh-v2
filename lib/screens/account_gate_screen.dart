import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../models/user_account.dart';
import '../services/account_service.dart';

class AccountGateScreen extends StatefulWidget {
  final Widget Function(UserAccount account) onAuthenticatedBuilder;

  const AccountGateScreen({
    super.key,
    required this.onAuthenticatedBuilder,
  });

  @override
  State<AccountGateScreen> createState() => _AccountGateScreenState();
}

class _AccountGateScreenState extends State<AccountGateScreen> {
  // ===== Controllers =====
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _pinController = TextEditingController();
  final _confirmPinController = TextEditingController();
  final _picker = ImagePicker();

  // ===== State =====
  bool _isChecking = true;
  bool _isSubmitting = false;
  bool _obscurePin = true;
  bool _obscureConfirmPin = true;
  String? _generalError;
  UserAccount? _account;

  // ===== Avatar =====
  Uint8List? _avatarBytes;
  String? _avatarBase64;

  // ===== Lifecycle =====
  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _pinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final existing = await AccountService.instance.loadExistingAccount();
    if (!mounted) return;
    setState(() {
      _account = existing;
      _isChecking = false;
    });
  }

  // ===== Avatar Picker =====
  Future<void> _pickAvatar() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 60,
        maxWidth: 256,
        maxHeight: 256,
      );
      if (picked == null) return;

      final bytes = await picked.readAsBytes();
      setState(() {
        _avatarBytes = bytes;
        _avatarBase64 = base64Encode(bytes);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _generalError = 'تعذّر اختيار الصورة');
    }
  }

  // ===== Create Account =====
  Future<void> _createAccount() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isSubmitting = true;
      _generalError = null;
    });

    try {
      final created = await AccountService.instance.createAccountOnce(
        displayName: _nameController.text.trim(),
        pin: _pinController.text.trim(),
        avatarBase64: _avatarBase64,
      );

      if (!mounted) return;
      setState(() {
        _account = created;
        _isSubmitting = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _generalError = 'تعذّر إنشاء الحساب، حاول مرة أخرى';
      });
    }
  }

  // ===== Build =====
  @override
  Widget build(BuildContext context) {
    if (_isChecking) {
      return const Scaffold(
        backgroundColor: Color(0xFF121212),
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF1E88E5)),
        ),
      );
    }

    // في تطبيق Mesh: إذا وُجدت هوية محلية، ندخل مباشرة (لا يوجد سيرفر)
    if (_account != null) {
      return widget.onAuthenticatedBuilder(_account!);
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Form(
              key: _formKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 16),

                  // ===== Avatar =====
                  _buildAvatarPicker(),

                  const SizedBox(height: 24),
                  const Text(
                    'إنشاء هوية الناصح',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'هوية محلية تعمل بدون إنترنت.\nالاسم والصورة يظهران لأصدقائك في الشبكة.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.5),
                  ),
                  const SizedBox(height: 24),

                  // ===== Form Card =====
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Name
                        TextFormField(
                          controller: _nameController,
                          style: const TextStyle(color: Colors.white),
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => _clearError(),
                          validator: (v) {
                            final t = (v ?? '').trim();
                            if (t.length < 2) return 'يرجى إدخال اسم واضح';
                            return null;
                          },
                          decoration: _inputDecoration(
                            label: 'اسم الحساب',
                            hint: 'مثال: أحمد أو أختي',
                          ),
                        ),
                        const SizedBox(height: 12),

                        // PIN
                        TextFormField(
                          controller: _pinController,
                          obscureText: _obscurePin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => _clearError(),
                          validator: (v) {
                            final p = (v ?? '').trim();
                            if (!AccountService.instance.isValidPin(p)) {
                              return 'الرقم السري يجب أن يتكون من 4 إلى 6 أرقام';
                            }
                            return null;
                          },
                          decoration: _inputDecoration(
                            label: 'رقم سري (4 إلى 6 أرقام)',
                            hint: '••••',
                            suffix: IconButton(
                              icon: Icon(
                                _obscurePin
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                color: Colors.white54,
                              ),
                              onPressed: () =>
                                  setState(() => _obscurePin = !_obscurePin),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Confirm PIN
                        TextFormField(
                          controller: _confirmPinController,
                          obscureText: _obscureConfirmPin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.done,
                          onChanged: (_) => _clearError(),
                          onFieldSubmitted: (_) => _createAccount(),
                          validator: (v) {
                            if ((v ?? '').trim() != _pinController.text.trim()) {
                              return 'الرقم السري غير متطابق';
                            }
                            return null;
                          },
                          decoration: _inputDecoration(
                            label: 'تأكيد الرقم السري',
                            hint: '••••',
                            suffix: IconButton(
                              icon: Icon(
                                _obscureConfirmPin
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(
                                  () => _obscureConfirmPin = !_obscureConfirmPin),
                            ),
                          ),
                        ),

                        // Error
                        if (_generalError != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _generalError!,
                            style: const TextStyle(
                              color: Color(0xFFD32F2F),
                              fontSize: 13,
                            ),
                          ),
                        ],

                        const SizedBox(height: 16),

                        // Submit
                        ElevatedButton(
                          onPressed: _isSubmitting ? null : _createAccount,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1E88E5),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: _isSubmitting
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  'إنشاء الهوية والدخول',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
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
        ),
      ),
    );
  }

  // ===== Avatar Widget =====
  Widget _buildAvatarPicker() {
    return Column(
      children: [
        Center(
          child: GestureDetector(
            onTap: _pickAvatar,
            child: Stack(
              children: [
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      colors: [Color(0xFF1E88E5), Color(0xFF00E5FF)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF1E88E5).withValues(alpha: 0.4),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: CircleAvatar(
                    radius: 48,
                    backgroundColor: const Color(0xFF121212),
                    backgroundImage: _avatarBytes != null
                        ? MemoryImage(_avatarBytes!)
                        : null,
                    child: _avatarBytes == null
                        ? const Icon(
                            Icons.person_rounded,
                            color: Colors.white54,
                            size: 48,
                          )
                        : null,
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF1E88E5),
                      border: Border.all(
                        color: const Color(0xFF121212),
                        width: 2,
                      ),
                    ),
                    child: const Icon(
                      Icons.camera_alt_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _avatarBytes == null
              ? 'اضغط لإضافة صورة الحساب'
              : 'اضغط لتغيير الصورة',
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ],
    );
  }

  // ===== Helpers =====
  void _clearError() {
    if (_generalError != null) {
      setState(() => _generalError = null);
    }
  }

  InputDecoration _inputDecoration({
    required String label,
    String? hint,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: Colors.white70),
      hintStyle: const TextStyle(color: Colors.white38),
      filled: true,
      fillColor: const Color(0xFF121212),
      suffixIcon: suffix,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none,
      ),
    );
  }
}
