import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final _pinFocus = FocusNode();
  final _confirmPinFocus = FocusNode();

  bool _isChecking = true;
  bool _isSubmitting = false;
  bool _obscurePin = true;
  bool _obscureConfirmPin = true;
  String? _generalError;
  UserAccount? _account;

  @override
  void initState() {
    super.initState();
    _initAccountCheck();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _pinController.dispose();
    _confirmPinController.dispose();
    _pinFocus.dispose();
    _confirmPinFocus.dispose();
    super.dispose();
  }

  Future<void> _initAccountCheck() async {
    final existing = await AccountService.instance.loadExistingAccount();
    if (!mounted) return;
    setState(() {
      _account = existing;
      _isChecking = false;
    });
  }

  Future<void> _handleCreateAccount() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isSubmitting = true;
      _generalError = null;
    });

    try {
      final created = await AccountService.instance.createAccountOnce(
        displayName: _nameController.text.trim(),
        pin: _pinController.text.trim(),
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

  void _clearError() {
    if (_generalError != null) {
      setState(() => _generalError = null);
    }
  }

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

    // ✅ إذا كان الحساب موجوداً، نطلب تسجيل الدخول بـ PIN
    if (_account != null) {
      return widget.onAuthenticatedBuilder(_account!);
      // ⚠️ يجب استبدال هذا بـ PinLoginScreen (سننشئها لاحقاً)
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
                  const SizedBox(height: 24),
                  const Icon(
                    Icons.shield_rounded,
                    size: 64,
                    color: Color(0xFF1E88E5),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'إنشاء حساب الناصح',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'حساب واحد لكل هاتف مع رقم سري لحماية حسابك وإظهار اسمك لأصدقائك وعائلتك',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                  const SizedBox(height: 24),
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
                          onChanged: (_) => _clearError(),
                          validator: (v) {
                            final t = (v ?? '').trim();
                            if (t.length < 2) {
                              return 'يرجى إدخال اسم واضح لحسابك';
                            }
                            return null;
                          },
                          decoration: _inputDecoration(
                            label: 'اسم الحساب',
                            hint: 'مثال: أحمد أو أختي',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _pinController,
                          focusNode: _pinFocus,
                          obscureText: _obscurePin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => _clearError(),
                          validator: (v) {
                            final pin = (v ?? '').trim();
                            if (!AccountService.instance.isValidPin(pin)) {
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
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                                color: Colors.white54,
                              ),
                              onPressed: () =>
                                  setState(() => _obscurePin = !_obscurePin),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _confirmPinController,
                          focusNode: _confirmPinFocus,
                          obscureText: _obscureConfirmPin,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(6),
                          ],
                          textInputAction: TextInputAction.done,
                          onChanged: (_) => _clearError(),
                          onFieldSubmitted: (_) => _handleCreateAccount(),
                          validator: (v) {
                            final pin = _pinController.text.trim();
                            final confirm = (v ?? '').trim();
                            if (confirm != pin) {
                              return 'الرقم السري غير متطابق مع التأكيد';
                            }
                            return null;
                          },
                          decoration: _inputDecoration(
                            label: 'تأكيد الرقم السري',
                            hint: '••••',
                            suffix: IconButton(
                              icon: Icon(
                                _obscureConfirmPin
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                                color: Colors.white54,
                              ),
                              onPressed: () => setState(
                                  () => _obscureConfirmPin = !_obscureConfirmPin),
                            ),
                          ),
                        ),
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
                        ElevatedButton(
                          onPressed:
                              _isSubmitting ? null : _handleCreateAccount,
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
                                  'إنشاء الحساب والدخول',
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
