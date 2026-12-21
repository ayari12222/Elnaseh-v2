// lib/family_pulse_all.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/account_service.dart' hide UserAccount;

enum PulseState { safe, partial, danger }

DateTime? _parseDate(dynamic v) {
  if (v == null) return null;
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
  if (v is String) return DateTime.tryParse(v);
  return null;
}

// ═══════════════════════════════════════════════════════════════
// Models
// ═══════════════════════════════════════════════════════════════

class PulseMember {
  final String id;
  final String name;
  final String role;
  final String status;
  final double? lat;
  final double? lng;
  final double? accuracy;
  final double? speed;
  final double? heading;
  final double? altitude;
  final int? battery;
  final DateTime? lastSeen;
  final DateTime? lastPulseAt;

  const PulseMember({
    required this.id,
    required this.name,
    required this.role,
    required this.status,
    this.lat,
    this.lng,
    this.accuracy,
    this.speed,
    this.heading,
    this.altitude,
    this.battery,
    this.lastSeen,
    this.lastPulseAt,
  });

  bool get isOnline =>
      lastSeen != null && DateTime.now().difference(lastSeen!).inMinutes < 5;

  bool get isSos => status == 'sos';

  Map<String, dynamic> toJson({bool forCache = false}) => {
        'id': id,
        'name': name,
        'role': role,
        'status': status,
        'lat': lat,
        'lng': lng,
        'accuracy': accuracy,
        'speed': speed,
        'heading': heading,
        'altitude': altitude,
        'battery': battery,
        'lastSeen': forCache
            ? lastSeen?.millisecondsSinceEpoch
            : (lastSeen != null ? Timestamp.fromDate(lastSeen!) : null),
        'lastPulseAt': forCache
            ? lastPulseAt?.millisecondsSinceEpoch
            : (lastPulseAt != null ? Timestamp.fromDate(lastPulseAt!) : null),
      };

  factory PulseMember.fromJson(Map<String, dynamic> j) => PulseMember(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        role: (j['role'] ?? 'member').toString(),
        status: (j['status'] ?? 'safe').toString(),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        accuracy: (j['accuracy'] as num?)?.toDouble(),
        speed: (j['speed'] as num?)?.toDouble(),
        heading: (j['heading'] as num?)?.toDouble(),
        altitude: (j['altitude'] as num?)?.toDouble(),
        battery: (j['battery'] as num?)?.toInt(),
        lastSeen: _parseDate(j['lastSeen']),
        lastPulseAt: _parseDate(j['lastPulseAt']),
      );

  PulseMember copyWith({
    String? name,
    String? role,
    String? status,
    double? lat,
    double? lng,
    double? accuracy,
    double? speed,
    double? heading,
    double? altitude,
    int? battery,
    DateTime? lastSeen,
    DateTime? lastPulseAt,
  }) =>
      PulseMember(
        id: id,
        name: name ?? this.name,
        role: role ?? this.role,
        status: status ?? this.status,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
        accuracy: accuracy ?? this.accuracy,
        speed: speed ?? this.speed,
        heading: heading ?? this.heading,
        altitude: altitude ?? this.altitude,
        battery: battery ?? this.battery,
        lastSeen: lastSeen ?? this.lastSeen,
        lastPulseAt: lastPulseAt ?? this.lastPulseAt,
      );
}

class FamilyPulseSettings {
  final bool shareLocation;
  final bool shareSOS;
  final bool shareFall;
  final bool shareDDM;
  final bool voiceWhisper;
  final bool autoCircle;
  final bool silentGuardianEnabled;
  final String silentGuardianStart;
  final String silentGuardianEnd;
  final bool collectivePeaceEnabled;

  const FamilyPulseSettings({
    this.shareLocation = true,
    this.shareSOS = true,
    this.shareFall = true,
    this.shareDDM = true,
    this.voiceWhisper = true,
    this.autoCircle = true,
    this.silentGuardianEnabled = false,
    this.silentGuardianStart = '22:00',
    this.silentGuardianEnd = '06:00',
    this.collectivePeaceEnabled = true,
  });

  Map<String, dynamic> toJson() => {
        'shareLocation': shareLocation,
        'shareSOS': shareSOS,
        'shareFall': shareFall,
        'shareDDM': shareDDM,
        'voiceWhisper': voiceWhisper,
        'autoCircle': autoCircle,
        'silentGuardianEnabled': silentGuardianEnabled,
        'silentGuardianStart': silentGuardianStart,
        'silentGuardianEnd': silentGuardianEnd,
        'collectivePeaceEnabled': collectivePeaceEnabled,
      };

  factory FamilyPulseSettings.fromJson(Map<String, dynamic> j) =>
      FamilyPulseSettings(
        shareLocation: j['shareLocation'] != false,
        shareSOS: j['shareSOS'] != false,
        shareFall: j['shareFall'] != false,
        shareDDM: j['shareDDM'] != false,
        voiceWhisper: j['voiceWhisper'] != false,
        autoCircle: j['autoCircle'] != false,
        silentGuardianEnabled: j['silentGuardianEnabled'] == true,
        silentGuardianStart: (j['silentGuardianStart'] ?? '22:00').toString(),
        silentGuardianEnd: (j['silentGuardianEnd'] ?? '06:00').toString(),
        collectivePeaceEnabled: j['collectivePeaceEnabled'] != false,
      );
}

class FamilyPact {
  final String text;
  final List<String> signedBy;
  final DateTime? updatedAt;

  const FamilyPact({
    required this.text,
    required this.signedBy,
    this.updatedAt,
  });

  Map<String, dynamic> toJson({bool forCache = false}) => {
        'text': text,
        'signedBy': signedBy,
        'updatedAt': forCache
            ? updatedAt?.millisecondsSinceEpoch
            : (updatedAt != null ? Timestamp.fromDate(updatedAt!) : null),
      };

  factory FamilyPact.fromJson(Map<String, dynamic> j) => FamilyPact(
        text: (j['text'] ?? '').toString(),
        signedBy: List<String>.from(j['signedBy'] ?? const []),
        updatedAt: _parseDate(j['updatedAt']),
      );
}

class FamilyPulseGroup {
  final String id;
  final String name;
  final String ownerId;
  final String ownerName;
  final String inviteCode;
  final DateTime createdAt;
  final List<PulseMember> members;
  final FamilyPulseSettings settings;
  final FamilyPact? pact;
  final DateTime? lastPulseAt;

  const FamilyPulseGroup({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.ownerName,
    required this.inviteCode,
    required this.createdAt,
    required this.members,
    required this.settings,
    this.pact,
    this.lastPulseAt,
  });

  int get onlineCount => members.where((m) => m.isOnline).length;
  int get sosCount => members.where((m) => m.isSos).length;
  bool get everyoneSafe => sosCount == 0;

  PulseState get pulseState {
    if (sosCount > 0) return PulseState.danger;
    if (onlineCount < members.length) return PulseState.partial;
    return PulseState.safe;
  }

  Map<String, dynamic> toJson({bool forCache = false}) => {
        'id': id,
        'name': name,
        'ownerId': ownerId,
        'ownerName': ownerName,
        'inviteCode': inviteCode,
        'createdAt': forCache
            ? createdAt.millisecondsSinceEpoch
            : Timestamp.fromDate(createdAt),
        'members': members.map((m) => m.toJson(forCache: forCache)).toList(),
        'settings': settings.toJson(),
        'pact': pact?.toJson(forCache: forCache),
        'lastPulseAt': forCache
            ? lastPulseAt?.millisecondsSinceEpoch
            : (lastPulseAt != null ? Timestamp.fromDate(lastPulseAt!) : null),
      };

