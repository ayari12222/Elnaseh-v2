import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crypto_helper.dart';
import '../database_helper.dart';

// ---------------------------------------------------------------------------
// 1. قلب الرادار المحلي المعزول (قرب / بلوتوث / ترحيل داخلي)
// ---------------------------------------------------------------------------
class IsolatedRadarCore {
  final Strategy strategy;
  final String serviceId;
  final int maxConcurrentConnects;
  final int maxActiveLinks;
  final int staleGraceMs;

  final void Function(String epId, MeshPacket packet) onPacketReceived;
  final void Function(String peerName, bool isAppPeer) onPeerFoundAlert;
  final void Function() onRadarStateChanged;

  final targets = List.empty(growable: true);
  final senderLocations = {};
  final linkedEndpoints = List.empty(growable: true);
  final connectingEndpoints = List.empty(growable: true);
  final connectQueue = Queue();
  final failCooldownUntil = {};
  final processedIds = LinkedHashSet();
  final recentRelayPackets = {};

  String advertiseName = '';
  String deviceId = '';
  int maxTtl = 10;
  bool batterySaver = false;

  bool isScanning = false;
  bool isAdvertising = false;
  bool _discoveryBusy = false;
  bool _advertiseBusy = false;
  bool _preferAdvertiseNext = false;
  int activeConnectWorkers = 0;
  int lastDiscoveryRefreshMs = 0;
  Timer? _healthTimer;

  IsolatedRadarCore({
    required this.strategy,
    required this.serviceId,
    required this.onPacketReceived,
    required this.onPeerFoundAlert,
    required this.onRadarStateChanged,
    this.maxConcurrentConnects = 4,
    this.maxActiveLinks = 10,
    this.staleGraceMs = 90000,
  });

  void configure({
    required String advertiseName,
    required String deviceId,
    required int maxTtl,
    required bool batterySaver,
  }) {
    this.advertiseName = advertiseName;
    this.deviceId = deviceId;
    this.maxTtl = maxTtl;
    this.batterySaver = batterySaver;
  }

  Future<void> resetNearbySession() async {
    try {
      await Nearby().stopAdvertising().catchError((_) {});
    } catch (_) {}
    try {
      await Nearby().stopDiscovery().catchError((_) {});
    } catch (_) {}
    try {
      await Nearby().stopAllEndpoints().catchError((_) {});
    } catch (_) {}
    isAdvertising = false;
    isScanning = false;
    linkedEndpoints.clear();
    connectingEndpoints.clear();
    onRadarStateChanged();
  }

  Future<void> startCore() async {
    await resetNearbySession();
    await Future.delayed(const Duration(milliseconds: 250));
    await ensureAdvertising(forceRestart: true);
    await Future.delayed(const Duration(milliseconds: 650));
    await ensureDiscovery(forceRestart: true);
    startHealthLoop();
  }

  Future<void> manualRefresh() async {
    failCooldownUntil.clear();
    _preferAdvertiseNext = !_preferAdvertiseNext;
    if (_preferAdvertiseNext) {
      await ensureAdvertising(forceRestart: true);
      await Future.delayed(const Duration(milliseconds: 500));
      await ensureDiscovery(forceRestart: true);
    } else {
      await ensureDiscovery(forceRestart: true);
      await Future.delayed(const Duration(milliseconds: 500));
      await ensureAdvertising(forceRestart: true);
    }

    for (final rawT in List.of(targets)) {
      final t = rawT as Map;
      final id = t['id'] as String;
      if (!linkedEndpoints.contains(id)) {
        enqueueConnect(id, highPriority: t['isElnaseh'] == true);
      }
    }
    pumpConnectQueue();
    forwardRecentRelaysToNewLinks();
  }

  Future<void> ensureAdvertising({bool forceRestart = false}) async {
    if (_advertiseBusy) return;
    if (isAdvertising && !forceRestart) return;
    _advertiseBusy = true;
    try {
      if (forceRestart) {
        await Nearby().stopAdvertising().catchError((_) {});
        isAdvertising = false;
      }
      await Nearby().startAdvertising(
        advertiseName,
        strategy,
        onConnectionInitiated: _onConnectInit,
        onConnectionResult: _onConnectResult,
        onDisconnected: _onDisconnect,
        serviceId: serviceId,
      );
      isAdvertising = true;
      onRadarStateChanged();
    } catch (_) {
      isAdvertising = false;
      onRadarStateChanged();
    } finally {
      _advertiseBusy = false;
    }
  }

