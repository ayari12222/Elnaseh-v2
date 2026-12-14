import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FontFeature;
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vibration/vibration.dart';
import '../dead_mans_switch_service.dart';

class DmsRosterFriendItem {
  final String friendId;
  final String displayName;

  const DmsRosterFriendItem({
    required this.friendId,
    required this.displayName,
  });
}

class DmsSelectedFriendEntry {
  final String friendId;
  final String friendName;
  final bool enabled;

  const DmsSelectedFriendEntry({
    required this.friendId,
    required this.friendName,
    this.enabled = true,
  });

  DmsSelectedFriendEntry copyWith({
    String? friendId,
    String? friendName,
    bool? enabled,
  }) {
    return DmsSelectedFriendEntry(
      friendId: friendId ?? this.friendId,
      friendName: friendName ?? this.friendName,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toMap() => {
        'friendId': friendId.trim().toUpperCase(),
        'friendName': friendName.trim(),
        'enabled': enabled,
      };

  factory DmsSelectedFriendEntry.fromMap(Map<String, dynamic> map) {
    return DmsSelectedFriendEntry(
      friendId: (map['friendId'] ?? '').toString().trim().toUpperCase(),
      friendName: (map['friendName'] ?? 'صديق').toString().trim(),
      enabled: map['enabled'] != false,
    );
  }
}

class DeadMansSwitchScreen extends StatefulWidget {
  final Future<dynamic> Function(String message)? onBroadcastSos;
  final double? targetLat;
  final double? targetLng;
  final String? currentUserId;
  final String? currentUserName;
  final List<DmsRosterFriendItem>? rosterFriends;

  const DeadMansSwitchScreen({
    super.key,
    this.onBroadcastSos,
    this.targetLat,
    this.targetLng,
    this.currentUserId,
    this.currentUserName,
    this.rosterFriends,
  });

  @override
  State<DeadMansSwitchScreen> createState() => _DeadMansSwitchScreenState();
}

class _DeadMansSwitchScreenState extends State<DeadMansSwitchScreen>
    with WidgetsBindingObserver {
  static const Color _bgColor = Color(0xFF0B0F14);
  static const Color _cardColor = Color(0xFF131922);
  static const Color _surfaceColor = Color(0xFF1A222E);
  static const Color _accentTeal = Color(0xFF14B8A6);
  static const Color _accentAmber = Color(0xFFF59E0B);
  static const Color _accentRed = Color(0xFFEF4444);

  static const int _maxDmsFriends = 10;
  static const String _prefEnabledKey = 'dms_is_enabled';
  static const String _prefTimeoutSecKey = 'dms_timeout_seconds';
  static const String _prefDeadlineMsKey = 'dms_cycle_deadline_ms';
  static const String _prefBroadcastSentKey = 'dms_cycle_broadcast_sent';
  static const String _prefBroadcastCountKey = 'dms_broadcast_count';
  static const String _prefSoundKey = 'dms_enable_sound';
  static const String _prefVibrationKey = 'dms_enable_vibration';
  static const String _prefFlashKey = 'dms_enable_flash';
  static const String _prefLatKey = 'dms_last_lat';
  static const String _prefLngKey = 'dms_last_lng';
  static const String _prefAccKey = 'dms_last_acc';
  static const String _prefTsMsKey = 'dms_last_ts_ms';
  static const String _prefPlaceKey = 'dms_last_place';
  static const String _prefLogsKey = 'dms_saved_logs';
  static const String _prefDmsFriendsListKey = 'dms_selected_friends_v1';

  int _timeoutSeconds = 300;
  int _remainingSeconds = 300;
  DateTime? _cycleDeadline;
  int _broadcastCount = 0;

  static const int _preAlertSeconds = 15;
  static const int _maxSensoryAlertSeconds = 60;

  bool _isEnabled = false;
  bool _isInPreAlert = false;
  bool _isAlertSoundAndFlashActive = false;
  bool _cycleBroadcastSent = false;
  bool _isBroadcastingNow = false;

  bool _enableSound = true;
  bool _enableVibration = true;
  bool _enableFlash = true;
  bool _isFetchingLocation = false;
  bool _isLoadingRoute = false;
  bool _isLoadingRoster = false;

  String _resolvedUserId = '';
  String _resolvedUserName = 'مستخدم';
  List<DmsRosterFriendItem> _rosterFriends = const [];
  List<DmsSelectedFriendEntry> _selectedDmsFriends = const [];

  Position? _lastKnownPosition;
  DateTime? _lastPositionTimestamp;
  String? _lastKnownPlaceName;
  String _locationStatus = 'لم يتم التقاط احداثيات بعد';
  String _lastUpdatedTime = 'لم يتم التحديث بعد';

  LatLng? _responderPosition;
  List<LatLng> _routePoints = [];
  double? _straightDistanceMeters;
  double? _routeDistanceMeters;
  double? _routeDurationSeconds;
  String _routeSummaryText = 'اضغط رسم الطريق لحساب المسافة والطريق الفعلي';

  final List<String> _logs = [];

  final MapController _mapController = MapController();
  static const LatLng _fallbackCenter = LatLng(35.6759, 10.5800);

  Timer? _countdownTimer;
  Timer? _sensoryPulseTimer;
  Timer? _autoStopSensoryTimer;
  StreamSubscription? _serviceEventSub;
  StreamSubscription? _broadcastTriggeredSub;
  bool _torchOn = false;
  final AudioPlayer _audioPlayer = AudioPlayer();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _remainingSeconds = _timeoutSeconds;
    _resolvedUserId = (widget.currentUserId ?? '').trim().toUpperCase();
    if ((widget.currentUserName ?? '').trim().isNotEmpty) {
      _resolvedUserName = widget.currentUserName!.trim();
    }
    if (widget.rosterFriends != null && widget.rosterFriends!.isNotEmpty) {
      _rosterFriends = widget.rosterFriends!;
    }
    if (widget.targetLat != null && widget.targetLng != null) {
      _locationStatus =
          'مرجع اولي: ${widget.targetLat!.toStringAsFixed(6)}, ${widget.targetLng!.toStringAsFixed(6)}';
    }
    _listenToBackgroundEvents();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _sensoryPulseTimer?.cancel();
    _autoStopSensoryTimer?.cancel();
    unawaited(_serviceEventSub?.cancel());
    unawaited(_broadcastTriggeredSub?.cancel());
    unawaited(_stopSensoryAlerts());
    unawaited(_audioPlayer.dispose());
    _mapController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _countdownTimer?.cancel();
      unawaited(_persistState());
      return;
    }

    if (state == AppLifecycleState.resumed) {
      unawaited(_syncExternalAlarmState());
      if (_isEnabled) {
        _syncRemainingWithClock();
        _startCountdown();
      }
    }
  }

  void _listenToBackgroundEvents() {
    try {
      final service = FlutterBackgroundService();
      _serviceEventSub = service.on('deadlineReached').listen((event) {
        if (!mounted || !_isEnabled) return;
        unawaited(_syncExternalAlarmState());
        _syncRemainingWithClock();
      });
      _broadcastTriggeredSub = service.on('dmsBroadcastTriggered').listen((event) {
        if (!mounted) return;
        unawaited(_syncExternalAlarmState());
      });
    } catch (_) {}
  }

  Future<void> _syncExternalAlarmState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final extCount = prefs.getInt(_prefBroadcastCountKey) ?? _broadcastCount;
      final extDeadlineMs = prefs.getInt(_prefDeadlineMsKey);
      final extRinging = prefs.getBool(DmsPrefsKeys.alarmRinging) ?? false;

      if (!mounted) return;
      final shouldTriggerAlert = extRinging && !_isAlertSoundAndFlashActive;

      setState(() {
        if (extCount > _broadcastCount) {
          _broadcastCount = extCount;
        }
        if (_isEnabled && extDeadlineMs != null) {
          _cycleDeadline = DateTime.fromMillisecondsSinceEpoch(extDeadlineMs);
        }
      });