  factory FamilyPulseGroup.fromJson(Map<String, dynamic> j) => FamilyPulseGroup(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        ownerId: (j['ownerId'] ?? '').toString(),
        ownerName: (j['ownerName'] ?? '').toString(),
        inviteCode: (j['inviteCode'] ?? '').toString(),
        createdAt: _parseDate(j['createdAt']) ?? DateTime.now(),
        members: (j['members'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => PulseMember.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        settings: FamilyPulseSettings.fromJson(
          Map<String, dynamic>.from((j['settings'] as Map?) ?? const {}),
        ),
        pact: j['pact'] is Map
            ? FamilyPact.fromJson(Map<String, dynamic>.from(j['pact'] as Map))
            : null,
        lastPulseAt: _parseDate(j['lastPulseAt']),
      );

  FamilyPulseGroup copyWith({
    String? name,
    String? ownerId,
    String? ownerName,
    String? inviteCode,
    List<PulseMember>? members,
    FamilyPulseSettings? settings,
    FamilyPact? pact,
    DateTime? lastPulseAt,
  }) =>
      FamilyPulseGroup(
        id: id,
        name: name ?? this.name,
        ownerId: ownerId ?? this.ownerId,
        ownerName: ownerName ?? this.ownerName,
        inviteCode: inviteCode ?? this.inviteCode,
        createdAt: createdAt,
        members: members ?? this.members,
        settings: settings ?? this.settings,
        pact: pact ?? this.pact,
        lastPulseAt: lastPulseAt ?? this.lastPulseAt,
      );
}

class FamilyPulseAlert {
  final String id;
  final String fromId;
  final String fromName;
  final String kind;
  final String message;
  final double? lat;
  final double? lng;
  final DateTime createdAt;
  final List<Map<String, dynamic>> nearestResponders;
  final List<String> responders;
  final bool viaMesh;

  const FamilyPulseAlert({
    required this.id,
    required this.fromId,
    required this.fromName,
    required this.kind,
    required this.message,
    this.lat,
    this.lng,
    required this.createdAt,
    this.nearestResponders = const [],
    this.responders = const [],
    this.viaMesh = false,
  });

  Map<String, dynamic> toJson({bool forCache = false}) => {
        'id': id,
        'fromId': fromId,
        'fromName': fromName,
        'kind': kind,
        'message': message,
        'lat': lat,
        'lng': lng,
        'createdAt': forCache
            ? createdAt.millisecondsSinceEpoch
            : Timestamp.fromDate(createdAt),
        'nearestResponders': nearestResponders,
        'responders': responders,
        'viaMesh': viaMesh,
      };

  factory FamilyPulseAlert.fromJson(Map<String, dynamic> j) => FamilyPulseAlert(
        id: (j['id'] ?? '').toString(),
        fromId: (j['fromId'] ?? '').toString(),
        fromName: (j['fromName'] ?? '').toString(),
        kind: (j['kind'] ?? 'SOS').toString(),
        message: (j['message'] ?? '').toString(),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        createdAt: _parseDate(j['createdAt']) ?? DateTime.now(),
        nearestResponders: (j['nearestResponders'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        responders: List<String>.from(j['responders'] ?? const []),
        viaMesh: j['viaMesh'] == true,
      );
}

class RadarEntry {
  final String id;
  final String name;
  final String status;
  final double distanceKm;
  final double bearing;
  final String direction;
  final double lat;
  final double lng;
  final double? accuracy;
  final double? speed;

  const RadarEntry({
    required this.id,
    required this.name,
    required this.status,
    required this.distanceKm,
    required this.bearing,
    required this.direction,
    required this.lat,
    required this.lng,
    this.accuracy,
    this.speed,
  });

  String get distanceText {
    if (distanceKm < 1.0) {
      final meters = distanceKm * 1000;
      return '${meters.toStringAsFixed(0)} م';
    }
    return '${distanceKm.toStringAsFixed(2)} كم';
  }
}

// ═══════════════════════════════════════════════════════════════
// Service
// ═══════════════════════════════════════════════════════════════

class FamilyPulseService {
  FamilyPulseService._();
  static final FamilyPulseService instance = FamilyPulseService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const String _prefsFamilyId = 'elnaseh_family_id_v1';
  static const String _prefsQueue = 'elnaseh_family_queue_v1';
  static String _groupCacheKey(String id) => 'elnaseh_family_group_$id';
  static String _alertsCacheKey(String id) => 'elnaseh_family_alerts_$id';

  Timer? _pulseTimer;
  Timer? _healthTimer;
  Timer? _discoveryTimer;
  bool _flushing = false;

  MeshNetwork? _mesh;
  StreamSubscription<MeshMessage>? _meshSub;
  bool _meshReady = false;
  bool _internetAvailable = true;
  final Set<String> _seenMeshIds = <String>{};
  final StreamController<Map<String, dynamic>> _meshIncoming =
      StreamController<Map<String, dynamic>>.broadcast();

  final Map<String, Map<String, dynamic>> _discoveredFamilies = {};
  final StreamController<Map<String, Map<String, dynamic>>>
      _discoveryController = StreamController.broadcast();

  Stream<Map<String, dynamic>> get meshIncoming => _meshIncoming.stream;
  Stream<Map<String, Map<String, dynamic>>> get discoveredFamilies =>
      _discoveryController.stream;

  bool get isMeshReady => _meshReady;
  bool get isInternetAvailable => _internetAvailable;
  MeshNetwork? get mesh => _mesh;

  String _currentUserId() {
    final account = AccountService.instance.currentAccount;
    if (account != null && account.userId.trim().isNotEmpty) {
      return account.userId.trim().toUpperCase();
    }
    final fbUser = FirebaseAuth.instance.currentUser;
    if (fbUser != null && fbUser.uid.trim().isNotEmpty) {
      return fbUser.uid.trim().toUpperCase();
    }
    return '';
  }

  String _currentUserName() {
    final account = AccountService.instance.currentAccount;
    if (account != null && account.displayName.trim().isNotEmpty) {
      return account.displayName.trim();
    }
    final fbUser = FirebaseAuth.instance.currentUser;
    if (fbUser != null && (fbUser.displayName ?? '').trim().isNotEmpty) {
      return fbUser.displayName!.trim();
    }
    return 'عضو';
  }

  void bindMeshNetwork(MeshNetwork mesh) {
    _mesh = mesh;
    _meshSub?.cancel();
    try {
      _meshSub = mesh.onMessage.listen(
        _onMeshMessage,
        onError: (e) => debugPrint('[Pulse] mesh stream error: $e'),
      );
    } catch (e) {
      debugPrint('[Pulse] mesh listen error: $e');
    }
    _meshReady = true;
    startFamilyDiscovery();
  }

  void unbindMeshNetwork() {
    _meshSub?.cancel();
    _meshSub = null;
    _mesh = null;
    _meshReady = false;
    stopFamilyDiscovery();
  }

  void _onMeshMessage(MeshMessage msg) {
    try {
      String raw = '';
      try {
        raw = msg.payload.toString();
      } catch (_) {
        raw = msg.toString();
      }
      if (raw.isEmpty || raw == 'null') return;

      if (!raw.startsWith('{')) {
        try {
          raw = (msg as dynamic).message.toString();
        } catch (_) {}
      }
      if (raw.isEmpty || !raw.startsWith('{')) return;

      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);

      final id = (data['id'] ?? '').toString();
      if (id.isNotEmpty) {
        if (_seenMeshIds.contains(id)) return;
        _seenMeshIds.add(id);
        if (_seenMeshIds.length > 500) {
          _seenMeshIds.remove(_seenMeshIds.first);
        }
      }

      final incomingFamilyId = (data['familyId'] ?? '').toString();
      unawaited(_processMeshMessage(data, incomingFamilyId));
    } catch (e) {
      debugPrint('[Pulse] mesh parse error: $e');
    }
  }

  Future<void> _processMeshMessage(
    Map<String, dynamic> data,
    String incomingFamilyId,
  ) async {
    final op = (data['op'] ?? '').toString();

    if (op == 'family_announce') {
      await _handleFamilyAnnounce(data);
      _meshIncoming.add(data);
      return;
    }
    if (op == 'join_request') {
      await _handleIncomingJoinRequest(data);
      _meshIncoming.add(data);
      return;
    }
    if (op == 'join_accepted') {
      await _handleIncomingJoinAccepted(data);
      _meshIncoming.add(data);
      return;
    }

    final myFamilyId = await getCurrentFamily();
    if (myFamilyId != null &&
        myFamilyId.isNotEmpty &&
        incomingFamilyId.isNotEmpty &&
        incomingFamilyId != myFamilyId) {
      return;
    }

    switch (op) {
      case 'alert':
        await _handleIncomingAlert(data);
        break;
      case 'location':
        await _handleIncomingLocation(data);
        break;
      case 'pact':
        await _handleIncomingPact(data);
        break;
      default:
        break;
    }

    _meshIncoming.add(data);
  }

  Future<bool> _broadcastViaMesh(Map<String, dynamic> payload) async {
    final mesh = _mesh;
    if (mesh == null || !_meshReady) return false;
    try {
      final msg = jsonEncode(payload);
      await mesh.sendText(msg);
      return true;
    } catch (e) {
      debugPrint('[Pulse] mesh broadcast error: $e');
      return false;
    }
  }

  Future<void> announceFamilyViaMesh() async {
    final fid = await getCurrentFamily();
    if (fid == null || fid.isEmpty) return;

    final group = await getCachedGroup(fid);
    if (group == null) return;

    final payload = <String, dynamic>{
      'op': 'family_announce',
      'id': 'announce_${DateTime.now().millisecondsSinceEpoch}_${group.inviteCode}',
      'familyId': group.id,
      'familyName': group.name,
      'ownerId': group.ownerId,
      'ownerName': group.ownerName,
      'inviteCode': group.inviteCode,
      'memberCount': group.members.length,
      'createdAt': group.createdAt.millisecondsSinceEpoch,
    };

    await _broadcastViaMesh(payload);
  }

  void startFamilyDiscovery() {
    _discoveryTimer?.cancel();
    _discoveryTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      final fid = await getCurrentFamily();
      if (fid == null || fid.isEmpty) return;
      await announceFamilyViaMesh();
    });
    unawaited(announceFamilyViaMesh());
  }

  void stopFamilyDiscovery() {
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
  }

  Future<void> _handleFamilyAnnounce(Map<String, dynamic> data) async {
    try {
      final inviteCode = (data['inviteCode'] ?? '').toString().toUpperCase();
      if (inviteCode.isEmpty) return;

      final familyId = (data['familyId'] ?? '').toString();
      final familyName = (data['familyName'] ?? '').toString();
      final ownerId = (data['ownerId'] ?? '').toString();
      final ownerName = (data['ownerName'] ?? '').toString();
      final memberCount = (data['memberCount'] as num?)?.toInt() ?? 1;

      _discoveredFamilies[inviteCode] = {
        'familyId': familyId,
        'familyName': familyName,
        'ownerId': ownerId,
        'ownerName': ownerName,
        'inviteCode': inviteCode,
        'memberCount': memberCount,
        'discoveredAt': DateTime.now().millisecondsSinceEpoch,
      };

      _discoveryController
          .add(Map<String, Map<String, dynamic>>.from(_discoveredFamilies));
    } catch (e) {
      debugPrint('[Pulse] _handleFamilyAnnounce error: $e');
    }
  }

  Future<void> _handleIncomingAlert(Map<String, dynamic> data) async {
    final familyId = (data['familyId'] ?? '').toString();
    if (familyId.isEmpty) return;

    final alert = FamilyPulseAlert(
      id: (data['id'] ?? '').toString(),
      fromId: (data['fromId'] ?? '').toString(),
      fromName: (data['fromName'] ?? '').toString(),
      kind: (data['kind'] ?? 'SOS').toString(),
      message: (data['message'] ?? '').toString(),
      lat: (data['lat'] as num?)?.toDouble(),
      lng: (data['lng'] as num?)?.toDouble(),
      createdAt: DateTime.now(),
      viaMesh: true,
    );

    final cached = await getCachedAlerts(familyId);
    final exists = cached.any((a) => a.id == alert.id);
    if (!exists) {
      final updated = [alert, ...cached].take(30).toList();
      await cacheAlerts(familyId, updated);
    }

    if (alert.kind == 'SOS' || alert.kind == 'FALL' || alert.kind == 'DDM') {
      await _markMemberSosInCache(familyId, alert.fromId);
    }
  }

  Future<void> _handleIncomingLocation(Map<String, dynamic> data) async {
    final familyId = (data['familyId'] ?? '').toString();
    final memberId = (data['memberId'] ?? '').toString();
    final lat = (data['lat'] as num?)?.toDouble();
    final lng = (data['lng'] as num?)?.toDouble();
    if (familyId.isEmpty || memberId.isEmpty || lat == null || lng == null) {
      return;
    }

    await _updateMemberLocationInCache(
      familyId,
      memberId,
      lat,
      lng,
      accuracy: (data['accuracy'] as num?)?.toDouble(),
      speed: (data['speed'] as num?)?.toDouble(),
      battery: (data['battery'] as num?)?.toInt(),
    );
  }

  Future<void> _handleIncomingPact(Map<String, dynamic> data) async {
    final familyId = (data['familyId'] ?? '').toString();
    final memberId = (data['memberId'] ?? '').toString();
    if (familyId.isEmpty || memberId.isEmpty) return;
    await _signPactInCache(familyId, memberId);
  }

  Future<void> _handleIncomingJoinRequest(Map<String, dynamic> data) async {
    try {
      final code = (data['inviteCode'] ?? '').toString().toUpperCase();
      final memberId = (data['memberId'] ?? '').toString();
      final memberName = (data['memberName'] ?? '').toString();
      if (code.isEmpty || memberId.isEmpty) return;

      final myFamilyId = await getCurrentFamily();
      if (myFamilyId == null || myFamilyId.isEmpty) return;

      final myGroup = await getCachedGroup(myFamilyId);
      if (myGroup == null || myGroup.inviteCode != code) return;

      if (myGroup.members.any((m) => m.id == memberId)) {
        await _broadcastViaMesh({
          'op': 'join_accepted',
          'id': 'accepted_${DateTime.now().millisecondsSinceEpoch}',
          'familyId': myGroup.id,
          'memberId': memberId,
          'inviteCode': code,
          'familyName': myGroup.name,
          'ownerName': myGroup.ownerName,
          'ownerId': myGroup.ownerId,
        });
        return;
      }

      if (myGroup.members.length >= 8) return;

      final newMember = PulseMember(
        id: memberId,
        name: memberName,
        role: 'member',
        status: 'safe',
        lat: (data['lat'] as num?)?.toDouble(),
        lng: (data['lng'] as num?)?.toDouble(),
        lastSeen: DateTime.now(),
        lastPulseAt: DateTime.now(),
      );
      final updatedMembers = [...myGroup.members, newMember];
      await cacheGroup(myGroup.copyWith(members: updatedMembers));

      try {
        final familyRef = _db.collection('elnaseh_families').doc(myFamilyId);
        final familySnap = await familyRef.get();
        if (familySnap.exists) {
          await familyRef.update({
            'members': updatedMembers.map((m) => m.toJson()).toList(),
          });
        }
      } catch (_) {
        await _enqueueOp({
          'op': 'add_member',
          'familyId': myFamilyId,
          'memberId': memberId,
          'memberName': memberName,
          'lat': data['lat'],
          'lng': data['lng'],
        });
      }

      await _broadcastViaMesh({
        'op': 'join_accepted',
        'id': 'accepted_${DateTime.now().millisecondsSinceEpoch}',
        'familyId': myGroup.id,
        'memberId': memberId,
        'inviteCode': code,
        'familyName': myGroup.name,
        'ownerName': myGroup.ownerName,
        'ownerId': myGroup.ownerId,
      });
    } catch (e) {
      debugPrint('[Pulse] _handleIncomingJoinRequest error: $e');
    }
  }

  Future<void> _handleIncomingJoinAccepted(Map<String, dynamic> data) async {
    try {
      final familyId = (data['familyId'] ?? '').toString();
      final memberId = (data['memberId'] ?? '').toString();
      final inviteCode = (data['inviteCode'] ?? '').toString();
      final familyName = (data['familyName'] ?? '').toString();
      final ownerName = (data['ownerName'] ?? '').toString();
      final ownerId = (data['ownerId'] ?? '').toString();

      if (familyId.isEmpty || memberId.isEmpty) return;

      final currentUserId = _currentUserId();
      if (currentUserId.isEmpty ||
          currentUserId.toUpperCase() != memberId.toUpperCase()) {
        return;
      }

      final now = DateTime.now();
      final me = PulseMember(
        id: memberId,
        name: _currentUserName(),
        role: 'member',
        status: 'safe',
        lastSeen: now,
        lastPulseAt: now,
      );

      final existing = await getCachedGroup(familyId);
      if (existing != null) {
        if (!existing.members.any((m) => m.id == memberId)) {
          await cacheGroup(
            existing.copyWith(members: [...existing.members, me]),
          );
        }
      } else {
        await cacheGroup(
          FamilyPulseGroup(
            id: familyId,
            name: familyName.isEmpty ? 'عائلة' : familyName,
            ownerId: ownerId,
            ownerName: ownerName.isEmpty ? 'المالك' : ownerName,
            inviteCode: inviteCode,
            createdAt: now,
            members: [me],
            settings: const FamilyPulseSettings(),
            lastPulseAt: now,
          ),
        );
      }

      await saveCurrentFamily(familyId);
      await _enqueueOp({
        'op': 'sync_membership',
        'familyId': familyId,
        'memberId': memberId,
        'inviteCode': inviteCode,
      });
    } catch (e) {
      debugPrint('[Pulse] _handleIncomingJoinAccepted error: $e');
    }
  }

  Future<void> _markMemberSosInCache(String familyId, String memberId) async {
    try {
      final cached = await getCachedGroup(familyId);
      if (cached == null) return;
      final members = cached.members
          .map((m) => m.id == memberId ? m.copyWith(status: 'sos') : m)
          .toList();
      await cacheGroup(cached.copyWith(members: members));
    } catch (_) {}
  }

  Future<void> _updateMemberLocationInCache(
    String familyId,
    String memberId,
    double lat,
    double lng, {
    double? accuracy,
    double? speed,
    int? battery,
  }) async {
    try {
      final cached = await getCachedGroup(familyId);
      if (cached == null) return;
      final members = cached.members.map((m) {
        if (m.id == memberId) {
          return m.copyWith(
            lat: lat,
            lng: lng,
            accuracy: accuracy,
            speed: speed,
            battery: battery,
            lastSeen: DateTime.now(),
            lastPulseAt: DateTime.now(),
          );
        }
        return m;
      }).toList();
      await cacheGroup(cached.copyWith(members: members));
    } catch (_) {}
  }

  Future<void> _signPactInCache(String familyId, String memberId) async {
    try {
      final cached = await getCachedGroup(familyId);
      if (cached == null) return;
      final pact = cached.pact;
      final signed = List<String>.from(pact?.signedBy ?? const []);
      if (!signed.contains(memberId)) signed.add(memberId);
      await cacheGroup(
        cached.copyWith(
          pact: FamilyPact(
            text: pact?.text ??
                'نحن عائلة، نحمي بعضنا، ونستجيب لأي نداء استغاثة.',
            signedBy: signed,
            updatedAt: DateTime.now(),
          ),
        ),
      );
    } catch (_) {}
  }

  Future<bool> _checkInternet() async {
    try {
      await _db
          .collection('_health_check')
          .doc('ping')
          .set({'ts': FieldValue.serverTimestamp()}, SetOptions(merge: true))
          .timeout(const Duration(seconds: 3));
      _internetAvailable = true;
      return true;
    } catch (_) {
      _internetAvailable = false;
      return false;
    }
  }

  void startHealthMonitor() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      final online = await _checkInternet();
      if (online) unawaited(flushPendingOps());
    });
  }

  void stopHealthMonitor() {
    _healthTimer?.cancel();
    _healthTimer = null;
  }

  Future<void> saveCurrentFamily(String familyId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsFamilyId, familyId);
  }

  Future<String?> getCurrentFamily() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_prefsFamilyId);
  }

  Future<void> clearCurrentFamily() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsFamilyId);
  }

  Future<int> getPendingOpsCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_prefsQueue) ?? const []).length;
    } catch (_) {
      return 0;
    }
  }

  Future<void> cacheGroup(FamilyPulseGroup group) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _groupCacheKey(group.id),
        jsonEncode(group.toJson(forCache: true)),
      );
    } catch (_) {}
  }

  Future<FamilyPulseGroup?> getCachedGroup(String familyId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_groupCacheKey(familyId));
      if (raw == null || raw.isEmpty) return null;
      return FamilyPulseGroup.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> cacheAlerts(
      String familyId, List<FamilyPulseAlert> alerts) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _alertsCacheKey(familyId),
        jsonEncode(
            alerts.take(30).map((a) => a.toJson(forCache: true)).toList()),
      );
    } catch (_) {}
  }

  Future<List<FamilyPulseAlert>> getCachedAlerts(String familyId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_alertsCacheKey(familyId));
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List;
      return list
          .whereType<Map>()
          .map((e) => FamilyPulseAlert.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _enqueueOp(Map<String, dynamic> op) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_prefsQueue) ?? <String>[];
      list.add(jsonEncode(op));
      await prefs.setStringList(_prefsQueue, list);
    } catch (_) {}
  }

  Future<void> flushPendingOps() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(_prefsQueue) ?? <String>[];
      if (rawList.isEmpty) return;

      final remaining = <String>[];
      for (final raw in rawList) {
        try {
          final op = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          final opType = (op['op'] ?? '').toString();
          final familyId = (op['familyId'] ?? '').toString();
          bool sent = false;

          try {
            if (opType == 'create_family') {
              sent = await _flushCreateFamily(op);
            } else if (opType == 'add_member') {
              sent = await _flushAddMember(op);
            } else if (opType == 'sync_membership') {
              sent = await _flushSyncMembership(op);
            } else if (opType == 'alert') {
              await sendFamilyAlert(
                familyId: familyId,
                fromId: (op['fromId'] ?? '').toString(),
                fromName: (op['fromName'] ?? '').toString(),
                kind: (op['kind'] ?? 'SOS').toString(),
                message: (op['message'] ?? '').toString(),
                lat: (op['lat'] as num?)?.toDouble(),
                lng: (op['lng'] as num?)?.toDouble(),
                queueOnFail: false,
                allowMesh: false,
              );
              sent = true;
            } else if (opType == 'location') {
              final lat = (op['lat'] as num?)?.toDouble();
              final lng = (op['lng'] as num?)?.toDouble();
              if (lat == null || lng == null) continue;
              await updateMemberLocation(
                familyId: familyId,
                memberId: (op['memberId'] ?? '').toString(),
                lat: lat,
                lng: lng,
                accuracy: (op['accuracy'] as num?)?.toDouble(),
                speed: (op['speed'] as num?)?.toDouble(),
                battery: (op['battery'] as num?)?.toInt(),
                queueOnFail: false,
                allowMesh: false,
              );
              sent = true;
            } else if (opType == 'pact') {
              await signPact(
                familyId: familyId,
                memberId: (op['memberId'] ?? '').toString(),
                queueOnFail: false,
                allowMesh: false,
              );
              sent = true;
            } else if (opType == 'join_family') {
              sent = await _flushJoinFamily(op);
            }
          } catch (_) {}

          if (!sent) remaining.add(raw);
        } catch (_) {
          remaining.add(raw);
        }
      }
      await prefs.setStringList(_prefsQueue, remaining);
    } finally {
      _flushing = false;
    }
  }

  Future<bool> _flushCreateFamily(Map<String, dynamic> op) async {
    try {
      final localId = (op['localId'] ?? '').toString();
      final familyName = (op['familyName'] ?? '').toString();
      final ownerId = (op['ownerId'] ?? '').toString();
      final ownerName = (op['ownerName'] ?? '').toString();
      final inviteCode = (op['inviteCode'] ?? '').toString();
      final createdAtMs = (op['createdAt'] as num?)?.toInt();
      final createdAt = createdAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
          : DateTime.now();

      if (familyName.isEmpty || ownerId.isEmpty || inviteCode.isEmpty) {
        return false;
      }

      final inviteSnap =
          await _db.collection('elnaseh_family_invites').doc(inviteCode).get();
      if (inviteSnap.exists) {
        op['inviteCode'] = _generateInviteCode();
        await _enqueueOp(op);
        return false;
      }

      final localGroup = await getCachedGroup(localId);
      if (localGroup == null) return false;

      final docRef = _db.collection('elnaseh_families').doc();
      final remoteGroup = FamilyPulseGroup(
        id: docRef.id,
        name: familyName,
        ownerId: ownerId,
        ownerName: ownerName,
        inviteCode: inviteCode,
        createdAt: createdAt,
        members: localGroup.members,
        settings: localGroup.settings,
        pact: localGroup.pact,
        lastPulseAt: localGroup.lastPulseAt,
      );

      await docRef
          .set(remoteGroup.toJson())
          .timeout(const Duration(seconds: 5));
      await _db.collection('elnaseh_family_invites').doc(inviteCode).set({
        'familyId': docRef.id,
        'familyName': familyName,
        'ownerName': ownerName,
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 5));

      final currentFid = await getCurrentFamily();
      if (currentFid == localId) await saveCurrentFamily(docRef.id);
      await cacheGroup(remoteGroup);

      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(_prefsQueue) ?? <String>[];
      final updated = <String>[];
      for (final raw in rawList) {
        try {
          final o = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          if ((o['familyId'] ?? '').toString() == localId) {
            o['familyId'] = docRef.id;
          }
          updated.add(jsonEncode(o));
        } catch (_) {
          updated.add(raw);
        }
      }
      await prefs.setStringList(_prefsQueue, updated);
      await prefs.remove(_groupCacheKey(localId));

      _internetAvailable = true;
      return true;
    } catch (e) {
      debugPrint('[Pulse] _flushCreateFamily error: $e');
      _internetAvailable = false;
      return false;
    }
  }

  Future<bool> _flushAddMember(Map<String, dynamic> op) async {
    try {
      final familyId = (op['familyId'] ?? '').toString();
      final memberId = (op['memberId'] ?? '').toString();
      final memberName = (op['memberName'] ?? '').toString();
      if (familyId.isEmpty || memberId.isEmpty) return false;

      final familyRef = _db.collection('elnaseh_families').doc(familyId);
      final familySnap = await familyRef.get();
      if (!familySnap.exists) return false;

      final current = FamilyPulseGroup.fromJson(
        Map<String, dynamic>.from(familySnap.data()!),
      );
      if (current.members.any((m) => m.id == memberId)) return true;

      final updatedMembers = [
        ...current.members,
        PulseMember(
          id: memberId,
          name: memberName,
          role: 'member',
          status: 'safe',
          lat: (op['lat'] as num?)?.toDouble(),
          lng: (op['lng'] as num?)?.toDouble(),
          lastSeen: DateTime.now(),
          lastPulseAt: DateTime.now(),
        ),
      ];
      await familyRef.update({
        'members': updatedMembers.map((m) => m.toJson()).toList(),
      });
      return true;
    } catch (e) {
      debugPrint('[Pulse] _flushAddMember error: $e');
      return false;
    }
  }

  Future<bool> _flushSyncMembership(Map<String, dynamic> op) async {
    try {
      final familyId = (op['familyId'] ?? '').toString();
      final memberId = (op['memberId'] ?? '').toString();
      if (familyId.isEmpty || memberId.isEmpty) return false;

      final familyRef = _db.collection('elnaseh_families').doc(familyId);
      final familySnap = await familyRef.get();
      if (!familySnap.exists) return false;

      final current = FamilyPulseGroup.fromJson(
        Map<String, dynamic>.from(familySnap.data()!),
      );
      if (current.members.any((m) => m.id == memberId)) {
        await cacheGroup(current);
        await saveCurrentFamily(familyId);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[Pulse] _flushSyncMembership error: $e');
      return false;
    }
  }

  Future<bool> _flushJoinFamily(Map<String, dynamic> op) async {
    try {
      final code = (op['inviteCode'] ?? '').toString().toUpperCase();
      final memberId = (op['memberId'] ?? '').toString();
      final memberName = (op['memberName'] ?? '').toString();
      if (code.isEmpty || memberId.isEmpty) return false;

      final inviteSnap =
          await _db.collection('elnaseh_family_invites').doc(code).get();
      if (!inviteSnap.exists) return false;

      final familyId = (inviteSnap.data()?['familyId'] ?? '').toString();
      if (familyId.isEmpty) return false;

      final familyRef = _db.collection('elnaseh_families').doc(familyId);
      final familySnap = await familyRef.get();
      if (!familySnap.exists) return false;

      final current = FamilyPulseGroup.fromJson(
        Map<String, dynamic>.from(familySnap.data()!),
      );
      if (current.members.any((m) => m.id == memberId)) {
        await saveCurrentFamily(familyId);
        await cacheGroup(current);
        return true;
      }

      final updatedMembers = [
        ...current.members,
        PulseMember(
          id: memberId,
          name: memberName,
          role: 'member',
          status: 'safe',
          lat: (op['lat'] as num?)?.toDouble(),
          lng: (op['lng'] as num?)?.toDouble(),
          lastSeen: DateTime.now(),
          lastPulseAt: DateTime.now(),
        ),
      ];
      await familyRef.update({
        'members': updatedMembers.map((m) => m.toJson()).toList(),
      });
      final updated = current.copyWith(members: updatedMembers);
      await saveCurrentFamily(familyId);
      await cacheGroup(updated);
      return true;
    } catch (e) {
      debugPrint('[Pulse] _flushJoinFamily error: $e');
      return false;
    }
  }

  static String _generateInviteCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = math.Random.secure();
    final body =
        List.generate(6, (_) => chars[rnd.nextInt(chars.length)]).join();
    return 'FAM-$body';
  }

  Future<FamilyPulseGroup?> createFamily({
    required String familyName,
    required String ownerId,
    required String ownerName,
    double? lat,
    double? lng,
  }) async {
    final inviteCode = _generateInviteCode();
    final now = DateTime.now();
    final owner = PulseMember(
      id: ownerId,
      name: ownerName,
      role: 'owner',
      status: 'safe',
      lat: lat,
      lng: lng,
      lastSeen: now,
      lastPulseAt: now,
    );

    final localId = 'local_${now.millisecondsSinceEpoch}_$ownerId';
    final localGroup = FamilyPulseGroup(
      id: localId,
      name: familyName.trim(),
      ownerId: ownerId,
      ownerName: ownerName,
      inviteCode: inviteCode,
      createdAt: now,
      members: [owner],
      settings: const FamilyPulseSettings(),
      lastPulseAt: now,
    );

    await saveCurrentFamily(localId);
    await cacheGroup(localGroup);

    unawaited(announceFamilyViaMesh());
    startFamilyDiscovery();

    try {
      final docRef = _db.collection('elnaseh_families').doc();
      final remoteGroup = FamilyPulseGroup(
        id: docRef.id,
        name: familyName.trim(),
        ownerId: ownerId,
        ownerName: ownerName,
        inviteCode: inviteCode,
        createdAt: now,
        members: [owner],
        settings: const FamilyPulseSettings(),
        lastPulseAt: now,
      );

      await docRef
          .set(remoteGroup.toJson())
          .timeout(const Duration(seconds: 5));
      await _db.collection('elnaseh_family_invites').doc(inviteCode).set({
        'familyId': docRef.id,
        'familyName': familyName.trim(),
        'ownerName': ownerName,
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 5));

      await saveCurrentFamily(docRef.id);
      await cacheGroup(remoteGroup);
      _internetAvailable = true;
      return remoteGroup;
    } catch (e) {
      debugPrint('[Pulse] createFamily Firestore error: $e');
      _internetAvailable = false;
    }

    await _enqueueOp({
      'op': 'create_family',
      'localId': localId,
      'familyId': localId,
      'familyName': familyName.trim(),
      'ownerId': ownerId,
      'ownerName': ownerName,
      'inviteCode': inviteCode,
      'lat': lat,
      'lng': lng,
      'createdAt': now.millisecondsSinceEpoch,
    });

    return localGroup;
  }

  Future<FamilyPulseGroup?> joinFamily({
    required String inviteCode,
    required String memberId,
    required String memberName,
    double? lat,
    double? lng,
  }) async {
    try {
      final code = inviteCode.trim().toUpperCase();
      if (!code.startsWith('FAM-')) return null;

      try {
        final inviteSnap = await _db
            .collection('elnaseh_family_invites')
            .doc(code)
            .get()
            .timeout(const Duration(seconds: 5));
        if (inviteSnap.exists) {
          final familyId = (inviteSnap.data()?['familyId'] ?? '').toString();
          if (familyId.isEmpty) return null;

          final familyRef = _db.collection('elnaseh_families').doc(familyId);
          final familySnap =
              await familyRef.get().timeout(const Duration(seconds: 5));
          if (!familySnap.exists) return null;

          final current = FamilyPulseGroup.fromJson(
            Map<String, dynamic>.from(familySnap.data()!),
          );
          if (current.members.length >= 8) return null;

          if (current.members.any((m) => m.id == memberId)) {
            await saveCurrentFamily(familyId);
            await cacheGroup(current);
            return current;
          }

          final updatedMembers = [
            ...current.members,
            PulseMember(
              id: memberId,
              name: memberName,
              role: 'member',
              status: 'safe',
              lat: lat,
              lng: lng,
              lastSeen: DateTime.now(),
              lastPulseAt: DateTime.now(),
            ),
          ];
          await familyRef.update({
            'members': updatedMembers.map((m) => m.toJson()).toList(),
          });
          final updated = current.copyWith(members: updatedMembers);
          await saveCurrentFamily(familyId);
          await cacheGroup(updated);
          _internetAvailable = true;
          return updated;
        }
      } catch (e) {
        debugPrint('[Pulse] joinFamily Firestore error: $e');
        _internetAvailable = false;
      }

      if (_discoveredFamilies[code] != null) {
        final ok = await _broadcastViaMesh({
          'op': 'join_request',
          'id': '${DateTime.now().millisecondsSinceEpoch}_join_$memberId',
          'inviteCode': code,
          'memberId': memberId,
          'memberName': memberName,
          'lat': lat,
          'lng': lng,
        });
        if (ok) return null;
      }

      await _enqueueOp({
        'op': 'join_family',
        'inviteCode': code,
        'memberId': memberId,
        'memberName': memberName,
        'lat': lat,
        'lng': lng,
      });
      return null;
    } catch (e) {
      debugPrint('[Pulse] joinFamily error: $e');
      return null;
    }
  }

  Stream<FamilyPulseGroup?> streamFamily(String familyId) {
    return _db
        .collection('elnaseh_families')
        .doc(familyId)
        .snapshots()
        .map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      final group = FamilyPulseGroup.fromJson(
        Map<String, dynamic>.from(snap.data()!),
      );
      unawaited(cacheGroup(group));
      return group;
    });
  }

  Future<void> updateMemberLocation({
    required String familyId,
    required String memberId,
    required double lat,
    required double lng,
    double? accuracy,
    double? speed,
    double? heading,
    double? altitude,
    int? battery,
    bool queueOnFail = true,
    bool allowMesh = true,
  }) async {
    final payload = <String, dynamic>{
      'op': 'location',
      'id': '${DateTime.now().millisecondsSinceEpoch}_loc_$memberId',
      'familyId': familyId,
      'memberId': memberId,
      'lat': lat,
      'lng': lng,
      'accuracy': accuracy,
      'speed': speed,
      'heading': heading,
      'altitude': altitude,
      'battery': battery,
    };

    bool firestoreOk = false;
    try {
      final ref = _db.collection('elnaseh_families').doc(familyId);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists) return;
        final data = Map<String, dynamic>.from(snap.data()!);
        final members = (data['members'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => PulseMember.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final idx = members.indexWhere((m) => m.id == memberId);
        if (idx < 0) return;
        members[idx] = members[idx].copyWith(
          lat: lat,
          lng: lng,
          accuracy: accuracy,
          speed: speed,
          heading: heading,
          altitude: altitude,
          battery: battery,
          lastSeen: DateTime.now(),
          lastPulseAt: DateTime.now(),
          status: members[idx].status == 'sos' ? 'sos' : 'safe',
        );
        tx.update(ref, {
          'members': members.map((m) => m.toJson()).toList(),
          'lastPulseAt': FieldValue.serverTimestamp(),
        });
      });
      firestoreOk = true;
      _internetAvailable = true;
    } catch (e) {
      debugPrint('[Pulse] updateMemberLocation Firestore error: $e');
      _internetAvailable = false;
    }

    if (!firestoreOk && allowMesh) {
      final meshOk = await _broadcastViaMesh(payload);
      if (meshOk) {
        await _updateMemberLocationInCache(
          familyId,
          memberId,
          lat,
          lng,
          accuracy: accuracy,
          speed: speed,
          battery: battery,
        );
        return;
      }
    }

    if (!firestoreOk && queueOnFail) await _enqueueOp(payload);
    if (firestoreOk) unawaited(flushPendingOps());
  }

  void startPulse({
    required String familyId,
    required String memberId,
    required Future<Position?> Function() getPosition,
  }) {
    _pulseTimer?.cancel();
    _pulseTimer = Timer.periodic(const Duration(seconds: 25), (_) async {
      try {
        final pos = await getPosition();
        if (pos == null) return;
        await updateMemberLocation(
          familyId: familyId,
          memberId: memberId,
          lat: pos.latitude,
          lng: pos.longitude,
          accuracy: pos.accuracy,
          speed: pos.speed,
          heading: pos.heading,
          altitude: pos.altitude,
        );
      } catch (_) {}
    });
  }

  void stopPulse() {
    _pulseTimer?.cancel();
    _pulseTimer = null;
  }

  double _haversine(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371.0;
    final dLat = _rad(lat2 - lat1);
    final dLon = _rad(lon2 - lon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_rad(lat1)) *
            math.cos(_rad(lat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  double _rad(double d) => d * math.pi / 180.0;
  double _deg(double r) => r * 180.0 / math.pi;

  double _bearing(double lat1, double lon1, double lat2, double lon2) {
    final dLon = _rad(lon2 - lon1);
    final y = math.sin(dLon) * math.cos(_rad(lat2));
    final x = math.cos(_rad(lat1)) * math.sin(_rad(lat2)) -
        math.sin(_rad(lat1)) * math.cos(_rad(lat2)) * math.cos(dLon);
    return (_deg(math.atan2(y, x)) + 360) % 360;
  }

  String _directionFromBearing(double b) {
    if (b >= 337.5 || b < 22.5) return 'شمال';
    if (b < 67.5) return 'شمال شرق';
    if (b < 112.5) return 'شرق';
    if (b < 157.5) return 'جنوب شرق';
    if (b < 202.5) return 'جنوب';
    if (b < 247.5) return 'جنوب غرب';
    if (b < 292.5) return 'غرب';
    return 'شمال غرب';
  }

  Future<List<RadarEntry>> getRadar({
    required String familyId,
    required double myLat,
    required double myLng,
  }) async {
    List<PulseMember> members = const [];
    try {
      final snap =
          await _db.collection('elnaseh_families').doc(familyId).get();
      if (snap.exists && snap.data() != null) {
        final group = FamilyPulseGroup.fromJson(
          Map<String, dynamic>.from(snap.data()!),
        );
        unawaited(cacheGroup(group));
        members = group.members;
      }
    } catch (_) {
      final cached = await getCachedGroup(familyId);
      if (cached != null) members = cached.members;
    }

    final list = <RadarEntry>[];
    for (final m in members) {
      if (m.lat == null || m.lng == null) continue;
      final dist = _haversine(myLat, myLng, m.lat!, m.lng!);
      final bearing = _bearing(myLat, myLng, m.lat!, m.lng!);
      list.add(RadarEntry(
        id: m.id,
        name: m.name,
        status: m.status,
        distanceKm: dist,
        bearing: bearing,
        direction: _directionFromBearing(bearing),
        lat: m.lat!,
        lng: m.lng!,
        accuracy: m.accuracy,
        speed: m.speed,
      ));
    }
    list.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
    return list;
  }

  Future<void> sendFamilyAlert({
    required String familyId,
    required String fromId,
    required String fromName,
    required String kind,
    required String message,
    double? lat,
    double? lng,
    bool queueOnFail = true,
    bool allowMesh = true,
  }) async {
    final payload = <String, dynamic>{
      'op': 'alert',
      'id': '${DateTime.now().millisecondsSinceEpoch}_alert_$fromId',
      'familyId': familyId,
      'fromId': fromId,
      'fromName': fromName,
      'kind': kind,
      'message': message,
      'lat': lat,
      'lng': lng,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
    };

    bool firestoreOk = false;
    try {
      final alertRef = _db
          .collection('elnaseh_families')
          .doc(familyId)
          .collection('alerts')
          .doc();
      List<Map<String, dynamic>> nearest = [];
      if (lat != null && lng != null) {
        final radar =
            await getRadar(familyId: familyId, myLat: lat, myLng: lng);
        nearest = radar
            .where((r) => r.id != fromId)
            .take(3)
            .map((r) => {
                  'id': r.id,
                  'name': r.name,
                  'distanceKm': r.distanceKm,
                  'direction': r.direction,
                })
            .toList();
      }
      await alertRef.set({
        'id': alertRef.id,
        'fromId': fromId,
        'fromName': fromName,
        'kind': kind,
        'message': message,
        'lat': lat,
        'lng': lng,
        'nearestResponders': nearest,
        'responders': <String>[],
        'viaMesh': false,
        'createdAt': FieldValue.serverTimestamp(),
      });

      if (kind == 'SOS' || kind == 'FALL' || kind == 'DDM') {
        final familyRef = _db.collection('elnaseh_families').doc(familyId);
        await _db.runTransaction((tx) async {
          final snap = await tx.get(familyRef);
          if (!snap.exists) return;
          final data = Map<String, dynamic>.from(snap.data()!);
          final members = (data['members'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => PulseMember.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          final idx = members.indexWhere((m) => m.id == fromId);
          if (idx < 0) return;
          members[idx] = members[idx].copyWith(status: 'sos');
          tx.update(familyRef, {
            'members': members.map((m) => m.toJson()).toList(),
          });
        });
      }
      firestoreOk = true;
      _internetAvailable = true;
    } catch (e) {
      debugPrint('[Pulse] sendFamilyAlert Firestore error: $e');
      _internetAvailable = false;
    }

    if (!firestoreOk && allowMesh) {
      final meshOk = await _broadcastViaMesh(payload);
      if (meshOk) {
        final alert = FamilyPulseAlert(
          id: payload['id'].toString(),
          fromId: fromId,
          fromName: fromName,
          kind: kind,
          message: message,
          lat: lat,
          lng: lng,
          createdAt: DateTime.now(),
          viaMesh: true,
        );
        final cached = await getCachedAlerts(familyId);
        await cacheAlerts(familyId, [alert, ...cached].take(30).toList());
        if (kind == 'SOS' || kind == 'FALL' || kind == 'DDM') {
          await _markMemberSosInCache(familyId, fromId);
        }
        return;
      }
    }

    if (!firestoreOk && queueOnFail) await _enqueueOp(payload);
    if (firestoreOk) unawaited(flushPendingOps());
  }

  Stream<List<FamilyPulseAlert>> streamAlerts(String familyId) {
    return _db
        .collection('elnaseh_families')
        .doc(familyId)
        .collection('alerts')
        .orderBy('createdAt', descending: true)
        .limit(30)
        .snapshots()
        .map((snap) {
      final alerts = snap.docs
          .map((d) =>
              FamilyPulseAlert.fromJson(Map<String, dynamic>.from(d.data())))
          .toList();
      unawaited(cacheAlerts(familyId, alerts));
      return alerts;
    });
  }

  Future<void> checkIn({
    required String familyId,
    required String memberId,
    required String memberName,
    double? lat,
    double? lng,
  }) async {
    await sendFamilyAlert(
      familyId: familyId,
      fromId: memberId,
      fromName: memberName,
      kind: 'CHECKIN',
      message: 'أنا بخير ✅',
      lat: lat,
      lng: lng,
    );
    if (lat != null && lng != null) {
      await updateMemberLocation(
        familyId: familyId,
        memberId: memberId,
        lat: lat,
        lng: lng,
      );
    }
  }

  Future<void> requestCheck({
    required String familyId,
    required String fromId,
    required String fromName,
  }) async {
    await sendFamilyAlert(
      familyId: familyId,
      fromId: fromId,
      fromName: fromName,
      kind: 'REQUEST',
      message: '$fromName يطلب الاطمئنان',
    );
  }

  Future<void> respondToAlert({
    required String familyId,
    required String alertId,
    required String responderId,
  }) async {
    try {
      await _db
          .collection('elnaseh_families')
          .doc(familyId)
          .collection('alerts')
          .doc(alertId)
          .update({
        'responders': FieldValue.arrayUnion([responderId]),
      });
    } catch (e) {
      debugPrint('[Pulse] respondToAlert error: $e');
    }
  }

  Future<void> clearMemberSos({
    required String familyId,
    required String memberId,
  }) async {
    try {
      final familyRef = _db.collection('elnaseh_families').doc(familyId);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(familyRef);
        if (!snap.exists) return;
        final data = Map<String, dynamic>.from(snap.data()!);
        final members = (data['members'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => PulseMember.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final idx = members.indexWhere((m) => m.id == memberId);
        if (idx < 0) return;
        members[idx] = members[idx].copyWith(status: 'safe');
        tx.update(familyRef, {
          'members': members.map((m) => m.toJson()).toList(),
        });
      });
    } catch (_) {}
  }

  Future<void> leaveFamily({
    required String familyId,
    required String memberId,
  }) async {
    try {
      final ref = _db.collection('elnaseh_families').doc(familyId);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists) return;
        final data = Map<String, dynamic>.from(snap.data()!);
        if ((data['ownerId'] ?? '').toString() == memberId) {
          tx.delete(ref);
          return;
        }
        final members = (data['members'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => PulseMember.fromJson(Map<String, dynamic>.from(e)))
            .where((m) => m.id != memberId)
            .toList();
        tx.update(ref, {
          'members': members.map((m) => m.toJson()).toList(),
        });
      });
      await clearCurrentFamily();
    } catch (e) {
      debugPrint('[Pulse] leaveFamily error: $e');
    }
  }

  Future<void> updateSettings({
    required String familyId,
    required FamilyPulseSettings settings,
  }) async {
    await _db.collection('elnaseh_families').doc(familyId).update({
      'settings': settings.toJson(),
    });
  }

  Future<void> signPact({
    required String familyId,
    required String memberId,
    bool queueOnFail = true,
    bool allowMesh = true,
  }) async {
    final payload = <String, dynamic>{
      'op': 'pact',
      'id': '${DateTime.now().millisecondsSinceEpoch}_pact_$memberId',
      'familyId': familyId,
      'memberId': memberId,
    };

    bool firestoreOk = false;
    try {
      final ref = _db.collection('elnaseh_families').doc(familyId);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists) return;
        final data = Map<String, dynamic>.from(snap.data()!);
        final pactMap =
            Map<String, dynamic>.from((data['pact'] as Map?) ?? const {});
        final signed = List<String>.from(pactMap['signedBy'] ?? const []);
        if (!signed.contains(memberId)) signed.add(memberId);
        pactMap['signedBy'] = signed;
        pactMap['text'] = pactMap['text'] ??
            'نحن عائلة، نحمي بعضنا، ونستجيب لأي نداء استغاثة.';
        pactMap['updatedAt'] = FieldValue.serverTimestamp();
        tx.update(ref, {'pact': pactMap});
      });
      firestoreOk = true;
    } catch (_) {}

    if (!firestoreOk && allowMesh) {
      final meshOk = await _broadcastViaMesh(payload);
      if (meshOk) {
        await _signPactInCache(familyId, memberId);
        return;
      }
    }

    if (!firestoreOk && queueOnFail) await _enqueueOp(payload);
  }

  Future<List<String>> analyzeFamilyHealth({
    required String familyId,
  }) async {
    final insights = <String>[];
    FamilyPulseGroup? group;
    try {
      final snap =
          await _db.collection('elnaseh_families').doc(familyId).get();
      if (snap.exists && snap.data() != null) {
        group =
            FamilyPulseGroup.fromJson(Map<String, dynamic>.from(snap.data()!));
        unawaited(cacheGroup(group));
      }
    } catch (_) {
      group = await getCachedGroup(familyId);
    }
    if (group == null) return insights;

    final now = DateTime.now();
    for (final m in group.members) {
      if (m.isSos) {
        insights.add('🚨 ${m.name} في حالة طوارئ!');
      } else if (m.lastSeen != null &&
          now.difference(m.lastSeen!).inHours > 6) {
        insights.add(
          '⚠️ ${m.name} لم يظهر منذ ${now.difference(m.lastSeen!).inHours} ساعات',
        );
      } else if (m.lastSeen != null &&
          now.difference(m.lastSeen!).inMinutes > 60) {
        insights.add(
          'ℹ️ ${m.name} آخر ظهور قبل ${now.difference(m.lastSeen!).inMinutes} دقيقة',
        );
      }
    }
    if (group.everyoneSafe && group.onlineCount == group.members.length) {
      insights.add('🕊️ الجميع متصل وبخير — طمأنينة');
    }
    return insights;
  }

  void dispose() {
    stopPulse();
    stopHealthMonitor();
    stopFamilyDiscovery();
    unbindMeshNetwork();
    _meshIncoming.close();
    _discoveryController.close();
  }
}

