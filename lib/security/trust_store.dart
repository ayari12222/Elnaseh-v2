import 'mesh_crypto.dart';

/// يمثل سجل ثقة لجهاز معين.
class TrustEntry {
  final String senderId;
  final String displayName;
  final AuthLevel authLevel;
  final int score; // 0..100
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

/// مخزن الثقة.
///
/// الإصلاح الأمني الأهم هنا: الثقة مربوطة بـ `senderId` وليس `displayName`.
/// هذا يمنع أي مهاجم من انتحال اسم جهاز آخر، لأنه لا يملك الـ ID الخاص به.
class TrustStore {
  static const int maxEntries = 400;

  /// إذا كان `strictMode == true`، سيتم رفض رسائل HMAC القديمة تماماً.
  bool strictMode;

  final Map<String, TrustEntry> _bySenderId = {};

  TrustStore({this.strictMode = false});

  TrustEntry? get(String senderId) => _bySenderId[senderId];

  /// يعيد false إذا رُفض الدخول (مثلاً رسالة قديمة في وضع strictMode).
  bool record({
    required String senderId,
    required String displayName,
    required AuthLevel authLevel,
    required int score,
    required String status,
  }) {
    if (authLevel == AuthLevel.none) return false;
    if (strictMode && authLevel == AuthLevel.legacy) return false;

    // وضع سقف للثقة إذا كانت الرسالة من النوع القديم (legacy)
    final capped = authLevel == AuthLevel.strong
        ? score.clamp(0, 100)
        : score.clamp(0, 60);

    final prev = _bySenderId[senderId];
    final finalScore = prev == null
        ? capped
        : (prev.authLevel == AuthLevel.strong
            ? capped
            : (prev.score + capped) ~/ 2);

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

  /// للعرض فقط: اجمع كل المرسلين الذين يزعمون نفس الاسم.
  /// إذا كان العدد > 1، فهناك محاولة انتحال.
  List<TrustEntry> entriesClaimingName(String displayName) =>
      _bySenderId.values.where((e) => e.displayName == displayName).toList();
}