  Future<void> ensureDiscovery({bool forceRestart = false}) async {
    if (_discoveryBusy) return;
    if (isScanning && !forceRestart) return;
    _discoveryBusy = true;
    try {
      if (forceRestart) {
        await Nearby().stopDiscovery().catchError((_) {});
        isScanning = false;
      }
      await Nearby().startDiscovery(
        advertiseName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (svcId != serviceId) return;
          final existed = targets.any((rawT) => (rawT as Map)['id'] == id);
          final isAppPeer = name.startsWith('E_');
          final peerName = name.contains('_') ? name.split('_').last : name;
          final resolvedName = peerName.isEmpty ? 'جهاز' : peerName;
          final connected = linkedEndpoints.contains(id);
          upsertTarget(
            id: id,
            name: resolvedName,
            color: connected ? Colors.cyanAccent : Colors.amberAccent,
            state: connected ? 'connected' : 'discovered',
            isElnaseh: isAppPeer,
          );
          if (!existed) {
            onPeerFoundAlert(resolvedName, isAppPeer);
          }
          if (!connected) {
            enqueueConnect(id, highPriority: true);
            pumpConnectQueue();
          }
        },
        onEndpointLost: (id) {
          if (id != null) markTargetStaleOrRemove(id);
        },
        serviceId: serviceId,
      );
      lastDiscoveryRefreshMs = DateTime.now().millisecondsSinceEpoch;
      isScanning = true;
      onRadarStateChanged();
    } catch (_) {
      isScanning = false;
      onRadarStateChanged();
    } finally {
      _discoveryBusy = false;
    }
  }

  void startHealthLoop() {
    _healthTimer?.cancel();
    final period = batterySaver
        ? const Duration(seconds: 9)
        : const Duration(seconds: 5);

    _healthTimer = Timer.periodic(period, (_) async {
      pruneStaleTargets();
      pruneOldRelayPackets();

      if (!isAdvertising) {
        await ensureAdvertising(forceRestart: false);
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final discoveryStale =
          (now - lastDiscoveryRefreshMs) > (batterySaver ? 24000 : 14000);
      if (!isScanning || (discoveryStale && targets.isEmpty)) {
        _preferAdvertiseNext = !_preferAdvertiseNext;
        if (_preferAdvertiseNext) {
          await ensureAdvertising(forceRestart: true);
          await Future.delayed(const Duration(milliseconds: 400));
          await ensureDiscovery(forceRestart: true);
        } else {
          await ensureDiscovery(forceRestart: true);
        }
      }

      for (final rawT in List.of(targets)) {
        final t = rawT as Map;
        final id = t['id'] as String;
        if (!linkedEndpoints.contains(id) && t['state'] != 'stale') {
          enqueueConnect(id, highPriority: t['isElnaseh'] == true);
        }
      }
      pumpConnectQueue();
    });
  }

  void pruneStaleTargets() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final toRemove = List.empty(growable: true);
    for (final rawT in targets) {
      final t = rawT as Map;
      final id = t['id'] as String;
      final lastSeen = (t['lastSeenMs'] as int?) ?? now;
      if (!linkedEndpoints.contains(id) && (now - lastSeen) > staleGraceMs) {
        toRemove.add(id);
      }
    }
    if (toRemove.isEmpty) return;
    targets.removeWhere((rawT) => toRemove.contains((rawT as Map)['id']));
    recomputeRadarAngles();
    onRadarStateChanged();
  }

  void pruneOldRelayPackets() {
    final now = DateTime.now().millisecondsSinceEpoch;
    recentRelayPackets.removeWhere(
      (_, pkt) => (now - (pkt as MeshPacket).timestampMs) > 10 * 60 * 1000,
    );
  }

  void forwardRecentRelaysToNewLinks() {
    if (linkedEndpoints.isEmpty || recentRelayPackets.isEmpty) return;
    for (final rawPkt in List.of(recentRelayPackets.values)) {
      final pkt = rawPkt as MeshPacket;
      if (pkt.ttl > 1) {
        final relay = MeshPacket(
          messageId: pkt.messageId,
          senderId: pkt.senderId,
          senderName: pkt.senderName,
          targetId: pkt.targetId,
          ttl: pkt.ttl - 1,
          type: pkt.type,
          timestampMs: pkt.timestampMs,
          encryptedPayload: pkt.encryptedPayload,
          lat: pkt.lat,
          lng: pkt.lng,
        );
        final relayBytes = Uint8List.fromList(utf8.encode(relay.encodePacket()));
        for (final ep in List.of(linkedEndpoints)) {
          unawaited(sendBytes(ep as String, relayBytes));
        }
      }
    }
  }

  void markTargetStaleOrRemove(String id) {
    if (linkedEndpoints.contains(id)) {
      setTargetVisual(id, Colors.amberAccent, 'stale');
      return;
    }
    for (final rawT in targets) {
      final t = rawT as Map;
      if (t['id'] == id) {
        t['color'] = Colors.white38;
        t['state'] = 'stale';
      }
    }
    onRadarStateChanged();
  }

  void recomputeRadarAngles() {
    final count = max(1, targets.length);
    for (int i = 0; i < targets.length; i++) {
      final t = targets[i] as Map;
      t['angle'] = (i * (2 * pi / count)) - (pi / 2);
      t['radius'] = targets.length > 8 ? (i.isEven ? 115.0 : 142.0) : 135.0;
    }
  }

  void upsertTarget({
    required String id,
    required String name,
    required Color color,
    required String state,
    String? senderId,
    double? lat,
    double? lng,
    bool? isElnaseh,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final isConnected = linkedEndpoints.contains(id);
    final resolvedColor = isConnected ? Colors.cyanAccent : color;
    final resolvedState = isConnected ? 'connected' : state;

    double? resolvedLat = lat;
    double? resolvedLng = lng;
    if ((resolvedLat == null || resolvedLng == null) &&
        senderId != null &&
        senderLocations.containsKey(senderId)) {
      final savedPt = senderLocations[senderId] as LatLng;
      resolvedLat ??= savedPt.latitude;
      resolvedLng ??= savedPt.longitude;
    }

    final idx = targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
    if (idx != -1) {
      final t = targets[idx] as Map;
      if (name.isNotEmpty) t['name'] = name;
      t['color'] = resolvedColor;
      t['state'] = resolvedState;
      t['lastSeenMs'] = now;
      if (senderId != null) t['senderId'] = senderId;
      if (resolvedLat != null) t['lat'] = resolvedLat;
      if (resolvedLng != null) t['lng'] = resolvedLng;
      if (isElnaseh == true) t['isElnaseh'] = true;
    } else {
      if (targets.length >= 28) {
        targets.removeAt(0);
      }
      targets.add({
        'id': id,
        'senderId': senderId,
        'name': name,
        'angle': 0.0,
        'radius': 135.0,
        'color': resolvedColor,
        'state': resolvedState,
        'lastSeenMs': now,
        'lat': resolvedLat,
        'lng': resolvedLng,
        'isElnaseh': isElnaseh ?? false,
      });
      recomputeRadarAngles();
    }
    onRadarStateChanged();
  }

  void enqueueConnect(String id, {bool highPriority = false}) {
    if (linkedEndpoints.contains(id) || connectingEndpoints.contains(id)) {
      return;
    }
    if (linkedEndpoints.length >= maxActiveLinks) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cooldown = (failCooldownUntil[id] as int?) ?? 0;
    if (now < cooldown) return;
    if (!connectQueue.contains(id)) {
      if (highPriority) {
        connectQueue.addFirst(id);
      } else {
        connectQueue.addLast(id);
      }
    }
  }

  void pumpConnectQueue() {
    while (activeConnectWorkers < maxConcurrentConnects &&
        connectQueue.isNotEmpty &&
        linkedEndpoints.length < maxActiveLinks) {
      final nextId = connectQueue.removeFirst() as String;
      if (linkedEndpoints.contains(nextId) ||
          connectingEndpoints.contains(nextId)) {
        continue;
      }
      activeConnectWorkers++;
      unawaited(() async {
        try {
          await connectTo(nextId);
        } finally {
          activeConnectWorkers = max(0, activeConnectWorkers - 1);
          pumpConnectQueue();
        }
      }());
    }
  }

  void _onConnectInit(String id, ConnectionInfo info) async {
    if (!connectingEndpoints.contains(id)) connectingEndpoints.add(id);
    final existed = targets.any((rawT) => (rawT as Map)['id'] == id);
    final isAppPeer = info.endpointName.startsWith('E_');
    final name = info.endpointName.contains('_')
        ? info.endpointName.split('_').last
        : info.endpointName;
    final resolvedName = name.isEmpty ? 'جهاز' : name;
    upsertTarget(
      id: id,
      name: resolvedName,
      color: Colors.amberAccent,
      state: 'discovered',
      isElnaseh: isAppPeer,
    );
    if (!existed) {
      onPeerFoundAlert(resolvedName, isAppPeer);
    }

    try {
      await Nearby().acceptConnection(
        id,
        onPayLoadRecieved: (epId, payload) {
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            handleIncomingBytes(epId, payload.bytes!);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (_) {
      connectingEndpoints.remove(id);
    }
  }

  void _onConnectResult(String id, Status status) {
    connectingEndpoints.remove(id);
    if (status == Status.CONNECTED) {
      if (!linkedEndpoints.contains(id)) linkedEndpoints.add(id);
      failCooldownUntil.remove(id);
      setTargetVisual(id, Colors.cyanAccent, 'connected');
      forwardRecentRelaysToNewLinks();
    } else {
      linkedEndpoints.remove(id);
      failCooldownUntil[id] = DateTime.now().millisecondsSinceEpoch + 1500;
      setTargetVisual(id, Colors.amberAccent, 'discovered');
    }
  }

  void _onDisconnect(String id) {
    connectingEndpoints.remove(id);
    linkedEndpoints.remove(id);
    final idx = targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
    if (idx != -1) {
      final t = targets[idx] as Map;
      t['color'] = Colors.amberAccent;
      t['state'] = 'discovered';
      t['lastSeenMs'] = DateTime.now().millisecondsSinceEpoch;
    }
    onRadarStateChanged();
    enqueueConnect(id, highPriority: true);
    pumpConnectQueue();
  }

  void setTargetVisual(String id, Color color, String state) {
    for (final rawT in targets) {
      final t = rawT as Map;
      if (t['id'] == id) {
        t['color'] = color;
        t['state'] = state;
        t['lastSeenMs'] = DateTime.now().millisecondsSinceEpoch;
      }
    }
    onRadarStateChanged();
  }

  Future<bool> connectTo(String id) async {
    if (linkedEndpoints.contains(id)) return true;
    if (connectingEndpoints.contains(id)) return false;
    connectingEndpoints.add(id);
    try {
      await Nearby().requestConnection(
        advertiseName,
        id,
        onConnectionInitiated: _onConnectInit,
        onConnectionResult: _onConnectResult,
        onDisconnected: _onDisconnect,
      );
      for (int i = 0; i < 8; i++) {
        if (linkedEndpoints.contains(id)) return true;
        await Future.delayed(const Duration(milliseconds: 150));
      }
      return linkedEndpoints.contains(id);
    } catch (_) {
      connectingEndpoints.remove(id);
      failCooldownUntil[id] = DateTime.now().millisecondsSinceEpoch + 1500;
      return false;
    }
  }

  Future<bool> sendBytes(String epId, Uint8List bytes) async {
    for (int i = 0; i < 2; i++) {
      try {
        if (!linkedEndpoints.contains(epId)) {
          final ok = await connectTo(epId);
          if (!ok) {
            await Future.delayed(const Duration(milliseconds: 200));
            continue;
          }
        }
        await Nearby().sendBytesPayload(epId, bytes);
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  void broadcastPacket(MeshPacket packet, {List? explicitEndpoints}) {
    if (processedIds.length >= 1500) {
      processedIds.remove(processedIds.first);
    }
    processedIds.add(packet.messageId);
    recentRelayPackets[packet.messageId] = packet;

    final bytes = Uint8List.fromList(utf8.encode(packet.encodePacket()));
    final sendIds = List.empty(growable: true);

    if (explicitEndpoints != null) {
      for (final rawT in explicitEndpoints) {
        final epId = (rawT as Map)['id'] as String;
        if (!sendIds.contains(epId)) sendIds.add(epId);
      }
    }
    for (final epId in linkedEndpoints) {
      if (!sendIds.contains(epId)) sendIds.add(epId);
    }
    for (final epId in sendIds) {
      unawaited(sendBytes(epId as String, bytes));
    }
  }

  void relayPacket(MeshPacket packet, String fromId) {
    if (packet.ttl <= 1) return;
    final relay = MeshPacket(
      messageId: packet.messageId,
      senderId: packet.senderId,
      senderName: packet.senderName,
      targetId: packet.targetId,
      ttl: packet.ttl - 1,
      type: packet.type,
      timestampMs: packet.timestampMs,
      encryptedPayload: packet.encryptedPayload,
      lat: packet.lat,
      lng: packet.lng,
    );
    final relayBytes = Uint8List.fromList(utf8.encode(relay.encodePacket()));
    for (final ep in List.of(linkedEndpoints)) {
      if (ep != fromId) unawaited(sendBytes(ep as String, relayBytes));
    }
  }

  void handleIncomingBytes(String fromId, Uint8List bytes) {
    try {
      final raw = utf8.decode(bytes);
      final packet = MeshPacket.tryDecodePacket(raw);
      if (packet == null) return;
      final ageMs = DateTime.now().millisecondsSinceEpoch - packet.timestampMs;
      if (ageMs > 15 * 60 * 1000) return;
      if (packet.messageId.isEmpty || packet.senderId.isEmpty) return;

      if (packet.lat != null && packet.lng != null) {
        senderLocations[packet.senderId] = LatLng(packet.lat!, packet.lng!);
      }

      upsertTarget(
        id: fromId,
        senderId: packet.senderId,
        name: packet.senderName,
        color: linkedEndpoints.contains(fromId)
            ? Colors.cyanAccent
            : Colors.amberAccent,
        state: linkedEndpoints.contains(fromId) ? 'connected' : 'discovered',
        lat: packet.lat,
        lng: packet.lng,
        isElnaseh: true,
      );

      onPacketReceived(fromId, packet);
    } catch (_) {}
  }

  void disposeCore() {
    _healthTimer?.cancel();
    Future.microtask(() async {
      try {
        await Nearby().stopAdvertising();
      } catch (_) {}
      try {
        await Nearby().stopDiscovery();
      } catch (_) {}
      try {
        await Nearby().stopAllEndpoints();
      } catch (_) {}
    });
  }
}

// ---------------------------------------------------------------------------
// 2. طبقة الإنترنت المعزولة للرادار (بث واستقبال واستكشاف عبر الشبكة)
// ---------------------------------------------------------------------------
class OnlineRadarBridge {
  final void Function(MeshPacket packet) onOnlinePacketReceived;
  final void Function(bool online) onOnlineStatusChanged;

  RealtimeChannel? _channel;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;

  bool isOnline = false;
  bool enabled = true;
  String deviceId = '';
  String senderName = '';
  String channelName = 'elnaseh_radar_v1';

  OnlineRadarBridge({
    required this.onOnlinePacketReceived,
    required this.onOnlineStatusChanged,
  });

  void configure({
    required String deviceId,
    required String senderName,
    required bool enabled,
  }) {
    this.deviceId = deviceId;
    this.senderName = senderName;
    this.enabled = enabled;
  }

  Future<void> start() async {
    if (!enabled) {
      await stop();
      return;
    }

    try {
      final client = Supabase.instance.client;
      await _channel?.unsubscribe().catchError((_) {});

      final ch = client.channel(
        channelName,
        opts: const RealtimeChannelConfig(self: false),
      );

      ch.onBroadcast(
        event: 'radar_packet',
        callback: (payload, _) {
          try {
            final raw = payload['packet'];
            if (raw is! String) return;
            final pkt = MeshPacket.tryDecodePacket(raw);
            if (pkt != null) {
              onOnlinePacketReceived(pkt);
            }
          } catch (_) {}
        },
      );

      ch.subscribe((status, err) {
        final connected = status == RealtimeSubscribeStatus.subscribed;
        if (isOnline != connected) {
          isOnline = connected;
          onOnlineStatusChanged(connected);
        }
        if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            err != null) {
          _scheduleReconnect();
        }
      });

      _channel = ch;
      _startHeartbeat();
      _sendImmediatePresence();
    } catch (_) {
      isOnline = false;
      onOnlineStatusChanged(false);
      _scheduleReconnect();
    }
  }

  void _sendImmediatePresence() {
    if (!enabled || deviceId.isEmpty) return;
    final pulse = MeshPacket(
      messageId: 'hb_${deviceId}_${DateTime.now().millisecondsSinceEpoch}',
      senderId: deviceId,
      senderName: senderName.isEmpty ? 'مستخدم' : senderName,
      targetId: 'ALL',
      ttl: 1,
      type: 'LOC',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: '',
    );
    unawaited(publishPacket(pulse));
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!enabled || deviceId.isEmpty) return;
      _sendImmediatePresence();
    });
  }

  void _scheduleReconnect() {
    if (!enabled) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 6), () {
      if (enabled) unawaited(start());
    });
  }

  Future<void> publishPacket(MeshPacket packet) async {
    if (!enabled || _channel == null) return;
    try {
      await _channel!.sendBroadcastMessage(
        event: 'radar_packet',
        payload: {'packet': packet.encodePacket()},
      );
    } catch (_) {}
  }

  Future<void> stop() async {
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    isOnline = false;
    onOnlineStatusChanged(false);
    try {
      await _channel?.unsubscribe();
    } catch (_) {}
    _channel = null;
  }
}

