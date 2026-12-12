import 'dart:async';
import 'package:flutter/material.dart';

class EmergencyInactivityService {
  Timer? _inactivityTimer;
  Timer? _graceTimer;
  bool _isArmed = false;

  bool get isArmed => _isArmed;

  /// تفعيل مراقبة عدم التفاعل بمدة محددة
  void arm(
    Duration timeout, {
    required VoidCallback onPreAlert,
    required Future<void> Function() onTriggerSos,
    Duration gracePeriod = const Duration(seconds: 30),
  }) {
    disarm();
    _isArmed = true;
    _startInactivityTimer(
      timeout,
      onPreAlert: onPreAlert,
      onTriggerSos: onTriggerSos,
      gracePeriod: gracePeriod,
    );
  }

  /// إعادة ضبط المؤقت عند تأكيد المستخدم ("أنا بخير")
  void confirmAlive(
    Duration timeout, {
    required VoidCallback onPreAlert,
    required Future<void> Function() onTriggerSos,
    Duration gracePeriod = const Duration(seconds: 30),
  }) {
    if (!_isArmed) return;
    _cancelTimersOnly();
    _startInactivityTimer(
      timeout,
      onPreAlert: onPreAlert,
      onTriggerSos: onTriggerSos,
      gracePeriod: gracePeriod,
    );
  }

  /// إيقاف مراقبة الطوارئ بالكامل
  void disarm() {
    _cancelTimersOnly();
    _isArmed = false;
  }

  void _cancelTimersOnly() {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
    _graceTimer?.cancel();
    _graceTimer = null;
  }

  void _startInactivityTimer(
    Duration timeout, {
    required VoidCallback onPreAlert,
    required Future<void> Function() onTriggerSos,
    required Duration gracePeriod,
  }) {
    _inactivityTimer = Timer(timeout, () {
      if (!_isArmed) return;

      onPreAlert();

      _graceTimer = Timer(gracePeriod, () async {
        if (!_isArmed) return;
        await onTriggerSos();
      });
    });
  }
}
