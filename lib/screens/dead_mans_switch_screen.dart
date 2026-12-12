import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:torch_light/torch_light.dart';

class DeadMansSwitchScreen extends StatefulWidget {
  final Future<void> Function(String message, Position? position)? onBroadcastSos;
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
  // نص استغاثة ثابت لا يمكن للمستخدم تعديله
  static const String _fixedSosHeader =
      '[SOS - عدم التفاعل]\nالحالة: نداء استغاثة تلقائي غير قابل للتعديل';

  // مدة عدم التفاعل بالثواني (الافتراضي: 5 دقائق = 300 ثانية)
  int _timeoutSeconds = 300;
  int _remainingSeconds = 300;

  // مدة مرحلة الإنذار المسبق بالثواني قبل الإطلاق التلقائي
  static const int _preAlertSeconds = 15;

  bool _isEnabled = false;
  bool _isInPreAlert = false;
  bool _isAlertSoundAndFlashActive = false;
  bool _enableSound = true;
  bool _enableVibration = true;
  bool _enableFlash = true;
  bool _isFetchingLocation = false;

  Position? _lastKnownPosition;
  String? _lastKnownPlaceName;
  String _locationStatus = 'لم يتم التقاط إحداثيات بعد';
  final List<String> _logs = [];

  final MapController _mapController = MapController();
  static const LatLng _fallbackCenter = LatLng(35.6759, 10.5800);

  Timer? _countdownTimer;
  Timer? _sensoryPulseTimer;
  bool _torchOn = false;
  final AudioPlayer _audioPlayer = AudioPlayer();

  @override
  void initState() {
    super.initState();
    _remainingSeconds = _timeoutSeconds;
    if (widget.targetLat != null && widget.targetLng != null) {
      _locationStatus =
          'مرجع أولي: ${widget.targetLat!.toStringAsFixed(6)}, ${widget.targetLng!.toStringAsFixed(6)} (جاري تحديث GPS)';
    }
    _refreshLocation(silent: true);
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _sensoryPulseTimer?.cancel();
    _stopSensoryAlerts();
    _audioPlayer.dispose();
    _mapController.dispose();
    super.dispose();
  }

