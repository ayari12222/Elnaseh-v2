import 'mesh_crypto.dart';

class TrustEntry {
  final String senderId;
  final String displayName;
  final AuthLevel authLevel;
  final int score;
  final String status;
  final int lastSeenMs;

  const TrustEntry({
    required this.senderId,
    required this.displayName,
    required this.authLevel,
    required this.score,
    required this.status,
    required this.lastSeenMs,
  });
}

class TrustStore {
  static const int maxEntries = 400;

  bool strictMode;
  final Map<String, TrustEntry> _bySenderId = {};

  TrustStore({this.strictMode = false});

  TrustEntry? get(String senderId) => _bySenderId[senderId];

  bool record({
    required String senderId,
    required String displayName,
    required AuthLevel authLevel,
    required int score,
    required String status,
  }) {
    if (authLevel == AuthLevel.none) return false;
    if (strictMode && authLevel == AuthLevel.legacy) return false;

    final capped = authLevel == AuthLevel.strong
        ? score.clamp(0, 100)
        : score.clamp(0, 60);

    final prev = _bySenderId[senderId];
    final int finalScore;
    if (prev == null) {
      finalScore = capped;
    } else if (prev.authLevel == AuthLevel.strong) {
      finalScore = prev.score > capped ? prev.score : capped;
    } else {
      finalScore = (prev.score + capped) ~/ 2;
    }

    if (_bySenderId.length >= maxEntries && prev == null) {
      _evictOldest();
    }

    _bySenderId[senderId] = TrustEntry(
      senderId: senderId,
      displayName: displayName,
      authLevel: authLevel,
      score: finalScore,
      status: status,
      lastSeenMs: DateTime.now().millisecondsSinceEpoch,
    );
    return true;
  }

  void _evictOldest() {
    String? oldestId;
    int oldestMs = 1 << 62;
    _bySenderId.forEach((id, e) {
      if (e.lastSeenMs < oldestMs) {
        oldestMs = e.lastSeenMs;
        oldestId = id;
      }
    });
    if (oldestId != null) _bySenderId.remove(oldestId);
  }

  List<TrustEntry> entriesClaimingName(String displayName) =>
      _bySenderId.values.where((e) => e.displayName == displayName).toList();
}
