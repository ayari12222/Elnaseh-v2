import 'dart:convert';

class MeshPacket {
  final String messageId;
  final String senderId;
  final String senderName; // للعرض فقط — لا يدخل في التوقيع
  final String targetId;
  final int ttl;
  final String type;
  final int timestampMs;
  final String encryptedPayload;
  final double? lat;
  final double? lng;
  final String? hmac;       // للتوافق مع النسخة القديمة
  final String? signature;  // توقيع Ed25519 (Base64)
  final String? publicKey;  // المفتاح العام Ed25519 (Base64)

  static const int maxRawPacketBytes = 320000;

  const MeshPacket({
    required this.messageId,
    required this.senderId,
    required this.senderName,
    required this.targetId,
    required this.ttl,
    required this.type,
    required this.timestampMs,
    required this.encryptedPayload,
    this.lat,
    this.lng,
    this.hmac,
    this.signature,
    this.publicKey,
  });

  /// الحقول التي يتم توقيعها. (الاسم مستبعد لأنه غير موثوق)
  String canonicalBody() {
    final map = <String, String>{
      'messageId': messageId,
      'senderId': senderId,
      'targetId': targetId,
      'ttl': ttl.toString(),
      'type': type,
      'timestampMs': timestampMs.toString(),
      'encryptedPayload': encryptedPayload,
      'lat': lat?.toString() ?? '',
      'lng': lng?.toString() ?? '',
    };
    final keys = map.keys.toList()..sort();
    final buf = StringBuffer();
    for (final k in keys) {
      final v = map[k]!;
      buf.write('$k:${v.length}:$v;');
    }
    return buf.toString();
  }

  MeshPacket copyWith({
    int? ttl,
    String? signature,
    String? publicKey,
  }) =>
      MeshPacket(
        messageId: messageId,
        senderId: senderId,
        senderName: senderName,
        targetId: targetId,
        ttl: ttl ?? this.ttl,
        type: type,
        timestampMs: timestampMs,
        encryptedPayload: encryptedPayload,
        lat: lat,
        lng: lng,
        hmac: hmac,
        signature: signature ?? this.signature,
        publicKey: publicKey ?? this.publicKey,
      );

  Map<String, dynamic> toJson() => {
        'messageId': messageId,
        'senderId': senderId,
        'senderName': senderName,
        'targetId': targetId,
        'ttl': ttl,
        'type': type,
        'timestampMs': timestampMs,
        'encryptedPayload': encryptedPayload,
        'lat': lat,
        'lng': lng,
        if (hmac != null) 'hmac': hmac,
        if (signature != null) 'sig': signature,
        if (publicKey != null) 'pk': publicKey,
      };

  String encode() => jsonEncode(toJson());

  static String _clip(String s, int max, {String fallback = ''}) {
    final t = s.trim();
    if (t.isEmpty) return fallback;
    return t.length <= max ? t : t.substring(0, max);
  }

  static MeshPacket? tryDecode(String raw) {
    if (raw.isEmpty || raw.length > maxRawPacketBytes) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final msgId = _clip('${m['messageId'] ?? ''}', 64);
      final sId = _clip('${m['senderId'] ?? ''}', 64);
      final enc = '${m['encryptedPayload'] ?? ''}';
      final ts = (m['timestampMs'] as num?)?.toInt() ?? 0;
      if (msgId.isEmpty || sId.isEmpty || enc.isEmpty || ts <= 0) return null;
      if (enc.length > 200000) return null;
      return MeshPacket(
        messageId: msgId,
        senderId: sId,
        senderName: _clip('${m['senderName'] ?? 'مستخدم'}', 32, fallback: 'مستخدم'),
        targetId: _clip('${m['targetId'] ?? 'ALL'}', 32, fallback: 'ALL'),
        ttl: ((m['ttl'] as num?)?.toInt() ?? 1).clamp(0, 30),
        type: _clip('${m['type'] ?? 'SOS'}', 16, fallback: 'SOS'),
        timestampMs: ts,
        encryptedPayload: enc,
        lat: (m['lat'] as num?)?.toDouble(),
        lng: (m['lng'] as num?)?.toDouble(),
        hmac: m['hmac'] is String ? _clip(m['hmac'] as String, 256) : null,
        signature: m['sig'] is String ? _clip(m['sig'] as String, 256) : null,
        publicKey: m['pk'] is String ? _clip(m['pk'] as String, 128) : null,
      );
    } catch (_) {
      return null;
    }
  }
}
