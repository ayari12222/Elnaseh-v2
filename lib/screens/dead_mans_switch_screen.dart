import 'dart:async';
import 'package:flutter/material.dart';
import 'package:elnaseh_app/services/emergency_inactivity_service.dart';
import 'package:elnaseh_app/services/sos_coordinator_service.dart';

class DeadMansSwitchScreen extends StatefulWidget {
  final Future<bool> Function(String encodedMessage)? onBroadcastSos;
  final double? targetLat;
  final double? targetLng;

  const DeadMansSwitchScreen({
    super.key,
    this.onBroadcastSos,
    this.targetLat,
    this.targetLng,
  });

  @override
  State<DeadMansSwitchScreen> createState() => _DeadMansSwitchScreenState();
}

class _DeadMansSwitchScreenState extends State<DeadMansSwitchScreen> {
  final EmergencyInactivityService _inactivityService =
      EmergencyInactivityService();

  int _selectedMinutes = 15;
  static const int _graceSeconds = 30;

  String _statusText = 'متوقف';
  bool _isPreAlertActive = false;
  int _remainingGraceSeconds = _graceSeconds;
  Timer? _countdownTimer;
  Map<String, dynamic>? _lastSosPayload;
  List> _logs = [];

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  Future<void> _loadLogs() async {
    final logs = await SosCoordinatorService.getSavedSosLogs();
    if (!mounted) return;
    setState(() {
      _logs = logs;
    });
  }

  Duration get _timeoutDuration => Duration(minutes: _selectedMinutes);
  Duration get _graceDuration => const Duration(seconds: _graceSeconds);

  void _armSwitch() {
    _stopCountdown();
    setState(() {
      _isPreAlertActive = false;
      _statusText = 'مفعّل — بانتظار التفاعل كل $_selectedMinutes دقيقة';
    });

    _inactivityService.arm(
      _timeoutDuration,
      gracePeriod: _graceDuration,
      onPreAlert: _handlePreAlert,
      onTriggerSos: _handleTriggerSos,
    );
  }

  void _confirmAlive() {
    _stopCountdown();
    if (!_inactivityService.isArmed) return;

    _inactivityService.confirmAlive(
      _timeoutDuration,
      gracePeriod: _graceDuration,
      onPreAlert: _handlePreAlert,
      onTriggerSos: _handleTriggerSos,
    );

    setState(() {
      _isPreAlertActive = false;
      _statusText = 'تم تأكيد السلامة — أُعيد ضبط المؤقت ($_selectedMinutes د)';
    });
  }

  void _disarmSwitch() {
    _stopCountdown();
    _inactivityService.disarm();
    setState(() {
      _isPreAlertActive = false;
      _statusText = 'متوقف';
    });
  }

  void _handlePreAlert() {
    if (!mounted) return;
    setState(() {
      _isPreAlertActive = true;
      _remainingGraceSeconds = _graceSeconds;
      _statusText = 'تحذير قبل الإطلاق! اضغط "أنا بخير" خلال $_remainingGraceSeconds ث';
    });

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isPreAlertActive) {
        timer.cancel();
        return;
      }
      setState(() {
        if (_remainingGraceSeconds > 1) {
          _remainingGraceSeconds--;
          _statusText =
              'تحذير قبل الإطلاق! اضغط "أنا بخير" خلال $_remainingGraceSeconds ث';
        } else {
          _remainingGraceSeconds = 0;
          timer.cancel();
        }
      });
    });
  }

  Future<void> _handleTriggerSos() async {
    _stopCountdown();
    if (!mounted) return;

    setState(() {
      _isPreAlertActive = false;
      _statusText = 'جاري حفظ وبث نداء الطوارئ...';
    });

    final payload = await SosCoordinatorService.executeInactivitySos(
      targetLat: widget.targetLat,
      targetLng: widget.targetLng,
      broadcastTransport: widget.onBroadcastSos,
    );

    await _loadLogs();

    if (!mounted) return;
    setState(() {
      _lastSosPayload = payload;
      _statusText = 'تم حفظ نداء الطوارئ وإطلاق البث';
    });
  }

  void _stopCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
  }

  @override
  void dispose() {
    _stopCountdown();
    _inactivityService.disarm();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E1116),
      appBar: AppBar(
        backgroundColor: const Color(0xFF161B22),
        title: const Text('مراقبة عدم التفاعل (SOS)'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: const Text(
                'مخصص لحالات عدم الاستجابة أو تعذر استخدام الهاتف بسبب الإغماء أو الإصابات البليغة أو الوفاة؛ يطلق نداء الطوارئ تلقائياً مع الموقع والاتجاه بعد انتهاء المهلة وفترة السماح.',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _isPreAlertActive
                    ? const Color(0xFF4A1515)
                    : const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _isPreAlertActive ? Colors.redAccent : Colors.white12,
                ),
              ),
              child: Text(
                _statusText,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Text(
                  'مهلة عدم التفاعل: ',
                  style: TextStyle(color: Colors.white70),
                ),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  dropdownColor: const Color(0xFF161B22),
                  value: _selectedMinutes,
                  items: const [1, 5, 15, 30, 60]
                      .map(
                        (m) => DropdownMenuItem(
                          value: m,
                          child: Text(
                            '$m دقيقة',
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    setState(() => _selectedMinutes = val);
                    if (_inactivityService.isArmed) {
                      _armSwitch();
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: _confirmAlive,
              child: const Text('أنا بخير (إعادة ضبط المؤقت)'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange.shade800,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _armSwitch,
                    child: const Text('تفعيل المراقبة'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: const BorderSide(color: Colors.redAccent),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _disarmSwitch,
                    child: const Text('إيقاف'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: _handleTriggerSos,
              child: const Text(
                'إطلاق نداء الطوارئ الآن (اختبار فوري)',
                style: TextStyle(color: Colors.redAccent),
              ),
            ),
            if (_lastSosPayload != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF161B22),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'آخر حزمة: lat=${_lastSosPayload!['lat'] ?? '-'}, '
                  'lng=${_lastSosPayload!['lng'] ?? '-'}, '
                  'dir=${_lastSosPayload!['direction'] ?? '-'}, '
                  'dist=${_lastSosPayload!['distance_m'] ?? '-'}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'السجلات المحفوظة محلياً (${_logs.length})',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView.builder(
                itemCount: _logs.length,
                itemBuilder: (context, index) {
                  final item = _logs[index];
                  final sent = item['is_sent'] == true;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'نداء #${item['id']} — ${item['created_at']}',
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    subtitle: Text(
                      sent ? 'حالة البث: تم الإرسال' : 'حالة البث: محفوظ محلياً',
                      style: TextStyle(
                        color: sent ? Colors.greenAccent : Colors.amber,
                        fontSize: 11,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
