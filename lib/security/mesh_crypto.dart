import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as legacy_crypto;
import 'package:cryptography/cryptography.dart';

/// مستوى توثيق الرسالة.
///
/// يُستخدم لتحديد مقدار الثقة التي يُمنحها المرسل:
/// - [strong]: توقيع Ed25519 صحيح + المفتاح العام مطابق للمفتاح المعروف
///   لهذا `senderId`. لا يمكن انتحاله إلا بسرقة المفتاح الخاص.
/// - [legacy]: HMAC-SHA256 صحيح بالمفتاح المتماثل. يمنح ثقة محدودة فقط
///   (توافق خلفي أثناء الترقية).
/// - [none]: لا توثيق — يجب رفض الرسالة.
enum AuthLevel {
  strong,
  legacy,
  none,
}

/// طبقة تشفير الشبكة.
///
/// المسؤوليات:
/// - توليد هوية الجهاز (زوج مفاتيح Ed25519).
/// - توقيع/التحقق من الحزمة (canonical body).
/// - توليد مفتاح DH لكل زوج (X25519) — للمرحلة 4.
/// - التحقق من HMAC القديم (توافق خلفي فقط).
///
/// كل الدوال static وقابلة للاختبار، ولا تعتمد على Flutter أو المنصة.
class MeshCrypto {
  MeshCrypto._();

  static final Ed25519 _ed25519 = Ed25519();
  static final X25519 _x25519 = X25519();
  static final Random _rng = Random.secure();

  /// طول بذرة Ed25519 بالبايت.
  static const int seedLength = 32;

  // ═══════════════════════════════════════════════════════════
  // Ed25519 — التوقيع الرقمي (يمنع انتحال الهوية)
  // ═══════════════════════════════════════════════════════════

  /// يُولّد بذرة عشوائية آمنة (32 بايت) لهوية جديدة.
  ///
  /// تُخزَّن في `flutter_secure_storage`، وتُستخدم مع
  /// [loadIdentity] لإعادة بناء زوج المفاتيح لاحقًا.
  static Uint8List generateSeed() {
    final Uint8List seed = Uint8List(seedLength);
    for (int i = 0; i < seedLength; i++) {
      seed[i] = _rng.nextInt(256);
    }
    return seed;
  }

  /// يستعيد زوج مفاتيح Ed25519 من بذرة محفوظة.
  ///
  /// هذه هي الطريقة **الوحيدة** لاستعادة الهوية عبر إعادة تشغيل
  /// التطبيق. البذرة نفسها = نفس المفتاح = نفس الهوية.
  static Future<SimpleKeyPair> loadIdentity({
    required Uint8List seed,
  }) async {
    if (seed.length != seedLength) {
      throw ArgumentError(
        'Ed25519 seed must be exactly $seedLength bytes, got ${seed.length}',
      );
    }
    return _ed25519.newKeyPairFromSeed(seed);
  }

  /// يسترجع المفتاح العام (Base64) من زوج المفاتيح.
  ///
  /// هذا ما يُنشر للآخرين (عبر QR أو أي وسيلة موثوقة) ليتمكنوا من
  /// التحقق من توقيعك.
  static Future<String> publicKeyBase64(SimpleKeyPair pair) async {
    final SimplePublicKey pk = await pair.extractPublicKey();
    return base64Encode(pk.bytes);
  }

  /// يوقّع `canonicalBody` بمفتاح الجهاز الخاص.
  ///
  /// يُرجع التوقيع Base64.
  static Future<String> signBody(
    String canonicalBody,
    SimpleKeyPair pair,
  ) async {
    final Signature sig = await _ed25519.sign(
      utf8.encode(canonicalBody),
      keyPair: pair,
    );
    return base64Encode(sig.bytes);
  }

  /// يتحقق من توقيع `canonicalBody` بمفتاح عام معروف.
  ///
  /// يُرجع `true` فقط إذا كان التوقيع صحيحًا.
  static Future<bool> verifyBody({
    required String canonicalBody,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    try {
      final Signature sig = Signature(
        base64Decode(signatureBase64),
        publicKey: SimplePublicKey(
          base64Decode(publicKeyBase64),
          type: KeyPairType.ed25519,
        ),
      );
      return await _ed25519.verify(utf8.encode(canonicalBody), signature: sig);
    } catch (_) {
      return false;
    }
  }

  // ═══════════════════════════════════════════════════════════
  // X25519 — تبادل مفتاح لكل زوج (للمرحلة 4)
  // ═══════════════════════════════════════════════════════════

  /// يُولّد زوج مفاتيح DH (X25519) لجلسة تبادل مفاتيح.
  static Future<SimpleKeyPair> generateDh() => _x25519.newKeyPair();

  /// يستخرج السر المشترك بين جهازك وجهاز آخر (DH).
  ///
  /// يُستخدم لاحقًا لتوليد مفتاح تشفير لكل زوج (forward secrecy).
  static Future<Uint8List> sharedSecret({
    required SimpleKeyPair myPair,
    required String peerPublicBase64,
  }) async {
    final SharedSecretKey shared = await _x25519.sharedSecretKey(
      keyPair: myPair,
      remotePublicKey: SimplePublicKey(
        base64Decode(peerPublicBase64),
        type: KeyPairType.x25519,
      ),
    );
    return Uint8List.fromList(await shared.extractBytes());
  }

  // ═══════════════════════════════════════════════════════════
  // HMAC القديم — توافق خلفي فقط
  // ═══════════════════════════════════════════════════════════

  /// يتحقق من HMAC-SHA256 القديم.
  ///
  /// **لا يمنح ثقة كاملة**: حتى لو نجح، يُرجع [AuthLevel.legacy] فقط.
  /// السبب: كل من يملك المفتاح المتماثل يستطيع إنتاج HMAC صحيح، فلا
  /// يمكن التمييز بين مرسل مشروع ومهاجم يملك المفتاح.
  ///
  /// آمن ضد هجمات التوقيت (XOR diff، لا مقارنة سلسلة).
  static AuthLevel legacyHmacLevel({
    required String canonicalBody,
    required String hmacBase64,
    required String sharedKeyBase64,
  }) {
    try {
      final List<int> keyBytes = base64Decode(sharedKeyBase64);
      final legacy_crypto.Hmac mac =
          legacy_crypto.Hmac(legacy_crypto.sha256, keyBytes);
      final String expected =
          mac.convert(utf8.encode(canonicalBody)).toString();

      if (expected.length != hmacBase64.length) return AuthLevel.none;

      int diff = 0;
      for (int i = 0; i < expected.length; i++) {
        diff |= expected.codeUnitAt(i) ^ hmacBase64.codeUnitAt(i);
      }
      return diff == 0 ? AuthLevel.legacy : AuthLevel.none;
    } catch (_) {
      return AuthLevel.none;
    }
  }
}