  void _addLog(String entry) {
    final now = DateTime.now();
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '[$timeStr] $entry');
      if (_logs.length > 30) {
        _logs.removeLast();
      }
    });
  }

  void _moveMapTo(double lat, double lng) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _mapController.move(LatLng(lat, lng), 15.5);
      } catch (_) {}
    });
  }

  Future<String?> _resolvePlaceName(double lat, double lng) async {
    try {
      final placemarks = await placemarkFromCoordinates(lat, lng)
          .timeout(const Duration(seconds: 6));
      if (placemarks.isEmpty) return null;

      final p = placemarks.first;
      final parts = <String>[];

      void addUnique(String? val) {
        final cleaned = val?.trim();
        if (cleaned != null &&
            cleaned.isNotEmpty &&
            !parts.contains(cleaned)) {
          parts.add(cleaned);
        }
      }

      addUnique(p.street);
      addUnique(p.subLocality);
      addUnique(p.locality);
      addUnique(p.administrativeArea);
      addUnique(p.country);

      if (parts.isEmpty) return null;
      return parts.take(3).join('، ');
    } catch (_) {
      return null;
    }
  }

  Future<void> _refreshLocation({bool silent = false}) async {
    if (_isFetchingLocation) return;
    setState(() {
      _isFetchingLocation = true;
      if (!silent) _locationStatus = 'جاري تحديد الموقع الحقيقي...';
    });

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (!mounted) return;
        setState(() {
          _locationStatus = 'خدمة الموقع (GPS) متوقفة';
          _isFetchingLocation = false;
        });
        if (!silent) _addLog('خدمة GPS متوقفة على الجهاز.');
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!mounted) return;
        setState(() {
          _locationStatus = 'صلاحية الموقع غير مفعلة';
          _isFetchingLocation = false;
        });
        if (!silent) _addLog('لم يتم منح صلاحية الوصول للموقع.');
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      );

      final placeName = await _resolvePlaceName(pos.latitude, pos.longitude);

      if (!mounted) return;
      setState(() {
        _lastKnownPosition = pos;
        if (placeName != null && placeName.isNotEmpty) {
          _lastKnownPlaceName = placeName;
        }
        final areaText =
            (_lastKnownPlaceName != null && _lastKnownPlaceName!.isNotEmpty)
                ? '$_lastKnownPlaceName — '
                : '';
        _locationStatus =
            '$areaText${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)} (±${pos.accuracy.toStringAsFixed(0)}m)';
        _isFetchingLocation = false;
      });
      _moveMapTo(pos.latitude, pos.longitude);
      if (!silent) {
        _addLog('تم تحديث الإحداثيات الحقيقية والانتقال بالخريطة.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isFetchingLocation = false;
        if (_lastKnownPosition == null) {
          _locationStatus = widget.targetLat != null && widget.targetLng != null
              ? 'مرجع أولي: ${widget.targetLat!.toStringAsFixed(6)}, ${widget.targetLng!.toStringAsFixed(6)}'
              : 'تعذر التقاط إحداثيات فورية';
        }
      });
      if (!silent) {
        _addLog('تعذر التقاط موقع فوري؛ سيتم الاعتماد على آخر قراءة متاحة إن وجدت.');
      }
    }
  }

  void _toggleService(bool enable) {
    if (!enable) {
      // إغلاق كامل للخدمة بدون أي إزعاج
      _countdownTimer?.cancel();
      _sensoryPulseTimer?.cancel();
      _stopSensoryAlerts();
      setState(() {
        _isEnabled = false;
        _isInPreAlert = false;
        _isAlertSoundAndFlashActive = false;
        _remainingSeconds = _timeoutSeconds;
      });
      _addLog('تم إغلاق خدمة مراقبة عدم التفاعل بالكامل.');
      return;
    }

    _refreshLocation(silent: true);
    setState(() {
      _isEnabled = true;
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _remainingSeconds = _timeoutSeconds;
    });
    _addLog('تم تشغيل مراقبة عدم التفاعل (${_formatDuration(_timeoutSeconds)}).');
    _startCountdown();
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isEnabled) {
        timer.cancel();
        return;
      }

      if (_remainingSeconds > 1) {
        final nextSec = _remainingSeconds - 1;
        setState(() {
          _remainingSeconds = nextSec;
          if (nextSec <= _preAlertSeconds && !_isInPreAlert) {
            _isInPreAlert = true;
            _addLog('بدء فترة الإنذار المسبق قبل البث التلقائي.');
            _startSensoryAlerts();
          }
        });
      } else {
        timer.cancel();
        setState(() {
          _remainingSeconds = 0;
        });
        _triggerAutomaticBroadcast();
      }
    });
  }

  void _imOkayReset() {
    if (!_isEnabled) return;
    _sensoryPulseTimer?.cancel();
    _stopSensoryAlerts();
    _refreshLocation(silent: true);
    setState(() {
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _remainingSeconds = _timeoutSeconds;
    });
    _addLog('تم تأكيد "أنا بخير" وإعادة ضبط المؤقت.');
    _startCountdown();
  }

  void _cancelPreAlert() {
    _sensoryPulseTimer?.cancel();
    _stopSensoryAlerts();
    setState(() {
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _remainingSeconds = _timeoutSeconds;
    });
    _addLog('تم إلغاء البث خلال فترة الإنذار وإعادة ضبط العداد.');
    if (_isEnabled) {
      _startCountdown();
    }
  }

  void _setTimeoutMinutes(int minutes) {
    final seconds = minutes * 60;
    setState(() {
      _timeoutSeconds = seconds;
      _remainingSeconds = seconds;
      _isInPreAlert = false;
    });
    _addLog('تم ضبط مدة عدم التفاعل إلى $minutes دقيقة.');
    if (_isEnabled) {
      _countdownTimer?.cancel();
      _sensoryPulseTimer?.cancel();
      _stopSensoryAlerts();
      _startCountdown();
    }
  }

  void _startSensoryAlerts() {
    if (!_enableSound && !_enableVibration && !_enableFlash) return;
    setState(() {
      _isAlertSoundAndFlashActive = true;
    });

    _sensoryPulseTimer?.cancel();
    _pulseOnce();
    _sensoryPulseTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && _isAlertSoundAndFlashActive) {
        _pulseOnce();
      }
    });
  }

  Future<void> _pulseOnce() async {
    if (_enableVibration) {
      HapticFeedback.heavyImpact();
      await Future.delayed(const Duration(milliseconds: 140));
      HapticFeedback.vibrate();
    }

    if (_enableSound) {
      SystemSound.play(SystemSoundType.alert);
    }

    if (_enableFlash) {
      try {
        if (!_torchOn) {
          await TorchLight.enableTorch();
          _torchOn = true;
        } else {
          await TorchLight.disableTorch();
          _torchOn = false;
        }
      } catch (_) {}
    }
  }

  Future<void> _stopSensoryAlerts() async {
    _sensoryPulseTimer?.cancel();
    if (_torchOn) {
      try {
        await TorchLight.disableTorch();
      } catch (_) {}
      _torchOn = false;
    }
    try {
      await _audioPlayer.stop();
    } catch (_) {}
  }

  String _buildStructuredPayload(Position? pos) {
    final now = DateTime.now();
    final timeFormatted =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final placeText =
        (_lastKnownPlaceName != null && _lastKnownPlaceName!.trim().isNotEmpty)
            ? _lastKnownPlaceName!.trim()
            : 'غير متوفر حالياً (راجع الإحداثيات والخريطة)';

    if (pos == null) {
      if (widget.targetLat != null && widget.targetLng != null) {
        final latStr = widget.targetLat!.toStringAsFixed(6);
        final lngStr = widget.targetLng!.toStringAsFixed(6);
        final mapUrl = 'https://maps.google.com/?q=$latStr,$lngStr';
        return '$_fixedSosHeader\n'
            'الوقت: $timeFormatted\n'
            'الموقع: $placeText\n'
            'الإحداثيات: $latStr, $lngStr (مرجع أولي)\n'
            'الخريطة: $mapUrl\n'
            'الاتجاه/السرعة: غير متوفر\n'
            'مصدر الموقع: إحداثيات مرجعية';
      }

      return '$_fixedSosHeader\n'
          'الوقت: $timeFormatted\n'
          'الموقع: $placeText\n'
          'الإحداثيات: غير متاحة حالياً\n'
          'الخريطة: غير متاحة بدون إحداثيات\n'
          'الاتجاه/السرعة: غير متوفر\n'
          'مصدر الموقع: تعذر التقاط GPS';
    }

    final latStr = pos.latitude.toStringAsFixed(6);
    final lngStr = pos.longitude.toStringAsFixed(6);
    final accStr = '±${pos.accuracy.toStringAsFixed(0)}m';
    final mapUrl = 'https://maps.google.com/?q=$latStr,$lngStr';
    final headingStr =
        pos.heading >= 0 ? '${pos.heading.toStringAsFixed(0)}°' : 'غير محدد';
    final speedMps = pos.speed >= 0 ? pos.speed.toStringAsFixed(1) : '0.0';

    return '$_fixedSosHeader\n'
        'الوقت: $timeFormatted\n'
        'الموقع: $placeText\n'
        'الإحداثيات: $latStr, $lngStr (دقة $accStr)\n'
        'الخريطة: $mapUrl\n'
        'الاتجاه/السرعة: اتجاه $headingStr | سرعة $speedMps م/ث\n'
        'مصدر الموقع: قراءة GPS موثقة';
  }

  Future<void> _triggerAutomaticBroadcast() async {
    await _refreshLocation(silent: true);
    final pos = _lastKnownPosition;
    final finalPayload = _buildStructuredPayload(pos);

    _addLog('تم انتهاء المهلة؛ جاري بث نداء الاستغاثة المنظم.');
    if (_enableSound || _enableVibration || _enableFlash) {
      _startSensoryAlerts();
    }

    if (widget.onBroadcastSos != null) {
      try {
        await widget.onBroadcastSos!(finalPayload, pos);
        _addLog('تم إرسال نداء الاستغاثة عبر قناة البث.');
      } catch (_) {
        _addLog('حدث خطأ أثناء استدعاء دالة البث.');
      }
    } else {
      _addLog('النداء المهيكَل جاهز:\n$finalPayload');
    }

    if (mounted && _isEnabled) {
      setState(() {
        _isInPreAlert = false;
        _remainingSeconds = _timeoutSeconds;
      });
      _startCountdown();
    }
  }

  String _formatDuration(int totalSeconds) {
    final mins = totalSeconds ~/ 60;
    final secs = totalSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  Widget _buildLiveMapCard() {
    final pos = _lastKnownPosition;
    final hasPos = pos != null;
    final hasFallbackTarget = !hasPos && widget.targetLat != null && widget.targetLng != null;

    final LatLng center = hasPos
        ? LatLng(pos.latitude, pos.longitude)
        : (hasFallbackTarget
            ? LatLng(widget.targetLat!, widget.targetLng!)
            : _fallbackCenter);

    final LatLng? markerPoint = hasPos
        ? LatLng(pos.latitude, pos.longitude)
        : (hasFallbackTarget
            ? LatLng(widget.targetLat!, widget.targetLng!)
            : null);

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'الخريطة المباشرة للموقع',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
                TextButton.icon(
                  onPressed: _isFetchingLocation ? null : () => _refreshLocation(),
                  icon: const Icon(Icons.my_location, size: 18),
                  label: const Text('تحديث'),
                ),
              ],
            ),
          ),
          ClipRRect(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(14)),
            child: SizedBox(
              height: 220,
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: center,
                  initialZoom: markerPoint != null ? 15.5 : 12.0,
                ),
                children: [
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.example.elnaseh_app',
                  ),
                  if (markerPoint != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: markerPoint,
                          width: 44,
                          height: 44,
                          child: const Icon(
                            Icons.location_on,
                            color: Colors.redAccent,
                            size: 40,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusColor = !_isEnabled
        ? Colors.grey
        : (_isInPreAlert ? Colors.redAccent : Colors.tealAccent);

    return Scaffold(
      backgroundColor: const Color(0xFF0D1117),
      appBar: AppBar(
        backgroundColor: const Color(0xFF161B22),
        foregroundColor: Colors.white,
        title: const Text('مراقبة عدم التفاعل'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (_isAlertSoundAndFlashActive)
            IconButton(
              tooltip: 'إيقاف التنبيهات الصوتية والفلاش',
              icon: const Icon(Icons.volume_off, color: Colors.amber),
              onPressed: () {
                _stopSensoryAlerts();
                setState(() => _isAlertSoundAndFlashActive = false);
                _addLog('تم كتم الصوت والفلاش والاهتزاز يدوياً.');
              },
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // التحكم الرئيسي والإغلاق الكامل
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: statusColor.withValues(alpha: 0.45)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _isEnabled ? 'الخدمة مفعّلة' : 'الخدمة متوقفة بالكامل',
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _isEnabled
                                ? 'يتم رصد عدم التفاعل تلقائياً'
                                : 'لن يتم إطلاق أي تنبيه أو بث تلقائي',
                            style: const TextStyle(color: Colors.white70, fontSize: 13),
                          ),
                        ],
                      ),
                      Switch(
                        value: _isEnabled,
                        activeTrackColor: Colors.tealAccent.withValues(alpha: 0.45),
                        thumbColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? Colors.tealAccent
                              : Colors.grey,
                        ),
                        onChanged: _toggleService,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: Text(
                      _formatDuration(_remainingSeconds),
                      style: TextStyle(
                        color: _isInPreAlert ? Colors.redAccent : Colors.white,
                        fontSize: 44,
                        fontWeight: FontWeight.bold,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_isEnabled) ...[
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: _imOkayReset,
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text(
                        'أنا بخير — إعادة ضبط المؤقت',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (_isInPreAlert) ...[
                      const SizedBox(height: 10),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                        onPressed: _cancelPreAlert,
                        icon: const Icon(Icons.cancel_outlined),
                        label: const Text(
                          'إلغاء البث الآن',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),

            const SizedBox(height: 14),

            // الخريطة المباشرة على الشاشة
            _buildLiveMapCard(),

            const SizedBox(height: 14),

            // اختيار مدة عدم التفاعل
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'مدة عدم التفاعل قبل الإنذار',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [1, 5, 15, 30, 60].map((mins) {
                      final selected = _timeoutSeconds == mins * 60;
                      return ChoiceChip(
                        label: Text('$mins د'),
                        selected: selected,
                        onSelected: (_) => _setTimeoutMinutes(mins),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // الموقع والإحداثيات والرسالة الثابتة المهيكلة
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'اسم الموقع والإحداثيات (GPS)',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _locationStatus,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const Divider(color: Colors.white12, height: 20),
                  const Text(
                    'قالب نداء الاستغاثة (ثابت وغير قابل للتعديل)',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    _buildStructuredPayload(_lastKnownPosition),
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 12.5,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // التنبيهات الحسية: صوت، اهتزاز، فلاش
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'تنبيهات الجهاز أثناء الإنذار والطوارئ',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('صوت تنبيه', style: TextStyle(color: Colors.white)),
                    value: _enableSound,
                    onChanged: (v) => setState(() => _enableSound = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('اهتزاز', style: TextStyle(color: Colors.white)),
                    value: _enableVibration,
                    onChanged: (v) => setState(() => _enableVibration = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('فلاش الكاميرا (Torch)', style: TextStyle(color: Colors.white)),
                    value: _enableFlash,
                    onChanged: (v) => setState(() => _enableFlash = v),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // سجل مختصر
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF161B22),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'سجل الحالة',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  if (_logs.isEmpty)
                    const Text('لا توجد أحداث مسجلة بعد.', style: TextStyle(color: Colors.white54))
                  else
                    ..._logs.map(
                      (l) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          l,
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