// ---------------------------------------------------------------------------
// 3. شاشة الرادار الموحدة (جاري البحث + خريطة الموقع الحالي + خريطة الثقة + الصوت)
// ---------------------------------------------------------------------------
class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin {
  late AnimationController _sweepController;
  late AnimationController _pulseController;
  late IsolatedRadarCore _radarCore;
  late OnlineRadarBridge _onlineBridge;

  final _messageLog = List.empty(growable: true);
  final _sosLocations = {};
  final _voiceCache = {};
  final _ackedNames = List.empty(growable: true);
  final _pendingSos = Queue();
  final _onlinePeers = {};
  final _trustRecords = {};

  final Random _rng = Random();
  final AudioPlayer _alarmPlayer = AudioPlayer();
  final AudioPlayer _voicePlayer = AudioPlayer();
  final Battery _battery = Battery();

  static const int _defaultLongRangeTtl = 10;
  static const int _archiveRetentionMs = 24 * 60 * 60 * 1000;

  bool _isSosSending = false;
  bool _fetchingLocation = false;
  bool _dialogOpen = false;
  bool _batterySaver = false;
  bool _isPlayingVoice = false;
  bool _torchOn = false;
  bool _sosRouteActive = false;
  bool _onlineRadarEnabled = true;

  int _batteryLevel = 27;
  int _healthTicks = 0;
  int _torchBlinkCycles = 0;
  Position? _myPosition;

  String? _trackedSenderName;
  LatLng? _trackedTargetPoint;
  double? _lastTrackedDistanceMeters;
  String _movementTrendText = 'بانتظار الحركة';

  Timer? _archiveTimer;
  Timer? _resetSosTimer;
  Timer? _batteryTimer;
  Timer? _sendSoundStopTimer;
  Timer? _alarmRepeatTimer;
  Timer? _torchTimer;
  StreamSubscription<Position>? _livePositionSub;

  String _userName = '';
  String _deviceId = '';
  String _sharedKey = 'Elnaseh_Key_1';
  int _maxTtl = _defaultLongRangeTtl;
  String? _activeSosId;
  int _activeSosCount = 0;

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = 'com.elnaseh.app';

  String get _effectiveName =>
      _userName.trim().isEmpty ? 'مستخدم' : _userName.trim();

  String get _advertiseName {
    final shortId =
        _deviceId.length > 6 ? _deviceId.substring(0, 6) : _deviceId;
    final prefix = 'E_${shortId}_';
    final left = max(0, 17 - prefix.runes.length);
    final safeName = String.fromCharCodes(_effectiveName.runes.take(left));
    return '$prefix$safeName';
  }

