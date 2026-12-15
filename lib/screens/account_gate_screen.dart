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
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _pinController = TextEditingController();
  final _confirmPinController = TextEditingController();
  final _picker = ImagePicker();

  bool _isChecking = true;
  bool _isSubmitting = false;
  bool _obscurePin = true;
  bool _obscureConfirmPin = true;
  String? _generalError;
  UserAccount? _account;

  // الصورة
  Uint8List? _avatarBytes;
  String? _avatarBase64;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final existing = await AccountService.instance.loadExistingAccount();
    if (!mounted) return;
    setState(() {
      _account = existing;
      _isChecking = false;
    });
  }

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
        avatarBase64: _avatarBase64, // تمرير الصورة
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

  @override
  void dispose() {
    _nameController.dispose();
    _pinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isChecking) {
      return const Scaffold(
        backgroundColor: Color(0xFF121212),
        body: Center(child: CircularProgressIndicator(color: Color(0xFF1E88E5))),
      );
    }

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

                  // صورة الحساب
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
                                  ? const Icon(Icons.person_rounded,
                                      color: Colors.white54, size: 48)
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
                              child: const Icon(Icons.camera_alt_rounded,
                                  color: Colors.white, size: 16),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Center(
                    child: Text(
                      'اضغط لإضافة صورة الحساب',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ),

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
                    'هوية محلية تعمل بدون إنترنت. الاسم والصورة يظهران لأصدقائك في الشبكة.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 20),

                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextFormField(
                          controller: _nameController,
                          style: const TextStyle(color: Colors.white),
                          textInputAction: TextInputAction.next,
                          validator: (v) {
                            final t = (v ?? '').trim();
                            if (t.length < 2) return 'يرجى إدخال اسم واضح';
                            return null;
                          },
                          decoration: _dec('اسم الحساب', 'مثال: أحمد أو أختي'),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _pinController,
                          obscureText: _obscurePin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.next,
                          validator: (v) {
                            final p = (v ?? '').trim();
                            if (!AccountService.instance.isValidPin(p)) {
                              return 'الرقم السري يجب أن يتكون من 4 إلى 6 أرقام';
                            }
                            return null;
                          },
                          decoration: _dec(
                            'رقم سري (4 إلى 6 أرقام)',
                            '••••',
                            suffix: IconButton(
                              icon: Icon(
                                _obscurePin ? Icons.visibility_off : Icons.visibility,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(() => _obscurePin = !_obscurePin),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _confirmPinController,
                          obscureText: _obscureConfirmPin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => _createAccount(),
                          validator: (v) {
                            if ((v ?? '').trim() != _pinController.text.trim()) {
                              return 'الرقم السري غير متطابق';
                            }
                            return null;
                          },
                          decoration: _dec(
                            'تأكيد الرقم السري',
                            '••••',
                            suffix: IconButton(
                              icon: Icon(
                                _obscureConfirmPin ? Icons.visibility_off : Icons.visibility,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(() => _obscureConfirmPin = !_obscureConfirmPin),
                            ),
                          ),
                        ),
                        if (_generalError != null) ...[
                          const SizedBox(height: 10),
                          Text(_generalError!,
                              style: const TextStyle(color: Color(0xFFD32F2F), fontSize: 13)),
                        ],
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: _isSubmitting ? null : _createAccount,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF1E88E5),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: _isSubmitting
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white),
                                )
                              : const Text(
                                  'إنشاء الهوية والدخول',
                                  style: TextStyle(
                                      fontSize: 16, fontWeight: FontWeight.bold),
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

  InputDecoration _dec(String label, String hint, {Widget? suffix}) {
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