// ═══════════════════════════════════════════════════════════════
// UI Widgets
// ═══════════════════════════════════════════════════════════════

class PulseHeart extends StatefulWidget {
  final PulseState state;
  final double size;
  const PulseHeart({super.key, required this.state, this.size = 148});

  @override
  State<PulseHeart> createState() => _PulseHeartState();
}

class _PulseHeartState extends State<PulseHeart>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: _durationFor(widget.state),
    )..repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant PulseHeart old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) {
      _ctrl.duration = _durationFor(widget.state);
      _ctrl.repeat(reverse: true);
    }
  }

  Duration _durationFor(PulseState s) {
    switch (s) {
      case PulseState.danger:
        return const Duration(milliseconds: 380);
      case PulseState.partial:
        return const Duration(milliseconds: 850);
      case PulseState.safe:
        return const Duration(milliseconds: 1450);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Color _colorFor(PulseState s) {
    switch (s) {
      case PulseState.danger:
        return const Color(0xFFD32F2F);
      case PulseState.partial:
        return const Color(0xFFF59E0B);
      case PulseState.safe:
        return const Color(0xFF22C55E);
    }
  }

  String _labelFor(PulseState s) {
    switch (s) {
      case PulseState.danger:
        return 'نداء طوارئ نشط';
      case PulseState.partial:
        return 'بعض الأعضاء خارج التغطية';
      case PulseState.safe:
        return 'الكل بخير وطمأنينة';
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = _colorFor(widget.state);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (_, __) {
              final t = _ctrl.value;
              return Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    width: widget.size * (0.58 + t * 0.38),
                    height: widget.size * (0.58 + t * 0.38),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color.withValues(alpha: (1 - t) * 0.55),
                        width: 2,
                      ),
                    ),
                  ),
                  Container(
                    width: widget.size * 0.64,
                    height: widget.size * 0.64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          color.withValues(alpha: 0.28),
                          color.withValues(alpha: 0.03),
                        ],
                      ),
                      border: Border.all(
                        color: color.withValues(alpha: 0.5),
                        width: 1.5,
                      ),
                    ),
                    child: Center(
                      child: Transform.scale(
                        scale: 0.94 + (t * 0.14),
                        child: Icon(
                          Icons.favorite_rounded,
                          color: color,
                          size: widget.size * 0.34,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _labelFor(widget.state),
          style: TextStyle(
            color: color,
            fontSize: 16.5,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
  }
}

class FamilyRadar extends StatefulWidget {
  final List<RadarEntry> entries;
  final double size;
  final double heading;
  const FamilyRadar({
    super.key,
    required this.entries,
    this.size = 264,
    this.heading = 0,
  });

  @override
  State<FamilyRadar> createState() => _FamilyRadarState();
}

class _FamilyRadarState extends State<FamilyRadar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweepCtrl;

  @override
  void initState() {
    super.initState();
    _sweepCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
  }

  @override
  void dispose() {
    _sweepCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _sweepCtrl,
        builder: (_, __) => CustomPaint(
          painter: _RadarPainter(
            entries: widget.entries,
            sweepAngle: _sweepCtrl.value * math.pi * 2,
            heading: widget.heading,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final List<RadarEntry> entries;
  final double sweepAngle;
  final double heading;
  _RadarPainter({
    required this.entries,
    required this.sweepAngle,
    required this.heading,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 10;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFF102236), Color(0xFF0A111D)],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        startAngle: 0,
        endAngle: math.pi / 2.6,
        colors: [
          const Color(0xFF22D3EE).withValues(alpha: 0.0),
          const Color(0xFF22D3EE).withValues(alpha: 0.24),
        ],
        transform: GradientRotation(sweepAngle),
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, sweepPaint);

    final circlePaint = Paint()
      ..color = const Color(0xFF22D3EE).withValues(alpha: 0.2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (int i = 1; i <= 4; i++) {
      canvas.drawCircle(center, radius * i / 4, circlePaint);
    }

    final rayPaint = Paint()
      ..color = const Color(0xFF22D3EE).withValues(alpha: 0.09)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (int i = 0; i < 8; i++) {
      final angle = i * math.pi / 4;
      canvas.drawLine(
        center,
        Offset(
          center.dx + radius * math.cos(angle),
          center.dy + radius * math.sin(angle),
        ),
        rayPaint,
      );
    }

    final headingRad = heading * math.pi / 180.0;
    _drawLabel(canvas, center, radius, 'ش', -math.pi / 2 - headingRad);
    _drawLabel(canvas, center, radius, 'ج', math.pi / 2 - headingRad);
    _drawLabel(canvas, center, radius, 'ق', -headingRad);
    _drawLabel(canvas, center, radius, 'غ', math.pi - headingRad);

    canvas.drawCircle(center, 7, Paint()..color = const Color(0xFF22D3EE));
    canvas.drawCircle(
      center,
      12,
      Paint()
        ..color = const Color(0xFF22D3EE).withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    if (entries.isEmpty) return;
    final maxDist =
        entries.map((e) => e.distanceKm).reduce(math.max).clamp(0.001, 9999);
    for (final e in entries) {
      if (e.distanceKm < 0.005) {
        canvas.drawCircle(center, 4, Paint()..color = const Color(0xFF22C55E));
        continue;
      }
      final norm = (e.distanceKm / maxDist).clamp(0.12, 1.0);
      final angle = (e.bearing - 90 - heading) * math.pi / 180;
      final r = radius * 0.86 * norm;
      final x = center.dx + r * math.cos(angle);
      final y = center.dy + r * math.sin(angle);

      final color = e.status == 'sos'
          ? const Color(0xFFD32F2F)
          : const Color(0xFF22C55E);
      canvas.drawCircle(Offset(x, y), 5.5, Paint()..color = color);
      canvas.drawCircle(
        Offset(x, y),
        10,
        Paint()
          ..color = color.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );

      final tp = TextPainter(
        text: TextSpan(
          text: e.name,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.rtl,
      )..layout();
      tp.paint(canvas, Offset(x - tp.width / 2, y + 12));
    }
  }

  void _drawLabel(
    Canvas canvas,
    Offset center,
    double radius,
    String text,
    double angle,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          color: Color(0xFF22D3EE),
          fontSize: 11.5,
          fontWeight: FontWeight.w900,
        ),
      ),
      textDirection: TextDirection.rtl,
    )..layout();
    final x = center.dx + (radius - 4) * math.cos(angle);
    final y = center.dy + (radius - 4) * math.sin(angle);
    tp.paint(canvas, Offset(x - tp.width / 2, y - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.entries != entries ||
      old.sweepAngle != sweepAngle ||
      old.heading != heading;
}

// ═══════════════════════════════════════════════════════════════
// Screen
// ═══════════════════════════════════════════════════════════════

class FamilyPulseScreen extends StatefulWidget {
  const FamilyPulseScreen({super.key});

  @override
  State<FamilyPulseScreen> createState() => _FamilyPulseScreenState();
}

class _FamilyPulseScreenState extends State<FamilyPulseScreen> {
  static const Color _bg = Color(0xFF121212);
  static const Color _card = Color(0xFF1E1E1E);
  static const Color _blue = Color(0xFF1E88E5);
  static const Color _cyan = Color(0xFF22D3EE);
  static const Color _danger = Color(0xFFD32F2F);
  static const Color _safe = Color(0xFF22C55E);
  static const Color _warn = Color(0xFFF59E0B);

  String? _familyId;
  String _memberId = 'USER';
  String _memberName = 'مستخدم';

  StreamSubscription<FamilyPulseGroup?>? _familySub;
  StreamSubscription<List<FamilyPulseAlert>>? _alertsSub;
  StreamSubscription<Map<String, dynamic>>? _meshIncomingSub;
  StreamSubscription<MagnetometerEvent>? _magSub;

  FamilyPulseGroup? _group;
  List<FamilyPulseAlert> _alerts = [];
  List<RadarEntry> _radar = [];
  List<String> _insights = [];
  int _pendingOps = 0;

  bool _loading = true;
  bool _geocodingBusy = false;

  Position? _myPosition;
  String _myAddress = 'جاري تحديد المكان...';
  String _myCoordsText = '';
  double _myAccuracy = 0;
  double _myHeading = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
    _listenMeshIncoming();
    _startCompass();
  }

  Future<void> _init() async {
    final account = AccountService.instance.currentAccount;
    if (account != null) {
      _memberId = account.userId.trim().toUpperCase();
      _memberName = account.displayName.trim();
      if (_memberName.isEmpty) _memberName = 'عضو';
    } else {
      final user = FirebaseAuth.instance.currentUser;
      _memberId = (user?.uid ?? 'USER').toUpperCase();
      _memberName = (user?.displayName ?? 'مستخدم').trim();
      if (_memberName.isEmpty) _memberName = 'مستخدم';
    }

    if (_memberId.isEmpty || _memberId == 'USER') {
      final prefs = await SharedPreferences.getInstance();
      var tempId = prefs.getString('pulse_temp_member_id');
      if (tempId == null || tempId.isEmpty) {
        tempId = 'GUEST_${DateTime.now().millisecondsSinceEpoch}';
        await prefs.setString('pulse_temp_member_id', tempId);
      }
      _memberId = tempId;
    }

    final pending = await FamilyPulseService.instance.getPendingOpsCount();
    final fid = await FamilyPulseService.instance.getCurrentFamily();
    if (fid != null && fid.isNotEmpty) {
      final cachedGroup = await FamilyPulseService.instance.getCachedGroup(fid);
      final cachedAlerts =
          await FamilyPulseService.instance.getCachedAlerts(fid);
      if (mounted) {
        setState(() {
          _familyId = fid;
          _group = cachedGroup;
          _alerts = cachedAlerts;
          _pendingOps = pending;
          _loading = false;
        });
      }
      _attachFamily(fid);
      unawaited(_updateMyAddress());
      unawaited(_pushMyLocationNow());
      unawaited(_syncQueue());
    } else if (mounted) {
      setState(() {
        _pendingOps = pending;
        _loading = false;
      });
    }
  }

  void _startCompass() {
    _magSub?.cancel();
    _magSub = magnetometerEventStream().listen((event) {
      if (!mounted) return;
      final angle = math.atan2(event.y, event.x) * 180 / math.pi;
      final heading = (angle + 360) % 360;
      if ((heading - _myHeading).abs() >= 3.0) {
        setState(() => _myHeading = heading);
      }
    });
  }

  Future<Position?> _getCurrentPosition() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;

      final last = await Geolocator.getLastKnownPosition();
      if (last != null && last.accuracy < 50) return last;

      return await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.bestForNavigation,
        timeLimit: const Duration(seconds: 15),
      );
    } catch (_) {
      try {
        return await Geolocator.getLastKnownPosition();
      } catch (_) {
        return null;
      }
    }
  }

  Future<void> _updateMyAddress() async {
    if (_geocodingBusy) return;
    _geocodingBusy = true;
    try {
      final pos = await _getCurrentPosition();
      if (pos == null || !mounted) return;
      _myPosition = pos;
      _myAccuracy = pos.accuracy;

      setState(() {
        _myCoordsText =
            '${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)}';
      });

      try {
        final placemarks =
            await placemarkFromCoordinates(pos.latitude, pos.longitude);
        if (placemarks.isNotEmpty && mounted) {
          final p = placemarks.first;
          final parts = <String>[
            if ((p.locality ?? '').isNotEmpty) p.locality!,
            if ((p.subLocality ?? '').isNotEmpty) p.subLocality!,
            if ((p.administrativeArea ?? '').isNotEmpty) p.administrativeArea!,
          ];
          setState(() {
            _myAddress = parts.isEmpty ? 'موقع غير معروف' : parts.join('، ');
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _myAddress = 'الإحداثيات متاحة (اسم المدينة يحتاج إنترنت)';
          });
        }
      }
    } finally {
      _geocodingBusy = false;
    }
  }

  Future<void> _pushMyLocationNow() async {
    if (_familyId == null) return;
    final pos = await _getCurrentPosition();
    if (pos == null) return;
    _myPosition = pos;
    await FamilyPulseService.instance.updateMemberLocation(
      familyId: _familyId!,
      memberId: _memberId,
      lat: pos.latitude,
      lng: pos.longitude,
      accuracy: pos.accuracy,
      speed: pos.speed,
      heading: pos.heading,
      altitude: pos.altitude,
    );
    await _refreshRadar();
  }

  void _listenMeshIncoming() {
    _meshIncomingSub?.cancel();
    _meshIncomingSub =
        FamilyPulseService.instance.meshIncoming.listen((data) {
      if (!mounted) return;
      final op = (data['op'] ?? '').toString();
      if (op == 'alert') {
        unawaited(_reloadCachedAlerts());
        final kind = (data['kind'] ?? '').toString();
        if (kind == 'SOS' || kind == 'FALL' || kind == 'DDM') {
          final name = (data['fromName'] ?? 'عضو').toString();
          final msg = (data['message'] ?? '').toString();
          _toast('🚨 $name: $msg');
        }
      } else if (op == 'location' || op == 'pact') {
        unawaited(_refreshFromCache());
      } else if (op == 'join_accepted') {
        unawaited(_reloadFamilyAfterJoin());
      }
    });
  }

  Future<void> _reloadFamilyAfterJoin() async {
    final fid = await FamilyPulseService.instance.getCurrentFamily();
    if (fid == null || fid.isEmpty || !mounted) return;
    final cached = await FamilyPulseService.instance.getCachedGroup(fid);
    if (cached == null || !mounted) return;
    setState(() {
      _familyId = fid;
      _group = cached;
    });
    _attachFamily(fid);
    _toast('مرحباً بك في ${cached.name}');
  }

  Future<void> _reloadCachedAlerts() async {
    if (_familyId == null) return;
    final cached =
        await FamilyPulseService.instance.getCachedAlerts(_familyId!);
    if (!mounted) return;
    setState(() => _alerts = cached);
  }

  Future<void> _refreshFromCache() async {
    if (_familyId == null) return;
    final cached =
        await FamilyPulseService.instance.getCachedGroup(_familyId!);
    if (cached == null || !mounted) return;
    setState(() => _group = cached);
    await _refreshRadar();
  }

  Future<void> _syncQueue() async {
    await FamilyPulseService.instance.flushPendingOps();
    final pending = await FamilyPulseService.instance.getPendingOpsCount();
    if (mounted) setState(() => _pendingOps = pending);
  }

  void _attachFamily(String familyId) {
    _familyId = familyId;
    _familySub?.cancel();
    _alertsSub?.cancel();
    _familySub =
        FamilyPulseService.instance.streamFamily(familyId).listen((g) {
      if (!mounted) return;
      if (g != null) setState(() => _group = g);
      unawaited(_refreshRadar());
    }, onError: (e) {
      debugPrint('[Pulse] family stream error: $e');
    });
    _alertsSub =
        FamilyPulseService.instance.streamAlerts(familyId).listen((list) {
      if (!mounted) return;
      setState(() => _alerts = list);
    }, onError: (e) {
      debugPrint('[Pulse] alerts stream error: $e');
    });
    FamilyPulseService.instance.startPulse(
      familyId: familyId,
      memberId: _memberId,
      getPosition: _getCurrentPosition,
    );
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _refreshRadar() async {
    if (_familyId == null) return;
    final pos = _myPosition ?? await _getCurrentPosition();
    final insights = await FamilyPulseService.instance
        .analyzeFamilyHealth(familyId: _familyId!);
    List<RadarEntry> list = _radar;
    if (pos != null) {
      list = await FamilyPulseService.instance.getRadar(
        familyId: _familyId!,
        myLat: pos.latitude,
        myLng: pos.longitude,
      );
    }
    final pending = await FamilyPulseService.instance.getPendingOpsCount();
    if (!mounted) return;
    setState(() {
      _radar = list;
      _insights = insights;
      _pendingOps = pending;
    });
  }

  @override
  void dispose() {
    _meshIncomingSub?.cancel();
    _familySub?.cancel();
    _alertsSub?.cancel();
    _magSub?.cancel();
    FamilyPulseService.instance.stopPulse();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bg,
          elevation: 0,
          title: Text(
            _group?.name ?? 'نبض العائلة',
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
          actions: [
            if (_pendingOps > 0)
              IconButton(
                tooltip: 'إرسال التحديثات المعلقة ($_pendingOps)',
                icon: const Icon(Icons.sync_rounded, color: _warn),
                onPressed: () async {
                  await _syncQueue();
                  _toast('تم إرسال التحديثات المعلقة');
                },
              ),
            if (_group != null)
              IconButton(
                icon: const Icon(Icons.my_location, color: _cyan),
                tooltip: 'تحديث الموقع الآن',
                onPressed: () async {
                  await _updateMyAddress();
                  await _pushMyLocationNow();
                  _toast('تم تحديث الموقع');
                },
              ),
            if (_group != null)
              IconButton(
                icon: const Icon(Icons.share_rounded, color: _cyan),
                onPressed: _showInviteDialog,
              ),
            if (_group != null)
              IconButton(
                icon: const Icon(Icons.exit_to_app_rounded, color: _danger),
                onPressed: _confirmLeave,
              ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _cyan))
            : _group == null
                ? _buildEmpty()
                : _buildFamilyView(),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: _cyan.withValues(alpha: 0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _cyan.withValues(alpha: 0.12),
                  border: Border.all(color: _cyan.withValues(alpha: 0.5)),
                ),
                child:
                    const Icon(Icons.family_restroom, color: _cyan, size: 42),
              ),
              const SizedBox(height: 18),
              const Text(
                'نبض العائلة',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 23,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'عائلتك كيان حي متصل.\nكلهم في رادار واحد — تطمئنون على بعضكم وتستجيبون لنداء الاستغاثة بلمسة.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, height: 1.55),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _cyan,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: _createFamily,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text(
                    'إنشاء عائلة',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _cyan,
                    side: const BorderSide(color: _cyan),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onPressed: _joinFamily,
                  icon: const Icon(Icons.login_rounded),
                  label: const Text(
                    'الانضمام بكود الدعوة',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFamilyView() {
    final g = _group!;
    final pulseState = g.pulseState;
    final pulseColor = _pulseColor(pulseState);
    final online = FamilyPulseService.instance.isInternetAvailable;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: online
                  ? _safe.withValues(alpha: 0.4)
                  : _warn.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              Icon(
                online ? Icons.wifi : Icons.wifi_off,
                size: 16,
                color: online ? _safe : _warn,
              ),
              const SizedBox(width: 6),
              Text(
                online ? 'متصل بالعائلة' : 'غير متصل حالياً',
                style: TextStyle(
                  color: online ? _safe : _warn,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              if (_myAccuracy > 0)
                Text(
                  'دقة ±${_myAccuracy.toStringAsFixed(0)} م',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [pulseColor.withValues(alpha: 0.14), _card],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
            borderRadius: BorderRadius.circular(24),
            border:
                Border.all(color: pulseColor.withValues(alpha: 0.5), width: 1.6),
          ),
          child: Column(
            children: [
              PulseHeart(state: pulseState),
              const SizedBox(height: 14),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _showInviteDialog,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: _bg.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _cyan.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    'كود الدعوة: ${g.inviteCode}',
                    style: const TextStyle(
                      color: _cyan,
                      fontWeight: FontWeight.w900,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${g.onlineCount} من ${g.members.length} متصل الآن',
                style: const TextStyle(color: Colors.white70, fontSize: 12.5),
              ),
              if (_pendingOps > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '$_pendingOps تحديث بانتظار الإرسال',
                  style: const TextStyle(
                    color: _warn,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: _cyan.withValues(alpha: 0.25)),
          ),
          child: Column(
            children: [
              const Row(
                children: [
                  Icon(Icons.radar, color: _cyan, size: 19),
                  SizedBox(width: 8),
                  Text(
                    'الرادار الأسري',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              FamilyRadar(entries: _radar, size: 264, heading: _myHeading),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _bg.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _cyan.withValues(alpha: 0.3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.my_location, color: _cyan, size: 16),
                        const SizedBox(width: 6),
                        Text(
                          'موقعك الحالي: $_memberName',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '📍 $_myAddress',
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    if (_myCoordsText.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        '🌐 $_myCoordsText',
                        style:
                            const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ],
                    if (_myAccuracy > 0) ...[
                      const SizedBox(height: 3),
                      Text(
                        '🎯 الدقة: ±${_myAccuracy.toStringAsFixed(0)} متر',
                        style:
                            const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              if (_radar.isEmpty)
                const Text(
                  'لا توجد مواقع للأعضاء بعد',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                )
              else
                for (final e in _radar)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: _bg.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 9,
                          color: e.status == 'sos' ? _danger : _safe,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            e.id == _memberId ? '${e.name} (أنت)' : e.name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Text(
                          '${e.distanceText} • ${e.direction}',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildMembersCard(g),
        const SizedBox(height: 12),
        if (_insights.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: _warn.withValues(alpha: 0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.auto_awesome, color: _warn, size: 19),
                    SizedBox(width: 8),
                    Text(
                      'الذكاء العائلي',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final i in _insights)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      i,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        _buildAlertsCard(),
        const SizedBox(height: 14),
        _buildActions(),
      ],
    );
  }

  Widget _buildMembersCard(FamilyPulseGroup g) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.people_alt_rounded, color: _cyan, size: 19),
              const SizedBox(width: 8),
              Text(
                'الأعضاء (${g.members.length})',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final m in g.members)
            Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: _bg.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: m.isSos
                          ? _danger
                          : (m.isOnline ? _safe : Colors.white38),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      m.id == _memberId ? '${m.name} (أنت)' : m.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (m.role == 'owner')
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: _blue.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'مالك',
                        style: TextStyle(color: _cyan, fontSize: 11),
                      ),
                    ),
                  if (m.isSos) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: _danger.withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'طوارئ',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAlertsCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.notifications_active_rounded, color: _warn, size: 19),
              SizedBox(width: 8),
              Text(
                'الإنذارات الحديثة',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_alerts.isEmpty)
            const Text(
              'لا توجد إنذارات حديثة.',
              style: TextStyle(color: Colors.white54, fontSize: 12.5),
            )
          else
            for (final a in _alerts.take(5))
              Container(
                margin: const EdgeInsets.only(bottom: 7),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: _bg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(
                      a.kind == 'SOS'
                          ? Icons.warning_rounded
                          : (a.kind == 'CHECKIN'
                              ? Icons.check_circle_rounded
                              : Icons.info_rounded),
                      size: 18,
                      color: a.kind == 'SOS'
                          ? _danger
                          : (a.kind == 'CHECKIN' ? _safe : _cyan),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${a.fromName}: ${a.message}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    if (a.viaMesh)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: _cyan.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'قريب',
                          style: TextStyle(
                            color: _cyan,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildActions() {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _safe,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: _checkIn,
                icon: const Icon(Icons.check_circle_rounded),
                label: const Text(
                  'أنا بخير',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _danger,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: _sendSos,
                icon: const Icon(Icons.sos_rounded),
                label: const Text(
                  'SOS عائلي',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: _cyan,
              side: const BorderSide(color: _cyan),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: _requestCheck,
            icon: const Icon(Icons.notifications_rounded),
            label: const Text(
              'اطمئن عليّ',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    );
  }

  Color _pulseColor(PulseState s) {
    switch (s) {
      case PulseState.danger:
        return _danger;
      case PulseState.partial:
        return _warn;
      case PulseState.safe:
        return _safe;
    }
  }

  Future<void> _createFamily() async {
    final name = await _askText('اسم العائلة', 'عائلة الأحمد');
    if (name == null || name.trim().isEmpty) return;
    final pos = await _getCurrentPosition();
    _myPosition = pos;
    final group = await FamilyPulseService.instance.createFamily(
      familyName: name.trim(),
      ownerId: _memberId,
      ownerName: _memberName,
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    if (group != null && mounted) {
      setState(() => _group = group);
      _attachFamily(group.id);
      unawaited(_updateMyAddress());
      unawaited(_pushMyLocationNow());
      _toast('تم إنشاء العائلة');
    } else {
      _toast('تعذر إنشاء العائلة حالياً — حاول مرة أخرى');
    }
  }

  Future<void> _joinFamily() async {
    final code = await _askText('كود الدعوة', 'FAM-XXXXXX');
    if (code == null || code.trim().isEmpty) return;
    final pos = await _getCurrentPosition();
    _myPosition = pos;
    final group = await FamilyPulseService.instance.joinFamily(
      inviteCode: code.trim(),
      memberId: _memberId,
      memberName: _memberName,
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    if (group != null && mounted) {
      setState(() => _group = group);
      _attachFamily(group.id);
      unawaited(_updateMyAddress());
      unawaited(_pushMyLocationNow());
      _toast('مرحباً بك في ${group.name}');
    } else {
      _toast('جاري البحث عن العائلة...');
      await Future.delayed(const Duration(seconds: 3));
      if (!mounted) return;
      final fid = await FamilyPulseService.instance.getCurrentFamily();
      if (fid != null && fid.isNotEmpty) {
        final cached =
            await FamilyPulseService.instance.getCachedGroup(fid);
        if (cached != null && mounted) {
          setState(() {
            _familyId = fid;
            _group = cached;
          });
          _attachFamily(fid);
          _toast('مرحباً بك في ${cached.name}');
        }
      } else {
        _toast('الكود غير صحيح أو العائلة مكتملة');
      }
    }
  }

  Future<void> _checkIn() async {
    if (_familyId == null) return;
    final pos = await _getCurrentPosition();
    _myPosition = pos;
    await FamilyPulseService.instance.checkIn(
      familyId: _familyId!,
      memberId: _memberId,
      memberName: _memberName,
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    await _pushMyLocationNow();
    await _syncQueue();
    _toast('تم إرسال: أنا بخير ✅');
  }

  Future<void> _sendSos() async {
    if (_familyId == null) return;
    final pos = await _getCurrentPosition();
    _myPosition = pos;
    await FamilyPulseService.instance.sendFamilyAlert(
      familyId: _familyId!,
      fromId: _memberId,
      fromName: _memberName,
      kind: 'SOS',
      message: 'نداء استغاثة عائلي!',
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    await _pushMyLocationNow();
    await _syncQueue();
    _toast('تم إرسال نداء الاستغاثة للعائلة');
  }

  Future<void> _requestCheck() async {
    if (_familyId == null) return;
    await FamilyPulseService.instance.requestCheck(
      familyId: _familyId!,
      fromId: _memberId,
      fromName: _memberName,
    );
    await _syncQueue();
    _toast('تم إرسال طلب الاطمئنان');
  }

  Future<void> _confirmLeave() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _card,
          title: const Text(
            'مغادرة العائلة',
            style: TextStyle(color: Colors.white),
          ),
          content: const Text(
            'هل أنت متأكد؟ إذا كنت المالك سيتم حذف المجموعة كاملة.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _danger),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('مغادرة'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || _familyId == null) return;
    await FamilyPulseService.instance
        .leaveFamily(familyId: _familyId!, memberId: _memberId);
    _familySub?.cancel();
    _alertsSub?.cancel();
    FamilyPulseService.instance.stopPulse();
    if (!mounted) return;
    setState(() {
      _group = null;
      _alerts = [];
      _radar = [];
      _familyId = null;
    });
  }

  void _showInviteDialog() {
    if (_group == null) return;
    showDialog<void>(
      context: context,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _card,
          title: const Text(
            'دعوة العائلة',
            style: TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'شارك هذا الكود مع أفراد العائلة:',
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 14),
              SelectableText(
                _group!.inviteCode,
                style: const TextStyle(
                  color: _cyan,
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 3,
                ),
              ),
              const SizedBox(height: 14),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _cyan,
                  foregroundColor: Colors.black,
                ),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _group!.inviteCode));
                  Navigator.pop(c);
                  _toast('تم نسخ كود الدعوة');
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text(
                  'نسخ الكود',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _askText(String title, String hint) async {
    final ctrl = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (c) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _card,
            title: Text(title, style: const TextStyle(color: Colors.white)),
            content: TextField(
              controller: ctrl,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: const TextStyle(color: Colors.white38),
                filled: true,
                fillColor: _bg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('إلغاء'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _cyan),
                onPressed: () => Navigator.pop(c, ctrl.text),
                child: const Text(
                  'تم',
                  style: TextStyle(
                      color: Colors.black, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      );
    } finally {
      ctrl.dispose();
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }
}

class FamilySosBridge {
  FamilySosBridge._();

  static Future<void> sendSosToFamily({
    required String fromId,
    required String fromName,
    required String kind,
    required String reason,
    double? lat,
    double? lng,
  }) async {
    try {
      final fid = await FamilyPulseService.instance.getCurrentFamily();
      if (fid == null || fid.isEmpty) return;
      await FamilyPulseService.instance.sendFamilyAlert(
        familyId: fid,
        fromId: fromId,
        fromName: fromName,
        kind: kind,
        message: reason,
        lat: lat,
        lng: lng,
      );
    } catch (e) {
      debugPrint('[FamilySosBridge] error: $e');
    }
  }
}

class FamilyPulseButton extends StatelessWidget {
  final Color color;
  final double size;
  const FamilyPulseButton({
    super.key,
    this.color = const Color(0xFF22D3EE),
    this.size = 22,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'نبض العائلة',
      icon: Icon(Icons.family_restroom, color: color, size: size),
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const FamilyPulseScreen()),
      ),
    );
  }
}