      if (shouldTriggerAlert &&
          (_enableSound || _enableVibration || _enableFlash)) {
        _startSensoryAlerts();
        _addLog('تم رصد انطلاق نداء الاستغاثة وتشغيل التنبيهات.');
      }
    } catch (_) {}
  }

  Future<void> _bootstrap() async {
    await _restorePersistedState();
    await _loadFriendsRosterFromDeviceAndCloud();
    await _syncExternalAlarmState();
    await _refreshLocation(silent: true);
    if (_isEnabled) {
      _syncRemainingWithClock();
    }
  }

  Future<void> _loadFriendsRosterFromDeviceAndCloud() async {
    if (_isLoadingRoster) return;
    if (mounted) {
      setState(() => _isLoadingRoster = true);
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      String uid = _resolvedUserId;
      String uname = _resolvedUserName;

      if (uid.isEmpty) {
        for (final key in prefs.getKeys()) {
          final lower = key.toLowerCase();
          if (lower.contains('user_id') ||
              lower.contains('userid') ||
              lower.contains('account_id')) {
            final val = prefs.get(key);
            if (val is String && val.trim().isNotEmpty) {
              uid = val.trim().toUpperCase();
              break;
            }
          }
        }
      }

      if (uname == 'مستخدم') {
        for (final key in prefs.getKeys()) {
          final lower = key.toLowerCase();
          if (lower.contains('user_name') ||
              lower.contains('username') ||
              lower.contains('display_name')) {
            final val = prefs.get(key);
            if (val is String && val.trim().isNotEmpty) {
              uname = val.trim();
              break;
            }
          }
        }
      }

      final Map<String, DmsRosterFriendItem> rosterMap = {
        for (final item in _rosterFriends)
          if (item.friendId.trim().isNotEmpty)
            item.friendId.trim().toUpperCase(): DmsRosterFriendItem(
              friendId: item.friendId.trim().toUpperCase(),
              displayName: item.displayName.trim().isNotEmpty
                  ? item.displayName.trim()
                  : item.friendId.trim().toUpperCase(),
            ),
      };

      // محاولة استخراج قائمة أصدقاء مخزّنة محلياً إن وجدت
      for (final key in prefs.getKeys()) {
        final lower = key.toLowerCase();
        if (key == _prefDmsFriendsListKey) continue;
        if (lower.contains('friend') || lower.contains('contact')) {
          final raw = prefs.getString(key);
          if (raw == null || !raw.trim().startsWith('[')) continue;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              for (final entry in decoded) {
                if (entry is Map) {
                  final fid = (entry['friendId'] ??
                          entry['friend_id'] ??
                          entry['id'] ??
                          entry['uid'] ??
                          '')
                      .toString()
                      .trim()
                      .toUpperCase();
                  final fname = (entry['displayName'] ??
                          entry['display_name'] ??
                          entry['friendName'] ??
                          entry['name'] ??
                          fid)
                      .toString()
                      .trim();
                  if (fid.isNotEmpty && fid != uid) {
                    rosterMap[fid] = DmsRosterFriendItem(
                      friendId: fid,
                      displayName: fname.isNotEmpty ? fname : fid,
                    );
                  }
                }
              }
            }
          } catch (_) {}
        }
      }

      // محاولة جلب الأصدقاء من Firestore (مجموعة friend_messages أو friends)
      if (uid.isNotEmpty) {
        try {
          final fs = FirebaseFirestore.instance;
          final asSender = await fs
              .collection('friend_messages')
              .where('senderId', isEqualTo: uid)
              .limit(60)
              .get();
          for (final doc in asSender.docs) {
            final data = doc.data();
            final rid =
                (data['receiverId'] ?? '').toString().trim().toUpperCase();
            final rname = (data['receiverName'] ?? rid).toString().trim();
            if (rid.isNotEmpty && rid != uid) {
              rosterMap.putIfAbsent(
                rid,
                () => DmsRosterFriendItem(
                  friendId: rid,
                  displayName: rname.isNotEmpty ? rname : rid,
                ),
              );
            }
          }

          final asReceiver = await fs
              .collection('friend_messages')
              .where('receiverId', isEqualTo: uid)
              .limit(60)
              .get();
          for (final doc in asReceiver.docs) {
            final data = doc.data();
            final sid =
                (data['senderId'] ?? '').toString().trim().toUpperCase();
            final sname = (data['senderName'] ?? sid).toString().trim();
            if (sid.isNotEmpty && sid != uid) {
              rosterMap.putIfAbsent(
                sid,
                () => DmsRosterFriendItem(
                  friendId: sid,
                  displayName: sname.isNotEmpty ? sname : sid,
                ),
              );
            }
          }
        } catch (_) {}
      }

      final validIds = rosterMap.keys.toSet();
      final syncedSelected = _selectedDmsFriends
          .where((f) => validIds.contains(f.friendId.trim().toUpperCase()))
          .take(_maxDmsFriends)
          .map(
            (f) => f.copyWith(
              friendName: rosterMap[f.friendId]?.displayName ?? f.friendName,
            ),
          )
          .toList();

      if (!mounted) return;
      setState(() {
        _resolvedUserId = uid;
        _resolvedUserName = uname;
        _rosterFriends = rosterMap.values.toList();
        _selectedDmsFriends = syncedSelected;
        _isLoadingRoster = false;
      });
      await _persistState();
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingRoster = false);
      }
    }
  }

  Future<void> _persistState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefEnabledKey, _isEnabled);
      await prefs.setInt(_prefTimeoutSecKey, _timeoutSeconds);
      await prefs.setBool(_prefBroadcastSentKey, _cycleBroadcastSent);
      await prefs.setInt(_prefBroadcastCountKey, _broadcastCount);
      await prefs.setBool(_prefSoundKey, _enableSound);
      await prefs.setBool(_prefVibrationKey, _enableVibration);
      await prefs.setBool(_prefFlashKey, _enableFlash);

      await prefs.setString(
        _prefDmsFriendsListKey,
        jsonEncode(_selectedDmsFriends.map((e) => e.toMap()).toList()),
      );

      final activeFriends =
          _selectedDmsFriends.where((f) => f.enabled).toList();
      if (activeFriends.isNotEmpty) {
        await prefs.setString(
            DmsPrefsKeys.targetFriendId, activeFriends.first.friendId);
        await prefs.setString(
            DmsPrefsKeys.targetFriendName, activeFriends.first.friendName);
      }
      if (_resolvedUserId.isNotEmpty) {
        await prefs.setString(DmsPrefsKeys.senderId, _resolvedUserId);
        await prefs.setString(DmsPrefsKeys.senderName, _resolvedUserName);
      }

      if (_cycleDeadline != null) {
        await prefs.setInt(
            _prefDeadlineMsKey, _cycleDeadline!.millisecondsSinceEpoch);
      } else {
        await prefs.remove(_prefDeadlineMsKey);
      }

      if (_lastKnownPosition != null) {
        await prefs.setDouble(_prefLatKey, _lastKnownPosition!.latitude);
        await prefs.setDouble(_prefLngKey, _lastKnownPosition!.longitude);
        await prefs.setDouble(_prefAccKey, _lastKnownPosition!.accuracy);
        final tsMs = (_lastPositionTimestamp ?? DateTime.now())
            .millisecondsSinceEpoch;
        await prefs.setInt(_prefTsMsKey, tsMs);
      }

      if (_lastKnownPlaceName != null && _lastKnownPlaceName!.trim().isNotEmpty) {
        await prefs.setString(_prefPlaceKey, _lastKnownPlaceName!.trim());
      }

      final trimmedLogs = _logs.take(10).toList();
      await prefs.setStringList(_prefLogsKey, trimmedLogs);
    } catch (_) {}
  }

  Future<void> _restorePersistedState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedEnabled = prefs.getBool(_prefEnabledKey) ?? false;
      final savedTimeout = prefs.getInt(_prefTimeoutSecKey) ?? 300;
      final savedBroadcastSent = prefs.getBool(_prefBroadcastSentKey) ?? false;
      final savedBroadcastCount = prefs.getInt(_prefBroadcastCountKey) ?? 0;
      final savedDeadlineMs = prefs.getInt(_prefDeadlineMsKey);

      final savedSound = prefs.getBool(_prefSoundKey) ?? true;
      final savedVibration = prefs.getBool(_prefVibrationKey) ?? true;
      final savedFlash = prefs.getBool(_prefFlashKey) ?? true;

      final savedLat = prefs.getDouble(_prefLatKey);
      final savedLng = prefs.getDouble(_prefLngKey);
      final savedAcc = prefs.getDouble(_prefAccKey) ?? 15.0;
      final savedTsMs = prefs.getInt(_prefTsMsKey);
      final savedPlace = prefs.getString(_prefPlaceKey);
      final savedLogs = prefs.getStringList(_prefLogsKey) ?? const <String>[];

      final List<DmsSelectedFriendEntry> restoredFriends = [];
      final rawFriends = prefs.getString(_prefDmsFriendsListKey);
      if (rawFriends != null && rawFriends.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawFriends);
          if (decoded is List) {
            for (final item in decoded) {
              if (item is Map) {
                final entry = DmsSelectedFriendEntry.fromMap(
                  item.map((k, v) => MapEntry('$k', v)),
                );
                if (entry.friendId.isNotEmpty &&
                    restoredFriends.length < _maxDmsFriends &&
                    !restoredFriends
                        .any((e) => e.friendId == entry.friendId)) {
                  restoredFriends.add(entry);
                }
              }
            }
          }
        } catch (_) {}
      }

      if (!mounted) return;

      DateTime? restoredDeadline;
      if (savedDeadlineMs != null) {
        restoredDeadline = DateTime.fromMillisecondsSinceEpoch(savedDeadlineMs);
      }

      Position? restoredPos;
      DateTime? restoredTs;
      if (savedLat != null && savedLng != null) {
        restoredTs = savedTsMs != null
            ? DateTime.fromMillisecondsSinceEpoch(savedTsMs)
            : DateTime.now();
        restoredPos = Position(
          latitude: savedLat,
          longitude: savedLng,
          timestamp: restoredTs,
          accuracy: savedAcc,
          altitude: 0.0,
          altitudeAccuracy: 0.0,
          heading: 0.0,
          headingAccuracy: 0.0,
          speed: 0.0,
          speedAccuracy: 0.0,
        );
      }

      setState(() {
        _timeoutSeconds = savedTimeout > 0 ? savedTimeout : 300;
        _isEnabled = savedEnabled;
        _cycleBroadcastSent = savedBroadcastSent;
        _broadcastCount = savedBroadcastCount;
        _cycleDeadline = restoredDeadline;
        _enableSound = savedSound;
        _enableVibration = savedVibration;
        _enableFlash = savedFlash;
        _selectedDmsFriends = restoredFriends;
        _lastKnownPosition = restoredPos;
        _lastPositionTimestamp = restoredTs;
        if (savedPlace != null && savedPlace.trim().isNotEmpty) {
          _lastKnownPlaceName = savedPlace.trim();
        }
        if (restoredTs != null) {
          _lastUpdatedTime = _formatTimestamp(restoredTs);
        }
        if (restoredPos != null) {
          final areaText =
              (_lastKnownPlaceName != null && _lastKnownPlaceName!.isNotEmpty)
                  ? '${_lastKnownPlaceName!} - '
                  : '';
          _locationStatus =
              '$areaText${restoredPos.latitude.toStringAsFixed(6)}, ${restoredPos.longitude.toStringAsFixed(6)} (دقة ${restoredPos.accuracy.toStringAsFixed(0)} متر)';
        }
        if (savedLogs.isNotEmpty) {
          _logs
            ..clear()
            ..addAll(savedLogs.take(10));
        }
        if (!_isEnabled) {
          _remainingSeconds = _timeoutSeconds;
        }
      });

      if (_isEnabled) {
        await _syncBackgroundServiceState(true);
        _startCountdown();
        _syncRemainingWithClock();
        _addLog('تم استرجاع الحالة والموعد والبيانات المحفوظة تلقائيا.');
      }
    } catch (_) {}
  }

  Future<void> _openPickFriendFromRosterDialog() async {
    await _loadFriendsRosterFromDeviceAndCloud();
    if (!mounted) return;

    if (_selectedDmsFriends.length >= _maxDmsFriends) {
      _addLog('تم الوصول للحد الاقصى وهو $_maxDmsFriends اصدقاء.');
      return;
    }

    final existingIds =
        _selectedDmsFriends.map((f) => f.friendId.trim().toUpperCase()).toSet();
    final candidates = _rosterFriends
        .where((r) => r.friendId.trim().isNotEmpty)
        .where((r) => !existingIds.contains(r.friendId.trim().toUpperCase()))
        .toList();

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardColor,
            title: const Text(
              'اختيار صديق من قائمة اصدقائك',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: candidates.isEmpty
                  ? const Text(
                      'لا يوجد اصدقاء اضافيون متاحون في قائمة اصدقائك حاليا.',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: candidates.length,
                      separatorBuilder: (_, __) =>
                          const Divider(color: Colors.white10, height: 1),
                      itemBuilder: (_, index) {
                        final item = candidates[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            item.displayName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            item.friendId,
                            style: const TextStyle(
                              color: _accentTeal,
                              fontSize: 12,
                            ),
                          ),
                          trailing: const Icon(
                            Icons.add_circle_outline,
                            color: _accentTeal,
                          ),
                          onTap: () {
                            Navigator.of(ctx).pop();
                            _addFriendFromRoster(item);
                          },
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('اغلاق', style: TextStyle(color: Colors.white60)),
              ),
            ],
          ),
        );
      },
    );
  }

  void _addFriendFromRoster(DmsRosterFriendItem item) {
    final cleanId = item.friendId.trim().toUpperCase();
    final isInRoster = _rosterFriends
        .any((r) => r.friendId.trim().toUpperCase() == cleanId);
    if (!isInRoster) {
      _addLog('لا يمكن اضافة شخص خارج قائمة اصدقائك.');
      return;
    }
    if (_selectedDmsFriends.length >= _maxDmsFriends) {
      _addLog('الحد الاقصى لقائمة الاستغاثة هو $_maxDmsFriends اصدقاء.');
      return;
    }
    if (_selectedDmsFriends.any((f) => f.friendId == cleanId)) {
      return;
    }

    final cleanName =
        item.displayName.trim().isNotEmpty ? item.displayName.trim() : cleanId;
    setState(() {
      _selectedDmsFriends = [
        ..._selectedDmsFriends,
        DmsSelectedFriendEntry(
          friendId: cleanId,
          friendName: cleanName,
          enabled: true,
        ),
      ];
    });
    unawaited(_persistState());
    _addLog('تمت اضافة الصديق ($cleanName) الى قائمة الاستغاثة.');
  }

  void _toggleFriendEnabled(String friendId, bool enabled) {
    final cleanId = friendId.trim().toUpperCase();
    String targetName = cleanId;
    setState(() {
      _selectedDmsFriends = _selectedDmsFriends.map((f) {
        if (f.friendId == cleanId) {
          targetName = f.friendName;
          return f.copyWith(enabled: enabled);
        }
        return f;
      }).toList();
    });
    unawaited(_persistState());
    _addLog(
      enabled
          ? 'تم تفعيل نداء الاستغاثة للصديق ($targetName).'
          : 'تم غلق نداء الاستغاثة عن الصديق ($targetName).',
    );
  }

  void _removeFriendFromDms(String friendId) {
    final cleanId = friendId.trim().toUpperCase();
    String removedName = cleanId;
    for (final f in _selectedDmsFriends) {
      if (f.friendId == cleanId) {
        removedName = f.friendName;
        break;
      }
    }
    setState(() {
      _selectedDmsFriends =
          _selectedDmsFriends.where((f) => f.friendId != cleanId).toList();
    });
    unawaited(_persistState());
    _addLog('تمت ازالة الصديق ($removedName) من قائمة الاستغاثة.');
  }

  String _buildFriendThreadId(String userA, String userB) {
    final cleanA = userA.trim().toUpperCase();
    final cleanB = userB.trim().toUpperCase();
    final sorted = [cleanA, cleanB]..sort();
    return '${sorted[0]}__${sorted[1]}';
  }

  Future<int> _dispatchSosToEnabledFriends(String payloadText) async {
    final validRosterIds =
        _rosterFriends.map((r) => r.friendId.trim().toUpperCase()).toSet();
    final enabledFriends = _selectedDmsFriends
        .where((f) =>
            f.enabled &&
            f.friendId.trim().isNotEmpty &&
            (validRosterIds.isEmpty || validRosterIds.contains(f.friendId)))
        .take(_maxDmsFriends)
        .toList();

    if (enabledFriends.isEmpty) {
      return 0;
    }

    final senderId = _resolvedUserId.trim().toUpperCase();
    final senderName =
        _resolvedUserName.trim().isNotEmpty ? _resolvedUserName.trim() : 'مستخدم';
    final now = DateTime.now();
    int sentCount = 0;

    final fs = FirebaseFirestore.instance;
    for (final friend in enabledFriends) {
      final friendId = friend.friendId.trim().toUpperCase();
      final msgId = '${now.microsecondsSinceEpoch}_$friendId';
      final threadId = senderId.isNotEmpty
          ? _buildFriendThreadId(senderId, friendId)
          : friendId;

      try {
        await fs.collection('friend_messages').doc(msgId).set({
          'id': msgId,
          'threadId': threadId,
          'senderId': senderId,
          'senderName': senderName,
          'receiverId': friendId,
          'receiverName': friend.friendName,
          'text': payloadText,
          'isRead': false,
          'isLiked': false,
          'isSosAlert': true,
          'sentAtMs': now.millisecondsSinceEpoch,
          'sentAtIso': now.toUtc().toIso8601String(),
          'createdAt': FieldValue.serverTimestamp(),
        }).timeout(const Duration(seconds: 8));
        sentCount++;
      } catch (_) {}
    }

    return sentCount;
  }

  Future<void> _syncBackgroundServiceState(bool shouldRun) async {
    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();
      if (shouldRun && !isRunning) {
        await service.startService();
      } else if (!shouldRun && isRunning) {
        service.invoke('stopService');
      }
    } catch (_) {}
  }

  void _syncRemainingWithClock() {
    if (!_isEnabled || _cycleDeadline == null || !mounted) return;
    final diffSeconds = _cycleDeadline!.difference(DateTime.now()).inSeconds;
    if (diffSeconds > 0) {
      setState(() {
        _remainingSeconds = diffSeconds;
        if (diffSeconds <= _preAlertSeconds && !_isInPreAlert) {
          _isInPreAlert = true;
          _addLog(
              'بدء فترة الانذار المسبق تلقائيا بدون انتظار لمس المستخدم.');
          _startSensoryAlerts();
        }
      });
    } else {
      setState(() {
        _remainingSeconds = 0;
        _isInPreAlert = true;
      });
      if (!_cycleBroadcastSent && !_isBroadcastingNow) {
        unawaited(
          _triggerAutomaticBroadcast().catchError((_) {
            _addLog('تعذر اتمام البث التلقائي حاليا.');
          }),
        );
      }
    }
  }

  String _formatClockNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
  }

  String _formatTimestamp(DateTime dt) {
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  String _formatFullTimestampNow() {
    return _formatTimestamp(DateTime.now());
  }

  String _formatLocationAgeText() {
    if (_lastPositionTimestamp == null) {
      return 'لا توجد قراءة موقع محفوظة';
    }
    final diff = DateTime.now().difference(_lastPositionTimestamp!);
    if (diff.inSeconds < 10) {
      return 'قبل لحظات';
    }
    if (diff.inSeconds < 60) {
      return 'قبل ${diff.inSeconds} ثانية';
    }
    if (diff.inMinutes < 60) {
      return 'قبل ${diff.inMinutes} دقيقة';
    }
    if (diff.inHours < 24) {
      return 'قبل ${diff.inHours} ساعة';
    }
    return 'قبل ${diff.inDays} يوم';
  }

  void _addLog(String entry) {
    final timeStr = _formatClockNow();
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '[$timeStr] $entry');
      if (_logs.length > 10) {
        _logs.removeRange(10, _logs.length);
      }
    });
    unawaited(_persistState());
  }

  void _moveMapTo(double lat, double lng) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _mapController.move(LatLng(lat, lng), 15.0);
      } catch (_) {}
    });
  }

  LatLng? _resolveEmergencyDestination() {
    if (_lastKnownPosition != null) {
      return LatLng(_lastKnownPosition!.latitude, _lastKnownPosition!.longitude);
    }
    if (widget.targetLat != null && widget.targetLng != null) {
      return LatLng(widget.targetLat!, widget.targetLng!);
    }
    return null;
  }

  String _formatDistanceText(double meters) {
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(2)} كم';
    }
    return '${meters.toStringAsFixed(0)} متر';
  }

  String _formatTravelDuration(double seconds) {
    final totalMins = (seconds / 60).round();
    if (totalMins < 60) {
      return '$totalMins دقيقة';
    }
    final hours = totalMins ~/ 60;
    final mins = totalMins % 60;
    return '$hours ساعة و $mins دقيقة';
  }

  Future<String?> _resolvePlaceName(double lat, double lng) async {
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$lat&lon=$lng&accept-language=ar',
      );
      final response = await http.get(
        uri,
        headers: {
          'User-Agent': 'com.example.elnaseh_app',
        },
      ).timeout(const Duration(seconds: 3));

      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;

      final address = decoded['address'];
      if (address is! Map<String, dynamic>) return null;

      final parts = <String>[];
      void addPart(dynamic value) {
        final text = value?.toString().trim();
        if (text != null && text.isNotEmpty && !parts.contains(text)) {
          parts.add(text);
        }
      }

      addPart(address['country']);
      addPart(address['state']);
      addPart(address['city'] ?? address['town'] ?? address['county']);
      addPart(address['suburb'] ?? address['neighbourhood'] ?? address['road']);

      if (parts.isEmpty) return null;
      return parts.join(' - ');
    } catch (_) {
      return null;
    }
  }

  Future<Position?> _captureBestAvailablePosition() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return _lastKnownPosition ?? await Geolocator.getLastKnownPosition();
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return _lastKnownPosition ?? await Geolocator.getLastKnownPosition();
      }

      try {
        final current = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 8),
        );
        return current;
      } catch (_) {
        return _lastKnownPosition ?? await Geolocator.getLastKnownPosition();
      }
    } catch (_) {
      return _lastKnownPosition;
    }
  }

  Future<void> _refreshLocation({bool silent = false}) async {
    if (_isFetchingLocation) return;
    if (!mounted) return;
    setState(() {
      _isFetchingLocation = true;
      if (!silent) _locationStatus = 'جاري تحديد الموقع الحقيقي';
    });

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (!mounted) return;
        setState(() {
          _locationStatus = 'خدمة الموقع متوقفة';
          _isFetchingLocation = false;
        });
        if (!silent) _addLog('خدمة الموقع متوقفة على الجهاز.');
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

      final pos = await _captureBestAvailablePosition();
      if (pos == null) {
        if (!mounted) return;
        setState(() {
          _isFetchingLocation = false;
          if (_lastKnownPosition == null) {
            _locationStatus = widget.targetLat != null && widget.targetLng != null
                ? 'مرجع اولي: ${widget.targetLat!.toStringAsFixed(6)}, ${widget.targetLng!.toStringAsFixed(6)}'
                : 'تعذر التقاط احداثيات فورية';
          }
        });
        if (!silent) {
          _addLog(
              'تعذر التقاط موقع فوري وسيتم الاعتماد على اخر قراءة متاحة ان وجدت.');
        }
        return;
      }

      final placeName = await _resolvePlaceName(pos.latitude, pos.longitude);
      final nowDt = DateTime.now();

      if (!mounted) return;
      setState(() {
        _lastKnownPosition = pos;
        _lastPositionTimestamp = nowDt;
        _lastUpdatedTime = _formatTimestamp(nowDt);
        if (placeName != null && placeName.isNotEmpty) {
          _lastKnownPlaceName = placeName;
        }
        final areaText =
            (_lastKnownPlaceName != null && _lastKnownPlaceName!.isNotEmpty)
                ? '${_lastKnownPlaceName!} - '
                : '';
        _locationStatus =
            '$areaText${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)} (دقة ${pos.accuracy.toStringAsFixed(0)} متر)';
        _isFetchingLocation = false;
      });
      await _persistState();
      _moveMapTo(pos.latitude, pos.longitude);
      if (!silent) {
        _addLog('تم تحديث الموقع والاحداثيات والانتقال بالخريطة.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isFetchingLocation = false;
      });
      if (!silent) {
        _addLog('تعذر تحديث الموقع حاليا.');
      }
    }
  }

  Future<void> _calculateRealDistanceAndRoute({bool silent = false}) async {
    final dest = _resolveEmergencyDestination();
    if (dest == null) {
      if (!silent) {
        _addLog('لا توجد احداثيات استغاثة متاحة لحساب المسافة والطريق.');
      }
      return;
    }

    if (_isLoadingRoute || !mounted) return;
    setState(() {
      _isLoadingRoute = true;
      if (!silent) _routeSummaryText = 'جاري تحديد موقعك وحساب المسافة والطريق';
    });

    try {
      final current = await _captureBestAvailablePosition();
      if (current == null) {
        if (!mounted) return;
        setState(() {
          _isLoadingRoute = false;
          _routeSummaryText = 'تعذر التقاط موقعك الحالي لحساب المسافة';
        });
        if (!silent) _addLog('تعذر التقاط موقعك الحالي لحساب المسافة.');
        return;
      }

      final responderLatLng = LatLng(current.latitude, current.longitude);
      final directMeters = Geolocator.distanceBetween(
        current.latitude,
        current.longitude,
        dest.latitude,
        dest.longitude,
      );

      List<LatLng> fetchedRoute = [];
      double? roadDistance;
      double? roadDuration;

      try {
        final url = Uri.parse(
          'https://router.project-osrm.org/route/v1/driving/'
          '${current.longitude},${current.latitude};${dest.longitude},${dest.latitude}'
          '?overview=full&geometries=geojson',
        );
        final res = await http.get(url).timeout(const Duration(seconds: 4));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data is Map<String, dynamic>) {
            final routes = data['routes'];
            if (routes is List && routes.isNotEmpty) {
              final firstRoute = routes.first as Map<String, dynamic>;
              roadDistance = (firstRoute['distance'] as num?)?.toDouble();
              roadDuration = (firstRoute['duration'] as num?)?.toDouble();
              final geometry = firstRoute['geometry'] as Map<String, dynamic>?;
              final coords = geometry?['coordinates'] as List?;
              if (coords != null) {
                fetchedRoute = coords
                    .whereType<List>()
                    .where((c) => c.length >= 2)
                    .map(
                      (c) => LatLng(
                        (c[1] as num).toDouble(),
                        (c[0] as num).toDouble(),
                      ),
                    )
                    .toList();
              }
            }
          }
        }
      } catch (_) {}

      if (!mounted) return;
      final summary = (fetchedRoute.isNotEmpty && roadDistance != null)
          ? 'مسافة الطريق: ${_formatDistanceText(roadDistance)} - المسافة الحقيقية المباشرة: ${_formatDistanceText(directMeters)}${roadDuration != null ? ' - الزمن التقريبي: ${_formatTravelDuration(roadDuration)}' : ''}'
          : 'المسافة الحقيقية المباشرة: ${_formatDistanceText(directMeters)} - تعذر جلب طريق الشوارع حاليا';

      setState(() {
        _responderPosition = responderLatLng;
        _straightDistanceMeters = directMeters;
        _routePoints = fetchedRoute;
        _routeDistanceMeters = roadDistance;
        _routeDurationSeconds = roadDuration;
        _routeSummaryText = summary;
        _isLoadingRoute = false;
      });

      _moveMapTo(dest.latitude, dest.longitude);

      if (!silent) {
        _addLog(summary);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingRoute = false;
        _routeSummaryText = 'تعذر التقاط موقعك الحالي لحساب المسافة';
      });
      if (!silent) _addLog('تعذر التقاط موقعك الحالي لحساب المسافة.');
    }
  }

  Future<void> _openBatteryOptimizationSettings() async {
    try {
      final uri =
          Uri.parse('android.settings.IGNORE_BATTERY_OPTIMIZATION_SETTINGS');
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (launched) {
        _addLog('تم فتح صفحة اعدادات تحسين البطارية على الجهاز.');
      } else {
        _addLog('يرجى فتح اعدادات البطارية للتطبيق يدويا وجعلها غير مقيدة.');
      }
    } catch (_) {
      _addLog('يرجى فتح اعدادات البطارية للتطبيق يدويا وجعلها غير مقيدة.');
    }
  }

  void _toggleService(bool enable) {
    if (!enable) {
      _countdownTimer?.cancel();
      _sensoryPulseTimer?.cancel();
      _autoStopSensoryTimer?.cancel();
      unawaited(_stopSensoryAlerts());
      setState(() {
        _isEnabled = false;
        _isInPreAlert = false;
        _isAlertSoundAndFlashActive = false;
        _cycleBroadcastSent = false;
        _isBroadcastingNow = false;
        _cycleDeadline = null;
        _remainingSeconds = _timeoutSeconds;
      });
      unawaited(_persistState());
      unawaited(_syncBackgroundServiceState(false));
      _addLog('تم اغلاق خدمة مراقبة عدم التفاعل بالكامل.');
      return;
    }

    unawaited(_refreshLocation(silent: true));
    final deadline = DateTime.now().add(Duration(seconds: _timeoutSeconds));
    setState(() {
      _isEnabled = true;
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _cycleBroadcastSent = false;
      _isBroadcastingNow = false;
      _cycleDeadline = deadline;
      _remainingSeconds = _timeoutSeconds;
    });
    unawaited(_persistState());
    unawaited(_syncBackgroundServiceState(true));
    _addLog(
        'تم تشغيل مراقبة عدم التفاعل وتعمل تلقائيا حتى لو كانت الشاشة مغلقة وبدون لمس (${_formatDuration(_timeoutSeconds)}).');
    _startCountdown();
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _cycleDeadline ??= DateTime.now().add(Duration(seconds: _remainingSeconds));
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isEnabled) {
        timer.cancel();
        return;
      }
      _syncRemainingWithClock();
    });
  }

  Future<void> _confirmAndResetImOkay() async {
    if (!_isEnabled || _isBroadcastingNow || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: _cardColor,
          title: const Text(
            'تاكيد حالة السلامة',
            style: TextStyle(
                color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'هل انت متاكد من رغبتك في تاكيد انك بخير واعادة ضبط مؤقت عدم التفاعل؟',
            style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('تراجع', style: TextStyle(color: Colors.white60)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _accentTeal,
                foregroundColor: _bgColor,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text(
                'تاكيد انا بخير',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      _imOkayReset();
    }
  }

  void _imOkayReset() {
    if (!_isEnabled || _isBroadcastingNow) return;
    _sensoryPulseTimer?.cancel();
    _autoStopSensoryTimer?.cancel();
    unawaited(_stopSensoryAlerts());
    unawaited(_refreshLocation(silent: true));
    final deadline = DateTime.now().add(Duration(seconds: _timeoutSeconds));
    setState(() {
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _cycleBroadcastSent = false;
      _isBroadcastingNow = false;
      _cycleDeadline = deadline;
      _remainingSeconds = _timeoutSeconds;
    });
    unawaited(_persistState());
    _addLog('تم تاكيد انا بخير واعادة ضبط المؤقت.');
    _startCountdown();
  }

  void _cancelPreAlert() {
    if (_isBroadcastingNow) return;
    _sensoryPulseTimer?.cancel();
    _autoStopSensoryTimer?.cancel();
    unawaited(_stopSensoryAlerts());
    final deadline = DateTime.now().add(Duration(seconds: _timeoutSeconds));
    setState(() {
      _isInPreAlert = false;
      _isAlertSoundAndFlashActive = false;
      _cycleBroadcastSent = false;
      _isBroadcastingNow = false;
      _cycleDeadline = deadline;
      _remainingSeconds = _timeoutSeconds;
    });
    unawaited(_persistState());
    _addLog('تم الغاء البث خلال فترة الانذار واعادة ضبط العداد.');
    if (_isEnabled) {
      _startCountdown();
    }
  }

  void _muteActiveAlertsNow() {
    _autoStopSensoryTimer?.cancel();
    unawaited(_stopSensoryAlerts());
    if (!mounted) return;
    setState(() => _isAlertSoundAndFlashActive = false);
    _addLog('تم كتم الصوت والفلاش والاهتزاز يدويا.');
  }

  void _setTimeoutMinutes(int minutes, {String? customLabel}) {
    final seconds = minutes * 60;
    final deadline =
        _isEnabled ? DateTime.now().add(Duration(seconds: seconds)) : null;
    setState(() {
      _timeoutSeconds = seconds;
      _remainingSeconds = seconds;
      _cycleDeadline = deadline;
      _isInPreAlert = false;
      _cycleBroadcastSent = false;
    });
    unawaited(_persistState());
    final label = customLabel ?? '$minutes دقيقة';
    _addLog('تم ضبط مدة عدم التفاعل الى $label.');
    if (_isEnabled) {
      _countdownTimer?.cancel();
      _sensoryPulseTimer?.cancel();
      _autoStopSensoryTimer?.cancel();
      unawaited(_stopSensoryAlerts());
      _startCountdown();
    }
  }

  Future<void> _startAlarmAudioIfNeeded() async {
    if (!_enableSound) return;
    try {
      await _audioPlayer.setVolume(1.0);
      await _audioPlayer.setReleaseMode(ReleaseMode.loop);
      await _audioPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
    } catch (_) {
      _addLog('تعذر تشغيل الصوت التنبيهي على الجهاز.');
    }
  }

  void _startSensoryAlerts() {
    if (!_enableSound && !_enableVibration && !_enableFlash) return;
    if (!mounted) return;
    setState(() {
      _isAlertSoundAndFlashActive = true;
    });

    unawaited(_startAlarmAudioIfNeeded());

    _sensoryPulseTimer?.cancel();
    unawaited(_pulseOnce());
    _sensoryPulseTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && _isAlertSoundAndFlashActive) {
        unawaited(_pulseOnce());
      }
    });

    _autoStopSensoryTimer?.cancel();
    _autoStopSensoryTimer = Timer(
      const Duration(seconds: _maxSensoryAlertSeconds),
      () {
        if (mounted && _isAlertSoundAndFlashActive) {
          unawaited(_stopSensoryAlerts());
          setState(() => _isAlertSoundAndFlashActive = false);
          _addLog('تم ايقاف التنبيهات الحسية تلقائيا بعد انتهاء مدتها.');
        }
      },
    );
  }

  Future<void> _pulseOnce() async {
    if (_enableSound) {
      try {
        await _audioPlayer.setVolume(1.0);
        if (_audioPlayer.state != PlayerState.playing) {
          await _audioPlayer.setReleaseMode(ReleaseMode.loop);
          await _audioPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
        }
      } catch (_) {}
    }

    if (_enableVibration) {
      try {
        final hasVibrator = await Vibration.hasVibrator();
        if (hasVibrator == true) {
          await Vibration.vibrate(duration: 900, amplitude: 255);
        }
      } catch (_) {}
    }

    if (_enableFlash) {
      try {
        final available = await TorchLight.isTorchAvailable();
        if (!available) {
          _addLog('فلاش الكاميرا غير متاح على هذا الجهاز.');
          return;
        }
        if (!_torchOn) {
          await TorchLight.enableTorch();
          _torchOn = true;
        } else {
          await TorchLight.disableTorch();
          _torchOn = false;
        }
      } catch (_) {
        _addLog('تعذر تشغيل الفلاش حاليا.');
      }
    }
  }

  Future<void> _stopSensoryAlerts() async {
    _sensoryPulseTimer?.cancel();
    _autoStopSensoryTimer?.cancel();
    try {
      await silenceDeadMansSwitchAlert();
    } catch (_) {}
    try {
      FlutterBackgroundService().invoke('silenceAlert');
    } catch (_) {}
    try {
      await Vibration.cancel();
    } catch (_) {}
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

  String _placeSummaryForDisplay() {
    if (_lastKnownPlaceName != null && _lastKnownPlaceName!.trim().isNotEmpty) {
      return _lastKnownPlaceName!.trim();
    }
    return 'غير متوفر حاليا وقد يكون الانترنت متوقفا - اعتمد على الاحداثيات والرابط';
  }

  String _coordinatesSummaryForDisplay(Position? pos) {
    if (pos != null) {
      return '${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)} (دقة ${pos.accuracy.toStringAsFixed(0)} متر)';
    }
    if (widget.targetLat != null && widget.targetLng != null) {
      return '${widget.targetLat!.toStringAsFixed(6)}, ${widget.targetLng!.toStringAsFixed(6)} (مرجع اولي)';
    }
    return 'غير متوفرة حاليا';
  }

  String _mapLinkForDisplay(Position? pos) {
    if (pos != null) {
      return 'https://maps.google.com/?q=${pos.latitude.toStringAsFixed(6)},${pos.longitude.toStringAsFixed(6)}';
    }
    if (widget.targetLat != null && widget.targetLng != null) {
      return 'https://maps.google.com/?q=${widget.targetLat!.toStringAsFixed(6)},${widget.targetLng!.toStringAsFixed(6)}';
    }
    return 'غير متوفر';
  }

  String _movementSummaryForDisplay(Position? pos) {
    if (pos == null) {
      return widget.targetLat != null && widget.targetLng != null
          ? 'موقع مرجعي محفوظ'
          : 'تعذر التقاط الموقع';
    }
    final headingStr = pos.heading >= 0
        ? 'اتجاه ${pos.heading.toStringAsFixed(0)} درجة'
        : 'اتجاه غير محدد';
    final speedMps = pos.speed >= 0 ? pos.speed.toStringAsFixed(1) : '0.0';
    return '$headingStr - سرعة $speedMps متر في الثانية';
  }

  String _buildStructuredPayload(Position? pos) {
    final timeFormatted = _formatFullTimestampNow();
    final placeText = _placeSummaryForDisplay();
    final coordsText = _coordinatesSummaryForDisplay(pos);
    final mapUrl = _mapLinkForDisplay(pos);
    final movementText = _movementSummaryForDisplay(pos);

    return 'نداء استغاثة بسبب عدم التفاعل\n'
        'البلد والمدينة والمنطقة: $placeText\n'
        'الوقت: $timeFormatted\n'
        'الاحداثيات: $coordsText\n'
        'رابط الوصول للخريطة:\n$mapUrl\n'
        'الحالة والحركة: $movementText';
  }

  Future<void> _triggerAutomaticBroadcast() async {
    if (_isBroadcastingNow || _cycleBroadcastSent || !_isEnabled) return;
    _isBroadcastingNow = true;
    _cycleBroadcastSent = true;
    _broadcastCount += 1;
    await _persistState();

    try {
      if (_enableSound || _enableVibration || _enableFlash) {
        _startSensoryAlerts();
      }

      final pos = await _captureBestAvailablePosition();
      final nowDt = DateTime.now();
      if (pos != null && mounted) {
        setState(() {
          _lastKnownPosition = pos;
          _lastPositionTimestamp = nowDt;
          _lastUpdatedTime = _formatTimestamp(nowDt);
        });
        await _persistState();
      }

      if (!mounted || !_isEnabled) return;

      final finalPayload = _buildStructuredPayload(_lastKnownPosition ?? pos);
      _addLog(
          'تم انتهاء المهلة بدون لمس وجاري بث نداء الاستغاثة تلقائيا (رقم $_broadcastCount).');

      final sentFriendsCount = await _dispatchSosToEnabledFriends(finalPayload);
      if (sentFriendsCount > 0) {
        _addLog(
            'تم ارسال نداء الاستغاثة الى $sentFriendsCount من الاصدقاء المفعّلين.');
      } else {
        _addLog('لا يوجد اصدقاء مفعّلون في قائمة الاستغاثة حاليا.');
      }

      if (widget.onBroadcastSos != null) {
        try {
          await widget.onBroadcastSos!(finalPayload);
          _addLog('تم ارسال نداء الاستغاثة عبر قناة البث.');
        } catch (_) {
          _addLog('حدث خطا اثناء استدعاء دالة البث.');
        }
      }

      if (mounted && _isEnabled) {
        final nextDeadline =
            DateTime.now().add(Duration(seconds: _timeoutSeconds));
        setState(() {
          _isInPreAlert = false;
          _cycleBroadcastSent = false;
          _cycleDeadline = nextDeadline;
          _remainingSeconds = _timeoutSeconds;
        });
        await _persistState();
        _startCountdown();
      }
    } finally {
      _isBroadcastingNow = false;
    }
  }

  String _formatDuration(int totalSeconds) {
    if (totalSeconds >= 3600) {
      final hours = totalSeconds ~/ 3600;
      final mins = (totalSeconds % 3600) ~/ 60;
      final secs = totalSeconds % 60;
      return '${hours.toString().padLeft(2, '0')}:'
          '${mins.toString().padLeft(2, '0')}:'
          '${secs.toString().padLeft(2, '0')}';
    }
    final mins = totalSeconds ~/ 60;
    final secs = totalSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  Widget _buildSectionCard({
    required Widget child,
    Color borderColor = Colors.white10,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _buildDmsFriendsCard() {
    final enabledCount = _selectedDmsFriends.where((f) => f.enabled).length;
    final canAddMore = _selectedDmsFriends.length < _maxDmsFriends;

    return _buildSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'اصدقاء نداء الاستغاثة (حتى 10 اصدقاء)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'مفعّل: $enabledCount من ${_selectedDmsFriends.length} • من قائمة اصدقائك فقط',
                      style: const TextStyle(
                        color: _accentTeal,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _surfaceColor,
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: (_isLoadingRoster || !canAddMore)
                    ? null
                    : () => unawaited(_openPickFriendFromRosterDialog()),
                icon: const Icon(Icons.person_add, size: 17, color: _accentTeal),
                label: const Text(
                  'اضافة',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_selectedDmsFriends.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'لم تقم باختيار اصدقاء بعد. اضغط اضافة لاختيار صديق من قائمة اصدقائك (بحد اقصى 10 اصدقاء) ويمكنك غلق الميزة عن اي منهم.',
                style: TextStyle(color: Colors.white54, fontSize: 12.5, height: 1.45),
              ),
            )
          else
            ..._selectedDmsFriends.map(
              (friend) => Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _surfaceColor,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: friend.enabled
                        ? _accentTeal.withValues(alpha: 0.35)
                        : Colors.white10,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            friend.friendName,
                            style: TextStyle(
                              color: friend.enabled ? Colors.white : Colors.white54,
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${friend.friendId} • ${friend.enabled ? "مفعّل" : "مغلق"}',
                            style: TextStyle(
                              color: friend.enabled
                                  ? _accentTeal
                                  : _accentAmber,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: friend.enabled,
                      activeTrackColor: _accentTeal.withValues(alpha: 0.45),
                      thumbColor: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.selected)
                            ? _accentTeal
                            : Colors.grey,
                      ),
                      onChanged: (val) =>
                          _toggleFriendEnabled(friend.friendId, val),
                    ),
                    IconButton(
                      tooltip: 'ازالة من القائمة',
                      icon: const Icon(
                        Icons.delete_outline,
                        color: _accentRed,
                        size: 20,
                      ),
                      onPressed: () => _removeFriendFromDms(friend.friendId),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDetailRow({
    required String label,
    required String value,
    Color valueColor = Colors.white,
    bool selectable = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          selectable
              ? SelectableText(
                  value,
                  style: TextStyle(
                    color: valueColor,
                    fontSize: 13,
                    height: 1.45,
                  ),
                )
              : Text(
                  value,
                  style: TextStyle(
                    color: valueColor,
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
        ],
      ),
    );
  }

  Widget _buildLiveMapCard() {
    final destPoint = _resolveEmergencyDestination();
    final LatLng center = destPoint ?? _fallbackCenter;

    final markers = <Marker>[];
    if (destPoint != null) {
      markers.add(
        Marker(
          point: destPoint,
          width: 44,
          height: 44,
          child: const Icon(
            Icons.location_on,
            color: _accentRed,
            size: 38,
          ),
        ),
      );
    }
    if (_responderPosition != null) {
      markers.add(
        Marker(
          point: _responderPosition!,
          width: 40,
          height: 40,
          child: const Icon(
            Icons.person_pin_circle,
            color: _accentTeal,
            size: 34,
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white10),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'الخريطة المباشرة والمسافة والطريق',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _locationStatus,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  decoration: BoxDecoration(
                    color: _surfaceColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: TextButton.icon(
                    onPressed: _isFetchingLocation
                        ? null
                        : () => unawaited(_refreshLocation()),
                    icon: const Icon(
                      Icons.my_location,
                      size: 16,
                      color: _accentTeal,
                    ),
                    label: const Text(
                      'تحديث',
                      style: TextStyle(color: Colors.white, fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          ClipRRect(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 220,
                  child: FlutterMap(
                    mapController: _mapController,
                    options: MapOptions(
                      initialCenter: center,
                      initialZoom: destPoint != null ? 14.5 : 12.0,
                    ),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.example.elnaseh_app',
                      ),
                      if (_routePoints.isNotEmpty)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: _routePoints,
                              strokeWidth: 4.5,
                              color: _accentTeal,
                            ),
                          ],
                        ),
                      if (markers.isNotEmpty) MarkerLayer(markers: markers),
                    ],
                  ),
                ),
                Container(
                  color: _surfaceColor,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _routeSummaryText,
                        style: TextStyle(
                          color: _straightDistanceMeters != null
                              ? _accentTeal
                              : Colors.white70,
                          fontSize: 12.5,
                          height: 1.45,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_routeDistanceMeters != null &&
                          _straightDistanceMeters != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'الطريق الحقيقي: ${_formatDistanceText(_routeDistanceMeters!)} - المباشر: ${_formatDistanceText(_straightDistanceMeters!)}${_routeDurationSeconds != null ? ' - الوقت: ${_formatTravelDuration(_routeDurationSeconds!)}' : ''}',
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 11.5),
                        ),
                      ],
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _cardColor,
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white12),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: _isLoadingRoute
                            ? null
                            : () => unawaited(_calculateRealDistanceAndRoute()),
                        icon: const Icon(Icons.alt_route,
                            size: 18, color: _accentAmber),
                        label: Text(
                          _isLoadingRoute
                              ? 'جاري حساب المسافة والطريق'
                              : 'رسم الطريق وحساب المسافة من موقعي',
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDurationChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          color: selected ? _bgColor : Colors.white,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
          fontSize: 13,
        ),
      ),
      selected: selected,
      selectedColor: _accentTeal,
      backgroundColor: _surfaceColor,
      side: BorderSide(
        color: selected ? _accentTeal : Colors.white12,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      onSelected: (_) => onTap(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusColor = !_isEnabled
        ? Colors.white54
        : (_isInPreAlert ? _accentRed : _accentTeal);

    return Scaffold(
      backgroundColor: _bgColor,
      appBar: AppBar(
        backgroundColor: _cardColor,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'مراقبة عدم التفاعل',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (_isAlertSoundAndFlashActive)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                tooltip: 'ايقاف التنبيهات الصوتية والفلاش',
                icon: const Icon(Icons.volume_off, color: _accentAmber),
                onPressed: _muteActiveAlertsNow,
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            _buildSectionCard(
              borderColor: statusColor.withValues(alpha: 0.45),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _isEnabled
                                  ? 'الخدمة مفعلة'
                                  : 'الخدمة متوقفة بالكامل',
                              style: TextStyle(
                                color: statusColor,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _isEnabled
                                  ? 'يعمل تلقائيا حتى لو كانت الشاشة مغلقة وبدون لمس - عدد البث: $_broadcastCount'
                                  : 'لن يتم اطلاق اي تنبيه او بث تلقائي - عدد البث: $_broadcastCount',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: _isEnabled,
                        activeTrackColor: _accentTeal.withValues(alpha: 0.45),
                        thumbColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? _accentTeal
                              : Colors.grey,
                        ),
                        onChanged: _toggleService,
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        vertical: 16, horizontal: 12),
                    decoration: BoxDecoration(
                      color: _surfaceColor,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _isInPreAlert
                            ? _accentRed.withValues(alpha: 0.5)
                            : Colors.white10,
                      ),
                    ),
                    child: Column(
                      children: [
                        Text(
                          _isInPreAlert
                              ? 'فترة الانذار المسبق قبل البث'
                              : 'الوقت المتبقي قبل الانذار',
                          style: TextStyle(
                            color: _isInPreAlert ? _accentRed : Colors.white60,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _formatDuration(_remainingSeconds),
                          style: TextStyle(
                            color: _isInPreAlert ? _accentRed : Colors.white,
                            fontSize: 42,
                            fontWeight: FontWeight.bold,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_isAlertSoundAndFlashActive) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _accentAmber,
                        side: const BorderSide(color: _accentAmber),
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _muteActiveAlertsNow,
                      icon: const Icon(Icons.volume_off),
                      label: const Text(
                        'كتم الصوت والفلاش والاهتزاز الان',
                        style: TextStyle(
                            fontSize: 13.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                  if (_isEnabled) ...[
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentTeal,
                        foregroundColor: _bgColor,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _isBroadcastingNow
                          ? null
                          : () => unawaited(_confirmAndResetImOkay()),
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text(
                        'انا بخير واعادة ضبط المؤقت',
                        style: TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (_isInPreAlert) ...[
                      const SizedBox(height: 10),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentRed,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _isBroadcastingNow ? null : _cancelPreAlert,
                        icon: const Icon(Icons.cancel_outlined),
                        label: const Text(
                          'الغاء البث الان',
                          style: TextStyle(
                              fontSize: 14.5, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white12),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () =>
                        unawaited(_openBatteryOptimizationSettings()),
                    icon: const Icon(Icons.battery_saver,
                        size: 18, color: _accentAmber),
                    label: const Text(
                      'اعدادات تحسين البطارية للتطبيق',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildDmsFriendsCard(),
            const SizedBox(height: 16),
            _buildLiveMapCard(),
            const SizedBox(height: 16),
            _buildSectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'مدة عدم التفاعل قبل الانذار',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ...[1, 5, 15, 30, 60].map(
                        (mins) => _buildDurationChip(
                          label: '$mins د',
                          selected: _timeoutSeconds == mins * 60,
                          onTap: () => _setTimeoutMinutes(mins),
                        ),
                      ),
                      _buildDurationChip(
                        label: 'يوم',
                        selected: _timeoutSeconds == 24 * 60 * 60,
                        onTap: () =>
                            _setTimeoutMinutes(24 * 60, customLabel: 'يوم'),
                      ),
                      _buildDurationChip(
                        label: '3 ايام',
                        selected: _timeoutSeconds == 3 * 24 * 60 * 60,
                        onTap: () => _setTimeoutMinutes(3 * 24 * 60,
                            customLabel: '3 ايام'),
                      ),
                      _buildDurationChip(
                        label: '7 ايام',
                        selected: _timeoutSeconds == 7 * 24 * 60 * 60,
                        onTap: () => _setTimeoutMinutes(7 * 24 * 60,
                            customLabel: '7 ايام'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildSectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'تفاصيل الموقع وبيانات الاستغاثة',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildDetailRow(
                    label: 'البلد والمدينة والمنطقة',
                    value: _placeSummaryForDisplay(),
                    valueColor: Colors.white,
                  ),
                  const Divider(color: Colors.white10, height: 10),
                  _buildDetailRow(
                    label: 'الاحداثيات والدقة',
                    value: _coordinatesSummaryForDisplay(_lastKnownPosition),
                    valueColor: _accentTeal,
                  ),
                  const Divider(color: Colors.white10, height: 10),
                  _buildDetailRow(
                    label: 'عمر القراءة واخر تحديث وحركة الجهاز',
                    value:
                        '${_formatLocationAgeText()} (اخر تحديث: $_lastUpdatedTime) - ${_movementSummaryForDisplay(_lastKnownPosition)}',
                    valueColor: Colors.white70,
                  ),
                  const Divider(color: Colors.white10, height: 10),
                  _buildDetailRow(
                    label: 'رابط الوصول للخريطة',
                    value: _mapLinkForDisplay(_lastKnownPosition),
                    valueColor: _accentAmber,
                    selectable: true,
                  ),
                  const Divider(color: Colors.white10, height: 14),
                  const Text(
                    'قالب الرسالة الثابتة عند البث',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _surfaceColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: SelectableText(
                      _buildStructuredPayload(_lastKnownPosition),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        height: 1.55,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildSectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'تنبيهات الجهاز اثناء الانذار والطوارئ',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeTrackColor: _accentTeal.withValues(alpha: 0.45),
                    thumbColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? _accentTeal
                          : Colors.grey,
                    ),
                    title: const Text(
                      'صوت تنبيه',
                      style: TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    value: _enableSound,
                    onChanged: (v) {
                      setState(() => _enableSound = v);
                      unawaited(_persistState());
                    },
                  ),
                  const Divider(color: Colors.white10, height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeTrackColor: _accentTeal.withValues(alpha: 0.45),
                    thumbColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? _accentTeal
                          : Colors.grey,
                    ),
                    title: const Text(
                      'اهتزاز',
                      style: TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    value: _enableVibration,
                    onChanged: (v) {
                      setState(() => _enableVibration = v);
                      unawaited(_persistState());
                    },
                  ),
                  const Divider(color: Colors.white10, height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeTrackColor: _accentTeal.withValues(alpha: 0.45),
                    thumbColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? _accentTeal
                          : Colors.grey,
                    ),
                    title: const Text(
                      'فلاش الكاميرا',
                      style: TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    value: _enableFlash,
                    onChanged: (v) {
                      setState(() => _enableFlash = v);
                      unawaited(_persistState());
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _buildSectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'سجل الحالة',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_logs.isEmpty)
                    const Text(
                      'لا توجد احداث مسجلة بعد.',
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    )
                  else
                    Container(
                      constraints: const BoxConstraints(maxHeight: 180),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _surfaceColor,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: _logs.length,
                        itemBuilder: (context, index) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2.5),
                            child: Text(
                              _logs[index],
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          );
                        },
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
