import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../crypto_helper.dart' hide MeshPacket;
import '../database_helper.dart';
import '../models/mesh_packet.dart';
import '../security/mesh_crypto.dart';
import '../security/secure_mesh_key_manager.dart';
import '../security/trust_store.dart';
import 'dead_mans_switch_screen.dart';
import 'friend_sync_service.dart';

class SosMessage {
  final String id;
  final String sender;
  final int ttl;
  final String content;
  final int timestampMs;
  final String type;
  final double? lat;
  final double? lng;
  final bool isMine;

  const SosMessage({
    required this.id,
    required this.sender,
    required this.ttl,
    required this.content,
    required this.timestampMs,
    required this.type,
    this.lat,
    this.lng,
    this.isMine = false,
  });
}

class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late AnimationController _sweepController;
  late AnimationController _pulseController;

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = 'com.elnaseh.app';
  final AudioPlayer _alarmPlayer = AudioPlayer();
  final AudioPlayer _voicePlayer = AudioPlayer();
  final Battery _battery = Battery();
  final Random _rng = Random.secure();
  final FriendSyncService _friendSyncService = FriendSyncService();

  static const Color _bgDark = Color(0xFF121212);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _sosRed = Color(0xFFD32F2F);
  static const int _retentionMs = 24 * 60 * 60 * 1000;
  static const int _restartCooldownMs = 12000;
  static const int _storeForwardMaxAgeMs = 72 * 60 * 60 * 1000;
  static const int _futureClockSkewMs = 10 * 60 * 1000;
  static const int _onlinePeerStaleMs = 5 * 60 * 1000;
  static const int _ackSendCooldownMs = 4000;
  static const int _presencePingCooldownMs = 45000;
  static const int _freshLocationMaxAgeMs = 30000;
  static const int _connectTimeoutMs = 15000;
  static const int _broadcastThrottleMs = 120;
  static const int _maxBroadcastQueue = 240;
  static const int _maxSenderNameChars = 32;
  static const int _maxContentChars = 500;
  static const int _maxPendingSos = 20;
  static const int _maxVoiceBytes = 450 * 1024;
  static const int _maxVoiceCacheEntries = 32;
  static const int _maxRelayedPerEndpoint = 500;
  static const int _maxStoreForwardEntries = 180;
  static const int _maxAckedEntries = 1200;
  static const int _linkAttemptCooldownMs = 15000;

  final targets = [];
  final linkedEndpoints = [];
  final connectingEndpoints = [];
  final _connectingSinceMs = {};
  final Map<String, int> _lastLinkAttemptMs = {};
  final knownPeerIds = LinkedHashSet();
  final trustedSenderIds = LinkedHashSet();
  final processedIds = LinkedHashSet();
  final processedAckKeys = LinkedHashSet();
  final uploadedOnlineIds = LinkedHashSet();
  final ackedMessageIds = LinkedHashSet();
  final _repliedPeerIds = LinkedHashSet();
  final ackSendersByMsg = {};
  final lastAckSentMsByMsg = {};
  final locallyRelayedByEndpoint = {};
  final storeForwardQueue = {};
  final onlinePeers = {};

  final TrustStore trustMap = TrustStore(strictMode: false);

  final messageLog = [];
  final voiceCache = {};
  final pendingSos = Queue();
  final _broadcastQueue = Queue();

  StreamSubscription<QuerySnapshot>>? _firestoreSub;
  String? _activeFirestoreChannel;
  Timer? _healthTimer;
  Timer? _broadcastPumpTimer;
  Timer? _sendSoundTimer;
  Timer? _sendTorchTimer;
  Timer? _receiveRepeatTimer;
  Timer? _torchTimer;
  Timer? _overlayToastTimer;
  Timer? _uiDebounceTimer;
  OverlayEntry? _activeToastEntry;
  StreamSubscription? _posSub;
  Completer<void>? _posSubCompleter;

  bool _posSubStarting = false;
  bool _trackingStarting = false;
  bool _startingOnlineChannel = false;
  bool _isDisposed = false;
  String? _activeTempVoicePath;

  String _userName = 'مستخدم';
  String _deviceId = '';
  Uint8List? _myAvatarBytes;
  String? _sharedKey;
  String _radarVisibilityMode = 'all';
  var _allowedRadarFriendIds = [];
  int _maxTtl = 12;
  int _batteryLevel = 100;
  int _lastRestartMs = 0;
  int _lastPresencePingMs = 0;
  int _lastLocationFetchMs = 0;
  int _onlineFailStreak = 0;
  int _nextOnlineRetryAtMs = 0;
  int _healthTickCount = 0;
  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _isOnline = false;
  bool _onlineEnabled = true;
  bool _batterySaver = false;
  bool _isSending = false;
  bool _flushingStoreForward = false;
  bool _dialogOpen = false;
  bool _isShowingAlert = false;
  bool _torchOn = false;
  bool _torchBusy = false;
  bool _playingVoice = false;
  bool _fetchingLoc = false;

  // ─── هوية Ed25519 ───
  Uint8List? _ed25519Seed;
  SimpleKeyPair? _ed25519KeyPair;
  String? _ed25519PublicKeyB64;

  // ─── كاش HMAC ───
  final Map<String, String> _hmacCache = {};
  static const int _maxHmacCacheEntries = 256;

  Position? _myPosition;
  LatLng? _trackedPoint;
  String? _trackedName;
  double? _lastDistanceMeters;
  String _moveTrend = 'بانتظار احداثيات الموقع';

  bool get _canUpdateUi => !_isDisposed && mounted;

  bool get _hasActiveKey =>
      _sharedKey != null && CryptoHelper.isValidKeyLength(_sharedKey!);

  bool get _isFirebaseReady {
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _scheduleUiUpdate({int delayMs = 60}) {
    if (_isDisposed) return;
    if (delayMs <= 0) {
      _uiDebounceTimer?.cancel();
      _uiDebounceTimer = null;
      if (_canUpdateUi) setState(() {});
      return;
    }
    if (_uiDebounceTimer != null && _uiDebounceTimer!.isActive) return;
    _uiDebounceTimer = Timer(Duration(milliseconds: delayMs), () {
      _uiDebounceTimer = null;
      if (_canUpdateUi) setState(() {});
    });
  }

  // ═══════════════════════════════════════════════════════════════
  //  التوقيع — النسخة المتزامنة (HMAC فقط، تحافظ على signature موجود)
  // ═══════════════════════════════════════════════════════════════

  MeshPacket _signPacket(MeshPacket pkt) {
    if (!_hasActiveKey) return pkt;
    try {
      final body = pkt.canonicalBody();
      String? hmacB64 = _hmacCache[body];
      if (hmacB64 == null) {
        final keyBytes = base64Decode(_sharedKey!);
        hmacB64 = crypto.Hmac(crypto.sha256, keyBytes)
            .convert(utf8.encode(body))
            .toString();
        while (_hmacCache.length >= _maxHmacCacheEntries) {
          _hmacCache.remove(_hmacCache.keys.first);
        }
        _hmacCache[body] = hmacB64;
      }
      return pkt.copyWith(hmac: hmacB64);
    } catch (e) {
      _logDebug('HMAC sync failed: $e');
      return pkt;
    }
  }

  Future<MeshPacket> _signPacketAsync(MeshPacket pkt) async {
    if (!_hasActiveKey) return pkt;
    final withHmac = _signPacket(pkt);

    if (_ed25519KeyPair != null && _ed25519PublicKeyB64 != null) {
      try {
        final sig = await MeshCrypto.signBody(
          pkt.canonicalBody(),
          _ed25519KeyPair!,
        );
        return withHmac.copyWith(
          signature: sig,
          publicKey: _ed25519PublicKeyB64,
        );
      } catch (e) {
        _logDebug('Ed25519 signing failed: $e');
      }
    }
    return withHmac;
  }

  void _enqueueBroadcastPacket(MeshPacket pkt) {
    if (_isDisposed ||
        !_hasActiveKey ||
        !_onlineEnabled ||
        !_isOnline ||
        !_isFirebaseReady) {
      return;
    }
    final encoded = _signPacket(pkt).encode();
    while (_broadcastQueue.length >= _maxBroadcastQueue) {
      _broadcastQueue.removeFirst();
    }
    _broadcastQueue.add(encoded);
    _ensureBroadcastPump();
  }

  void _ensureBroadcastPump() {
    if (_isDisposed) return;
    if (_broadcastPumpTimer != null && _broadcastPumpTimer!.isActive) return;
    _broadcastPumpTimer = Timer.periodic(
      const Duration(milliseconds: _broadcastThrottleMs),
      (_) {
        if (!_canUpdateUi ||
            _broadcastQueue.isEmpty ||
            !_onlineEnabled ||
            !_isOnline ||
            !_isFirebaseReady) {
          _broadcastPumpTimer?.cancel();
          _broadcastPumpTimer = null;
          return;
        }
        final payloadStr = _broadcastQueue.removeFirst();
        final pkt = MeshPacket.tryDecode(payloadStr);
        if (pkt != null) {
          final safeDocId =
              pkt.messageId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
          if (safeDocId.isNotEmpty) {
            unawaited(
              FirebaseFirestore.instance
                  .collection('radar_packets')
                  .doc(safeDocId)
                  .set(
                {
                  'channel': _activeChannelName(),
                  'packet': payloadStr,
                  'senderId': pkt.senderId,
                  'type': pkt.type,
                  'timestampMs': pkt.timestampMs,
                  'updatedAt': FieldValue.serverTimestamp(),
                },
                SetOptions(merge: true),
              ).catchError((_) {}),
            );
          }
        }
        if (_broadcastQueue.isEmpty) {
          _broadcastPumpTimer?.cancel();
          _broadcastPumpTimer = null;
        }
      },
    );
  }

  Future<void> _stopOnlineChannel() async {
    try {
      await _firestoreSub?.cancel();
    } catch (_) {}
    _firestoreSub = null;
    _activeFirestoreChannel = null;
    _isOnline = false;
  }

  void _syncSweepAnimationWithSaver() {
    if (_isDisposed) return;
    if (_batterySaver) {
      if (_sweepController.isAnimating) _sweepController.stop();
      _sweepController.value = 0.0;
      if (_pulseController.isAnimating) _pulseController.stop();
      _pulseController.value = 0.0;
    } else {
      if (!_sweepController.isAnimating) _sweepController.repeat();
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    }
  }

  Widget _buildDarkDialogShell({
    required BuildContext context,
    required Widget title,
    required Widget content,
    required actions,
    bool barrierDismissible = true,
  }) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        backgroundColor: _cardDark,
        title: title,
        content: content,
        actions: [...actions],
      ),
    );
  }

  String _truncateChars(String input, int maxChars, {String fallback = ''}) {
    final clean = input.trim();
    if (clean.isEmpty) return fallback;
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars)}..';
  }

  String _sanitizeSenderName(String raw) =>
      _truncateChars(raw, _maxSenderNameChars, fallback: 'مستخدم');

  String _sanitizeContent(String raw) =>
      _truncateChars(raw, _maxContentChars, fallback: '');

  String _generatePairingKey() {
    final bytes = [for (int i = 0; i < 32; i++) _rng.nextInt(256)];
    return base64Encode(bytes);
  }

  String _normalizeKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    String candidate = trimmed;
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.queryParameters['key'] != null) {
      candidate = uri.queryParameters['key']!.trim();
    } else if (trimmed.contains('key=')) {
      final idx = trimmed.indexOf('key=') + 4;
      final rest = trimmed.substring(idx);
      final amp = rest.indexOf('&');
      candidate = (amp == -1 ? rest : rest.substring(0, amp)).trim();
    }
    if (!CryptoHelper.isValidKeyLength(candidate)) return '';
    return base64Encode(crypto.sha256.convert(utf8.encode(candidate)).bytes);
  }

  void _logDebug(String msg) {
    if (kDebugMode) {
      debugPrint('[ElnasehRadar] $msg');
    }
  }

  String get _effectiveName =>
      _userName.trim().isEmpty ? 'مستخدم' : _userName.trim();

  String _truncateToUtf8Bytes(String input, int maxBytes) {
    if (maxBytes <= 0) return '';
    final out = StringBuffer();
    int usedBytes = 0;
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final chBytes = utf8.encode(ch).length;
      if (usedBytes + chBytes > maxBytes) break;
      out.write(ch);
      usedBytes += chBytes;
    }
    return out.toString();
  }

  String get _advName {
    final idPart = _truncateToUtf8Bytes(
      _deviceId.length > 6 ? _deviceId.substring(0, 6) : _deviceId,
      6,
    );
    if (_radarVisibilityMode == 'none') {
      return 'E_${idPart}_HID';
    }
    final prefix = 'E_${idPart}_';
    final prefixBytes = utf8.encode(prefix).length;
    final remainingBytes = max(0, 17 - prefixBytes);
    final namePart = _truncateToUtf8Bytes(_effectiveName, remainingBytes);
    return '$prefix$namePart';
  }

  bool _isPacketFreshEnough(MeshPacket pkt) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (pkt.timestampMs > now + _futureClockSkewMs) {
      _logDebug('Rejected future packet: ${pkt.messageId}');
      return false;
    }
    if ((now - pkt.timestampMs) > _storeForwardMaxAgeMs) {
      _logDebug('Rejected expired packet: ${pkt.messageId}');
      return false;
    }
    return true;
  }

  _buildExternalFriendsPayload() {
    final friendPayloadItems = [];
    for (final rawId in _allowedRadarFriendIds) {
      final cleanId = rawId.toString().trim().toUpperCase();
      if (cleanId.isNotEmpty) {
        friendPayloadItems.add({
          'id': cleanId,
          'name': cleanId,
          'radarVisible': true,
          'friendAllowedMe': true,
        });
      }
    }
    return friendPayloadItems.isEmpty ? null : friendPayloadItems;
  }

  Future<void> _syncFriendServiceIds({bool mergeIntoAllowed = false}) async {
    if (_isDisposed) return;
    try {
      _friendSyncService.updateAccountIdentity(
        accountId: 'NS-6844',
        accountName: _effectiveName,
      );
      final customList = _buildExternalFriendsPayload();
      await _friendSyncService.syncFriendsToRadar(externalFriends: customList);

      final synced = _friendSyncService.radarFriendIds;
      if (!mergeIntoAllowed || _isDisposed) return;

      final mergedIds = [];
      for (final item in _allowedRadarFriendIds) {
        final s = item.toString().trim().toUpperCase();
        if (s.isNotEmpty && !mergedIds.contains(s)) mergedIds.add(s);
      }
      for (final item in synced) {
        final s = item.toString().trim().toUpperCase();
        if (s.isNotEmpty && !mergedIds.contains(s)) mergedIds.add(s);
      }
      _allowedRadarFriendIds = [...mergedIds];
    } catch (_) {}
  }

  bool _isSenderAllowedInCurrentMode(String senderId) {
    if (_radarVisibilityMode == 'none') return false;
    if (_radarVisibilityMode == 'selected') {
      final cleanId = senderId.trim().toUpperCase();
      final isMutual = _friendSyncService.canShowMutualPeer(cleanId);
      final syncedIds = _friendSyncService.radarFriendIds;
      final inSynced = syncedIds.any(
        (id) => id.toString().trim().toUpperCase() == cleanId,
      );
      if (isMutual) {
        return _allowedRadarFriendIds.contains(cleanId) || inSynced;
      }
      if (_allowedRadarFriendIds.isEmpty && !inSynced) return false;
      return _allowedRadarFriendIds.contains(cleanId) ||
          inSynced ||
          trustedSenderIds.contains(senderId);
    }
    return true;
  }

  void _markConnecting(String id) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _connectingSinceMs[id] = now;
    if (!connectingEndpoints.contains(id)) connectingEndpoints.add(id);
  }

  void _clearConnecting(String id) {
    connectingEndpoints.remove(id);
    _connectingSinceMs.remove(id);
  }

  void _pruneStaleConnectingEndpoints() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final timedOut = [];
    _connectingSinceMs.forEach((id, startedAt) {
      if ((now - startedAt) >= _connectTimeoutMs) timedOut.add(id);
    });
    for (final id in timedOut) {
      _clearConnecting(id);
      if (!linkedEndpoints.contains(id)) {
        unawaited(Nearby().disconnectFromEndpoint(id).catchError((_) {}));
      }
    }
  }

  void _enqueuePendingSos(SosMessage msg) {
    if (pendingSos.length >= _maxPendingSos) {
      final dropped = pendingSos.removeFirst();
      _logDebug('pendingSos full, evicted ${dropped.id} for ${msg.id}');
    }
    pendingSos.add(msg);
  }

  Future<void> _deleteTempVoiceFile(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void _recordRepliedPeer(String peerId) {
    if (_repliedPeerIds.contains(peerId)) _repliedPeerIds.remove(peerId);
    while (_repliedPeerIds.length >= _maxAckedEntries) {
      _repliedPeerIds.remove(_repliedPeerIds.first);
    }
    _repliedPeerIds.add(peerId);
  }

  void _recalculateAllTargetGeo() {
    if (_isDisposed || _myPosition == null) return;
    bool changed = false;
    for (final t in targets) {
      final pt = t['point'] as LatLng?;
      if (pt != null) {
        final newDist = Geolocator.distanceBetween(
          _myPosition!.latitude,
          _myPosition!.longitude,
          pt.latitude,
          pt.longitude,
        );
        final newBearing = Geolocator.bearingBetween(
          _myPosition!.latitude,
          _myPosition!.longitude,
          pt.latitude,
          pt.longitude,
        );
        final oldDist = t['dist'] as double?;
        final oldBearing = t['bearing'] as double?;
        if (oldDist == null ||
            (oldDist - newDist).abs() >= 2.0 ||
            oldBearing == null ||
            (oldBearing - newBearing).abs() >= 3.0) {
          t['dist'] = newDist;
          t['bearing'] = newBearing;
          changed = true;
        }
      }
    }
    if (changed) {
      _recomputeAngles();
      _scheduleUiUpdate();
    }
  }

  void _pruneStaleOnlinePeers() {
    if (_isDisposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final staleIds = [];
    onlinePeers.forEach((peerId, info) {
      final seenMs = (info['seenMs'] as int?) ?? 0;
      if ((now - seenMs) > _onlinePeerStaleMs) staleIds.add(peerId);
    });
    if (staleIds.isEmpty) return;
    bool clearedTracked = false;
    for (final id in staleIds) {
      final staleName =
          _sanitizeSenderName((onlinePeers[id]?['name'] ?? '').toString());
      onlinePeers.remove(id);
      targets.removeWhere((t) => t['id'] == 'online_$id');
      if (staleName.isNotEmpty && _trackedName == staleName) {
        _trackedName = null;
        _trackedPoint = null;
        _lastDistanceMeters = null;
        _moveTrend = 'انتهت صلاحية تتبع الهدف';
        clearedTracked = true;
      }
    }
    if (clearedTracked) {
      unawaited(_posSub?.cancel());
      _posSub = null;
    }
    _recomputeAngles();
    _scheduleUiUpdate(delayMs: 0);
  }

  Future<void> _setTorchSafe(bool enable) async {
    if (_torchBusy) return;
    _torchBusy = true;
    try {
      if (enable) {
        await TorchLight.enableTorch();
        _torchOn = true;
      } else {
        await TorchLight.disableTorch();
        _torchOn = false;
      }
    } catch (_) {
    } finally {
      _torchBusy = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    _voicePlayer.onPlayerComplete.listen((_) {
      final path = _activeTempVoicePath;
      _activeTempVoicePath = null;
      unawaited(_deleteTempVoiceFile(path));
      if (_canUpdateUi) setState(() => _playingVoice = false);
    });
    unawaited(_initAll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _canUpdateUi) {
      _onlineFailStreak = 0;
      _nextOnlineRetryAtMs = 0;
      unawaited(_refreshBattery());
      if (!_hasFreshLocation()) {
        unawaited(_fetchLocation(forceFresh: true));
      }
      if (_onlineEnabled && _hasActiveKey && !_isOnline) {
        unawaited(_startOnlineChannel(force: true));
      } else if (_isOnline) {
        _sendPresencePing(force: true);
      }
      unawaited(_flushStoreForward());
    }
  }

  // ═══════════════════════════════════════════════════════════════
  //  هوية Ed25519
  // ═══════════════════════════════════════════════════════════════

  Future<void> _initEd25519Identity() async {
    if (_isDisposed) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedSeed = prefs.getString('ed25519Seed');

      if (savedSeed != null && savedSeed.isNotEmpty) {
        try {
          final bytes = base64Decode(savedSeed);
          if (bytes.length == 32) {
            _ed25519Seed = Uint8List.fromList(bytes);
          }
        } catch (_) {
          _ed25519Seed = null;
        }
      }

      _ed25519Seed ??= MeshCrypto.generateSeed();
      await prefs.setString('ed25519Seed', base64Encode(_ed25519Seed!));

      _ed25519KeyPair = await MeshCrypto.loadIdentity(seed: _ed25519Seed!);
      _ed25519PublicKeyB64 =
          await MeshCrypto.publicKeyBase64(_ed25519KeyPair!);

      _logDebug('Ed25519 identity ready: $_ed25519PublicKeyB64');
    } catch (e) {
      _logDebug('Failed to init Ed25519: $e');
      _ed25519Seed = null;
      _ed25519KeyPair = null;
      _ed25519PublicKeyB64 = null;
    }
  }

  Future<void> _loadIdentityProfile() async {
    if (_isDisposed) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/elnaseh_audience_identity.json');
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final name = (decoded['displayName'] ?? '').toString().trim();
            if (name.isNotEmpty) _userName = name;

            final avatarRaw =
                (decoded['avatarBase64'] ?? '').toString().trim();
            if (avatarRaw.isNotEmpty) {
              try {
                final clean = avatarRaw.contains(',')
                    ? avatarRaw.split(',').last
                    : avatarRaw;
                final bytes = base64Decode(clean);
                if (bytes.isNotEmpty && bytes.length <= 1500000) {
                  _myAvatarBytes = bytes;
                }
              } catch (_) {
                _myAvatarBytes = null;
              }
            }

            final savedMode =
                (decoded['radarVisibilityMode'] ?? '').toString().trim();
            if (savedMode == 'all' ||
                savedMode == 'selected' ||
                savedMode == 'none') {
              _radarVisibilityMode = savedMode;
            }

            final rawAllowed = decoded['allowedRadarFriendIds'];
            if (rawAllowed != null) {
              _allowedRadarFriendIds = [
                for (final e in (rawAllowed as Iterable))
                  if (e.toString().trim().isNotEmpty)
                    e.toString().trim().toUpperCase(),
              ];
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveVisibilityProfile({
    required String mode,
    required allowedIds,
  }) async {
    _radarVisibilityMode = mode;
    _allowedRadarFriendIds = [
      for (final e in (allowedIds as Iterable))
        if (e.toString().trim().isNotEmpty) e.toString().trim().toUpperCase(),
    ];
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('radarVisibilityMode', _radarVisibilityMode);
      await prefs.setStringList(
          'allowedRadarFriendIds', [..._allowedRadarFriendIds]);

      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/elnaseh_audience_identity.json');
      var map = {};
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) map = Map.from(decoded);
        }
      }
      map['radarVisibilityMode'] = _radarVisibilityMode;
      map['allowedRadarFriendIds'] = _allowedRadarFriendIds;
      await file.writeAsString(jsonEncode(map), flush: true);
    } catch (_) {}
  }

  bool _canBroadcastPresenceToTarget() {
    if (_radarVisibilityMode == 'none') return false;
    return _radarVisibilityMode == 'all' || _radarVisibilityMode == 'selected';
  }

  String _visibilityModeLabel(String mode) {
    switch (mode) {
      case 'none':
        return 'مخفي بالكامل';
      case 'selected':
        return 'أصدقاء محددون (${_allowedRadarFriendIds.length})';
      case 'all':
      default:
        return 'ظاهر للجميع';
    }
  }

  Future<void> _initAll() async {
    if (_isDisposed) return;
    final prefs = await SharedPreferences.getInstance();
    if (_isDisposed) return;
    _userName = (prefs.getString('userName') ?? 'مستخدم').trim();
    if (_userName.isEmpty) _userName = 'مستخدم';
    await _loadIdentityProfile();
    if (_isDisposed) return;

    final prefMode = (prefs.getString('radarVisibilityMode') ?? '').trim();
    if (prefMode == 'all' || prefMode == 'selected' || prefMode == 'none') {
      _radarVisibilityMode = prefMode;
    }
    final prefAllowed = prefs.getStringList('allowedRadarFriendIds');
    if (prefAllowed != null && prefAllowed.isNotEmpty) {
      _allowedRadarFriendIds = [
        for (final e in prefAllowed)
          if (e.toString().trim().isNotEmpty)
            e.toString().trim().toUpperCase(),
      ];
    }

    await _syncFriendServiceIds(mergeIntoAllowed: true);
    if (_isDisposed) return;

    _deviceId = prefs.getString('deviceId') ?? const Uuid().v4();
    await prefs.setString('deviceId', _deviceId);
    if (_isDisposed) return;

    await _initEd25519Identity();
    if (_isDisposed) return;

    _sharedKey = await SecureMeshKeyManager.loadKey();
    if (_isDisposed) return;

    if (_sharedKey == null) {
      final legacy = (prefs.getString('pairedMeshKey') ?? '').trim();
      if (legacy.isNotEmpty && CryptoHelper.isValidKeyLength(legacy)) {
        _sharedKey = legacy;
        try {
          await SecureMeshKeyManager.saveKey(legacy);
          await prefs.remove('pairedMeshKey');
        } catch (_) {}
      }
    }

    _maxTtl = max(10, prefs.getInt('maxTtl') ?? 12);
    _onlineEnabled = prefs.getBool('onlineRadarEnabled') ?? true;
    _batterySaver = prefs.getBool('batterySaver') ?? false;
    _syncSweepAnimationWithSaver();

    await _refreshBattery();
    if (_isDisposed) return;
    _pruneOldMessages();
    _pruneStoreForward();

    await [
      Permission.location,
      Permission.locationWhenInUse,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
      Permission.microphone,
    ].request();
    if (_isDisposed) return;

    unawaited(_fetchLocation());
    await _restartNearby(force: true);
    if (_isDisposed) return;
    if (_onlineEnabled && _hasActiveKey) {
      unawaited(_startOnlineChannel(force: true));
    }
    _startHealthTimer();
    _scheduleUiUpdate(delayMs: 0);
  }

  Future<void> _applyMeshKey(String? rawKey) async {
    if (_isDisposed) return;
    _onlineFailStreak = 0;
    _nextOnlineRetryAtMs = 0;

    if (rawKey != null && rawKey.trim().isNotEmpty) {
      final normalized = _normalizeKey(rawKey);
      if (normalized.isEmpty) {
        _showToast('المفتاح قصير أو غير صالح (16 حرفاً على الأقل)');
        return;
      }
      _sharedKey = normalized;
      try {
        await SecureMeshKeyManager.saveKey(normalized);
      } catch (e) {
        _logDebug('Failed to save secure key: $e');
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('pairedMeshKey');
      _showToast('تم تفعيل مفتاح التشفير للمدى العالمي');
    } else {
      _sharedKey = null;
      try {
        await SecureMeshKeyManager.clearKey();
      } catch (_) {}
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('pairedMeshKey');
      await _stopOnlineChannel();
      _showToast('تم إزالة مفتاح التشفير الخاص');
    }
    _hmacCache.clear();
    if (_isDisposed) return;
    _scheduleUiUpdate(delayMs: 0);
    await _restartNearby(force: true);
    if (_isDisposed) return;
    if (_onlineEnabled && _hasActiveKey) {
      unawaited(_startOnlineChannel(force: true));
    }
  }

  Future<void> _openPairingDialog() async {
    String generatedKey = _generatePairingKey();
    final pasteCtrl = TextEditingController();

    try {
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final currentInput = pasteCtrl.text.trim();
            final isShortInput = currentInput.isNotEmpty &&
                currentInput.length < CryptoHelper.recommendedKeyLength;
            final activeFingerprint =
                _hasActiveKey ? CryptoHelper.fingerprintOf(_sharedKey!) : '';

            return _buildDarkDialogShell(
              context: ctx,
              title: const Text('مفتاح التشفير والمدى العالمي',
                  style: TextStyle(color: Colors.white, fontSize: 16)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _hasActiveKey
                          ? 'الحالة: مفتاح تشفير خاص مفعل'
                          : 'الحالة: لا يوجد مفتاح مفعل',
                      style: TextStyle(
                        color: _hasActiveKey
                            ? Colors.lightGreenAccent
                            : Colors.redAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (_hasActiveKey && activeFingerprint.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'بصمة المفتاح 96 بت: $activeFingerprint',
                          style: const TextStyle(
                            color: Colors.cyanAccent,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    if (_ed25519PublicKeyB64 != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'هوية Ed25519: ${_ed25519PublicKeyB64!.substring(0, 16)}...',
                          style: const TextStyle(
                            color: Colors.greenAccent,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    const Text(
                      'ولد مفتاحاً عشوائياً جديداً لمشاركته بأمان، أو الصق مفتاحاً مشتركاً:',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _bgDark,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              generatedKey,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.cyanAccent,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'توليد مفتاح جديد',
                            icon: const Icon(Icons.autorenew,
                                color: Colors.amberAccent, size: 18),
                            onPressed: () {
                              setLocal(() {
                                generatedKey = _generatePairingKey();
                              });
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'نسخ المفتاح',
                            icon: const Icon(Icons.copy,
                                color: Colors.lightGreenAccent, size: 18),
                            onPressed: () {
                              SecureMeshKeyManager.copyWithAutoClear(
                                  generatedKey);
                              _showToast('تم نسخ المفتاح (يُمسح بعد 20 ثانية)');
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: pasteCtrl,
                      obscureText: true,
                      onChanged: (_) => setLocal(() {}),
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      decoration: InputDecoration(
                        hintText: 'الصق مفتاح التشفير هنا',
                        hintStyle: const TextStyle(color: Colors.white38),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.paste,
                              color: Colors.cyanAccent, size: 20),
                          onPressed: () async {
                            final data =
                                await Clipboard.getData('text/plain');
                            if (data?.text != null &&
                                data!.text!.trim().isNotEmpty) {
                              pasteCtrl.text = data.text!.trim();
                              setLocal(() {});
                            }
                          },
                        ),
                      ),
                    ),
                    if (isShortInput)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text(
                          'تحذير: المفتاح قصير نسبياً؛ يفضل مفتاح عشوائي أطول.',
                          style: TextStyle(
                              color: Colors.amberAccent, fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                if (_hasActiveKey)
                  TextButton(
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await _applyMeshKey(null);
                    },
                    child: const Text('إزالة المفتاح',
                        style: TextStyle(color: Colors.redAccent)),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('إلغاء',
                      style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: _royalBlue),
                  onPressed: () async {
                    final input = pasteCtrl.text.trim().isNotEmpty
                        ? pasteCtrl.text.trim()
                        : generatedKey;
                    Navigator.pop(ctx);
                    await _applyMeshKey(input);
                  },
                  child: const Text('حفظ وتفعيل',
                      style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      pasteCtrl.dispose();
    }
  }

  Future<void> _refreshBattery() async {
    if (_isDisposed) return;
    try {
      final lvl = await _battery.batteryLevel;
      if (_canUpdateUi && lvl != _batteryLevel) {
        _batteryLevel = lvl;
        _scheduleUiUpdate();
      }
    } catch (_) {}
  }

  void _pruneOldMessages() {
    final now = DateTime.now().millisecondsSinceEpoch;
    messageLog.removeWhere(
      (msg) => (now - (msg as SosMessage).timestampMs) > _retentionMs,
    );
  }

  void _recordAckedMessage(String messageId, {String? senderName}) {
    if (ackedMessageIds.contains(messageId)) {
      ackedMessageIds.remove(messageId);
    }
    while (ackedMessageIds.length >= _maxAckedEntries) {
      final removed = ackedMessageIds.first;
      ackedMessageIds.remove(removed);
      ackSendersByMsg.remove(removed);
    }
    ackedMessageIds.add(messageId);
    if (senderName != null && senderName.trim().isNotEmpty) {
      ackSendersByMsg
          .putIfAbsent(messageId, () => LinkedHashSet())
          .add(senderName);
    }
  }

  void _cacheVoice(String id, Uint8List bytes) {
    if (voiceCache.containsKey(id)) voiceCache.remove(id);
    voiceCache[id] = bytes;
    while (voiceCache.length > _maxVoiceCacheEntries) {
      voiceCache.remove(voiceCache.keys.first);
    }
  }

  LinkedHashSet _getRelayedSet(String endpointId) {
    final existing = locallyRelayedByEndpoint[endpointId];
    if (existing != null) return existing;
    final set = LinkedHashSet();
    locallyRelayedByEndpoint[endpointId] = set;
    return set;
  }

  void _recordRelayedMessage(String endpointId, String messageId) {
    final sentSet = _getRelayedSet(endpointId);
    if (sentSet.contains(messageId)) return;
    while (sentSet.length >= _maxRelayedPerEndpoint) {
      sentSet.remove(sentSet.first);
    }
    sentSet.add(messageId);
  }

  bool _hasRelayedMessage(String endpointId, String messageId) {
    return _getRelayedSet(endpointId).contains(messageId);
  }

  void _pruneStoreForward() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final expiredKeys = [];
    for (final entry in storeForwardQueue.entries) {
      final pkt = entry.value as MeshPacket;
      if (ackedMessageIds.contains(pkt.messageId) ||
          (now - pkt.timestampMs) > _storeForwardMaxAgeMs) {
        expiredKeys.add(entry.key);
      }
    }
    for (final k in expiredKeys) {
      storeForwardQueue.remove(k);
    }
  }

  void _enqueueStoreForward(MeshPacket pkt) {
    _pruneStoreForward();
    if (ackedMessageIds.contains(pkt.messageId)) return;
    while (storeForwardQueue.length >= _maxStoreForwardEntries) {
      storeForwardQueue.remove(storeForwardQueue.keys.first);
    }
    storeForwardQueue[pkt.messageId] = pkt;
  }

  Future<void> _sendBytesWithRetry(
    String endpointId,
    Uint8List raw, {
    String? relayMessageId,
    int maxAttempts = 2,
  }) async {
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      if (_isDisposed) return;
      try {
        await Nearby().sendBytesPayload(endpointId, raw);
        if (relayMessageId != null && relayMessageId.isNotEmpty) {
          _recordRelayedMessage(endpointId, relayMessageId);
        }
        return;
      } catch (_) {
        if (attempt < maxAttempts) {
          await Future.delayed(Duration(milliseconds: 220 * attempt));
        }
      }
    }
  }

  Future<void> _flushStoreForward({
    String? targetEndpoint,
    int batchSize = 10,
  }) async {
    if (_isDisposed || _flushingStoreForward) return;
    _flushingStoreForward = true;
    try {
      _pruneStoreForward();
      if (!_hasActiveKey || storeForwardQueue.isEmpty) return;

      final eps = targetEndpoint != null ? [targetEndpoint] : [...linkedEndpoints];
      int sent = 0;
      for (final rawPkt in [...storeForwardQueue.values]) {
        if (_isDisposed || sent >= batchSize) break;
        final pkt = rawPkt as MeshPacket;
        if (ackedMessageIds.contains(pkt.messageId)) {
          storeForwardQueue.remove(pkt.messageId);
          continue;
        }
        final signedPkt = _signPacket(pkt);
        for (final ep in eps) {
          _sendToSpecificEndpoint(ep.toString(), signedPkt);
        }
        if (_onlineEnabled &&
            _isFirebaseReady &&
            _isOnline &&
            !uploadedOnlineIds.contains(signedPkt.messageId)) {
          _sendToOnlineOnce(signedPkt);
        }
        sent++;
      }
    } finally {
      _flushingStoreForward = false;
    }
  }

  void _sendToSpecificEndpoint(String endpointId, MeshPacket pkt) {
    if (_isDisposed || !_hasActiveKey) return;
    if (_hasRelayedMessage(endpointId, pkt.messageId)) return;
    final signedPkt = _signPacket(pkt);
    final raw = Uint8List.fromList(utf8.encode(signedPkt.encode()));
    unawaited(
      _sendBytesWithRetry(endpointId, raw, relayMessageId: signedPkt.messageId),
    );
  }

  bool _hasFreshLocation({int maxAgeMs = _freshLocationMaxAgeMs}) {
    if (_myPosition == null || _lastLocationFetchMs <= 0) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    return (now - _lastLocationFetchMs) <= maxAgeMs;
  }

  Future<Position?> _fetchLocation({bool forceFresh = true}) async {
    if (_isDisposed) return _myPosition;
    if (!forceFresh && _hasFreshLocation()) return _myPosition;
    if (_fetchingLoc) return _myPosition;
    _fetchingLoc = true;
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled || _isDisposed) return _myPosition;

      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever ||
          _isDisposed) {
        return _myPosition;
      }

      final last = await Geolocator.getLastKnownPosition();
      if (last != null && _canUpdateUi) {
        _myPosition = last;
        _lastLocationFetchMs = last.timestamp.millisecondsSinceEpoch;
        _updateTrend(last);
        _recalculateAllTargetGeo();
        _scheduleUiUpdate();
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy:
            _batterySaver ? LocationAccuracy.medium : LocationAccuracy.high,
        timeLimit: Duration(seconds: _batterySaver ? 8 : 6),
      );
      if (_canUpdateUi) {
        _myPosition = pos;
        _lastLocationFetchMs = pos.timestamp.millisecondsSinceEpoch;
        _updateTrend(pos);
        _recalculateAllTargetGeo();
        _scheduleUiUpdate();
      }
      return pos;
    } catch (_) {
      return _myPosition;
    } finally {
      _fetchingLoc = false;
    }
  }

  void _updateTrend(Position pos) {
    if (_trackedPoint == null) return;
    final d = Geolocator.distanceBetween(
      pos.latitude,
      pos.longitude,
      _trackedPoint!.latitude,
      _trackedPoint!.longitude,
    );
    final deg = Geolocator.bearingBetween(
      pos.latitude,
      pos.longitude,
      _trackedPoint!.latitude,
      _trackedPoint!.longitude,
    );
    if (_lastDistanceMeters != null) {
      final diff = _lastDistanceMeters! - d;
      if (diff > 2.5) {
        _moveTrend =
            '${_fmtDist(d)} ${_dirName(deg)} - تقترب ناقص ${_fmtDist(diff)}';
      } else if (diff < -2.5) {
        _moveTrend =
            '${_fmtDist(d)} ${_dirName(deg)} - تبتعد زائد ${_fmtDist(diff.abs())}';
      } else {
        _moveTrend = '${_fmtDist(d)} ${_dirName(deg)} - ثابت حاليا';
      }
    } else {
      _moveTrend = '${_fmtDist(d)} - اتجاه ${_dirName(deg)}';
    }
    _lastDistanceMeters = d;
  }

  Future<void> _startTrackingTarget(String name, LatLng pt) async {
    if (_isDisposed) return;
    if (_trackingStarting) {
      _showToast('تتبع هدف آخر قيد التشغيل — انتظر لحظة');
      return;
    }
    _trackingStarting = true;
    try {
      if (_posSubStarting && _posSubCompleter != null) {
        await _posSubCompleter!.future.catchError((_) {});
      }
      if (_isDisposed) return;
      _posSubStarting = true;
      _posSubCompleter = Completer<void>();

      final bool sameTarget = _trackedName == name &&
          _trackedPoint != null &&
          (_trackedPoint!.latitude - pt.latitude).abs() < 0.00001 &&
          (_trackedPoint!.longitude - pt.longitude).abs() < 0.00001;

      _trackedName = name;
      _trackedPoint = pt;
      if (!sameTarget) {
        _lastDistanceMeters = null;
        _moveTrend = 'جاري حساب المسافة والاتجاه';
      }
      _scheduleUiUpdate();

      await _fetchLocation(forceFresh: !sameTarget);
      if (!_canUpdateUi) return;
      if (_myPosition != null) _updateTrend(_myPosition!);

      if (_posSub == null || !sameTarget) {
        await _posSub?.cancel();
        _posSub = null;
        if (!_canUpdateUi) return;
        _posSub = Geolocator.getPositionStream(
          locationSettings: LocationSettings(
            accuracy:
                _batterySaver ? LocationAccuracy.medium : LocationAccuracy.high,
            distanceFilter: _batterySaver ? 15 : 3,
          ),
        ).listen((p) {
          if (!_canUpdateUi) return;
          _myPosition = p;
          _lastLocationFetchMs = p.timestamp.millisecondsSinceEpoch;
          _updateTrend(p);
          _recalculateAllTargetGeo();
          _scheduleUiUpdate();
        });
      }
      _scheduleUiUpdate();
    } catch (_) {
    } finally {
      _posSubStarting = false;
      if (_posSubCompleter != null && !_posSubCompleter!.isCompleted) {
        _posSubCompleter!.complete();
      }
      _posSubCompleter = null;
      _trackingStarting = false;
    }
  }

  String _fmtDist(double meters) => meters < 1000
      ? '${meters.toStringAsFixed(0)} م'
      : '${(meters / 1000).toStringAsFixed(2)} كم';

  String _fmtTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  String _dirName(double deg) {
    final n = (deg + 360) % 360;
    if (n >= 337.5 || n < 22.5) return 'شمال';
    if (n < 67.5) return 'شمال شرق';
    if (n < 112.5) return 'شرق';
    if (n < 157.5) return 'جنوب شرق';
    if (n < 202.5) return 'جنوب';
    if (n < 247.5) return 'جنوب غرب';
    if (n < 292.5) return 'غرب';
    return 'شمال غرب';
  }

  Future<void> _restartNearby({bool force = false}) async {
    if (_isDisposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && (now - _lastRestartMs) < _restartCooldownMs) return;
    _lastRestartMs = now;

    try {
      await Nearby().stopAdvertising().catchError((_) {});
      await Nearby().stopDiscovery().catchError((_) {});
      await Nearby().stopAllEndpoints().catchError((_) {});
    } catch (_) {}
    if (_isDisposed) return;
    linkedEndpoints.clear();
    connectingEndpoints.clear();
    _connectingSinceMs.clear();
    _lastLinkAttemptMs.clear();
    locallyRelayedByEndpoint.clear();
    _isAdvertising = false;
    _isScanning = false;

    if (_canBroadcastPresenceToTarget() && !_isDisposed) {
      try {
        await Nearby().startAdvertising(
          _advName,
          strategy,
          onConnectionInitiated: _onConnectInit,
          onConnectionResult: _onConnectResult,
          onDisconnected: _onDisconnect,
          serviceId: serviceId,
        );
        _isAdvertising = true;
      } catch (_) {}
    }

    await Future.delayed(const Duration(milliseconds: 350));
    if (_isDisposed) return;

    try {
      await Nearby().startDiscovery(
        _advName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (_isDisposed || svcId != serviceId) return;
          final existed = targets.any((t) => t['id'] == id);
          final peerName = name.contains('_') ? name.split('_').last : name;
          final cleanName = _sanitizeSenderName(peerName);
          _upsertPeer(id: id, name: cleanName, connected: false);
          if (!existed) {
            _logDebug('Found peer: $cleanName ($id)');
            _addTrust(cleanName, 'قريب', 70, 'مكتشف قريبا', null, senderId: id);
            HapticFeedback.selectionClick();
            _showToast('تم العثور على جهاز قريب: $cleanName');
          }
          _requestLinkThrottled(id);
        },
        onEndpointLost: (id) {
          if (_isDisposed || id == null) return;
          _logDebug('Lost peer: $id');
          if (linkedEndpoints.contains(id)) {
            final idx = targets.indexWhere((t) => t['id'] == id);
            if (idx != -1) {
              targets[idx]['connected'] = false;
            }
          } else {
            targets.removeWhere((t) => t['id'] == id);
          }
          linkedEndpoints.remove(id);
          _clearConnecting(id);
          _lastLinkAttemptMs.remove(id);
          locallyRelayedByEndpoint.remove(id);
          _recomputeAngles();
          _scheduleUiUpdate();
        },
        serviceId: serviceId,
      );
      _isScanning = true;
    } catch (_) {}

    _scheduleUiUpdate();
  }

  int _computeBackoffDelayMs() {
    final exp = min(_onlineFailStreak, 6);
    return min(300000, 8000 * (1 << exp));
  }

  void _startHealthTimer() {
    _healthTimer?.cancel();
    if (_isDisposed) return;
    _healthTickCount = 0;
    final sec = _batterySaver ? 10 : 6;
    _healthTimer = Timer.periodic(Duration(seconds: sec), (_) async {
      if (!_canUpdateUi) {
        _healthTimer?.cancel();
        _healthTimer = null;
        return;
      }
      _healthTickCount++;
      _pruneStaleConnectingEndpoints();
      await _refreshBattery();
      if (!_canUpdateUi) return;
      _pruneOldMessages();
      _pruneStaleOnlinePeers();
      await _flushStoreForward();
      if (!_canUpdateUi) return;

      if (_onlineEnabled && _hasActiveKey && _isFirebaseReady) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (!_isOnline && now >= _nextOnlineRetryAtMs) {
          unawaited(_startOnlineChannel());
        } else if (_isOnline) {
          _sendPresencePing();
        }
      }

      final shouldCycleMesh =
          !_batterySaver && targets.length >= 6 && (_healthTickCount % 12 == 0);
      if ((!_isAdvertising && _canBroadcastPresenceToTarget()) ||
          !_isScanning ||
          shouldCycleMesh) {
        await _restartNearby(force: shouldCycleMesh);
        if (!_canUpdateUi) return;
      }
      for (final t in [...targets]) {
        if (_isDisposed) return;
        final id = t['id'] as String;
        if (!id.startsWith('online_') && !linkedEndpoints.contains(id)) {
          _requestLinkThrottled(id);
        }
      }
      _scheduleUiUpdate();
    });
  }

  void _recomputeAngles() {
    for (int i = 0; i < targets.length; i++) {
      final t = targets[i];
      final bearing = t['bearing'] as double?;
      if (bearing != null) {
        t['angle'] = (bearing - 90.0) * (pi / 180.0);
      } else {
        final idStr = (t['id'] ?? '').toString();
        final hash = idStr.hashCode.abs();
        t['angle'] = ((hash % 360) * pi / 180.0) - pi / 2;
      }
      t['radius'] = 112.0;
    }
  }

  void _upsertPeer({
    required String id,
    required String name,
    required bool connected,
    double? distMeters,
    double? bearingDeg,
    LatLng? point,
    bool isOnlinePeer = false,
    bool deferUi = true,
  }) {
    if (_isDisposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final safeName = _sanitizeSenderName(name);
    final idx = targets.indexWhere((t) => t['id'] == id);
    if (idx == -1) {
      targets.add({
        'id': id,
        'name': safeName,
        'connected': connected,
        'dist': distMeters,
        'bearing': bearingDeg,
        'point': point,
        'isOnline': isOnlinePeer,
        'lastSeenMs': now,
        'angle': 0.0,
        'radius': 112.0,
      });
    } else {
      final t = targets[idx];
      final previousOnline = (t['isOnline'] as bool?) ?? false;
      t['name'] = safeName;
      t['connected'] = connected;
      t['isOnline'] = isOnlinePeer || previousOnline;
      t['lastSeenMs'] = now;
      if (distMeters != null) t['dist'] = distMeters;
      if (bearingDeg != null) t['bearing'] = bearingDeg;
      if (point != null) t['point'] = point;
    }
    _recomputeAngles();
    if (deferUi) {
      _scheduleUiUpdate();
    } else if (_canUpdateUi) {
      setState(() {});
    }
  }

  void _addTrust(
    String name,
    String source,
    int score,
    String status,
    LatLng? pt, {
    String senderId = '',
    AuthLevel authLevel = AuthLevel.legacy,
  }) {
    final safeName = _sanitizeSenderName(name);
    final targetId = senderId.isEmpty ? safeName : senderId;
    trustMap.record(
      senderId: targetId,
      displayName: safeName,
      authLevel: authLevel,
      score: score,
      status: status,
    );
  }

  void _onConnectInit(String id, ConnectionInfo info) async {
    if (_isDisposed ||
        _radarVisibilityMode == 'none' ||
        !_canBroadcastPresenceToTarget()) {
      _clearConnecting(id);
      unawaited(Nearby().disconnectFromEndpoint(id).catchError((_) {}));
      return;
    }
    if (linkedEndpoints.contains(id)) {
      _clearConnecting(id);
      return;
    }
    _markConnecting(id);
    knownPeerIds.add(id);
    final existed = targets.any((t) => t['id'] == id);
    final peerName = info.endpointName.contains('_')
        ? info.endpointName.split('_').last
        : info.endpointName;
    final cleanName = _sanitizeSenderName(peerName);
    _upsertPeer(id: id, name: cleanName, connected: false);
    if (!existed) {
      _addTrust(cleanName, 'قريب', 70, 'مكتشف قريبا', null, senderId: id);
      HapticFeedback.selectionClick();
      _showToast('تم العثور على جهاز قريب: $cleanName');
    }
    try {
      await Nearby().acceptConnection(
        id,
        onPayLoadRecieved: (epId, payload) {
          if (_isDisposed) return;
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            _onBytes(epId, payload.bytes!, isLocal: true);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (_) {
      _clearConnecting(id);
    }
  }

  void _onConnectResult(String id, Status status) {
    if (_isDisposed) return;
    _clearConnecting(id);
    final idx = targets.indexWhere((t) => t['id'] == id);
    final name = idx != -1
        ? _sanitizeSenderName(targets[idx]['name'] as String)
        : 'مستخدم';
    if (status == Status.CONNECTED) {
      knownPeerIds.add(id);
      if (!linkedEndpoints.contains(id)) linkedEndpoints.add(id);
      locallyRelayedByEndpoint.putIfAbsent(id, () => LinkedHashSet());
      _upsertPeer(id: id, name: name, connected: true);
      _addTrust(name, 'قريب', 92, 'متصل قريبا', null, senderId: id);
      _sendPresencePing(targetEndpoint: id);
      unawaited(_flushStoreForward(targetEndpoint: id));
    } else {
      linkedEndpoints.remove(id);
      _upsertPeer(id: id, name: name, connected: false);
    }
  }

  void _onDisconnect(String id) {
    if (_isDisposed) return;
    _clearConnecting(id);
    linkedEndpoints.remove(id);
    locallyRelayedByEndpoint.remove(id);
    String? disconnectedName;
    final idx = targets.indexWhere((t) => t['id'] == id);
    if (idx != -1) {
      disconnectedName =
          _sanitizeSenderName((targets[idx]['name'] ?? '').toString());
      targets[idx]['connected'] = false;
    }
    if (disconnectedName != null &&
        disconnectedName.isNotEmpty &&
        _trackedName == disconnectedName) {
      _trackedName = null;
      _trackedPoint = null;
      _lastDistanceMeters = null;
      _moveTrend = 'تم فصل الجهاز المتتبع';
      unawaited(_posSub?.cancel());
      _posSub = null;
    }
    _scheduleUiUpdate();
  }

  void _requestLink(String id) {
    if (_isDisposed || id.startsWith('online_')) return;
    if (linkedEndpoints.contains(id) || connectingEndpoints.contains(id)) return;
    _markConnecting(id);
    Nearby()
        .requestConnection(
      _advName,
      id,
      onConnectionInitiated: _onConnectInit,
      onConnectionResult: _onConnectResult,
      onDisconnected: _onDisconnect,
    )
        .catchError((_) {
      _clearConnecting(id);
    });
  }

  void _requestLinkThrottled(String id) {
    if (_isDisposed || id.startsWith('online_')) return;
    if (linkedEndpoints.contains(id) || connectingEndpoints.contains(id)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = _lastLinkAttemptMs[id] ?? 0;
    if ((now - prev) < _linkAttemptCooldownMs) return;
    _lastLinkAttemptMs[id] = now;
    _requestLink(id);
  }

  String _activeChannelName() {
    final base =
        _hasActiveKey ? CryptoHelper.channelIdOf(_sharedKey!) : 'default';
    return 'elnaseh_radar_global_$base';
  }

  Future<void> _sendPresencePing({
    String? targetEndpoint,
    bool force = false,
  }) async {
    if (_isDisposed || !_hasActiveKey || !_canBroadcastPresenceToTarget()) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force &&
        targetEndpoint == null &&
        (now - _lastPresencePingMs) < _presencePingCooldownMs) {
      return;
    }
    if (targetEndpoint == null) _lastPresencePingMs = now;

    final rawPing = MeshPacket(
      messageId: 'ping_${_deviceId}_$now',
      senderId: _deviceId,
      senderName: _sanitizeSenderName(_effectiveName),
      targetId: 'ALL',
      ttl: 1,
      type: 'PING',
      timestampMs: now,
      encryptedPayload: CryptoHelper.encrypt('PING', _sharedKey!),
      lat: _batterySaver ? null : _myPosition?.latitude,
      lng: _batterySaver ? null : _myPosition?.longitude,
    );
    final ping = await _signPacketAsync(rawPing);
    if (_isDisposed) return;

    if (targetEndpoint != null) {
      final raw = Uint8List.fromList(utf8.encode(ping.encode()));
      unawaited(_sendBytesWithRetry(targetEndpoint, raw, maxAttempts: 1));
      return;
    }
    if (_onlineEnabled && _isFirebaseReady && _isOnline) {
      _enqueueBroadcastPacket(ping);
    }
  }

  Future<void> _startOnlineChannel({bool force = false}) async {
    if (_isDisposed ||
        !_onlineEnabled ||
        !_hasActiveKey ||
        _startingOnlineChannel) {
      return;
    }
    if (!_isFirebaseReady) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now < _nextOnlineRetryAtMs) return;
    _startingOnlineChannel = true;
    try {
      final channelName = _activeChannelName();
      if (!force &&
          _firestoreSub != null &&
          _activeFirestoreChannel == channelName) {
        _isOnline = true;
        return;
      }

      await _stopOnlineChannel();
      if (_isDisposed) return;

      _activeFirestoreChannel = channelName;
      _firestoreSub = FirebaseFirestore.instance
          .collection('radar_packets')
          .where('channel', isEqualTo: channelName)
          .snapshots()
          .listen(
        (snap) {
          if (!_canUpdateUi || !_onlineEnabled || !_hasActiveKey) return;
          _isOnline = true;
          _onlineFailStreak = 0;
          _nextOnlineRetryAtMs = 0;

          for (final change in snap.docChanges) {
            if (change.type == DocumentChangeType.removed) continue;
            final data = change.doc.data();
            if (data == null) continue;
            final raw = data['packet'];
            if (raw is String && raw.isNotEmpty) {
              final pkt = MeshPacket.tryDecode(raw);
              if (pkt == null || pkt.senderId == _deviceId) continue;
              if (pkt.type != 'PING' &&
                  pkt.type != 'ACK' &&
                  processedIds.contains(pkt.messageId)) {
                continue;
              }
              _handlePacket(pkt, fromEpId: null);
            }
          }
          _scheduleUiUpdate();
        },
        onError: (_) {
          if (!_canUpdateUi) return;
          _isOnline = false;
          _onlineFailStreak++;
          _nextOnlineRetryAtMs =
              DateTime.now().millisecondsSinceEpoch + _computeBackoffDelayMs();
          _scheduleUiUpdate();
        },
      );

      _isOnline = true;
      _onlineFailStreak = 0;
      _nextOnlineRetryAtMs = 0;
      unawaited(_sendPresencePing(force: true));
      unawaited(_flushStoreForward());
      _scheduleUiUpdate();
    } catch (_) {
      _isOnline = false;
      _onlineFailStreak++;
      _nextOnlineRetryAtMs =
          DateTime.now().millisecondsSinceEpoch + _computeBackoffDelayMs();
    } finally {
      _startingOnlineChannel = false;
    }
  }

  void _onBytes(String fromId, Uint8List bytes, {required bool isLocal}) {
    if (_isDisposed || !_hasActiveKey) return;
    if (bytes.isEmpty || bytes.length > MeshPacket.maxRawPacketBytes) return;
    try {
      final pkt = MeshPacket.tryDecode(utf8.decode(bytes));
      if (pkt != null) _handlePacket(pkt, fromEpId: isLocal ? fromId : null);
    } catch (_) {}
  }

  String? _packPayload(String text, {Uint8List? voice}) {
    final key = _sharedKey;
    if (key == null || key.isEmpty) return null;
    final map = {
      'text': text,
      if (voice != null) 'voice': base64Encode(voice),
    };
    return CryptoHelper.encrypt(jsonEncode(map), key);
  }

  ({String text, Uint8List? voice})? _unpackPayload(String enc) {
    final key = _sharedKey;
    if (key == null || key.isEmpty) return null;
    final plain = CryptoHelper.decrypt(enc, key);
    if (plain == null) {
      _logDebug('Decrypt failed with active key');
      return null;
    }
    try {
      final d = jsonDecode(plain);
      if (d is Map) {
        final txt = _sanitizeContent((d['text'] ?? '').toString());
        Uint8List? v;
        final rawV = d['voice'];
        if (rawV is String && rawV.isNotEmpty && rawV.length <= 600000) {
          final decodedV = base64Decode(rawV);
          if (decodedV.length <= _maxVoiceBytes) {
            v = decodedV;
          } else {
            _logDebug('Skipped oversized voice payload');
          }
        }
        return (text: txt, voice: v);
      }
    } catch (_) {}
    return (text: _sanitizeContent(plain), voice: null);
  }

  void _markProcessed(String id) {
    if (processedIds.contains(id)) {
      processedIds.remove(id);
      processedIds.add(id);
      return;
    }
    while (processedIds.length >= 2400) {
      processedIds.remove(processedIds.first);
    }
    processedIds.add(id);
  }

  bool _markAckProcessed(String messageId, String ackSenderId) {
    final key = '${messageId}_$ackSenderId';
    if (processedAckKeys.contains(key)) return false;
    if (processedAckKeys.length >= 2400) {
      processedAckKeys.remove(processedAckKeys.first);
    }
    processedAckKeys.add(key);
    return true;
  }

  void _markUploadedOnline(String id) {
    if (uploadedOnlineIds.contains(id)) {
      uploadedOnlineIds.remove(id);
      uploadedOnlineIds.add(id);
      return;
    }
    while (uploadedOnlineIds.length >= 2400) {
      uploadedOnlineIds.remove(uploadedOnlineIds.first);
    }
    uploadedOnlineIds.add(id);
  }

  void _sendToLocalPeers(MeshPacket pkt, {String? skipEpId}) {
    if (_isDisposed || !_hasActiveKey) return;
    final signedPkt = _signPacket(pkt);
    final raw = Uint8List.fromList(utf8.encode(signedPkt.encode()));
    for (final epStr in [...linkedEndpoints]) {
      if (epStr != skipEpId) {
        unawaited(
          _sendBytesWithRetry(epStr.toString(), raw,
              relayMessageId: signedPkt.messageId),
        );
      }
    }
  }

  void _sendToOnlineOnce(MeshPacket pkt) {
    if (_isDisposed ||
        !_hasActiveKey ||
        !_onlineEnabled ||
        !_isFirebaseReady ||
        !_isOnline) {
      return;
    }
    if (uploadedOnlineIds.contains(pkt.messageId)) return;
    _markUploadedOnline(pkt.messageId);
    _enqueueBroadcastPacket(pkt);
  }

  Future<void> _sendAckToSender(
    MeshPacket ack, {
    required String originalMessageId,
    String? incomingEpId,
  }) async {
    if (_isDisposed || !_hasActiveKey) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final prevMs = lastAckSentMsByMsg[originalMessageId];
    if (prevMs != null && (now - prevMs) < _ackSendCooldownMs) return;
    lastAckSentMsByMsg[originalMessageId] = now;
    while (lastAckSentMsByMsg.length > 2400) {
      lastAckSentMsByMsg.remove(lastAckSentMsByMsg.keys.first);
    }

    final signedAck = await _signPacketAsync(ack);
    if (_isDisposed) return;

    final raw = Uint8List.fromList(utf8.encode(signedAck.encode()));
    bool sent = false;

    if (incomingEpId != null && linkedEndpoints.contains(incomingEpId)) {
      unawaited(_sendBytesWithRetry(incomingEpId, raw, maxAttempts: 2));
      sent = true;
    } else if (linkedEndpoints.isNotEmpty) {
      for (final epStr in [...linkedEndpoints]) {
        unawaited(_sendBytesWithRetry(epStr.toString(), raw, maxAttempts: 2));
      }
      sent = true;
    }

    if (_onlineEnabled && _isFirebaseReady && _isOnline) {
      _enqueueBroadcastPacket(signedAck);
      sent = true;
    }

    if (!sent) _enqueueStoreForward(signedAck);
  }

  bool _isValidLatLng(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    if (lat.isNaN || lng.isNaN || lat.isInfinite || lng.isInfinite) {
      return false;
    }
    return lat >= -90.0 && lat <= 90.0 && lng >= -180.0 && lng <= 180.0;
  }

  void _updatePeerGeoFromPacket(
    MeshPacket pkt, {
    String? fromEpId,
    bool allowGeoUpdate = true,
  }) {
    if (_isDisposed) return;
    final safeSenderName = _sanitizeSenderName(pkt.senderName);
    final pt = allowGeoUpdate && _isValidLatLng(pkt.lat, pkt.lng)
        ? LatLng(pkt.lat!, pkt.lng!)
        : null;
    double? distM;
    double? bearingDeg;
    if (_myPosition != null && pt != null) {
      distM = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        pt.latitude,
        pt.longitude,
      );
      bearingDeg = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        pt.latitude,
        pt.longitude,
      );
    }

    if (fromEpId != null && knownPeerIds.contains(fromEpId)) {
      _upsertPeer(
        id: fromEpId,
        name: safeSenderName,
        connected: true,
        distMeters: distM,
        bearingDeg: bearingDeg,
        point: pt,
      );
    } else if (fromEpId == null) {
      final existedOnline = onlinePeers.containsKey(pkt.senderId);
      onlinePeers[pkt.senderId] = {
        'name': safeSenderName,
        'point': pt,
        'seenMs': DateTime.now().millisecondsSinceEpoch,
      };
      _upsertPeer(
        id: 'online_${pkt.senderId}',
        name: safeSenderName,
        connected: true,
        distMeters: distM,
        bearingDeg: bearingDeg,
        point: pt,
        isOnlinePeer: true,
      );
      if (!existedOnline) {
        HapticFeedback.selectionClick();
        _showToast('تم العثور على جهاز مقترن عن بعد: $safeSenderName');
      }
    }
  }

  // ═══════════════════════════════════════════════════════════════
  //  التحقق من الحزم الواردة — Ed25519 أولاً، ثم HMAC
  // ═══════════════════════════════════════════════════════════════

  Future<AuthLevel> _verifyPacketAuth(MeshPacket pkt) async {
    if (_isDisposed || !_hasActiveKey) return AuthLevel.none;
    final body = pkt.canonicalBody();

    if (pkt.signature != null &&
        pkt.signature!.isNotEmpty &&
        pkt.publicKey != null &&
        pkt.publicKey!.isNotEmpty) {
      try {
        final ok = await MeshCrypto.verifyBody(
          canonicalBody: body,
          signatureBase64: pkt.signature!,
          publicKeyBase64: pkt.publicKey!,
        );
        if (ok) return AuthLevel.strong;
      } catch (_) {}
    }

    return MeshCrypto.legacyHmacLevel(
      canonicalBody: body,
      hmacBase64: pkt.hmac ?? '',
      sharedKeyBase64: _sharedKey!,
    );
  }

  void _handlePacket(MeshPacket pkt, {String? fromEpId}) async {
    if (_isDisposed || !_hasActiveKey) return;
    if (pkt.messageId.isEmpty || pkt.senderId == _deviceId) return;
    if (!_isPacketFreshEnough(pkt)) return;

    final authLevel = await _verifyPacketAuth(pkt);
    if (_isDisposed) return;

    if (authLevel == AuthLevel.none) {
      _logDebug('Rejected packet (no valid auth): ${pkt.messageId}');
      return;
    }

    final safeSenderName = _sanitizeSenderName(pkt.senderName);

    if (pkt.type == 'PING') {
      final pingPlain = CryptoHelper.decrypt(pkt.encryptedPayload, _sharedKey!);
      if (pingPlain != 'PING') return;
      final allowed = _isSenderAllowedInCurrentMode(pkt.senderId);
      if (!allowed) return;
      _updatePeerGeoFromPacket(pkt, fromEpId: fromEpId, allowGeoUpdate: true);
      final pt = _isValidLatLng(pkt.lat, pkt.lng)
          ? LatLng(pkt.lat!, pkt.lng!)
          : null;
      _addTrust(
        safeSenderName,
        fromEpId != null ? 'قريب' : 'عالمي',
        authLevel == AuthLevel.strong ? 92 : 86,
        'متصل ونشط',
        pt,
        senderId: pkt.senderId,
        authLevel: authLevel,
      );
      if (fromEpId != null &&
          linkedEndpoints.contains(fromEpId) &&
          !_repliedPeerIds.contains(pkt.senderId)) {
        _recordRepliedPeer(pkt.senderId);
        unawaited(_sendPresencePing(targetEndpoint: fromEpId, force: true));
      }
      return;
    }

    if (pkt.type == 'ACK') {
      final ackPlain = CryptoHelper.decrypt(pkt.encryptedPayload, _sharedKey!);
      if (ackPlain != 'ACK') return;
      if (!_markAckProcessed(pkt.messageId, pkt.senderId)) return;
      if (!_isSenderAllowedInCurrentMode(pkt.senderId)) {
        _logDebug('Ignored unauthorized ACK from ${pkt.senderId}');
        return;
      }
      if (pkt.targetId == _deviceId) {
        trustedSenderIds.add(pkt.senderId);
        _recordAckedMessage(pkt.messageId, senderName: safeSenderName);
        storeForwardQueue.remove(pkt.messageId);
        _addTrust(
          safeSenderName,
          fromEpId != null ? 'قريب' : 'عالمي',
          authLevel == AuthLevel.strong ? 100 : 98,
          'أكد الاستلام',
          _isValidLatLng(pkt.lat, pkt.lng)
              ? LatLng(pkt.lat!, pkt.lng!)
              : null,
          senderId: pkt.senderId,
          authLevel: authLevel,
        );
        _scheduleUiUpdate();
      }
      return;
    }

    if (!_isSenderAllowedInCurrentMode(pkt.senderId)) {
      _logDebug('Rejected relay/packet from unauthorized sender');
      return;
    }

    final unpacked = _unpackPayload(pkt.encryptedPayload);
    if (unpacked == null) return;

    final isFirstTime = !processedIds.contains(pkt.messageId);
    _markProcessed(pkt.messageId);

    if (pkt.ttl > 1) {
      final relay = _signPacket(pkt.copyWith(ttl: pkt.ttl - 1));
      _enqueueStoreForward(relay);
      _sendToLocalPeers(relay, skipEpId: fromEpId);
      if (fromEpId != null) _sendToOnlineOnce(relay);
    }

    final rawAck = MeshPacket(
      messageId: pkt.messageId,
      senderId: _deviceId,
      senderName: _sanitizeSenderName(_effectiveName),
      targetId: pkt.senderId,
      ttl: 1,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt('ACK', _sharedKey!),
      lat: _myPosition?.latitude,
      lng: _myPosition?.longitude,
    );
    unawaited(_sendAckToSender(
      rawAck,
      originalMessageId: pkt.messageId,
      incomingEpId: fromEpId,
    ));

    if (!isFirstTime || _isDisposed) return;

    trustedSenderIds.add(pkt.senderId);
    _updatePeerGeoFromPacket(pkt, fromEpId: fromEpId, allowGeoUpdate: true);

    final pt = _isValidLatLng(pkt.lat, pkt.lng)
        ? LatLng(pkt.lat!, pkt.lng!)
        : null;

    _addTrust(
      safeSenderName,
      fromEpId != null ? 'قريب' : 'عالمي',
      authLevel == AuthLevel.strong ? 95 : 90,
      'أرسل استغاثة',
      pt,
      senderId: pkt.senderId,
      authLevel: authLevel,
    );

    if (unpacked.voice != null) _cacheVoice(pkt.messageId, unpacked.voice!);

    final cleanText = _sanitizeContent(unpacked.text);
    final bodyContent = cleanText.isNotEmpty
        ? cleanText
        : (unpacked.voice != null ? 'رسالة صوتية طارئة' : '');

    final msg = SosMessage(
      id: pkt.messageId,
      sender: safeSenderName,
      ttl: pkt.ttl,
      content: bodyContent,
      timestampMs: pkt.timestampMs,
      type: pkt.type,
      lat: pt?.latitude,
      lng: pt?.longitude,
      isMine: false,
    );

    if (_canUpdateUi) {
      messageLog.insert(0, msg);
      _scheduleUiUpdate();
    }
    unawaited(
      DatabaseHelper.instance.saveMessage({
        'id': msg.id,
        'sender': msg.sender,
        'content': msg.content,
        'ttl': msg.ttl,
        'lat': msg.lat,
        'lng': msg.lng,
        'timestampMs': msg.timestampMs,
        'type': msg.type,
      }),
    );

    if (pt != null) unawaited(_startTrackingTarget(safeSenderName, pt));

    _enqueuePendingSos(msg);
    _showNextAlert();
  }

  Future<bool> _broadcastDeadManSwitchMessage(String encodedMessage) async {
    if (_isDisposed || !_hasActiveKey) return false;

    final packed = _packPayload(encodedMessage);
    if (packed == null) return false;

    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'dms_${now}_${_rng.nextInt(9999)}';
    _markProcessed(id);

    final rawPkt = MeshPacket(
      messageId: id,
      senderId: _deviceId,
      senderName: _sanitizeSenderName(_effectiveName),
      targetId: 'ALL',
      ttl: _maxTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: packed,
      lat: _myPosition?.latitude,
      lng: _myPosition?.longitude,
    );

    final pkt = await _signPacketAsync(rawPkt);
    if (_isDisposed) return false;

    messageLog.insert(
      0,
      SosMessage(
        id: id,
        sender: 'أنا (مراقبة عدم التفاعل)',
        ttl: _maxTtl,
        content: encodedMessage,
        timestampMs: now,
        type: 'SOS',
        lat: _myPosition?.latitude,
        lng: _myPosition?.longitude,
        isMine: true,
      ),
    );
    _enqueueStoreForward(pkt);
    _sendToLocalPeers(pkt);
    _sendToOnlineOnce(pkt);
    _scheduleUiUpdate();
    return true;
  }

  void _openDeadMansSwitchScreen() {
    if (!_canUpdateUi) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DeadMansSwitchScreen(
          targetLat: _trackedPoint?.latitude,
          targetLng: _trackedPoint?.longitude,
          onBroadcastSos: _broadcastDeadManSwitchMessage,
        ),
      ),
    );
  }

  void _openTargetDetails(Map target) {
    final targetId = (target['id'] ?? '').toString();
    showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (_) {
            final current = targets.firstWhere(
              (t) => t['id'] == targetId,
              orElse: () => target,
            );
            final name =
                _sanitizeSenderName((current['name'] ?? 'مستخدم').toString());
            final isOnlinePeer = (current['isOnline'] as bool?) ?? false;
            final connected = (current['connected'] as bool?) ?? false;
            final dist = current['dist'] as double?;
            final bearing = current['bearing'] as double?;
            final pt = current['point'] as LatLng?;

            final entry = trustMap.get(targetId);
            final score = entry?.score ?? (connected ? 85 : 70);
            final status = entry?.status ??
                (isOnlinePeer ? 'مقترن عبر البوابة' : 'مكتشف قريبا');
            final authLabel = entry?.authLevel == AuthLevel.strong
                ? 'موثّق (Ed25519)'
                : 'HMAC قديم — ثقة محدودة';

            return Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: _royalBlue.withValues(alpha: 0.2),
                        child: Icon(
                          isOnlinePeer
                              ? Icons.public
                              : Icons.bluetooth_connected,
                          color: Colors.cyanAccent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${isOnlinePeer ? 'مدى عالمي' : 'مدى قريب'} - $status - ثقة $score%',
                              style: const TextStyle(
                                color: Colors.cyanAccent,
                                fontSize: 12,
                              ),
                            ),
                            Text(
                              authLabel,
                              style: TextStyle(
                                color: entry?.authLevel == AuthLevel.strong
                                    ? Colors.greenAccent
                                    : Colors.amber,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _bgDark,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      dist != null
                          ? 'المسافة: ${_fmtDist(dist)}${bearing != null ? ' - الاتجاه: ${_dirName(bearing)} ${bearing.round()} درجة' : ''}'
                          : 'الإحداثيات الجغرافية غير متوفرة حاليا',
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                  if (pt != null) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: Colors.cyanAccent),
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              unawaited(_startTrackingTarget(name, pt));
                              _showToast('بدأ تتبع $name');
                            },
                            icon: const Icon(Icons.my_location,
                                color: Colors.cyanAccent, size: 18),
                            label: const Text('تتبع على الرادار',
                                style: TextStyle(color: Colors.cyanAccent)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _royalBlue,
                            ),
                            onPressed: () {
                              Navigator.pop(ctx);
                              unawaited(
                                _openCurrentLocationMap(
                                    target: pt, label: name),
                              );
                            },
                            icon: const Icon(Icons.map,
                                color: Colors.white, size: 18),
                            label: const Text('فتح الخريطة',
                                style: TextStyle(color: Colors.white)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _playSendAlert() async {
    if (_isDisposed) return;
    _sendSoundTimer?.cancel();
    _sendTorchTimer?.cancel();
    try {
      await _voicePlayer.stop().catchError((_) {});
      await _deleteTempVoiceFile(_activeTempVoicePath);
      _activeTempVoicePath = null;
      if (_canUpdateUi) setState(() => _playingVoice = false);
      HapticFeedback.mediumImpact();
      await _setTorchSafe(true);
      await _alarmPlayer.stop().catchError((_) {});
      await _alarmPlayer.setVolume(1.0);
      await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));

      _sendTorchTimer = Timer(const Duration(milliseconds: 900), () async {
        await _setTorchSafe(false);
      });
      _sendSoundTimer = Timer(const Duration(seconds: 2), () {
        _alarmPlayer.stop().catchError((_) {});
      });
    } catch (_) {}
  }

  Future<void> _startReceiveAlert() async {
    if (_isDisposed) return;
    _receiveRepeatTimer?.cancel();
    _torchTimer?.cancel();
    Future<void> ringOnce() async {
      if (!_dialogOpen || !_canUpdateUi) return;
      try {
        HapticFeedback.heavyImpact();
        await _voicePlayer.stop().catchError((_) {});
        await _deleteTempVoiceFile(_activeTempVoicePath);
        _activeTempVoicePath = null;
        if (_canUpdateUi) setState(() => _playingVoice = false);
        await _alarmPlayer.stop().catchError((_) {});
        await _alarmPlayer.setVolume(1.0);
        await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
      } catch (_) {}
    }

    await ringOnce();
    _receiveRepeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_dialogOpen || !_canUpdateUi) {
        _receiveRepeatTimer?.cancel();
        _receiveRepeatTimer = null;
        return;
      }
      ringOnce();
    });
    _torchTimer = Timer.periodic(const Duration(milliseconds: 550), (_) async {
      if (!_dialogOpen || !_canUpdateUi) {
        _torchTimer?.cancel();
        _torchTimer = null;
        await _setTorchSafe(false);
        return;
      }
      await _setTorchSafe(!_torchOn);
    });
  }

  Future<void> _stopAlerts() async {
    _sendSoundTimer?.cancel();
    _sendTorchTimer?.cancel();
    _receiveRepeatTimer?.cancel();
    _torchTimer?.cancel();
    await _setTorchSafe(false);
    await _alarmPlayer.stop().catchError((_) {});
    await _voicePlayer.stop().catchError((_) {});
    await _deleteTempVoiceFile(_activeTempVoicePath);
    _activeTempVoicePath = null;
    if (_canUpdateUi) setState(() => _playingVoice = false);
  }

  Future<void> _toggleVoice(String msgId) async {
    if (_isDisposed) return;
    if (_playingVoice) {
      await _voicePlayer.stop().catchError((_) {});
      await _deleteTempVoiceFile(_activeTempVoicePath);
      _activeTempVoicePath = null;
      if (_canUpdateUi) setState(() => _playingVoice = false);
      return;
    }
    final bytes = voiceCache[msgId] as Uint8List?;
    if (bytes == null || bytes.isEmpty) {
      _showToast('لا يوجد مقطع صوتي');
      return;
    }
    try {
      await _alarmPlayer.stop().catchError((_) {});
      await _deleteTempVoiceFile(_activeTempVoicePath);
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/sos_$msgId.m4a';
      _activeTempVoicePath = path;
      final f = File(path);
      await f.writeAsBytes(bytes, flush: true);
      if (_canUpdateUi) setState(() => _playingVoice = true);
      await _voicePlayer.play(DeviceFileSource(path));
    } catch (_) {
      await _deleteTempVoiceFile(_activeTempVoicePath);
      _activeTempVoicePath = null;
      if (_canUpdateUi) setState(() => _playingVoice = false);
    }
  }

  Future<void> _closeCurrentAlertDialog(BuildContext ctx) async {
    _dialogOpen = false;
    await _stopAlerts();
    if (ctx.mounted) {
      final nav = Navigator.of(ctx, rootNavigator: true);
      if (nav.canPop()) nav.pop();
    }
    await Future.delayed(const Duration(milliseconds: 50));
    if (_canUpdateUi && pendingSos.isNotEmpty) _showNextAlert();
  }

  void _showNextAlert() {
    if (_dialogOpen ||
        _isShowingAlert ||
        _isSending ||
        pendingSos.isEmpty ||
        !_canUpdateUi) {
      return;
    }
    _isShowingAlert = true;
    _dialogOpen = true;
    final msg = pendingSos.removeFirst() as SosMessage;
    unawaited(_startReceiveAlert());

    String infoLine = 'وقت ${_fmtTime(msg.timestampMs)}';
    if (_myPosition != null && msg.lat != null && msg.lng != null) {
      final m = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        msg.lat!,
        msg.lng!,
      );
      final deg = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        msg.lat!,
        msg.lng!,
      );
      infoLine += ' - ${_fmtDist(m)} - ${_dirName(deg)}';
    } else {
      infoLine += ' - إحداثيات GPS غير متوفرة';
    }
    final hasVoice = voiceCache[msg.id] != null;

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => _buildDarkDialogShell(
            context: ctx,
            barrierDismissible: false,
            title: Text('استغاثة من ${msg.sender}',
                style: const TextStyle(color: Colors.white)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(msg.content,
                    style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 8),
                Text(infoLine,
                    style: const TextStyle(
                        color: Colors.cyanAccent, fontSize: 12)),
                if (hasVoice) ...[
                  const SizedBox(height: 10),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: _royalBlue),
                    onPressed: () async {
                      await _toggleVoice(msg.id);
                      if (ctx.mounted) setLocal(() {});
                    },
                    icon: Icon(
                        _playingVoice ? Icons.stop : Icons.play_arrow,
                        color: Colors.white),
                    label: Text(
                      _playingVoice ? 'إيقاف الصوت' : 'تشغيل الصوت',
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => unawaited(_stopAlerts()),
                child: const Text('إيقاف الصوت',
                    style: TextStyle(color: Colors.amberAccent)),
              ),
              if (msg.lat != null && msg.lng != null)
                TextButton(
                  onPressed: () async {
                    await _closeCurrentAlertDialog(ctx);
                    if (!_canUpdateUi) return;
                    await _openCurrentLocationMap(
                      target: LatLng(msg.lat!, msg.lng!),
                      label: msg.sender,
                    );
                  },
                  child: const Text('خريطة الموقع الحالي',
                      style: TextStyle(color: Colors.cyanAccent)),
                ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _sosRed),
                onPressed: () => unawaited(_closeCurrentAlertDialog(ctx)),
                child: const Text('إغلاق',
                    style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      ).whenComplete(() {
        _isShowingAlert = false;
        if (!_dialogOpen && _canUpdateUi && pendingSos.isNotEmpty) {
          _showNextAlert();
        }
      });
    } catch (_) {
      _isShowingAlert = false;
      _dialogOpen = false;
    }
  }

  Future<void> _sendSos() async {
    if (_isDisposed || _isSending) return;
    if (!_hasActiveKey) {
      _showToast('يرجى ضبط مفتاح التشفير المشترك أولا قبل الإرسال');
      await _openPairingDialog();
      return;
    }

    final ctrl = TextEditingController();
    AudioRecorder? recorder;
    Uint8List? voiceBytes;
    bool isRecording = false;
    String? tempPath;

    const presets = [
      'حالة طارئة - أحتاج مساعدة فورية في موقعي',
      'حالة طبية عاجلة - بحاجة لإسعاف',
      'تعطل المركبة او تائه في الطريق',
    ];

    var result = null;
    try {
      result = await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            Future<void> toggleRecord() async {
              recorder ??= AudioRecorder();
              if (!isRecording) {
                final ok = await recorder!.hasPermission();
                if (!ok) {
                  _showToast('يرجى السماح بصلاحية الميكروفون');
                  return;
                }
                final dir = await getTemporaryDirectory();
                tempPath =
                    '${dir.path}/sos_rec_${DateTime.now().millisecondsSinceEpoch}.m4a';
                await recorder!.start(
                  const RecordConfig(encoder: AudioEncoder.aacLc),
                  path: tempPath!,
                );
                setLocal(() => isRecording = true);
              } else {
                final path = await recorder!.stop();
                setLocal(() => isRecording = false);
                final targetPath = path ?? tempPath;
                if (targetPath != null) {
                  final f = File(targetPath);
                  if (await f.exists()) {
                    final raw = await f.readAsBytes();
                    if (raw.isNotEmpty) {
                      if (raw.length > _maxVoiceBytes) {
                        _showToast(
                            'المقطع كبير جدا الحد الأقصى ${(_maxVoiceBytes / 1024).toStringAsFixed(0)} كب');
                      } else {
                        setLocal(() => voiceBytes = raw);
                      }
                    }
                    await _deleteTempVoiceFile(targetPath);
                  }
                }
              }
            }

            return _buildDarkDialogShell(
              context: ctx,
              barrierDismissible: false,
              title: const Text('إرسال استغاثة SOS مشفرة',
                  style: TextStyle(color: Colors.white)),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: presets
                          .map(
                            (p) => ActionChip(
                              backgroundColor: _bgDark,
                              side: BorderSide(
                                color: _sosRed.withValues(alpha: 0.55),
                              ),
                              label: Text(
                                p,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11,
                                ),
                              ),
                              onPressed: () {
                                ctrl.text = p;
                                setLocal(() {});
                              },
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: ctrl,
                      maxLines: 3,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        hintText: 'اكتب وصف الحالة أو اختر رسالة سريعة',
                        hintStyle: TextStyle(color: Colors.white38),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color: isRecording
                                    ? _sosRed
                                    : Colors.cyanAccent,
                              ),
                            ),
                            onPressed: () => unawaited(toggleRecord()),
                            icon: Icon(
                              isRecording ? Icons.stop : Icons.mic,
                              color: isRecording
                                  ? _sosRed
                                  : Colors.cyanAccent,
                            ),
                            label: Text(
                              isRecording ? 'إيقاف التسجيل' : 'تسجيل صوتي',
                              style: TextStyle(
                                color: isRecording
                                    ? _sosRed
                                    : Colors.cyanAccent,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        if (voiceBytes != null) ...[
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: 'حذف التسجيل',
                            icon: const Icon(Icons.delete_outline,
                                color: Colors.amberAccent),
                            onPressed: () =>
                                setLocal(() => voiceBytes = null),
                          ),
                        ],
                      ],
                    ),
                    if (voiceBytes != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'تم تسجيل مقطع صوتي ${(voiceBytes!.length / 1024).toStringAsFixed(1)} كب',
                          style: const TextStyle(
                              color: Colors.lightGreenAccent, fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () async {
                    if (isRecording && recorder != null) {
                      await recorder!.stop().catchError((_) {});
                    }
                    await _deleteTempVoiceFile(tempPath);
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  child: const Text('إلغاء',
                      style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: _sosRed),
                  onPressed: () async {
                    if (isRecording && recorder != null) {
                      final path = await recorder!
                          .stop()
                          .catchError((_) => null);
                      final targetPath = path ?? tempPath;
                      if (targetPath != null) {
                        final f = File(targetPath);
                        if (await f.exists()) {
                          final raw = await f.readAsBytes();
                          if (raw.isNotEmpty) {
                            if (raw.length > _maxVoiceBytes) {
                              _showToast(
                                  'تم تجاهل المقطع الصوتي لأنه يتجاوز الحد');
                            } else {
                              voiceBytes = raw;
                            }
                          }
                        }
                        await _deleteTempVoiceFile(targetPath);
                      }
                    }
                    if (ctx.mounted) {
                      Navigator.pop(
                        ctx,
                        {'text': ctrl.text.trim(), 'voice': voiceBytes},
                      );
                    }
                  },
                  child: const Text('إرسال',
                      style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      ctrl.dispose();
      try {
        if (isRecording && recorder != null) {
          await recorder!.stop().catchError((_) {});
        }
      } catch (_) {}
      await _deleteTempVoiceFile(tempPath);
      if (recorder != null) {
        await recorder!.dispose().catchError((_) {});
      }
    }

    if (_isDisposed || result is! Map) return;
    final rawText = (result['text'] ?? '').toString();
    final rawVoice = result['voice'] as Uint8List?;
    final cleanText = _sanitizeContent(rawText);
    if (cleanText.isEmpty && rawVoice == null) return;

    final packed = _packPayload(cleanText, voice: rawVoice);
    if (packed == null) {
      _showToast('تعذر تشفير الرسالة: لا يوجد مفتاح مفعل');
      return;
    }

    if (_canUpdateUi) setState(() => _isSending = true);
    try {
      unawaited(_playSendAlert());
      if (!_hasFreshLocation()) {
        unawaited(_fetchLocation(forceFresh: true));
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final id = '${now}_${_rng.nextInt(9999)}';
      _markProcessed(id);
      if (rawVoice != null) _cacheVoice(id, rawVoice);

      final displayBody =
          cleanText.isNotEmpty ? cleanText : 'رسالة صوتية طارئة';

      final rawPkt = MeshPacket(
        messageId: id,
        senderId: _deviceId,
        senderName: _sanitizeSenderName(_effectiveName),
        targetId: 'ALL',
        ttl: _maxTtl,
        type: 'SOS',
        timestampMs: now,
        encryptedPayload: packed,
        lat: _myPosition?.latitude,
        lng: _myPosition?.longitude,
      );
      final pkt = await _signPacketAsync(rawPkt);
      if (_isDisposed) return;

      messageLog.insert(
        0,
        SosMessage(
          id: id,
          sender: 'أنا',
          ttl: _maxTtl,
          content: displayBody,
          timestampMs: now,
          type: 'SOS',
          lat: _myPosition?.latitude,
          lng: _myPosition?.longitude,
          isMine: true,
        ),
      );
      _enqueueStoreForward(pkt);
      _sendToLocalPeers(pkt);
      _sendToOnlineOnce(pkt);
      _showToast('تم بث الاستغاثة - بانتظار التأكيد');
    } finally {
      if (_canUpdateUi) setState(() => _isSending = false);
    }
  }

  String _ackStatusLabel(SosMessage m) {
    if (!m.isMine) return 'واردة';
    final senders = ackSendersByMsg[m.id] as LinkedHashSet?;
    if (ackedMessageIds.contains(m.id) ||
        (senders != null && senders.isNotEmpty)) {
      final count = senders?.length ?? 1;
      return 'تم التأكيد $count';
    }
    return 'بانتظار التأكيد';
  }

  Future<void> _openArchive() async {
    _pruneOldMessages();
    if (!_canUpdateUi) return;
    await showDialog(
      context: context,
      builder: (ctx) => _buildDarkDialogShell(
        context: ctx,
        title: Text('الأرشيف ${messageLog.length}',
            style: const TextStyle(color: Colors.white, fontSize: 16)),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: messageLog.isEmpty
              ? const Center(
                  child: Text('لا توجد رسائل خلال 24 ساعة',
                      style: TextStyle(color: Colors.white54)),
                )
              : ListView.builder(
                  itemCount: messageLog.length,
                  itemBuilder: (_, i) {
                    final m = messageLog[i] as SosMessage;
                    final hasV = voiceCache[m.id] != null;
                    final isAcked = ackedMessageIds.contains(m.id);
                    return ListTile(
                      title: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${m.sender} - ${_fmtTime(m.timestampMs)}',
                              style: const TextStyle(
                                  color: Colors.cyanAccent, fontSize: 12),
                            ),
                          ),
                          if (m.isMine)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: isAcked
                                    ? Colors.green.withValues(alpha: 0.25)
                                    : Colors.amber.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                _ackStatusLabel(m),
                                style: TextStyle(
                                  color: isAcked
                                      ? Colors.lightGreenAccent
                                      : Colors.amberAccent,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                        ],
                      ),
                      subtitle: Text(m.content,
                          style: const TextStyle(color: Colors.white)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasV)
                            IconButton(
                              icon: Icon(
                                _playingVoice
                                    ? Icons.stop
                                    : Icons.play_arrow,
                                color: Colors.cyanAccent,
                              ),
                              onPressed: () =>
                                  unawaited(_toggleVoice(m.id)),
                            ),
                          if (m.lat != null && m.lng != null)
                            IconButton(
                              icon: const Icon(Icons.map,
                                  color: Colors.amberAccent),
                              onPressed: () {
                                Navigator.pop(ctx);
                                unawaited(
                                  _openCurrentLocationMap(
                                    target: LatLng(m.lat!, m.lng!),
                                    label: m.sender,
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق',
                style: TextStyle(color: Colors.cyanAccent)),
          ),
        ],
      ),
    );
  }

  Future<void> _openSettings() async {
    await _syncFriendServiceIds(mergeIntoAllowed: false);
    if (!_canUpdateUi) return;
    final nameCtrl = TextEditingController(text: _effectiveName);
    final allowedCtrl = TextEditingController(
      text: _allowedRadarFriendIds.join(', '),
    );
    String visMode = _radarVisibilityMode;
    int ttl = _maxTtl;
    bool online = _onlineEnabled;
    bool saver = _batterySaver;

    try {
      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => _buildDarkDialogShell(
            context: ctx,
            title: const Text('الإعدادات',
                style: TextStyle(color: Colors.white)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'الاسم الظاهر على الرادار',
                      labelStyle: TextStyle(color: Colors.cyanAccent),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'الظهور والإخفاء على الرادار',
                    style: TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  DropdownButton(
                    value: visMode,
                    isExpanded: true,
                    dropdownColor: _cardDark,
                    style: const TextStyle(color: Colors.white),
                    items: const [
                      DropdownMenuItem(
                          value: 'all', child: Text('ظاهر للجميع')),
                      DropdownMenuItem(
                          value: 'selected',
                          child: Text('ظاهر لأصدقاء محددين فقط')),
                      DropdownMenuItem(
                          value: 'none',
                          child: Text('مخفي بالكامل عن الرادار')),
                    ],
                    onChanged: (v) {
                      if (v != null) setLocal(() => visMode = v.toString());
                    },
                  ),
                  if (visMode == 'selected') ...[
                    const SizedBox(height: 6),
                    TextField(
                      controller: allowedCtrl,
                      style: const TextStyle(
                          color: Colors.white, fontSize: 12),
                      decoration: const InputDecoration(
                        labelText: 'معرفات الأصدقاء المسموح لهم',
                        hintText: 'مثال: ID1, ID2',
                        hintStyle: TextStyle(color: Colors.white38),
                        labelStyle: TextStyle(
                            color: Colors.amberAccent, fontSize: 12),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.lock_outline,
                      color: _hasActiveKey
                          ? Colors.lightGreenAccent
                          : Colors.redAccent,
                    ),
                    title: const Text('مفتاح التشفير والمدى العالمي',
                        style:
                            TextStyle(color: Colors.white, fontSize: 13)),
                    subtitle: Text(
                      _hasActiveKey
                          ? 'مفتاح خاص مفعل - احتفاظ 72 ساعة'
                          : 'غير مفعل - مطلوب قبل الإرسال',
                      style: TextStyle(
                        color: _hasActiveKey
                            ? Colors.lightGreenAccent
                            : Colors.redAccent,
                        fontSize: 11,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_left,
                        color: Colors.cyanAccent),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_openPairingDialog());
                    },
                  ),
                  const SizedBox(height: 8),
                  DropdownButton(
                    value: ttl,
                    isExpanded: true,
                    dropdownColor: _cardDark,
                    style: const TextStyle(color: Colors.white),
                    items: const [
                      DropdownMenuItem(
                          value: 12, child: Text('نطاق واسع')),
                      DropdownMenuItem(
                          value: 20, child: Text('نطاق أقصى')),
                    ],
                    onChanged: (v) {
                      if (v != null) setLocal(() => ttl = v as int);
                    },
                  ),
                  SwitchListTile(
                    value: online,
                    activeColor: _royalBlue,
                    title: const Text('البوابة العالمية',
                        style: TextStyle(color: Colors.white)),
                    onChanged: (v) => setLocal(() => online = v),
                  ),
                  SwitchListTile(
                    value: saver,
                    activeColor: _royalBlue,
                    title: const Text('توفير البطارية',
                        style: TextStyle(color: Colors.white)),
                    onChanged: (v) => setLocal(() => saver = v),
                  ),
                  const SizedBox(height: 10),
                  Card(
                    color: const Color(0xFF2A1E00),
                    child: const Padding(
                      padding: EdgeInsets.all(10),
                      child: Text(
                        'ملاحظة أمنية: يتم الاحتفاظ بحزم الطوارئ حتى 72 ساعة وتمريرها عالميا عبر البوابة مشفرة وموقعة بمفتاحك المشترك.',
                        style: TextStyle(
                            color: Colors.amberAccent, fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء',
                    style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style:
                    ElevatedButton.styleFrom(backgroundColor: _royalBlue),
                onPressed: () async {
                  final prefs = await SharedPreferences.getInstance();
                  final clean = nameCtrl.text.trim().isEmpty
                      ? 'مستخدم'
                      : nameCtrl.text.trim();
                  final parsedFriendIds = [
                    for (final e
                        in allowedCtrl.text.split(RegExp(r'[,\s]+')))
                      if (e.trim().isNotEmpty) e.trim().toUpperCase(),
                  ];
                  await prefs.setString('userName', clean);
                  await prefs.setInt('maxTtl', ttl);
                  await prefs.setBool('onlineRadarEnabled', online);
                  await prefs.setBool('batterySaver', saver);
                  await _saveVisibilityProfile(
                    mode: visMode,
                    allowedIds: parsedFriendIds,
                  );
                  await _syncFriendServiceIds(mergeIntoAllowed: true);
                  if (!_canUpdateUi) return;
                  setState(() {
                    _userName = clean;
                    _maxTtl = ttl;
                    _onlineEnabled = online;
                    _batterySaver = saver;
                    _onlineFailStreak = 0;
                    _nextOnlineRetryAtMs = 0;
                  });
                  _syncSweepAnimationWithSaver();
                  _startHealthTimer();
                  unawaited(_restartNearby(force: true));
                  if (online && _hasActiveKey) {
                    unawaited(_startOnlineChannel(force: true));
                  } else {
                    _broadcastQueue.clear();
                    _broadcastPumpTimer?.cancel();
                    _broadcastPumpTimer = null;
                    await _stopOnlineChannel();
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                  _showToast(
                      'تم حفظ وضع الظهور: ${_visibilityModeLabel(visMode)}');
                },
                child: const Text('حفظ',
                    style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      );
    } finally {
      nameCtrl.dispose();
      allowedCtrl.dispose();
    }
  }

  Future<void> _openCurrentLocationMap({
    LatLng? target,
    String label = 'الهدف',
  }) async {
    await _fetchLocation(forceFresh: !_hasFreshLocation());
    if (!_canUpdateUi) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _CurrentLocationMapScreen(
          initialPos: _myPosition,
          target: target ?? _trackedPoint,
          targetLabel: target != null ? label : (_trackedName ?? label),
          trendText: _moveTrend,
        ),
      ),
    );
  }

  Widget _topAction({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        width: 42,
        height: 42,
        child: Material(
          color: _cardDark,
          borderRadius: BorderRadius.circular(12),
          child: IconButton(
            tooltip: tooltip,
            padding: EdgeInsets.zero,
            icon: Icon(icon, color: color, size: 20),
            onPressed: onTap,
          ),
        ),
      ),
    );
  }

  Widget _bottomCircleBtn({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 52,
      height: 52,
      child: Material(
        color: _cardDark,
        shape: CircleBorder(
          side:
              BorderSide(color: color.withValues(alpha: 0.45), width: 1.2),
        ),
        child: IconButton(
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          icon: Icon(icon, color: color, size: 22),
          onPressed: onTap,
        ),
      ),
    );
  }

  void _dismissOverlayToast() {
    _overlayToastTimer?.cancel();
    _overlayToastTimer = null;
    try {
      _activeToastEntry?.remove();
    } catch (_) {}
    _activeToastEntry = null;
  }

  void _showToast(String txt) {
    if (!_canUpdateUi) return;
    if (_dialogOpen) {
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay != null) {
        _dismissOverlayToast();
        final entry = OverlayEntry(
          builder: (_) => Positioned(
            left: 16,
            right: 16,
            bottom: 36,
            child: IgnorePointer(
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF262626),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color:
                              Colors.cyanAccent.withValues(alpha: 0.45)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                    child: Text(
                      txt,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        _activeToastEntry = entry;
        overlay.insert(entry);
        _overlayToastTimer = Timer(const Duration(seconds: 2), () {
          _dismissOverlayToast();
        });
        return;
      }
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(txt)));
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _dialogOpen = false;
    _isShowingAlert = false;
    _dismissOverlayToast();
    _uiDebounceTimer?.cancel();
    _uiDebounceTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _broadcastPumpTimer?.cancel();
    _broadcastPumpTimer = null;
    _broadcastQueue.clear();
    _posSub?.cancel();
    _posSub = null;
    if (_posSubCompleter != null && !_posSubCompleter!.isCompleted) {
      _posSubCompleter!.complete();
    }
    _sendSoundTimer?.cancel();
    _sendTorchTimer?.cancel();
    _receiveRepeatTimer?.cancel();
    _torchTimer?.cancel();
    unawaited(_setTorchSafe(false));
    unawaited(_deleteTempVoiceFile(_activeTempVoicePath));
    _activeTempVoicePath = null;
    _alarmPlayer.dispose().catchError((_) {});
    _voicePlayer.dispose().catchError((_) {});
    _sweepController.dispose();
    _pulseController.dispose();
    unawaited(_stopOnlineChannel());
    Nearby().stopAdvertising().catchError((_) {});
    Nearby().stopDiscovery().catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final localCount =
        targets.where((t) => !((t['isOnline'] as bool?) ?? false)).length;
    final onlineCount =
        targets.where((t) => (t['isOnline'] as bool?) ?? false).length;
    final foundCount = targets.length;
    final searchText = foundCount == 0
        ? 'جاري المسح'
        : 'قريب: $localCount - عالمي: $onlineCount';
    final latestMsg =
        messageLog.isNotEmpty ? messageLog.first as SosMessage : null;
    final media = MediaQuery.of(context);
    final bottomPad =
        max(media.padding.bottom, media.viewPadding.bottom) + 22.0;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _bgDark,
          elevation: 0,
          titleSpacing: 14,
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: _royalBlue.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: _royalBlue.withValues(alpha: 0.5)),
                ),
                child: const Icon(Icons.shield,
                    color: Colors.cyanAccent, size: 19),
              ),
              const SizedBox(width: 8),
              const Text(
                'الناصح',
                softWrap: false,
                overflow: TextOverflow.visible,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: _cardDark,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$_batteryLevel%',
                  softWrap: false,
                  style: TextStyle(
                    color: _batteryLevel > 20
                        ? Colors.lightGreenAccent
                        : Colors.redAccent,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            _topAction(
              icon: _hasActiveKey ? Icons.lock_outline : Icons.lock_open,
              color:
                  _hasActiveKey ? Colors.lightGreenAccent : Colors.redAccent,
              tooltip: 'مفتاح التشفير',
              onTap: () => unawaited(_openPairingDialog()),
            ),
            _topAction(
              icon: Icons.hourglass_bottom,
              color: Colors.orangeAccent,
              tooltip: 'مراقبة عدم التفاعل',
              onTap: _openDeadMansSwitchScreen,
            ),
            _topAction(
              icon: Icons.map_outlined,
              color: Colors.cyanAccent,
              tooltip: 'خريطة الموقع الحالي',
              onTap: () => unawaited(_openCurrentLocationMap()),
            ),
            _topAction(
              icon: Icons.history,
              color: Colors.amberAccent,
              tooltip: 'الأرشيف',
              onTap: () => unawaited(_openArchive()),
            ),
            _topAction(
              icon: Icons.settings,
              color: Colors.white70,
              tooltip: 'الإعدادات',
              onTap: () => unawaited(_openSettings()),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: _cardDark,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _hasActiveKey
                        ? Colors.white10
                        : Colors.redAccent.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: !_hasActiveKey
                                ? Colors.redAccent
                                : (foundCount > 0
                                    ? Colors.lightGreenAccent
                                    : Colors.cyanAccent),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _hasActiveKey
                              ? searchText
                              : 'اضبط مفتاح التشفير أولا',
                          style: TextStyle(
                            color: _hasActiveKey
                                ? Colors.cyanAccent
                                : Colors.redAccent,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '${_radarVisibilityMode == 'none' ? 'مخفي' : _visibilityModeLabel(_radarVisibilityMode)} - ${_isOnline ? 'عالمي' : 'قريب'}',
                      style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
              ),
            ),
            if (_trackedName != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 2),
                child: GestureDetector(
                  onTap: () => unawaited(
                    _openCurrentLocationMap(
                      target: _trackedPoint,
                      label: _trackedName!,
                    ),
                  ),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _royalBlue.withValues(alpha: 0.65),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.radar,
                            color: Colors.cyanAccent, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'تتبع: $_trackedName - $_moveTrend',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const Icon(Icons.chevron_left,
                            color: Colors.cyanAccent, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Center(
                child: SizedBox(
                  width: 304,
                  height: 304,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedBuilder(
                        animation: _sweepController,
                        builder: (_, __) => CustomPaint(
                          size: const Size(304, 304),
                          painter: _SweepPainter(
                            _sweepController.value * 2 * pi,
                            0.9 + (_pulseController.value * 0.1),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => unawaited(_openCurrentLocationMap()),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _bgDark,
                                border: Border.all(
                                    color: Colors.cyanAccent, width: 2.2),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.cyanAccent
                                        .withValues(alpha: 0.35),
                                    blurRadius: 12,
                                  ),
                                ],
                                image: _myAvatarBytes != null
                                    ? DecorationImage(
                                        image: MemoryImage(_myAvatarBytes!),
                                        fit: BoxFit.cover,
                                      )
                                    : null,
                              ),
                              child: _myAvatarBytes == null
                                  ? const Icon(
                                      Icons.person_pin_circle,
                                      color: Colors.cyanAccent,
                                      size: 26,
                                    )
                                  : null,
                            ),
                            const SizedBox(height: 3),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: _bgDark.withValues(alpha: 0.9),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: Colors.cyanAccent
                                        .withValues(alpha: 0.5)),
                              ),
                              child: Text(
                                _effectiveName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.cyanAccent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      for (final rawTarget in targets)
                        Builder(
                          builder: (_) {
                            final t = rawTarget as Map;
                            final ang = t['angle'] as double;
                            final rad = t['radius'] as double;
                            final conn =
                                (t['connected'] as bool?) ?? false;
                            final isOnlinePeer =
                                (t['isOnline'] as bool?) ?? false;
                            final dist = t['dist'] as double?;
                            final bearing = t['bearing'] as double?;
                            final col = isOnlinePeer
                                ? Colors.lightGreenAccent
                                : (conn
                                    ? Colors.cyanAccent
                                    : Colors.amberAccent);
                            final statusLabel = dist != null
                                ? '${_fmtDist(dist)}${bearing != null ? ' - ${_dirName(bearing)}' : ''}'
                                : (isOnlinePeer
                                    ? 'عالمي - بلا موقع'
                                    : (conn
                                        ? 'متصل - بلا موقع'
                                        : 'مكتشف - بلا موقع'));
                            return Transform.translate(
                              offset: Offset(cos(ang) * rad, sin(ang) * rad),
                              child: GestureDetector(
                                onTap: () => _openTargetDetails(t),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 36,
                                      height: 36,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _cardDark,
                                        border: Border.all(
                                            color: col, width: 2),
                                      ),
                                      child: Icon(
                                        isOnlinePeer
                                            ? Icons.public
                                            : Icons.smartphone,
                                        color: col,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      t['name'] as String,
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600),
                                    ),
                                    Text(
                                      statusLabel,
                                      style: TextStyle(
                                          color: col, fontSize: 10),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (latestMsg != null)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: _cardDark,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: _sosRed.withValues(alpha: 0.65)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: _sosRed,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text('SOS',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${latestMsg.sender}: ${latestMsg.content}${latestMsg.isMine ? ' ${_ackStatusLabel(latestMsg)}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 12),
                        ),
                      ),
                      if (voiceCache[latestMsg.id] != null)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            _playingVoice
                                ? Icons.stop
                                : Icons.volume_up,
                            color: Colors.cyanAccent,
                            size: 20,
                          ),
                          onPressed: () =>
                              unawaited(_toggleVoice(latestMsg.id)),
                        ),
                    ],
                  ),
                ),
              ),
            Container(
              color: _bgDark,
              padding: EdgeInsets.fromLTRB(14, 10, 14, bottomPad),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _sosRed,
                          elevation: 3,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15),
                          ),
                        ),
                        onPressed:
                            _isSending ? null : () => unawaited(_sendSos()),
                        icon: const Icon(Icons.sos,
                            color: Colors.white, size: 22),
                        label: Text(
                          _isSending ? 'جاري الإرسال' : 'إرسال استغاثة SOS',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _bottomCircleBtn(
                    icon: Icons.my_location,
                    color: Colors.cyanAccent,
                    tooltip: 'الموقع الحالي',
                    onTap: () => unawaited(_openCurrentLocationMap()),
                  ),
                  const SizedBox(width: 10),
                  _bottomCircleBtn(
                    icon: Icons.refresh,
                    color: Colors.lightGreenAccent,
                    tooltip: 'إعادة المسح',
                    onTap: () async {
                      _showToast('جاري المسح');
                      await _fetchLocation(forceFresh: true);
                      if (_isDisposed) return;
                      _onlineFailStreak = 0;
                      _nextOnlineRetryAtMs = 0;
                      if (_onlineEnabled && _hasActiveKey && !_isOnline) {
                        unawaited(_startOnlineChannel(force: true));
                      } else {
                        unawaited(_sendPresencePing(force: true));
                      }
                      await _restartNearby(force: true);
                    },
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

class _CurrentLocationMapScreen extends StatefulWidget {
  final Position? initialPos;
  final LatLng? target;
  final String targetLabel;
  final String trendText;

  const _CurrentLocationMapScreen({
    required this.initialPos,
    required this.target,
    required this.targetLabel,
    required this.trendText,
  });

  @override
  State<_CurrentLocationMapScreen> createState() =>
      _CurrentLocationMapScreenState();
}

class _CurrentLocationMapScreenState extends State<_CurrentLocationMapScreen> {
  final MapController _mapController = MapController();
  Position? _livePos;
  bool _locating = false;
  String _gpsStatus = 'جاري تحديد موقعك الحقيقي عبر GPS';

  @override
  void initState() {
    super.initState();
    _livePos = widget.initialPos;
    if (_livePos != null) {
      _gpsStatus =
          'موقع حقيقي - دقة ${_livePos!.accuracy.toStringAsFixed(0)} م';
    }
    unawaited(_refreshGps());
  }

  Future<void> _refreshGps() async {
    if (_locating || !mounted) return;
    setState(() {
      _locating = true;
      _gpsStatus = 'جاري تحديث موقعك الحقيقي عبر GPS';
    });
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() => _gpsStatus = 'خدمة الموقع متوقفة على الهاتف');
        }
        return;
      }
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() => _gpsStatus = 'صلاحية الموقع غير مفعلة');
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 8),
      );
      if (!mounted) return;
      setState(() {
        _livePos = pos;
        _gpsStatus = 'موقع حقيقي - دقة ${pos.accuracy.toStringAsFixed(0)} م';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          _mapController.move(LatLng(pos.latitude, pos.longitude), 15);
        } catch (_) {}
      });
    } catch (_) {
      if (mounted) {
        setState(() => _gpsStatus = 'تعذر التقاط إشارة GPS حاليا');
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final LatLng? targetPoint = widget.target;
    final String targetLabelText = widget.targetLabel;
    final String trendLineText = widget.trendText;
    final hasMyPos = _livePos != null;
    final center = hasMyPos
        ? LatLng(_livePos!.latitude, _livePos!.longitude)
        : targetPoint;

    final markers = [];
    if (hasMyPos) {
      markers.add(
        Marker(
          point: LatLng(_livePos!.latitude, _livePos!.longitude),
          width: 96,
          height: 58,
          child: Column(
            children: [
              const Icon(Icons.my_location,
                  color: Colors.cyanAccent, size: 28),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF121212).withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.cyanAccent, width: 1),
                ),
                child: const Text(
                  'موقعك الحالي',
                  style: TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (targetPoint != null) {
      markers.add(
        Marker(
          point: targetPoint,
          width: 86,
          height: 54,
          child: Column(
            children: [
              const Icon(Icons.sos, color: Color(0xFFD32F2F), size: 28),
              Text(targetLabelText,
                  style:
                      const TextStyle(color: Colors.white, fontSize: 10)),
            ],
          ),
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text('خريطة الموقع الحالي',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh, color: Colors.cyanAccent),
              onPressed: () => unawaited(_refreshGps()),
            ),
            if (center != null)
              IconButton(
                icon: const Icon(Icons.open_in_new,
                    color: Colors.cyanAccent),
                onPressed: () async {
                  final uri = Uri.parse(
                    'https://www.openstreetmap.org/?mlat=${center.latitude}&mlon=${center.longitude}#map=15/${center.latitude}/${center.longitude}',
                  );
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri,
                        mode: LaunchMode.externalApplication);
                  }
                },
              ),
          ],
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: const Color(0xFF1E1E1E),
              child: Text(
                targetPoint != null
                    ? 'الطريق إلى $targetLabelText - $trendLineText - $_gpsStatus'
                    : _gpsStatus,
                style:
                    const TextStyle(color: Colors.cyanAccent, fontSize: 12),
              ),
            ),
            Expanded(
              child: center == null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.location_searching,
                                color: Colors.cyanAccent, size: 42),
                            const SizedBox(height: 10),
                            Text(
                              _locating
                                  ? 'جاري التقاط موقعك الحقيقي'
                                  : _gpsStatus,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 13),
                            ),
                            const SizedBox(height: 14),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                  backgroundColor:
                                      const Color(0xFF1E88E5)),
                              onPressed: () => unawaited(_refreshGps()),
                              icon: const Icon(Icons.my_location,
                                  color: Colors.white),
                              label: const Text(
                                  'إعادة محاولة تحديد الموقع',
                                  style: TextStyle(color: Colors.white)),
                            ),
                          ],
                        ),
                      ),
                    )
                  : FlutterMap(
                      mapController: _mapController,
                      options: MapOptions(
                          initialCenter: center, initialZoom: 15),
                      children: [
                        TileLayer(
                          urlTemplate:
                              'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName: 'com.elnaseh.app',
                        ),
                        if (hasMyPos && targetPoint != null)
                          PolylineLayer(
                            polylines: [
                              Polyline(
                                points: [
                                  LatLng(_livePos!.latitude,
                                      _livePos!.longitude),
                                  targetPoint,
                                ],
                                strokeWidth: 3.5,
                                color: const Color(0xFFD32F2F),
                              ),
                            ],
                          ),
                        MarkerLayer(markers: [...markers]),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SweepPainter extends CustomPainter {
  final double angle;
  final double scale;
  const _SweepPainter(this.angle, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final bg = Paint()
      ..color = const Color(0xFF0E383A).withValues(alpha: 0.68);
    canvas.drawCircle(c, r, bg);

    final ring = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    canvas.drawCircle(c, r * 0.35 * scale, ring);
    canvas.drawCircle(c, r * 0.68 * scale, ring);
    canvas.drawCircle(c, r, ring);

    final sweep = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        endAngle: pi / 2,
        colors: [
          Colors.black.withValues(alpha: 0.45),
          const Color(0xFF1E88E5).withValues(alpha: 0.28),
        ],
        transform: GradientRotation(angle),
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, sweep);
  }

  @override
  bool shouldRepaint(covariant _SweepPainter old) =>
      old.angle != angle || old.scale != scale;
}