  void _recordTrustPeer({
    required String key,
    required String name,
    required String source,
    required int trustScore,
    required String statusLabel,
    double? lat,
    double? lng,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = _trustRecords[key] as Map?;
    final prevScore = (existing?['trustScore'] as int?) ?? 40;
    final nextScore = max(prevScore, trustScore).clamp(0, 100);
    final existingPt = existing?['point'] as LatLng?;
    final nextPt = (lat != null && lng != null) ? LatLng(lat, lng) : existingPt;

    _trustRecords[key] = {
      'key': key,
      'name': name.isEmpty ? 'جهاز' : name,
      'source': source,
      'trustScore': nextScore,
      'statusLabel': statusLabel,
      'lastSeenMs': now,
      'point': nextPt,
    };
  }

  @override
  void initState() {
    super.initState();
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);

    _radarCore = IsolatedRadarCore(
      strategy: strategy,
      serviceId: serviceId,
      onPacketReceived: (fromId, packet) {
        _handleUnifiedPacket(packet, fromLocalEpId: fromId);
      },
      onPeerFoundAlert: (peerName, isAppPeer) {
        _recordTrustPeer(
          key: peerName,
          name: peerName,
          source: isAppPeer ? 'تطبيق الناصح' : 'جهاز قريب',
          trustScore: isAppPeer ? 70 : 50,
          statusLabel: 'تم العثور عليه',
        );
        _showToast('تم العثور على جهاز: $peerName', Colors.cyan);
      },
      onRadarStateChanged: () {
        for (final rawT in _radarCore.targets) {
          final t = rawT as Map;
          final name = (t['name'] as String?) ?? 'جهاز';
          final id = (t['id'] as String?) ?? name;
          final isConn = _radarCore.linkedEndpoints.contains(id);
          final isApp = (t['isElnaseh'] as bool?) ?? false;
          _recordTrustPeer(
            key: name,
            name: name,
            source: isApp ? 'تطبيق الناصح' : 'قريب',
            trustScore: isConn ? 90 : (isApp ? 70 : 50),
            statusLabel: isConn ? 'متصل الآن' : 'تم العثور عليه',
          );
        }
        if (mounted) setState(() {});
      },
    );

    _onlineBridge = OnlineRadarBridge(
      onOnlinePacketReceived: (packet) {
        _handleUnifiedPacket(packet, fromLocalEpId: null);
      },
      onOnlineStatusChanged: (_) {
        if (mounted) setState(() {});
      },
    );

    _voicePlayer.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _isPlayingVoice = false);
    });

    _initializeApp();
  }

  Future<void> _initializeApp() async {
    unawaited(_refreshBattery());
    await _loadSettings();
    _pruneExpiredArchiveMessages();
    if (!mounted) return;
    _startBatteryWatch();
    _startArchiveMaintenanceTimer();
    unawaited(_startSystem());
  }

  void _startArchiveMaintenanceTimer() {
    _archiveTimer?.cancel();
    _archiveTimer = Timer.periodic(const Duration(seconds: 90), (_) {
      if (!mounted) return;
      _healthTicks++;
      if (_healthTicks % 1 == 0) {
        _pruneExpiredArchiveMessages();
      }
    });
  }

  bool _isOlderThan24Hours(int timestampMs) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return (now - timestampMs) > _archiveRetentionMs;
  }

  void _pruneExpiredArchiveMessages() {
    final cutoffMs = DateTime.now().millisecondsSinceEpoch - _archiveRetentionMs;
    if (mounted) {
      setState(() {
        _messageLog.removeWhere((rawMsg) {
          final m = rawMsg as SosMessage;
          return _isOlderThan24Hours(m.timestampMs);
        });
      });
    }
    try {
      (DatabaseHelper.instance as dynamic).deleteMessagesOlderThan(cutoffMs);
    } catch (_) {}
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('deviceId');
    if (id == null || id.isEmpty) {
      final raw = CryptoHelper.generateRandomKey();
      id = raw.length >= 8 ? raw.substring(0, 8) : raw.padRight(8, '0');
      await prefs.setString('deviceId', id);
    }

    var key = prefs.getString('sharedKey');
    if (key == null || key.isEmpty) {
      key = CryptoHelper.generateRandomKey();
      await prefs.setString('sharedKey', key);
    }

    final savedTtl = prefs.getInt('maxTtl');
    final effectiveTtl =
        (savedTtl == null || savedTtl < _defaultLongRangeTtl)
            ? _defaultLongRangeTtl
            : savedTtl;

    if (!mounted) return;
    setState(() {
      _userName = (prefs.getString('userName') ?? '').trim();
      _maxTtl = effectiveTtl;
      _batterySaver = prefs.getBool('batterySaver') ?? false;
      _onlineRadarEnabled = prefs.getBool('onlineRadarEnabled') ?? true;
      _deviceId = id!;
      _sharedKey = key!;
    });

    _radarCore.configure(
      advertiseName: _advertiseName,
      deviceId: _deviceId,
      maxTtl: _maxTtl,
      batterySaver: _batterySaver,
    );

    _onlineBridge.configure(
      deviceId: _deviceId,
      senderName: _effectiveName,
      enabled: _onlineRadarEnabled,
    );
  }

  void _startBatteryWatch() {
    _batteryTimer?.cancel();
    unawaited(_refreshBattery());
    _batteryTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_refreshBattery()),
    );
  }

  Future<void> _refreshBattery() async {
    try {
      final lvl = await _battery.batteryLevel;
      if (mounted && lvl != _batteryLevel) {
        setState(() => _batteryLevel = lvl);
      }
    } catch (_) {}
  }

  String _formatTime(int timestampMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _formatMeters(double meters) {
    if (meters < 1000) {
      return '${meters.toStringAsFixed(0)} م';
    }
    return '${(meters / 1000).toStringAsFixed(2)} كم';
  }

  String _bearingToArabicDirection(double bearingDeg) {
    final normalized = (bearingDeg + 360) % 360;
    if (normalized >= 337.5 || normalized < 22.5) return 'شمال';
    if (normalized >= 22.5 && normalized < 67.5) return 'شمال شرق';
    if (normalized >= 67.5 && normalized < 112.5) return 'شرق';
    if (normalized >= 112.5 && normalized < 157.5) return 'جنوب شرق';
    if (normalized >= 157.5 && normalized < 202.5) return 'جنوب';
    if (normalized >= 202.5 && normalized < 247.5) return 'جنوب غرب';
    if (normalized >= 247.5 && normalized < 292.5) return 'غرب';
    return 'شمال غرب';
  }

  void _updateTrackingMetrics(Position newPos) {
    if (!_sosRouteActive || _trackedTargetPoint == null) return;
    final currentDist = Geolocator.distanceBetween(
      newPos.latitude,
      newPos.longitude,
      _trackedTargetPoint!.latitude,
      _trackedTargetPoint!.longitude,
    );

    String trend = _movementTrendText;
    if (_lastTrackedDistanceMeters != null) {
      final diff = _lastTrackedDistanceMeters! - currentDist;
      if (diff > 3.0) {
        trend = 'تقترب نحوه (-${_formatMeters(diff)})';
      } else if (diff < -3.0) {
        trend = 'تبتعد عنه (+${_formatMeters(diff.abs())})';
      } else {
        trend = 'ثابت حاليًا';
      }
    }

    _lastTrackedDistanceMeters = currentDist;
    _movementTrendText = trend;
  }

  Future<void> _activateRouteAndDistanceForIncomingSos({
    required String senderName,
    required LatLng targetPoint,
  }) async {
    _sosRouteActive = true;
    _trackedSenderName = senderName;
    _trackedTargetPoint = targetPoint;
    _movementTrendText = 'جاري حساب المسافة والاتجاه...';

    await _fetchLocation();

    if (_myPosition != null) {
      _lastTrackedDistanceMeters = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        targetPoint.latitude,
        targetPoint.longitude,
      );
    } else {
      _lastTrackedDistanceMeters = null;
    }

    _livePositionSub?.cancel();
    try {
      _livePositionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 3,
        ),
      ).listen((pos) {
        if (!mounted || !_sosRouteActive) return;
        _updateTrackingMetrics(pos);
        setState(() => _myPosition = pos);
      });
    } catch (_) {}

    if (mounted) setState(() {});
  }

  void _stopSosRouteAndTracking() {
    _livePositionSub?.cancel();
    _livePositionSub = null;
    _sosRouteActive = false;
    if (!mounted) return;
    setState(() {
      _trackedSenderName = null;
      _trackedTargetPoint = null;
      _lastTrackedDistanceMeters = null;
      _movementTrendText = 'بانتظار الحركة';
    });
  }

  String _describeDistanceForSos(double? lat, double? lng) {
    if (lat == null || lng == null) {
      return 'بدون موقع GPS';
    }
    if (_myPosition == null) {
      return 'جاري تحديد موقعك...';
    }
    final meters = Geolocator.distanceBetween(
      _myPosition!.latitude,
      _myPosition!.longitude,
      lat,
      lng,
    );
    return _formatMeters(meters);
  }

  int _estimateHops(int packetTtl) {
    final base = max(_maxTtl, packetTtl);
    return max(1, base - packetTtl + 1);
  }

  Future<void> _setTorchSafe(bool enable) async {
    try {
      if (enable) {
        await TorchLight.enableTorch();
        _torchOn = true;
      } else {
        await TorchLight.disableTorch();
        _torchOn = false;
      }
    } catch (_) {
      _torchOn = false;
    }
  }

  void _startRemoteAttentionTorch() {
    _torchTimer?.cancel();
    _torchBlinkCycles = 0;

    _torchTimer = Timer.periodic(const Duration(milliseconds: 600),
        (timer) async {
      if (!mounted || !_dialogOpen || _torchBlinkCycles >= 40) {
        timer.cancel();
        await _setTorchSafe(false);
        return;
      }
      _torchBlinkCycles++;
      await _setTorchSafe(!_torchOn);
    });
  }

  Future<void> _playSendAlertSound({bool hasVoice = false}) async {
    _sendSoundStopTimer?.cancel();
    try {
      await _voicePlayer.stop().catchError((_) {});
      if (mounted) setState(() => _isPlayingVoice = false);
      await _alarmPlayer.stop().catchError((_) {});
      await _alarmPlayer.setVolume(1.0).catchError((_) {});
      await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
      final duration = Duration(seconds: hasVoice ? 4 : 2);
      _sendSoundStopTimer = Timer(duration, () async {
        await _alarmPlayer.stop().catchError((_) {});
      });
    } catch (_) {}
  }

  Future<void> _playReceiveAlertSound({bool hasVoice = false}) async {
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _startRemoteAttentionTorch();

    Future<void> triggerOnce() async {
      if (!mounted || !_dialogOpen) return;
      try {
        HapticFeedback.heavyImpact();
        await _voicePlayer.stop().catchError((_) {});
        if (mounted) setState(() => _isPlayingVoice = false);
        await _alarmPlayer.stop().catchError((_) {});
        await _alarmPlayer.setVolume(1.0).catchError((_) {});
        await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
        if (hasVoice) {
          _sendSoundStopTimer?.cancel();
          _sendSoundStopTimer = Timer(const Duration(seconds: 2), () async {
            await _alarmPlayer.stop().catchError((_) {});
          });
        }
      } catch (_) {}
    }

    await triggerOnce();

    _alarmRepeatTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (!mounted || !_dialogOpen) {
        _alarmRepeatTimer?.cancel();
        return;
      }
      await triggerOnce();
    });
  }

  Future<void> _stopAllSounds() async {
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _torchTimer?.cancel();
    await _setTorchSafe(false);
    await _alarmPlayer.stop().catchError((_) {});
    await _voicePlayer.stop().catchError((_) {});
    if (mounted) setState(() => _isPlayingVoice = false);
  }

  Future<void> _openCurrentLocationMap({
    LatLng? focusPoint,
    String? senderName,
  }) async {
    if (!mounted) return;
    if (_myPosition == null) {
      await _fetchLocation();
    }

    final targetPt = focusPoint ?? _trackedTargetPoint;
    final nameLabel = senderName ?? _trackedSenderName ?? 'الهدف';

    final sosPts = List.empty(growable: true);
    for (final v in _sosLocations.values) {
      if (v is LatLng) sosPts.add(v);
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MapTrackingScreen(
          myPosition: _myPosition,
          targetPoint: targetPt,
          targetName: nameLabel,
          movementTrendText: _movementTrendText,
          sosLocations: sosPts,
        ),
      ),
    );
  }

  Future<void> _openTrustMap() async {
    if (!mounted) return;
    if (_myPosition == null) {
      await _fetchLocation();
    }

    final items = List.empty(growable: true);
    _trustRecords.forEach((_, rawRec) {
      items.add(Map.of(rawRec as Map));
    });
    items.sort(
      (a, b) => ((b as Map)['trustScore'] as int)
          .compareTo(((a as Map)['trustScore'] as int)),
    );

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TrustMapScreen(
          myPosition: _myPosition,
          trustRecords: items,
          onOpenTargetOnMap: (pt, label) => _openCurrentLocationMap(
            focusPoint: pt,
            senderName: label,
          ),
        ),
      ),
    );
  }

  void _openMessageArchive() {
    _pruneExpiredArchiveMessages();
    final validMessages = _messageLog
        .where((rawMsg) => !_isOlderThan24Hours((rawMsg as SosMessage).timestampMs))
        .toList();

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: Row(
            children: [
              const Icon(Icons.history, color: Colors.cyanAccent, size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'أرشيف الرسائل (24 ساعة)',
                  style: TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
              Text(
                '${validMessages.length}',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 14),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: validMessages.isEmpty
                ? const Center(
                    child: Text(
                      'لا توجد رسائل مرسلة أو مستقبلة خلال آخر 24 ساعة',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                  )
                : ListView.separated(
                    itemCount: validMessages.length,
                    separatorBuilder: (_, __) =>
                        const Divider(color: Colors.white12, height: 10),
                    itemBuilder: (_, idx) {
                      final m = validMessages[idx] as SosMessage;
                      final isSentByMe = m.sender.startsWith('أنا');
                      final timeStr = _formatTime(m.timestampMs);
                      final hasVoice = _voiceCache[m.id] != null;
                      final hasSosRoute =
                          !isSentByMe && m.lat != null && m.lng != null;
                      final distStr = hasSosRoute
                          ? _describeDistanceForSos(m.lat, m.lng)
                          : null;

                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: isSentByMe
                              ? Colors.cyanAccent.withValues(alpha: 0.08)
                              : Colors.redAccent.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSentByMe
                                ? Colors.cyanAccent.withValues(alpha: 0.25)
                                : Colors.redAccent.withValues(alpha: 0.25),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  isSentByMe ? Icons.outbox : Icons.move_to_inbox,
                                  size: 16,
                                  color: isSentByMe
                                      ? Colors.cyanAccent
                                      : Colors.redAccent,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    m.sender,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                Text(
                                  timeStr,
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              m.content,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                            if (hasVoice) ...[
                              const SizedBox(height: 8),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(0, 28),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () =>
                                    unawaited(_playOrStopVoice(m.id)),
                                icon: const Icon(
                                  Icons.volume_up,
                                  color: Colors.cyanAccent,
                                  size: 16,
                                ),
                                label: const Text(
                                  'تشغيل / إيقاف الصوت',
                                  style: TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ],
                            if (hasSosRoute) ...[
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '📏 $distStr',
                                    style: const TextStyle(
                                      color: Colors.cyanAccent,
                                      fontSize: 11,
                                    ),
                                  ),
                                  InkWell(
                                    onTap: () async {
                                      final pt = LatLng(m.lat!, m.lng!);
                                      await _activateRouteAndDistanceForIncomingSos(
                                        senderName: m.sender,
                                        targetPoint: pt,
                                      );
                                      if (ctx.mounted) Navigator.pop(ctx);
                                      await _openCurrentLocationMap(
                                        focusPoint: pt,
                                        senderName: m.sender,
                                      );
                                    },
                                    child: const Text(
                                      'خريطة الموقع الحالي والطريق',
                                      style: TextStyle(
                                        color: Colors.amberAccent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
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
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق',
                  style: TextStyle(color: Colors.cyanAccent)),
            ),
          ],
        ),
      ),
    );
  }

  String _packPayload(String text, {Uint8List? voiceBytes}) {
    final obj = {
      'text': text,
      if (voiceBytes != null) 'voice': base64Encode(voiceBytes),
    };
    return CryptoHelper.encrypt(jsonEncode(obj), _sharedKey);
  }

  ({String text, Uint8List? voiceBytes})? _unpackPayload(String encrypted) {
    final plain = CryptoHelper.decrypt(encrypted, _sharedKey);
    if (plain == null) return null;
    try {
      final decoded = jsonDecode(plain);
      if (decoded is Map) {
        final text = (decoded['text'] ?? '').toString();
        Uint8List? voice;
        final rawVoice = decoded['voice'];
        if (rawVoice is String && rawVoice.isNotEmpty) {
          voice = base64Decode(rawVoice);
        }
        return (text: text, voiceBytes: voice);
      }
    } catch (_) {}
    return (text: plain, voiceBytes: null);
  }

  Future<void> _playOrStopVoice(String msgId) async {
    if (_isPlayingVoice) {
      await _voicePlayer.stop().catchError((_) {});
      if (mounted) setState(() => _isPlayingVoice = false);
      return;
    }

    final bytes = _voiceCache[msgId] as Uint8List?;
    if (bytes == null || bytes.isEmpty) {
      _showToast('لا يوجد مقطع صوتي لهذه الرسالة', Colors.orange);
      return;
    }

    try {
      _sendSoundStopTimer?.cancel();
      _alarmRepeatTimer?.cancel();
      await _alarmPlayer.stop().catchError((_) {});
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/sos_voice_$msgId.m4a');
      await file.writeAsBytes(bytes, flush: true);
      if (mounted) setState(() => _isPlayingVoice = true);
      await _voicePlayer.play(DeviceFileSource(file.path));
    } catch (_) {
      if (mounted) setState(() => _isPlayingVoice = false);
      _showToast('تعذر تشغيل المقطع الصوتي', Colors.red);
    }
  }

  @override
  void dispose() {
    _archiveTimer?.cancel();
    _resetSosTimer?.cancel();
    _batteryTimer?.cancel();
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _torchTimer?.cancel();
    _livePositionSub?.cancel();
    _setTorchSafe(false);
    _alarmPlayer.dispose();
    _voicePlayer.dispose();
    unawaited(_onlineBridge.stop());
    _radarCore.disposeCore();
    _sweepController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _startSystem() async {
    final perms = await [
      Permission.location,
      Permission.locationWhenInUse,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
    ].request();

    final locOk = (perms[Permission.locationWhenInUse]?.isGranted ?? false) ||
        (perms[Permission.location]?.isGranted ?? false);
    final btScanOk = perms[Permission.bluetoothScan]?.isGranted ?? true;
    final btConnOk = perms[Permission.bluetoothConnect]?.isGranted ?? true;

    if (!locOk || !btScanOk || !btConnOk) {
      _showToast(
        'فعّل أذونات الموقع والبلوتوث والأجهزة القريبة ليظهر الجهاز المجاور',
        Colors.orange,
      );
    }

    unawaited(_fetchLocation());
    await _radarCore.startCore();
    unawaited(_onlineBridge.start());
  }

  Future<void> _manualRefreshRadar() async {
    unawaited(_refreshBattery());
    unawaited(_fetchLocation());
    _pruneExpiredArchiveMessages();
    _showToast('جاري البحث عن الأجهزة القريبة...', Colors.cyan);
    await _radarCore.manualRefresh();
    if (_onlineRadarEnabled) {
      unawaited(_onlineBridge.start());
    }
  }

  Future<Position?> _fetchLocation() async {
    if (_fetchingLocation) return _myPosition;
    _fetchingLocation = true;
    try {
      try {
        if (!await Geolocator.isLocationServiceEnabled()) {
          return _myPosition;
        }
      } catch (_) {}

      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted && _myPosition == null) {
        _updateTrackingMetrics(last);
        setState(() => _myPosition = last);
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 4),
      );
      if (mounted) {
        _updateTrackingMetrics(pos);
        setState(() => _myPosition = pos);
      }
      return pos;
    } catch (_) {
      return _myPosition;
    } finally {
      _fetchingLocation = false;
    }
  }

  void _handleUnifiedPacket(MeshPacket packet, {String? fromLocalEpId}) {
    final ageMs = DateTime.now().millisecondsSinceEpoch - packet.timestampMs;
    if (ageMs > 15 * 60 * 1000) return;
    if (packet.messageId.isEmpty || packet.senderId.isEmpty) return;

    if (packet.lat != null && packet.lng != null) {
      _radarCore.senderLocations[packet.senderId] =
          LatLng(packet.lat!, packet.lng!);
    }

    if (packet.senderId != _deviceId) {
      final isNewOnline =
          fromLocalEpId == null && !_onlinePeers.containsKey(packet.senderId);
      if (fromLocalEpId == null) {
        _onlinePeers[packet.senderId] = {
          'name': packet.senderName,
          'lastSeenMs': DateTime.now().millisecondsSinceEpoch,
          'lat': packet.lat,
          'lng': packet.lng,
        };
      }
      _recordTrustPeer(
        key: packet.senderName,
        name: packet.senderName,
        source: fromLocalEpId != null ? 'قريب' : 'شبكة',
        trustScore: fromLocalEpId != null ? 92 : 75,
        statusLabel: 'نشط ومؤكد',
        lat: packet.lat,
        lng: packet.lng,
      );
      if (isNewOnline) {
        _showToast('تم العثور على جهاز: ${packet.senderName}', Colors.cyan);
      }
      if (mounted) setState(() {});
    }

    if (_sosRouteActive &&
        packet.lat != null &&
        packet.lng != null &&
        _trackedSenderName == packet.senderName &&
        _trackedTargetPoint != null) {
      _trackedTargetPoint = LatLng(packet.lat!, packet.lng!);
      if (_myPosition != null) {
        _updateTrackingMetrics(_myPosition!);
      }
    }

    if (packet.type == 'LOC') {
      if (!_radarCore.processedIds.contains(packet.messageId)) {
        _radarCore.processedIds.add(packet.messageId);
        if (fromLocalEpId != null) {
          _radarCore.relayPacket(packet, fromLocalEpId);
        }
      }
      return;
    }

    if (packet.type == 'ACK') {
      if (packet.targetId == _deviceId || packet.messageId == _activeSosId) {
        if (mounted) {
          setState(() {
            if (!_ackedNames.contains(packet.senderName)) {
              _ackedNames.add(packet.senderName);
            }
          });
        }
        _recordTrustPeer(
          key: packet.senderName,
          name: packet.senderName,
          source: fromLocalEpId != null ? 'قريب' : 'شبكة',
          trustScore: 98,
          statusLabel: 'أكد الاستلام',
          lat: packet.lat,
          lng: packet.lng,
        );
      }
      final ackKey = 'ack_${packet.messageId}_${packet.senderId}';
      if (!_radarCore.processedIds.contains(ackKey)) {
        _radarCore.processedIds.add(ackKey);
        if (fromLocalEpId != null) {
          _radarCore.relayPacket(packet, fromLocalEpId);
        }
      }
      return;
    }

    if (packet.senderId == _deviceId) return;

    if (_radarCore.processedIds.contains(packet.messageId)) {
      if (fromLocalEpId != null) {
        _radarCore.relayPacket(packet, fromLocalEpId);
      }
      return;
    }

    if (_radarCore.processedIds.length >= 1500) {
      _radarCore.processedIds.remove(_radarCore.processedIds.first);
    }
    _radarCore.processedIds.add(packet.messageId);
    _radarCore.recentRelayPackets[packet.messageId] = packet;

    final unpacked = _unpackPayload(packet.encryptedPayload);
    if (unpacked == null) return;

    if (unpacked.voiceBytes != null) {
      _voiceCache[packet.messageId] = unpacked.voiceBytes!;
    }

    final hopsCount = _estimateHops(packet.ttl);
    final sourceTag = fromLocalEpId != null
        ? (hopsCount > 1 ? 'مباشر عبر أجهزة قريبة' : 'قريب')
        : 'شبكة';
    final baseText = unpacked.text.isNotEmpty
        ? unpacked.text
        : (unpacked.voiceBytes != null ? 'رسالة صوتية طارئة' : '');
    final displayText = '$baseText • [$sourceTag]';

    final msg = SosMessage(
      id: packet.messageId,
      sender: packet.senderName,
      ttl: packet.ttl,
      content: displayText,
      timestampMs: packet.timestampMs,
      type: packet.type,
      lat: packet.lat,
      lng: packet.lng,
    );

    if (mounted) {
      setState(() {
        _messageLog.insert(0, msg);
        if (_messageLog.length > 200) _messageLog.removeLast();
      });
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

    unawaited(_handleArrivalLocationAndAck(packet, msg));
    if (fromLocalEpId != null) {
      _radarCore.relayPacket(packet, fromLocalEpId);
    }
  }

  Future<void> _handleArrivalLocationAndAck(
    MeshPacket packet,
    SosMessage msg,
  ) async {
    final pos = await _fetchLocation();
    if (packet.lat != null && packet.lng != null) {
      final targetPt = LatLng(packet.lat!, packet.lng!);
      _sosLocations[packet.messageId] = targetPt;
      await _activateRouteAndDistanceForIncomingSos(
        senderName: packet.senderName,
        targetPoint: targetPt,
      );
    }

    final ack = MeshPacket(
      messageId: packet.messageId,
      senderId: _deviceId,
      senderName: _effectiveName,
      targetId: packet.senderId,
      ttl: _maxTtl,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt('ACK', _sharedKey),
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    _radarCore.broadcastPacket(ack);
    if (_onlineRadarEnabled) {
      unawaited(_onlineBridge.publishPacket(ack));
    }

    if (mounted) _pushAlert(msg);
  }

  void _pushAlert(SosMessage msg) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    _pendingSos.add(msg);
    _showNextAlert();
  }

  void _showNextAlert() {
    if (_dialogOpen || _pendingSos.isEmpty || !mounted) return;
    _dialogOpen = true;
    final msg = _pendingSos.removeFirst() as SosMessage;

    final hasLoc = msg.lat != null && msg.lng != null;
    final distText = hasLoc ? _describeDistanceForSos(msg.lat, msg.lng) : null;
    final timeText = _formatTime(msg.timestampMs);
    final hasVoice = _voiceCache[msg.id] != null;

    String dirSummary = '';
    if (hasLoc && _myPosition != null) {
      final bearing = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        msg.lat!,
        msg.lng!,
      );
      dirSummary =
          '🧭 الاتجاه نحوه: ${_bearingToArabicDirection(bearing)} (${bearing.toStringAsFixed(0)}°)';
    }

    unawaited(_playReceiveAlertSound(hasVoice: hasVoice));

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: Text(
            'استغاثة من ${msg.sender}',
            style: const TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(msg.content, style: const TextStyle(color: Colors.white70)),
              const SizedBox(height: 10),
              Text(
                '🕒 الوقت: $timeText',
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
              if (distText != null) ...[
                const SizedBox(height: 4),
                Text(
                  '📏 المسافة الآن: $distText',
                  style:
                      const TextStyle(color: Colors.cyanAccent, fontSize: 12),
                ),
              ],
              if (dirSummary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  dirSummary,
                  style:
                      const TextStyle(color: Colors.greenAccent, fontSize: 12),
                ),
              ],
              if (hasVoice) ...[
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.cyanAccent,
                  ),
                  onPressed: () async {
                    await _playOrStopVoice(msg.id);
                    setLocal(() {});
                  },
                  icon: Icon(
                    _isPlayingVoice ? Icons.stop : Icons.play_arrow,
                    color: Colors.black,
                  ),
                  label: Text(
                    _isPlayingVoice
                        ? 'إيقاف الرسالة الصوتية'
                        : 'تشغيل الرسالة الصوتية',
                    style: const TextStyle(color: Colors.black),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: _stopAllSounds,
              child: const Text('إيقاف الصوت والفلاش',
                  style: TextStyle(color: Colors.amberAccent)),
            ),
            if (hasLoc)
              TextButton(
                onPressed: () async {
                  await _stopAllSounds();
                  final pt = LatLng(msg.lat!, msg.lng!);
                  await _activateRouteAndDistanceForIncomingSos(
                    senderName: msg.sender,
                    targetPoint: pt,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _openCurrentLocationMap(
                    focusPoint: pt,
                    senderName: msg.sender,
                  );
                },
                child: const Text('خريطة الموقع الحالي',
                    style: TextStyle(color: Colors.cyanAccent)),
              ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () async {
                await _stopAllSounds();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('إغلاق', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    ).then((_) async {
      _alarmRepeatTimer?.cancel();
      _torchTimer?.cancel();
      await _setTorchSafe(false);
      await _alarmPlayer.stop().catchError((_) {});
      _dialogOpen = false;
      if (mounted && _pendingSos.isNotEmpty) _showNextAlert();
    });
  }

  Future<void> _sendSos({String? targetId, String? targetName}) async {
    if (_isSosSending) return;
    if (targetId == null &&
        _radarCore.targets.isEmpty &&
        _onlinePeers.isEmpty &&
        !_onlineBridge.isOnline) {
      _showToast('جاري البحث... لا توجد أجهزة متاحة بعد', Colors.orange);
      return;
    }

    final ctrl = TextEditingController();

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Text(
          targetName != null ? 'استغاثة إلى $targetName' : 'إرسال استغاثة SOS',
          style: const TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'اكتب وصف الحالة...',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('إرسال', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (result == null) return;
    final cleanText = result.trim();
    if (cleanText.isEmpty) {
      _showToast('اكتب وصف الحالة قبل الإرسال', Colors.orange);
      return;
    }

    final list = targetId == null
        ? List.of(_radarCore.targets)
        : _radarCore.targets
            .where((rawT) => (rawT as Map)['id'] == targetId)
            .toList();

    setState(() {
      _isSosSending = true;
      _ackedNames.clear();
      _activeSosCount = max(
        list.length,
        max(_onlinePeers.length, _onlineBridge.isOnline ? 1 : 0),
      );
    });

    unawaited(_playSendAlertSound(hasVoice: false));

    final pos = await _fetchLocation();
    final now = DateTime.now().millisecondsSinceEpoch;
    final sentTimeText = _formatTime(now);
    final msgId = '${now}_${_rng.nextInt(9999)}';
    final longRangeTtl = max(_maxTtl, _defaultLongRangeTtl);
    _activeSosId = msgId;
    _resetSosTimer?.cancel();

    final packet = MeshPacket(
      messageId: msgId,
      senderId: _deviceId,
      senderName: _effectiveName,
      targetId: targetId ?? 'ALL',
      ttl: longRangeTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: _packPayload(cleanText),
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    if (pos != null) {
      _sosLocations[msgId] = LatLng(pos.latitude, pos.longitude);
    }

    final sentMsg = SosMessage(
      id: msgId,
      sender: 'أنا ($sentTimeText)',
      ttl: longRangeTtl,
      content: cleanText,
      timestampMs: now,
      type: 'SOS',
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    setState(() {
      _messageLog.insert(0, sentMsg);
      if (_messageLog.length > 200) _messageLog.removeLast();
    });

    unawaited(
      DatabaseHelper.instance.saveMessage({
        'id': packet.messageId,
        'sender': packet.senderName,
        'content': cleanText,
        'ttl': packet.ttl,
        'lat': packet.lat,
        'lng': packet.lng,
        'timestampMs': packet.timestampMs,
        'type': packet.type,
      }),
    );

    if (list.isNotEmpty || _radarCore.linkedEndpoints.isNotEmpty) {
      _radarCore.broadcastPacket(packet, explicitEndpoints: list);
    }
    if (_onlineRadarEnabled) {
      unawaited(_onlineBridge.publishPacket(packet));
    }

    await Future.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    setState(() => _isSosSending = false);

    final modeNote = _onlineBridge.isOnline ? 'قريب + شبكة' : 'قريب';
    _showToast(
      _ackedNames.isEmpty
          ? 'أُرسلت الساعة $sentTimeText ($modeNote • بانتظار التأكيد)'
          : 'أُرسلت الساعة $sentTimeText • تأكيد من ${_ackedNames.length}/$_activeSosCount',
      _ackedNames.isEmpty ? Colors.orange : Colors.green,
    );

    _resetSosTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() => _activeSosId = null);
    });
  }

  void _showToast(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(color: Colors.white)),
          backgroundColor: color,
        ),
      );
  }

  Future<void> _openSettings() async {
    unawaited(_refreshBattery());
    final nameCtrl = TextEditingController(text: _effectiveName);
    int ttl = _maxTtl;
    bool saver = _batterySaver;
    bool onlineOn = _onlineRadarEnabled;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: const Text('الإعدادات', style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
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
              DropdownButton<int>(
                value: ttl,
                dropdownColor: const Color(0xFF1A1F2B),
                isExpanded: true,
                style: const TextStyle(color: Colors.white),
                items: const [
                  DropdownMenuItem(value: 8, child: Text('نطاق متوسط')),
                  DropdownMenuItem(value: 10, child: Text('نطاق واسع')),
                  DropdownMenuItem(value: 15, child: Text('نطاق أقصى للطوارئ')),
                ],
                onChanged: (v) {
                  if (v != null) setLocal(() => ttl = v);
                },
              ),
              SwitchListTile(
                value: onlineOn,
                activeColor: Colors.cyanAccent,
                title: const Text('الاتصال بالشبكة',
                    style: TextStyle(color: Colors.white)),
                onChanged: (v) => setLocal(() => onlineOn = v),
              ),
              SwitchListTile(
                value: saver,
                activeColor: Colors.cyanAccent,
                title: const Text('توفير البطارية',
                    style: TextStyle(color: Colors.white)),
                onChanged: (v) => setLocal(() => saver = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent),
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                final cleanName = nameCtrl.text.trim().isEmpty
                    ? 'مستخدم'
                    : nameCtrl.text.trim();
                await prefs.setString('userName', cleanName);
                await prefs.setInt('maxTtl', ttl);
                await prefs.setBool('batterySaver', saver);
                await prefs.setBool('onlineRadarEnabled', onlineOn);
                if (!mounted) return;
                final changed = saver != _batterySaver;
                setState(() {
                  _userName = cleanName;
                  _maxTtl = ttl;
                  _batterySaver = saver;
                  _onlineRadarEnabled = onlineOn;
                });
                _radarCore.configure(
                  advertiseName: _advertiseName,
                  deviceId: _deviceId,
                  maxTtl: _maxTtl,
                  batterySaver: _batterySaver,
                );
                _onlineBridge.configure(
                  deviceId: _deviceId,
                  senderName: _effectiveName,
                  enabled: _onlineRadarEnabled,
                );
                unawaited(_radarCore.ensureAdvertising(forceRestart: true));
                unawaited(_radarCore.ensureDiscovery(forceRestart: true));
                unawaited(_onlineBridge.start());
                if (changed) _radarCore.startHealthLoop();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('حفظ', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: Row(
            children: [
              const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 20),
              const SizedBox(width: 6),
              const Text(
                'الناصح',
                style: TextStyle(color: Colors.white, fontSize: 17),
              ),
              const Spacer(),
              Text(
                '🔋 $_batteryLevel%',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'خريطة الموقع الحالي',
              icon: const Icon(Icons.my_location, color: Colors.cyanAccent),
              onPressed: () async {
                await _fetchLocation();
                if (!mounted) return;
                await _openCurrentLocationMap(
                  focusPoint: _myPosition != null
                      ? LatLng(_myPosition!.latitude, _myPosition!.longitude)
                      : _trackedTargetPoint,
                  senderName: _trackedSenderName ?? 'موقعك الحالي',
                );
              },
            ),
            IconButton(
              tooltip: 'خريطة الثقة',
              icon: const Icon(Icons.verified_user, color: Colors.greenAccent),
              onPressed: () => unawaited(_openTrustMap()),
            ),
            IconButton(
              tooltip: 'أرشيف الرسائل (24 ساعة)',
              icon: const Icon(Icons.history, color: Colors.amberAccent),
              onPressed: _openMessageArchive,
            ),
            IconButton(
              tooltip: 'الإعدادات',
              icon: const Icon(Icons.settings, color: Colors.white70),
              onPressed: _openSettings,
            ),
            IconButton(
              tooltip: 'التعليمات',
              icon: const Icon(Icons.help_outline, color: Colors.white70),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const HelpScreen()),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              _buildStatusBar(),
              if (_sosRouteActive &&
                  _trackedTargetPoint != null &&
                  _trackedSenderName != null)
                _buildSosRouteBanner(),
              Expanded(child: _buildRadar()),
              if (_messageLog.isNotEmpty) _buildLatestCard(),
              _buildBottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSosRouteBanner() {
    final target = _trackedTargetPoint!;
    String distNow = 'جاري الحساب...';
    String dirText = 'بانتظار الموقع';

    if (_myPosition != null) {
      final meters = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        target.latitude,
        target.longitude,
      );
      distNow = _formatMeters(meters);
      final bearing = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        target.latitude,
        target.longitude,
      );
      dirText =
          '${_bearingToArabicDirection(bearing)} (${bearing.toStringAsFixed(0)}°)';
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2234),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.navigation, color: Colors.cyanAccent, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'مسار وطريق استغاثة $_trackedSenderName',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
              InkWell(
                onTap: () => unawaited(
                  _openCurrentLocationMap(
                    focusPoint: target,
                    senderName: _trackedSenderName,
                  ),
                ),
                child: const Text(
                  'خريطة الموقع • ',
                  style: TextStyle(color: Colors.cyanAccent, fontSize: 11),
                ),
              ),
              InkWell(
                onTap: _stopSosRouteAndTracking,
                child: const Text(
                  'إنهاء',
                  style: TextStyle(color: Colors.amberAccent, fontSize: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '📏 المسافة: $distNow',
                style: const TextStyle(
                  color: Colors.cyanAccent,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              Text(
                '🧭 الاتجاه: $dirText',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '🚶 $_movementTrendText',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBar() {
    final totalFound = _radarCore.targets.length + _onlinePeers.length;
    final statusLabel = totalFound == 0
        ? 'جاري البحث...'
        : 'تم العثور على $totalFound';
    final netBadge = _onlineBridge.isOnline ? 'متصل بالشبكة' : 'وضع قريب';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: const Color(0xFF161B22),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              if (totalFound == 0) ...[
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: Colors.cyanAccent,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                statusLabel,
                style: const TextStyle(
                  color: Colors.cyanAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          Text(
            '$netBadge • متصل: ${_radarCore.linkedEndpoints.length}',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildLatestCard() {
    final latest = _messageLog.first as SosMessage;
    final isSentByMe = latest.sender.startsWith('أنا');
    final timeText = _formatTime(latest.timestampMs);
    final hasVoice = _voiceCache[latest.id] != null;
    final hasIncomingSosLoc =
        !isSentByMe && latest.lat != null && latest.lng != null;
    final distText = hasIncomingSosLoc
        ? _describeDistanceForSos(latest.lat, latest.lng)
        : null;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.redAccent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.sos, color: Colors.redAccent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${latest.sender}: ${latest.content}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (hasIncomingSosLoc)
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  tooltip: 'خريطة الموقع الحالي',
                  icon: const Icon(Icons.map, color: Colors.amberAccent),
                  onPressed: () => unawaited(
                    _openCurrentLocationMap(
                      focusPoint: LatLng(latest.lat!, latest.lng!),
                      senderName: latest.sender,
                    ),
                  ),
                ),
              if (hasVoice) ...[
                const SizedBox(width: 6),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: Icon(
                    _isPlayingVoice
                        ? Icons.stop_circle
                        : Icons.play_circle_fill,
                    color: Colors.cyanAccent,
                  ),
                  onPressed: () => unawaited(_playOrStopVoice(latest.id)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            distText != null
                ? '🕒 $timeText  •  📏 $distText'
                : '🕒 $timeText',
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
      color: const Color(0xFF161B22),
      child: Row(
        children: [
          IconButton(
            tooltip: 'تحديث البحث',
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFF21262D),
              padding: const EdgeInsets.all(12),
            ),
            onPressed: () => unawaited(_manualRefreshRadar()),
            icon: const Icon(Icons.refresh, color: Colors.cyanAccent),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'خريطة الموقع الحالي',
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFF21262D),
              padding: const EdgeInsets.all(12),
            ),
            onPressed: () async {
              await _fetchLocation();
              if (!mounted) return;
              await _openCurrentLocationMap(
                focusPoint: _myPosition != null
                    ? LatLng(_myPosition!.latitude, _myPosition!.longitude)
                    : _trackedTargetPoint,
                senderName: _trackedSenderName ?? 'موقعك الحالي',
              );
            },
            icon: const Icon(Icons.my_location, color: Colors.cyanAccent),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'خريطة الثقة',
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFF21262D),
              padding: const EdgeInsets.all(12),
            ),
            onPressed: () => unawaited(_openTrustMap()),
            icon: const Icon(Icons.verified_user, color: Colors.greenAccent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _isSosSending ? null : () => unawaited(_sendSos()),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.sos, color: Colors.white),
              label: Text(
                _isSosSending ? 'جاري الإرسال...' : 'إرسال استغاثة SOS',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRadar() {
    final displayNodes = List.empty(growable: true);
    for (final rawT in _radarCore.targets) {
      final t = rawT as Map;
      displayNodes.add({
        'id': t['id'],
        'name': t['name'],
        'isConnected': _radarCore.linkedEndpoints.contains(t['id']),
        'isElnaseh': (t['isElnaseh'] as bool?) ?? false,
        'isOnlinePeer': false,
      });
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    _onlinePeers.forEach((peerId, rawPeer) {
      final p = rawPeer as Map;
      final lastSeen = (p['lastSeenMs'] as int?) ?? now;
      if ((now - lastSeen) <= 120000) {
        final alreadyLocal = displayNodes.any(
          (rawN) => (rawN as Map)['name'] == p['name'],
        );
        if (!alreadyLocal) {
          displayNodes.add({
            'id': peerId,
            'name': p['name'] ?? 'جهاز',
            'isConnected': true,
            'isElnaseh': true,
            'isOnlinePeer': true,
          });
        }
      }
    });

    final totalCount = max(1, displayNodes.length);
    for (int i = 0; i < displayNodes.length; i++) {
      final node = displayNodes[i] as Map;
      node['angle'] = (i * (2 * pi / totalCount)) - (pi / 2);
      node['radius'] =
          displayNodes.length > 8 ? (i.isEven ? 115.0 : 142.0) : 135.0;
    }

    return Center(
      child: SizedBox(
        width: 310,
        height: 310,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: _sweepController,
              builder: (_, __) => CustomPaint(
                size: const Size(310, 310),
                painter: _RadarPainter(
                  sweepAngle: _sweepController.value * 2 * pi,
                  pulseScale: 0.85 + (_pulseController.value * 0.15),
                ),
              ),
            ),
            GestureDetector(
              onTap: () async {
                await _fetchLocation();
                if (!mounted) return;
                await _openCurrentLocationMap(
                  focusPoint: _myPosition != null
                      ? LatLng(_myPosition!.latitude, _myPosition!.longitude)
                      : _trackedTargetPoint,
                  senderName: _trackedSenderName ?? 'موقعك الحالي',
                );
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.cyanAccent.withValues(alpha: 0.2),
                      border: Border.all(color: Colors.cyanAccent, width: 2),
                    ),
                    child:
                        const Icon(Icons.person_pin, color: Colors.cyanAccent),
                  ),
                  const SizedBox(height: 3),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D1117).withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: Colors.cyanAccent.withValues(alpha: 0.6),
                      ),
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
            for (final rawNode in displayNodes)
              Builder(
                builder: (_) {
                  final node = rawNode as Map;
                  final angle = node['angle'] as double;
                  final radius = node['radius'] as double;
                  final id = node['id'] as String;
                  final isConnected = (node['isConnected'] as bool?) ?? false;
                  final isOnlinePeer = (node['isOnlinePeer'] as bool?) ?? false;
                  final color =
                      isConnected ? Colors.cyanAccent : Colors.amberAccent;
                  final name = node['name'] as String;
                  final isElnaseh = (node['isElnaseh'] as bool?) ?? false;
                  final statusTag = isOnlinePeer
                      ? 'عبر الشبكة'
                      : (isConnected ? 'متصل' : 'تم العثور عليه');

                  return Transform.translate(
                    offset: Offset(cos(angle) * radius, sin(angle) * radius),
                    child: GestureDetector(
                      onTap: () => unawaited(
                        _sendSos(
                          targetId: isOnlinePeer ? null : id,
                          targetName: name,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: color.withValues(alpha: 0.25),
                              border: Border.all(color: color, width: 2),
                            ),
                            child: Icon(
                              isOnlinePeer
                                  ? Icons.public
                                  : (isElnaseh
                                      ? Icons.smartphone
                                      : Icons.bluetooth),
                              color: color,
                              size: 18,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            name,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11),
                          ),
                          Text(
                            statusTag,
                            style: TextStyle(
                              color: color,
                              fontSize: 10,
                            ),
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
    );
  }
}

class TrustMapScreen extends StatelessWidget {
  final Position? myPosition;
  final List trustRecords;
  final Future<void> Function(LatLng point, String label) onOpenTargetOnMap;

  const TrustMapScreen({
    super.key,
    required this.myPosition,
    required this.trustRecords,
    required this.onOpenTargetOnMap,
  });

  Color _trustColor(int score) {
    if (score >= 85) return Colors.greenAccent;
    if (score >= 65) return Colors.cyanAccent;
    return Colors.amberAccent;
  }

  String _trustLevelText(int score) {
    if (score >= 85) return 'ثقة عالية';
    if (score >= 65) return 'ثقة متوسطة';
    return 'جديد / قيد التحقق';
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text(
            'خريطة الثقة',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: trustRecords.isEmpty
            ? const Center(
                child: Text(
                  'جاري البحث... لا توجد أجهزة مسجلة في خريطة الثقة بعد',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(14),
                itemCount: trustRecords.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (ctx, idx) {
                  final rec = trustRecords[idx] as Map;
                  final name = (rec['name'] as String?) ?? 'جهاز';
                  final source = (rec['source'] as String?) ?? 'قريب';
                  final score = (rec['trustScore'] as int?) ?? 50;
                  final statusLabel =
                      (rec['statusLabel'] as String?) ?? 'تم العثور عليه';
                  final pt = rec['point'] as LatLng?;
                  final badgeColor = _trustColor(score);

                  String distText = '';
                  if (myPosition != null && pt != null) {
                    final meters = Geolocator.distanceBetween(
                      myPosition!.latitude,
                      myPosition!.longitude,
                      pt.latitude,
                      pt.longitude,
                    );
                    distText = meters < 1000
                        ? '${meters.toStringAsFixed(0)} م'
                        : '${(meters / 1000).toStringAsFixed(2)} كم';
                  }

                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF161B22),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: badgeColor.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.verified_user,
                                color: badgeColor, size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: badgeColor.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${_trustLevelText(score)} ($score%)',
                                style: TextStyle(
                                  color: badgeColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'الحالة: $statusLabel • المصدر: $source',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                        if (distText.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            'المسافة: $distText',
                            style: const TextStyle(
                              color: Colors.cyanAccent,
                              fontSize: 11,
                            ),
                          ),
                        ],
                        if (pt != null) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: () async {
                                if (ctx.mounted) Navigator.pop(ctx);
                                await onOpenTargetOnMap(pt, name);
                              },
                              icon: const Icon(
                                Icons.map,
                                color: Colors.amberAccent,
                                size: 16,
                              ),
                              label: const Text(
                                'خريطة الموقع الحالي',
                                style: TextStyle(
                                  color: Colors.amberAccent,
                                  fontSize: 12,
                                ),
                              ),
                            ),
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
}

class MapTrackingScreen extends StatefulWidget {
  final Position? myPosition;
  final LatLng? targetPoint;
  final String targetName;
  final String movementTrendText;
  final List sosLocations;

  MapTrackingScreen({
    super.key,
    required this.myPosition,
    required this.targetPoint,
    required this.targetName,
    required this.movementTrendText,
    required this.sosLocations,
  });

  @override
  State<MapTrackingScreen> createState() => _MapTrackingScreenState();
}

class _MapTrackingScreenState extends State<MapTrackingScreen> {
  final MapController _mapController = MapController();
  Position? _currentPos;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _currentPos = widget.myPosition;
    unawaited(_refreshMyLocation());
  }

  Future<void> _refreshMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted && _currentPos == null) {
        setState(() => _currentPos = last);
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 4),
      );
      if (!mounted) return;
      setState(() => _currentPos = pos);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          _mapController.move(LatLng(pos.latitude, pos.longitude), 15);
        } catch (_) {}
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.targetPoint ??
        (_currentPos != null
            ? LatLng(_currentPos!.latitude, _currentPos!.longitude)
            : const LatLng(35.6781, 10.0963));

    final markers = List.empty(growable: true);
    if (_currentPos != null) {
      markers.add(
        Marker(
          point: LatLng(_currentPos!.latitude, _currentPos!.longitude),
          width: 96,
          height: 62,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.my_location, color: Colors.cyanAccent, size: 30),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D1117).withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.cyanAccent, width: 1),
                ),
                child: const Text(
                  'موقعك الحالي',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
    if (widget.targetPoint != null) {
      markers.add(
        Marker(
          point: widget.targetPoint!,
          width: 82,
          height: 56,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sos, color: Colors.redAccent, size: 30),
              Text(
                widget.targetName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  backgroundColor: Colors.redAccent,
                ),
              ),
            ],
          ),
        ),
      );
    }
    for (final rawPt in widget.sosLocations) {
      markers.add(
        Marker(
          point: rawPt as LatLng,
          width: 40,
          height: 40,
          child:
              const Icon(Icons.location_on, color: Colors.redAccent, size: 36),
        ),
      );
    }

    final lines = List.empty(growable: true);
    if (_currentPos != null && widget.targetPoint != null) {
      lines.add(
        Polyline(
          points: [
            LatLng(_currentPos!.latitude, _currentPos!.longitude),
            widget.targetPoint!,
          ],
          strokeWidth: 3.5,
          color: Colors.redAccent,
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text(
            'خريطة الموقع الحالي والطريق',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(initialCenter: center, initialZoom: 15),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.elnaseh.app',
                ),
                if (lines.isNotEmpty)
                  PolylineLayer(polylines: List.castFrom(lines)),
                MarkerLayer(markers: List.castFrom(markers)),
              ],
            ),
            if (_locating)
              Positioned(
                top: 12,
                right: 12,
                left: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1F2B).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.cyanAccent,
                        ),
                      ),
                      SizedBox(width: 8),
                      Text(
                        'جاري تحديد موقعك الحالي...',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            Positioned(
              bottom: 14,
              right: 14,
              child: FloatingActionButton.small(
                tooltip: 'موقعي الآن',
                backgroundColor: const Color(0xFF1A1F2B),
                onPressed: () => unawaited(_refreshMyLocation()),
                child: const Icon(Icons.my_location, color: Colors.cyanAccent),
              ),
            ),
            Positioned(
              bottom: 14,
              left: 14,
              child: FloatingActionButton.small(
                tooltip: 'فتح في الخرائط الخارجية',
                backgroundColor: const Color(0xFF1A1F2B),
                onPressed: () async {
                  final uri = Uri.parse(
                    'https://www.openstreetmap.org/?mlat=${center.latitude}&mlon=${center.longitude}#map=15/${center.latitude}/${center.longitude}',
                  );
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                child: const Icon(Icons.open_in_new, color: Colors.cyanAccent),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final double sweepAngle;
  final double pulseScale;

  const _RadarPainter({
    required this.sweepAngle,
    required this.pulseScale,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = size.width / 2;

    final ringPaint = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final factor in [0.33, 0.66, 1.0]) {
      canvas.drawCircle(center, maxR * factor * pulseScale, ringPaint);
    }

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        startAngle: 0,
        endAngle: pi / 2,
        colors: [
          Colors.cyanAccent.withValues(alpha: 0.0),
          Colors.cyanAccent.withValues(alpha: 0.32),
        ],
        transform: GradientRotation(sweepAngle),
      ).createShader(Rect.fromCircle(center: center, radius: maxR));

    canvas.drawCircle(center, maxR, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) =>
      oldDelegate.sweepAngle != sweepAngle || oldDelegate.pulseScale != pulseScale;
}

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text('التعليمات', style: TextStyle(color: Colors.white)),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'كيفية استخدام تطبيق الناصح للطوارئ',
              style: TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              '1. يبحث الرادار تلقائيًا عن الأجهزة القريبة ويُعلمك فور العثور على أي جهاز مع دعم الاتصال عبر الشبكة عند توفرها.\n'
              '2. تتيح «خريطة الموقع الحالي» عرض موقعك ومسار الاستغاثة على الخريطة، وتتيح «خريطة الثقة» متابعة مستوى ثقة الأجهزة.\n'
              '3. يحتفظ الأرشيف بالرسائل المرسلة والمستقبلة لمدة 24 ساعة فقط ثم يحذف القديم تلقائيًا.\n'
              '4. يصدر صوت التنبيه عند الإرسال لفترة قصيرة ثم يتوقف تلقائيًا، ويتكرر عند الاستقبال مع الاهتزاز وميض الفلاش حتى يتم إيقافه.',
              style: TextStyle(color: Colors.white70, fontSize: 15, height: 1.7),
            ),
            const SizedBox(height: 30),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('showInstructions', false);
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text(
                'فهمت، العودة للرادار',
                style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
