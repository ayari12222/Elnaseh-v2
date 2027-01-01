import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mesh/mesh_service.dart';
import '../services/freind_sync.dart';
import '../services/friend_crypto_service.dart';

class PeerChatScreen extends StatefulWidget {
  final String accountId;
  final String accountName;
  final String peerName;
  final String peerId;
  final String? peerPhotoUrl;
  final String? peerAvatarBase64;
  final String threadKey;
  final List<Map<String, dynamic>> initialLocalMessages;
  final bool Function() isBlockedCheck;
  final void Function(String threadKey, List<Map<String, dynamic>> messages)
      onMessagesUpdated;
  final void Function(String msg, {bool isError}) onNotice;
  final Widget Function(String label)? avatarBuilder;
  final Future<bool> Function({
    required String peerId,
    required String peerName,
    required String text,
  })? onSendMeshMessage;

  const PeerChatScreen({
    super.key,
    required this.accountId,
    required this.accountName,
    required this.peerName,
    required this.peerId,
    this.peerPhotoUrl,
    this.peerAvatarBase64,
    required this.threadKey,
    required this.initialLocalMessages,
    required this.isBlockedCheck,
    required this.onMessagesUpdated,
    required this.onNotice,
    this.avatarBuilder,
    this.onSendMeshMessage,
  });

  @override
  State<PeerChatScreen> createState() => _PeerChatScreenState();
}

class _PeerChatScreenState extends State<PeerChatScreen>
    with WidgetsBindingObserver {
  // ===== الألوان =====
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const Color _accentAmber = Color(0xFFFFB300);
  static const Color _accentGreen = Color(0xFF2ECC71);

  static const List<Color> _bubblePalette = [
    Color(0xFF1E88E5),
    Color(0xFF00897B),
    Color(0xFF6A1B9A),
    Color(0xFFD84315),
    Color(0xFF2E7D32),
    Color(0xFFAD1457),
    Color(0xFF4527A0),
    Color(0xFF00838F),
  ];

  static const List<int> _wallpaperColors = [
    0xFF121212,
    0xFF0D1B2A,
    0xFF1B1B2F,
    0xFF1E1E1E,
    0xFF0F2027,
    0xFF2C003E,
  ];

  static const List<String> _reactionEmojis = [
    '❤️',
    '😂',
    '😭',
    '👍',
    '😡',
    '🤔',
    '😍',
    '🔥',
  ];

  // ===== Controllers & State =====
  final TextEditingController _inputCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final List<Map<String, dynamic>> _messages = [];

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _chatSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _peerTypingSub;
  StreamSubscription<MeshMessage>? _meshSub;
  Timer? _typingDebounce;
  Timer? _expiryTicker;

  Map<String, dynamic>? _replyTarget;
  Color _myBubbleColor = _bubblePalette[0];
  int _wallpaperColor = _wallpaperColors[0];
  bool _searching = false;
  String _searchQuery = '';
  bool _sending = false;
  bool _muted = false;
  bool _pinnedChat = false;
  double _fontScale = 1.0;
  int _destructSeconds = 0; // 0 = off, 10, 60, 3600
  bool _peerTyping = false;
  String? _highlightedMsgId;
  Timer? _highlightTimer;

  String? _resolvedPhotoUrl;
  String? _resolvedAvatarBase64;

  final Set<String> _locallyPinnedIds = {};
  final Set<String> _locallyDeletedIds = {};
  bool _selectionMode = false;
  final Set<int> _selectedIndices = {};

  String? _inAppBannerTitle;
  String? _inAppBannerBody;
  bool _inAppBannerError = false;
  Timer? _bannerTimer;
  bool _initialStreamLoaded = false;
  final Set<String> _seenStreamIds = {};

  // منع تكرار رسائل Mesh بترتيب FIFO آمن
  static const int _maxMeshSeenIds = 500;
  final Queue<String> _meshSeenQueue = Queue<String>();
  final Set<String> _meshSeenIds = {};

  bool get _canUseCloud =>
      widget.peerId.trim().isNotEmpty && widget.accountId.trim().isNotEmpty;

  String get _threadId {
    final pair = [
      widget.accountId.trim().toUpperCase(),
      widget.peerId.trim().toUpperCase(),
    ]..sort();
    return pair.join('_');
  }

  String get _prefsPrefix => 'elnaseh_chat_${widget.threadKey}_';

  void _rememberMeshId(String id) {
    if (id.isEmpty || _meshSeenIds.contains(id)) return;
    _meshSeenIds.add(id);
    _meshSeenQueue.addLast(id);
    while (_meshSeenQueue.length > _maxMeshSeenIds) {
      final oldest = _meshSeenQueue.removeFirst();
      _meshSeenIds.remove(oldest);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolvedPhotoUrl = widget.peerPhotoUrl?.trim();
    _resolvedAvatarBase64 = widget.peerAvatarBase64?.trim();

    for (final m in widget.initialLocalMessages) {
      final copy = Map<String, dynamic>.from(m);
      final id = (copy['id'] ?? '').toString();
      if (id.isNotEmpty) {
        if (copy['pinned'] == true) _locallyPinnedIds.add(id);
        if (copy['deletedForMe'] == true) _locallyDeletedIds.add(id);
      }
      _messages.add(copy);
    }

    _inputCtrl.addListener(_onInputChanged);
    unawaited(_loadChatPreferences());
    unawaited(_resolvePeerAvatarFromCloud());
    _startChatStream();
    _startPeerTypingStream();
    _startMeshListener();
    _expiryTicker = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _pruneExpiredMessages(),
    );
    _scrollToBottom();
  }

  // الاستماع المباشر لرسائل Mesh (مع فك التشفير)
  void _startMeshListener() {
    unawaited(_meshSub?.cancel());
    _meshSub = FriendSyncService.instance.meshMessages.listen((msg) async {
      if (!mounted) return;
      if (msg.type != 'chat') return;
      if (widget.isBlockedCheck()) return;

      final fromId = msg.fromId.trim().toUpperCase();
      final peerIdUpper = widget.peerId.trim().toUpperCase();
      final myIdUpper = widget.accountId.trim().toUpperCase();

      if (fromId.isNotEmpty && fromId == myIdUpper) return;
      if (fromId.isNotEmpty &&
          peerIdUpper.isNotEmpty &&
          fromId != peerIdUpper) {
        return;
      }

      String rawText = msg.text.trim();
      if (rawText.isEmpty) return;

      String incomingId = (msg.messageId ?? '').trim();
      final fallbackTime = TimeOfDay.now().format(context);

      // فك تشفير الرسائل المشفرة (v2/v3) إذا كانت JSON
      if (rawText.startsWith('{') &&
          (rawText.contains('"v":2') || rawText.contains('"v":3'))) {
        try {
          final decoded = jsonDecode(rawText);
          if (decoded is Map) {
            final env = Map<String, dynamic>.from(decoded);
            final cryptoSvc = FriendCryptoService.instance;
            await cryptoSvc.ensureInitialized();
            final decrypted = await cryptoSvc.tryDecryptEnvelope(
              peerId: fromId,
              envelope: env,
            );
            if (decrypted != null) {
              rawText = decrypted;
              incomingId = (env['messageId'] ?? incomingId).toString().trim();
            } else {
              debugPrint('[PeerChat] mesh: failed to decrypt envelope');
              return;
            }
          }
        } catch (e) {
          debugPrint('[PeerChat] mesh: decrypt error: $e');
          return;
        }
      }

      if (!mounted) return;

      if (incomingId.isNotEmpty) {
        if (_meshSeenIds.contains(incomingId)) return;
        if (_messages.any((m) => (m['id'] ?? '').toString() == incomingId)) {
          _rememberMeshId(incomingId);
          return;
        }
      }

      if (incomingId.isNotEmpty && _locallyDeletedIds.contains(incomingId)) {
        return;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final timeLabel = msg.timestamp.isNotEmpty ? msg.timestamp : fallbackTime;

      final displayEntry = <String, dynamic>{
        'id': incomingId.isNotEmpty
            ? incomingId
            : 'mesh_${DateTime.now().microsecondsSinceEpoch}',
        'text': rawText,
        'fromId': msg.fromId,
        'fromName': msg.fromName.isNotEmpty ? msg.fromName : widget.peerName,
        'time': timeLabel,
        'replyToText': '',
        'replyToLine': '',
        'pinned': false,
        'reaction': '',
        'edited': false,
        'expiresAtMs': 0,
        'deletedForMe': false,
        'status': 'delivered',
        'via': 'mesh',
        'timestampMs': nowMs,
      };

      if (incomingId.isNotEmpty) {
        _rememberMeshId(incomingId);
      }

      setState(() {
        _messages.add(displayEntry);
      });

      if (!_muted) {
        _showInAppBanner(
          title:
              'رسالة جديدة من ${widget.peerName.isNotEmpty ? widget.peerName : widget.peerId}',
          body: rawText,
        );
      }

      widget.onMessagesUpdated(widget.threadKey, _messages);
      _scrollToBottom();
    }, onError: (Object e) {
      debugPrint('[PeerChat] mesh listener error: $e');
    });
  }

  void _onInputChanged() {
    if (!_canUseCloud) return;
    final hasText = _inputCtrl.text.trim().isNotEmpty;
    _typingDebounce?.cancel();
    unawaited(_setMyTyping(hasText));
    if (hasText) {
      _typingDebounce = Timer(const Duration(seconds: 3), () {
        unawaited(_setMyTyping(false));
      });
    }
  }

  Future<void> _setMyTyping(bool typing) async {
    if (!_canUseCloud) return;
    try {
      await FirebaseFirestore.instance
          .collection('elnaseh_chats')
          .doc(_threadId)
          .collection('meta')
          .doc(widget.accountId.trim().toUpperCase())
          .set({
        'typing': typing,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  void _startPeerTypingStream() {
    if (!_canUseCloud) return;
    unawaited(_peerTypingSub?.cancel());
    final peerDocId = widget.peerId.trim().toUpperCase();
    _peerTypingSub = FirebaseFirestore.instance
        .collection('elnaseh_chats')
        .doc(_threadId)
        .collection('meta')
        .doc(peerDocId)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final data = snap.data();
      final typing = data?['typing'] == true;
      if (typing != _peerTyping) {
        setState(() => _peerTyping = typing);
      }
    }, onError: (_) {});
  }

  Future<void> _resolvePeerAvatarFromCloud() async {
    final peerKey = widget.peerId.trim();
    if (peerKey.isEmpty) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedUrl = prefs.getString('elnaseh_peer_photo_$peerKey');
      final cachedB64 = prefs.getString('elnaseh_peer_b64_$peerKey');
      if (mounted &&
          ((_resolvedPhotoUrl == null || _resolvedPhotoUrl!.isEmpty) &&
              (cachedUrl != null && cachedUrl.isNotEmpty))) {
        setState(() => _resolvedPhotoUrl = cachedUrl);
      }
      if (mounted &&
          ((_resolvedAvatarBase64 == null || _resolvedAvatarBase64!.isEmpty) &&
              (cachedB64 != null && cachedB64.isNotEmpty))) {
        setState(() => _resolvedAvatarBase64 = cachedB64);
      }

      const collections = ['elnaseh_users', 'users'];
      for (final col in collections) {
        final doc = await FirebaseFirestore.instance
            .collection(col)
            .doc(peerKey)
            .get()
            .timeout(const Duration(seconds: 4));
        Map<String, dynamic>? data = doc.data();

        if (data == null) {
          final q = await FirebaseFirestore.instance
              .collection(col)
              .where('accountId', isEqualTo: peerKey)
              .limit(1)
              .get()
              .timeout(const Duration(seconds: 4));
          if (q.docs.isNotEmpty) data = q.docs.first.data();
        }

        if (data != null) {
          final url = (data['photoUrl'] ??
                  data['avatarUrl'] ??
                  data['photo'] ??
                  '')
              .toString()
              .trim();
          final b64 = (data['avatarBase64'] ?? data['photoBase64'] ?? '')
              .toString()
              .trim();

          if (url.isNotEmpty) {
            await prefs.setString('elnaseh_peer_photo_$peerKey', url);
          }
          if (b64.isNotEmpty) {
            await prefs.setString('elnaseh_peer_b64_$peerKey', b64);
          }

          if (!mounted) return;
          setState(() {
            if (url.isNotEmpty) _resolvedPhotoUrl = url;
            if (b64.isNotEmpty) _resolvedAvatarBase64 = b64;
          });
          if (url.isNotEmpty || b64.isNotEmpty) break;
        }
      }
    } catch (_) {}
  }

  void _pruneExpiredMessages() {
    if (!mounted || _messages.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final expiredIds = <String>[];
    var changed = false;

    _messages.removeWhere((m) {
      final exp = m['expiresAtMs'];
      if (exp is int && exp > 0 && nowMs >= exp) {
        final id = (m['id'] ?? '').toString();
        if (id.isNotEmpty) expiredIds.add(id);
        changed = true;
        return true;
      }
      return false;
    });

    if (changed) {
      setState(() {
        _locallyDeletedIds.addAll(expiredIds);
      });
      unawaited(_saveChatPreferences());
      widget.onMessagesUpdated(widget.threadKey, _messages);
    }
  }

  Future<void> _loadChatPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final colorValue = prefs.getInt('${_prefsPrefix}bubbleColor');
      final wallpaperValue = prefs.getInt('${_prefsPrefix}wallpaper');
      final muted = prefs.getBool('${_prefsPrefix}muted') ?? false;
      final pinned = prefs.getBool('${_prefsPrefix}pinned') ?? false;
      final fontScale = prefs.getDouble('${_prefsPrefix}fontScale') ?? 1.0;
      final destruct = prefs.getInt('${_prefsPrefix}destructSec') ?? 0;
      final pinnedIds = prefs.getStringList('${_prefsPrefix}pinnedIds') ?? [];
      final deletedIds =
          prefs.getStringList('${_prefsPrefix}deletedIds') ?? [];

      if (!mounted) return;
      setState(() {
        if (colorValue != null) _myBubbleColor = Color(colorValue);
        if (wallpaperValue != null) _wallpaperColor = wallpaperValue;
        _muted = muted;
        _pinnedChat = pinned;
        _fontScale = fontScale.clamp(0.8, 1.4);
        _destructSeconds = destruct;
        _locallyPinnedIds.addAll(pinnedIds);
        _locallyDeletedIds.addAll(deletedIds);
        _messages.removeWhere(
          (m) => _locallyDeletedIds.contains((m['id'] ?? '').toString()),
        );
        for (final m in _messages) {
          final id = (m['id'] ?? '').toString();
          if (id.isNotEmpty && _locallyPinnedIds.contains(id)) {
            m['pinned'] = true;
          }
        }
      });
      _pruneExpiredMessages();
    } catch (e) {
      debugPrint('_loadChatPreferences error: $e');
    }
  }

  Future<void> _saveChatPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('${_prefsPrefix}bubbleColor', _myBubbleColor.value);
      await prefs.setInt('${_prefsPrefix}wallpaper', _wallpaperColor);
      await prefs.setBool('${_prefsPrefix}muted', _muted);
      await prefs.setBool('${_prefsPrefix}pinned', _pinnedChat);
      await prefs.setDouble('${_prefsPrefix}fontScale', _fontScale);
      await prefs.setInt('${_prefsPrefix}destructSec', _destructSeconds);
      await prefs.setStringList(
        '${_prefsPrefix}pinnedIds',
        _locallyPinnedIds.toList(),
      );
      await prefs.setStringList(
        '${_prefsPrefix}deletedIds',
        _locallyDeletedIds.toList(),
      );
    } catch (e) {
      debugPrint('_saveChatPreferences error: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_setMyTyping(false));
      unawaited(_chatSub?.cancel());
      unawaited(_peerTypingSub?.cancel());
      unawaited(_meshSub?.cancel());
      _chatSub = null;
      _peerTypingSub = null;
      _meshSub = null;
    } else if (state == AppLifecycleState.resumed) {
      if (_chatSub == null && _canUseCloud) {
        _startChatStream();
        _startPeerTypingStream();
      }
      if (_meshSub == null) {
        _startMeshListener();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _typingDebounce?.cancel();
    _expiryTicker?.cancel();
    _bannerTimer?.cancel();
    _highlightTimer?.cancel();
    unawaited(_setMyTyping(false));
    unawaited(_chatSub?.cancel());
    unawaited(_peerTypingSub?.cancel());
    unawaited(_meshSub?.cancel());
    _meshSub = null;
    _inputCtrl.removeListener(_onInputChanged);
    _inputCtrl.dispose();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _jumpToMessage(String targetQuote) {
    if (targetQuote.isEmpty) return;
    final idx = _messages.indexWhere(
      (m) => (m['text'] ?? '').toString().contains(targetQuote),
    );
    if (idx < 0 || !_scrollCtrl.hasClients) return;
    final id = (_messages[idx]['id'] ?? '').toString();
    final approxOffset = (idx / (_messages.length.clamp(1, 999999))) *
        _scrollCtrl.position.maxScrollExtent;
    _scrollCtrl.animateTo(
      approxOffset.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
    if (id.isNotEmpty) {
      _highlightTimer?.cancel();
      setState(() => _highlightedMsgId = id);
      _highlightTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _highlightedMsgId = null);
      });
    }
  }

  void _showInAppBanner({
    required String title,
    required String body,
    bool isError = false,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!mounted) return;
    _bannerTimer?.cancel();
    setState(() {
      _inAppBannerTitle = title;
      _inAppBannerBody = body;
      _inAppBannerError = isError;
    });
    _bannerTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() {
        _inAppBannerTitle = null;
        _inAppBannerBody = null;
        _inAppBannerError = false;
      });
    });
  }

  void _startChatStream() {
    if (!_canUseCloud) return;
    unawaited(_chatSub?.cancel());
    _chatSub = FirebaseFirestore.instance
        .collection('elnaseh_chats')
        .doc(_threadId)
        .collection('messages')
        .orderBy('createdAt', descending: false)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;

      final synced = <Map<String, dynamic>>[];
      final unreadFromPeer = <DocumentReference<Map<String, dynamic>>>[];
      final myIdUpper = widget.accountId.trim().toUpperCase();
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      for (final d in snap.docs) {
        if (_locallyDeletedIds.contains(d.id)) continue;
        final m = d.data();
        final expMs = m['expiresAtMs'];
        if (expMs is int && expMs > 0 && nowMs >= expMs) continue;

        final fromId = (m['fromId'] ?? '').toString();
        final text = (m['text'] ?? '').toString();
        final isRead = m['readAt'] != null || m['status'] == 'read';
        final isDelivered =
            isRead || m['deliveredAt'] != null || m['status'] == 'delivered';

        if (fromId.toUpperCase() != myIdUpper && !isRead) {
          unreadFromPeer.add(d.reference);
        }

        final isNewFromPeer = _initialStreamLoaded &&
            fromId.toUpperCase() != myIdUpper &&
            !_seenStreamIds.contains(d.id);

        if (isNewFromPeer && !_muted && text.trim().isNotEmpty) {
          final senderLabel = (m['fromName'] ?? '').toString().trim().isNotEmpty
              ? (m['fromName'] ?? '').toString().trim()
              : (widget.peerName.isNotEmpty ? widget.peerName : widget.peerId);
          _showInAppBanner(
            title: 'رسالة جديدة من $senderLabel',
            body: text.trim(),
          );
        }
        _seenStreamIds.add(d.id);

        synced.add({
          'id': d.id,
          'text': text,
          'fromId': fromId,
          'fromName': (m['fromName'] ?? '').toString(),
          'time': (m['timeLabel'] ?? '').toString(),
          'replyToText': (m['replyToText'] ?? '').toString(),
          'replyToLine': (m['replyToLine'] ?? '').toString(),
          'pinned': _locallyPinnedIds.contains(d.id) || (m['pinned'] == true),
          'reaction': (m['reaction'] ?? '').toString(),
          'edited': m['edited'] == true,
          'expiresAtMs': expMs is int ? expMs : 0,
          'deletedForMe': false,
          'status': isRead ? 'read' : (isDelivered ? 'delivered' : 'sent'),
        });
      }

      if (unreadFromPeer.isNotEmpty) {
        unawaited(_markPeerMessagesRead(unreadFromPeer));
      }

      final localOnly = <Map<String, dynamic>>[];
      for (final m in _messages) {
        final id = (m['id'] ?? '').toString();
        final isLocal = id.isEmpty || id.startsWith('local_');
        final isMeshLocal = (m['via'] ?? '').toString() == 'mesh';
        if ((isLocal || isMeshLocal) && !_locallyDeletedIds.contains(id)) {
          if (!synced.any((s) => (s['id'] ?? '').toString() == id)) {
            localOnly.add(m);
          }
        }
      }

      setState(() {
        _messages
          ..clear()
          ..addAll(synced)
          ..addAll(localOnly);
        _selectedIndices.removeWhere((i) => i >= _messages.length);
        _initialStreamLoaded = true;
      });
      widget.onMessagesUpdated(widget.threadKey, _messages);
      _scrollToBottom();
    }, onError: (Object e) {
      debugPrint('PeerChatScreen stream error: $e');
    });
  }

  Future<void> _markPeerMessagesRead(
    List<DocumentReference<Map<String, dynamic>>> refs,
  ) async {
    for (final ref in refs.take(25)) {
      try {
        await ref.update({
          'status': 'read',
          'deliveredAt': FieldValue.serverTimestamp(),
          'readAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('_markPeerMessagesRead error: $e');
      }
    }
  }

  void _appendLocalEntry(Map<String, dynamic> entry) {
    if (!mounted) return;
    setState(() {
      _messages.add(entry);
      _replyTarget = null;
    });
    widget.onMessagesUpdated(widget.threadKey, _messages);
  }

  // إرسال هجين: Firestore أولاً → Mesh إذا فشل
  Future<void> _sendNow() async {
    if (_sending) return;
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;

    if (widget.isBlockedCheck()) {
      _showInAppBanner(
        title: 'تعذر الإرسال',
        body: 'المراسلة متوقفة بسبب الحظر المتبادل',
        isError: true,
      );
      widget.onNotice('المراسلة متوقفة بسبب الحظر المتبادل', isError: true);
      if (mounted) setState(() {});
      return;
    }

    setState(() => _sending = true);
    unawaited(_setMyTyping(false));
    final timeLabel = TimeOfDay.now().format(context);
    final replyText = (_replyTarget?['text'] ?? '').toString().trim();
    final localId = 'local_${DateTime.now().microsecondsSinceEpoch}';
    final expiresAtMs = _destructSeconds > 0
        ? DateTime.now()
            .add(Duration(seconds: _destructSeconds))
            .millisecondsSinceEpoch
        : 0;

    final entry = <String, dynamic>{
      'id': localId,
      'text': text,
      'fromId': widget.accountId,
      'fromName': widget.accountName,
      'time': timeLabel,
      'replyToText': replyText,
      'replyToLine': replyText,
      'pinned': false,
      'reaction': '',
      'edited': false,
      'expiresAtMs': expiresAtMs,
      'deletedForMe': false,
      'status': 'pending',
      'timestampMs': DateTime.now().millisecondsSinceEpoch,
    };

    bool sentCloud = false;
    bool sentMesh = false;

    try {
      if (_canUseCloud) {
        try {
          await FirebaseFirestore.instance
              .collection('elnaseh_chats')
              .doc(_threadId)
              .collection('messages')
              .add({
            'v': 1,
            'text': text,
            'fromId': widget.accountId,
            'fromName': widget.accountName,
            'timeLabel': timeLabel,
            'replyToText': replyText,
            'replyToLine': replyText,
            'pinned': false,
            'reaction': '',
            'edited': false,
            'expiresAtMs': expiresAtMs,
            'status': 'sent',
            'createdAt': FieldValue.serverTimestamp(),
            'timestampMs': DateTime.now().millisecondsSinceEpoch,
          }).timeout(const Duration(seconds: 5));
          sentCloud = true;
        } catch (e) {
          debugPrint('PeerChatScreen cloud send error: $e');
        }
      }

      if (!sentCloud && widget.onSendMeshMessage != null) {
        try {
          String meshText = text;
          final cryptoSvc = FriendCryptoService.instance;
          try {
            await cryptoSvc.ensureInitialized();
            if (cryptoSvc.hasPeerSessionKey(widget.peerId)) {
              final envelope = await cryptoSvc.encryptForPeer(
                peerId: widget.peerId,
                plaintext: text,
                threadId: _threadId,
                messageId: localId,
                timestampMs: DateTime.now().millisecondsSinceEpoch,
              );
              meshText = jsonEncode(envelope);
            }
          } catch (encErr) {
            debugPrint('PeerChatScreen mesh encrypt error: $encErr');
          }

          sentMesh = await widget.onSendMeshMessage!(
            peerId: widget.peerId,
            peerName: widget.peerName,
            text: meshText,
          );
          if (sentMesh) {
            entry['via'] = 'mesh';
          }
        } catch (meshErr) {
          debugPrint('PeerChatScreen mesh send error: $meshErr');
        }
      }

      if (!sentCloud) {
        entry['status'] = sentMesh ? 'delivered' : 'pending';
        _appendLocalEntry(entry);
      } else if (mounted && _replyTarget != null) {
        setState(() => _replyTarget = null);
      }

      _inputCtrl.clear();
      _scrollToBottom();
      widget.onNotice(
        sentCloud
            ? 'تم إرسال الرسالة إلى ${widget.peerName.isNotEmpty ? widget.peerName : widget.peerId}'
            : sentMesh
                ? 'تم إرسال الرسالة عبر الشبكة المحلية'
                : 'تم حفظ الرسالة محلياً',
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _editMessageDialog(Map<String, dynamic> msg) async {
    final msgId = (msg['id'] ?? '').toString();
    final ctrl = TextEditingController(text: (msg['text'] ?? '').toString());
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text('تعديل الرسالة',
              style: TextStyle(color: Colors.white, fontSize: 15)),
          content: TextField(
            controller: ctrl,
            maxLines: 4,
            style: const TextStyle(color: Colors.white, fontSize: 13.5),
            decoration: InputDecoration(
              filled: true,
              fillColor: _surfaceDark,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('حفظ', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();

    if (updated == null || updated.isEmpty) return;
    setState(() {
      msg['text'] = updated;
      msg['edited'] = true;
    });
    widget.onMessagesUpdated(widget.threadKey, _messages);

    if (_canUseCloud && msgId.isNotEmpty && !msgId.startsWith('local_')) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_chats')
            .doc(_threadId)
            .collection('messages')
            .doc(msgId)
            .update({'text': updated, 'edited': true}).timeout(
          const Duration(seconds: 4),
        );
      } catch (_) {}
    }
    _showInAppBanner(title: 'تم التعديل', body: 'تم تحديث نص الرسالة');
  }

  Widget _peerAvatar(String label, {double radius = 20}) {
    final photoUrl = (_resolvedPhotoUrl ?? widget.peerPhotoUrl ?? '').trim();
    if (photoUrl.isNotEmpty) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: _myBubbleColor.withOpacity(0.28),
        backgroundImage: NetworkImage(photoUrl),
        onBackgroundImageError: (_, __) {},
      );
    }

    final b64 = (_resolvedAvatarBase64 ?? widget.peerAvatarBase64 ?? '').trim();
    if (b64.isNotEmpty) {
      try {
        final clean = b64.contains(',') ? b64.split(',').last : b64;
        final Uint8List bytes = base64Decode(clean);
        return CircleAvatar(
          radius: radius,
          backgroundColor: _myBubbleColor.withOpacity(0.28),
          backgroundImage: MemoryImage(bytes),
        );
      } catch (_) {}
    }

    if (widget.avatarBuilder != null) {
      return widget.avatarBuilder!(label);
    }

    final initial =
        label.trim().isNotEmpty ? label.trim().characters.first : '?';
    return CircleAvatar(
      radius: radius,
      backgroundColor: _myBubbleColor.withOpacity(0.28),
      child: Text(
        initial,
        style:
            const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _statusIcon(String status) {
    switch (status) {
      case 'read':
        return const Icon(Icons.done_all, size: 13, color: _accentCyan);
      case 'delivered':
        return const Icon(Icons.done_all, size: 13, color: Colors.white70);
      case 'sent':
        return const Icon(Icons.done, size: 13, color: Colors.white60);
      default:
        return const Icon(Icons.schedule, size: 12, color: _accentAmber);
    }
  }

  Future<void> _openReplyPicker(Map<String, dynamic> msg) async {
    final fullText = (msg['text'] ?? '').toString();
    final lines = fullText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    if (lines.length <= 1) {
      setState(() => _replyTarget = Map<String, dynamic>.from(msg));
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'اختر السطر الذي تريد الرد عليه',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                ListTile(
                  dense: true,
                  tileColor: _surfaceDark,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  leading:
                      const Icon(Icons.forum_outlined, color: _accentCyan),
                  title: const Text(
                    'الرد على الرسالة كاملة',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    setState(
                        () => _replyTarget = Map<String, dynamic>.from(msg));
                  },
                ),
                const SizedBox(height: 8),
                ...List.generate(lines.length, (i) {
                  final line = lines[i];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      dense: true,
                      tileColor: _surfaceDark,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: const BorderSide(color: Colors.white12),
                      ),
                      leading: Text(
                        '${i + 1}',
                        style: const TextStyle(
                          color: _accentAmber,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      title: Text(
                        line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        final copy = Map<String, dynamic>.from(msg);
                        copy['text'] = line;
                        copy['replyToLine'] = line;
                        setState(() => _replyTarget = copy);
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showMessageActions(
      Map<String, dynamic> msg, int index) async {
    final text = (msg['text'] ?? '').toString();
    final isPinned = msg['pinned'] == true;
    final currentReaction = (msg['reaction'] ?? '').toString();
    final msgId = (msg['id'] ?? '').toString();
    final fromMe = (msg['fromId'] ?? '').toString().toUpperCase() ==
        widget.accountId.toUpperCase();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                  decoration: BoxDecoration(
                    color: _surfaceDark,
                    borderRadius: BorderRadius.circular(32),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: _reactionEmojis.map((emoji) {
                      final isSelected = currentReaction == emoji;
                      return GestureDetector(
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          unawaited(
                              _setReaction(msg, msgId, isSelected ? '' : emoji));
                        },
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? _accentCyan.withOpacity(0.25)
                                : Colors.transparent,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            emoji,
                            style: const TextStyle(fontSize: 24),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const Divider(color: Colors.white12, height: 1),
                ListTile(
                  leading: const Icon(Icons.reply, color: _accentCyan),
                  title: const Text('رد على الرسالة / سطر',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(_openReplyPicker(msg));
                  },
                ),
                if (fromMe)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined, color: _accentGreen),
                    title: const Text('تعديل الرسالة',
                        style: TextStyle(color: Colors.white)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      unawaited(_editMessageDialog(msg));
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.forward, color: _accentCyan),
                  title: const Text('تحويل',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(_showForwardDialog(text));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.copy, color: Colors.white70),
                  title: const Text('نسخ النص',
                      style: TextStyle(color: Colors.white)),
                  onTap: () async {
                    Navigator.pop(sheetCtx);
                    await Clipboard.setData(ClipboardData(text: text));
                    widget.onNotice('تم نسخ نص الرسالة');
                  },
                ),
                ListTile(
                  leading: Icon(
                    isPinned ? Icons.push_pin_outlined : Icons.push_pin,
                    color: _accentAmber,
                  ),
                  title: Text(
                    isPinned ? 'إلغاء تثبيت الرسالة' : 'تثبيت الرسالة',
                    style: const TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    setState(() {
                      msg['pinned'] = !isPinned;
                      if (msgId.isNotEmpty) {
                        if (!isPinned) {
                          _locallyPinnedIds.add(msgId);
                        } else {
                          _locallyPinnedIds.remove(msgId);
                        }
                      }
                    });
                    unawaited(_saveChatPreferences());
                    widget.onMessagesUpdated(widget.threadKey, _messages);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.palette, color: _accentAmber),
                  title: const Text('لون الفقاعة',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _openBubbleColorPicker();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.checklist, color: _accentCyan),
                  title: const Text('تحديد رسائل',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    setState(() {
                      _selectionMode = true;
                      _selectedIndices.clear();
                      _selectedIndices.add(index);
                    });
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline, color: _accentRed),
                  title:
                      const Text('حذف', style: TextStyle(color: _accentRed)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(_confirmDeleteMessage(msg, index, fromMe));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _setReaction(
      Map<String, dynamic> msg, String msgId, String emoji) async {
    setState(() => msg['reaction'] = emoji);
    widget.onMessagesUpdated(widget.threadKey, _messages);

    if (_canUseCloud && msgId.isNotEmpty && !msgId.startsWith('local_')) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_chats')
            .doc(_threadId)
            .collection('messages')
            .doc(msgId)
            .update({'reaction': emoji}).timeout(const Duration(seconds: 4));
      } catch (e) {
        debugPrint('_setReaction cloud error: $e');
      }
    }

    widget.onNotice(
        emoji.isEmpty ? 'تم إزالة التفاعل' : 'تم إضافة التفاعل $emoji');
  }

  Future<void> _confirmDeleteMessage(
      Map<String, dynamic> msg, int index, bool isFromMe) async {
    final msgId = (msg['id'] ?? '').toString();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text('حذف الرسالة',
              style: TextStyle(color: Colors.white, fontSize: 15)),
          content: Text(
            isFromMe
                ? 'هل تريد حذف الرسالة؟'
                : 'هذه رسالة من الطرف الآخر. هل تريد حذفها لديك فقط؟',
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child:
                  const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child: const Text('حذف لدي فقط',
                  style: TextStyle(color: _accentAmber)),
            ),
            if (isFromMe && _canUseCloud)
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
                onPressed: () => Navigator.pop(ctx, 'everyone'),
                child: const Text('حذف للجميع',
                    style: TextStyle(color: Colors.white)),
              ),
          ],
        ),
      ),
    );

    if (result == 'local') {
      await _deleteMessageLocal(msg, index);
    } else if (result == 'everyone') {
      await _deleteMessageForEveryone(msg, index);
    }
  }

  Future<void> _deleteMessageLocal(Map<String, dynamic> msg, int index) async {
    final msgId = (msg['id'] ?? '').toString();
    setState(() {
      if (index >= 0 && index < _messages.length) {
        _messages.removeAt(index);
      } else {
        _messages.removeWhere((m) => m['id'] == msgId);
      }
      if (msgId.isNotEmpty) _locallyDeletedIds.add(msgId);
      _selectedIndices.removeWhere((i) => i >= _messages.length);
    });
    await _saveChatPreferences();
    widget.onMessagesUpdated(widget.threadKey, _messages);
    widget.onNotice('تم حذف الرسالة لديك فقط');
  }

  Future<void> _deleteMessageForEveryone(
      Map<String, dynamic> msg, int index) async {
    final msgId = (msg['id'] ?? '').toString();
    setState(() {
      if (index >= 0 && index < _messages.length) {
        _messages.removeAt(index);
      } else {
        _messages.removeWhere((m) => m['id'] == msgId);
      }
      if (msgId.isNotEmpty) _locallyDeletedIds.add(msgId);
      _selectedIndices.removeWhere((i) => i >= _messages.length);
    });

    if (_canUseCloud && msgId.isNotEmpty && !msgId.startsWith('local_')) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_chats')
            .doc(_threadId)
            .collection('messages')
            .doc(msgId)
            .delete()
            .timeout(const Duration(seconds: 4));
      } catch (e) {
        debugPrint('_deleteMessageForEveryone cloud error: $e');
      }
    }

    await _saveChatPreferences();
    widget.onMessagesUpdated(widget.threadKey, _messages);
    widget.onNotice('تم حذف الرسالة للجميع');
  }

  Future<void> _deleteSelectedMessages() async {
    if (_selectedIndices.isEmpty) return;
    final count = _selectedIndices.length;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: Text('حذف $count رسالة',
              style: const TextStyle(color: Colors.white, fontSize: 15)),
          content: const Text('اختر طريقة الحذف:',
              style: TextStyle(color: Colors.white70, fontSize: 12.5)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child:
                  const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child:
                  const Text('لدي فقط', style: TextStyle(color: _accentAmber)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
              onPressed: () => Navigator.pop(ctx, 'everyone'),
              child: const Text('للجميع (التي أرسلتها)',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );

    if (result == null || result == 'cancel') return;

    final indices = _selectedIndices.toList()..sort((a, b) => b.compareTo(a));
    final deletedMsgIds = <String>[];
    final toDeleteCloud = <String>[];

    for (final idx in indices) {
      if (idx < 0 || idx >= _messages.length) continue;
      final m = _messages[idx];
      final id = (m['id'] ?? '').toString();
      final fromMe = (m['fromId'] ?? '').toString().toUpperCase() ==
          widget.accountId.toUpperCase();

      if (result == 'everyone' &&
          fromMe &&
          _canUseCloud &&
          id.isNotEmpty &&
          !id.startsWith('local_') &&
          (m['via'] ?? '').toString() != 'mesh') {
        toDeleteCloud.add(id);
      }
      if (id.isNotEmpty) deletedMsgIds.add(id);
    }

    setState(() {
      final keep = <Map<String, dynamic>>[];
      for (int i = 0; i < _messages.length; i++) {
        if (!_selectedIndices.contains(i)) keep.add(_messages[i]);
      }
      _messages
        ..clear()
        ..addAll(keep);
      _locallyDeletedIds.addAll(deletedMsgIds);
      _selectedIndices.clear();
      _selectionMode = false;
    });

    await _saveChatPreferences();
    widget.onMessagesUpdated(widget.threadKey, _messages);

    for (final id in toDeleteCloud) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_chats')
            .doc(_threadId)
            .collection('messages')
            .doc(id)
            .delete()
            .timeout(const Duration(seconds: 4));
      } catch (e) {
        debugPrint('_deleteSelectedMessages cloud error: $e');
      }
    }

    widget.onNotice('تم حذف $count رسالة');
  }

  Future<void> _showForwardDialog(String text) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text('تحويل الرسالة',
              style: TextStyle(color: Colors.white, fontSize: 15)),
          content: Text(
            'الرسالة:\n"$text"\n\nيمكنك نسخ النص واستخدامه في محادثة أخرى.',
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (ctx.mounted) Navigator.pop(ctx);
                widget.onNotice('تم نسخ النص للتحويل');
              },
              child: const Text('نسخ', style: TextStyle(color: _accentCyan)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('إغلاق', style: TextStyle(color: Colors.white54)),
            ),
          ],
        ),
      ),
    );
  }

  void _openDestructPicker() {
    const options = <int, String>{
      0: 'إيقاف',
      10: '10 ثوانٍ',
      60: 'دقيقة واحدة',
      3600: 'ساعة واحدة',
    };
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(14),
                child: Text('رسائل ذاتية الاختفاء',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold)),
              ),
              ...options.entries.map(
                (e) => ListTile(
                  leading: Icon(
                    Icons.timer_outlined,
                    color: _destructSeconds == e.key
                        ? _accentCyan
                        : Colors.white54,
                  ),
                  title: Text(e.value,
                      style: const TextStyle(color: Colors.white)),
                  trailing: _destructSeconds == e.key
                      ? const Icon(Icons.check, color: _accentCyan)
                      : null,
                  onTap: () {
                    setState(() => _destructSeconds = e.key);
                    unawaited(_saveChatPreferences());
                    Navigator.pop(ctx);
                    _showInAppBanner(
                      title: 'مؤقت الاختفاء',
                      body: e.key == 0
                          ? 'تم إيقاف الاختفاء التلقائي'
                          : 'ستختفي الرسائل بعد ${e.value}',
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openBubbleColorPicker() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('لون فقاعة الرسائل المرسلة',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: _bubblePalette.map((color) {
                    final selected = _myBubbleColor.value == color.value;
                    return GestureDetector(
                      onTap: () {
                        setState(() => _myBubbleColor = color);
                        unawaited(_saveChatPreferences());
                        Navigator.pop(sheetCtx);
                        widget.onNotice('تم تغيير لون الفقاعة');
                      },
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected ? Colors.white : Colors.white24,
                            width: selected ? 3 : 1.5,
                          ),
                        ),
                        child: selected
                            ? const Icon(Icons.check, color: Colors.white)
                            : null,
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openWallpaperPicker() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('خلفية المحادثة',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: _wallpaperColors.map((colorVal) {
                    final selected = _wallpaperColor == colorVal;
                    return GestureDetector(
                      onTap: () {
                        setState(() => _wallpaperColor = colorVal);
                        unawaited(_saveChatPreferences());
                        Navigator.pop(sheetCtx);
                        widget.onNotice('تم تغيير خلفية المحادثة');
                      },
                      child: Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          color: Color(colorVal),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected ? _accentCyan : Colors.white24,
                            width: selected ? 3 : 1.5,
                          ),
                        ),
                        child: selected
                            ? const Icon(Icons.check, color: Colors.white)
                            : null,
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openFontSizePicker() {
    double tempScale = _fontScale;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('حجم الخط',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                  Text('معاينة النص: مرحباً بك في المحادثة',
                      style: TextStyle(
                          color: Colors.white, fontSize: 14 * tempScale)),
                  const SizedBox(height: 16),
                  Slider(
                    value: tempScale,
                    min: 0.8,
                    max: 1.4,
                    divisions: 6,
                    activeColor: _accentCyan,
                    label: '${(tempScale * 100).round()}%',
                    onChanged: (v) => setSheetState(() => tempScale = v),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${(tempScale * 100).round()}%',
                          style: const TextStyle(color: Colors.white70)),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: _accentBlue),
                        onPressed: () {
                          setState(() => _fontScale = tempScale);
                          unawaited(_saveChatPreferences());
                          Navigator.pop(sheetCtx);
                          widget.onNotice('تم تغيير حجم الخط');
                        },
                        child: const Text('حفظ',
                            style: TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _confirmClearLocal() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text('مسح المحادثة المحلية',
              style: TextStyle(color: Colors.white, fontSize: 15)),
          content: const Text(
            'سيتم مسح كل الرسائل من هذا الجهاز فقط. الرسائل السحابية ستبقى محفوظة للطرف الآخر.',
            style: TextStyle(color: Colors.white70, fontSize: 12.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
              onPressed: () {
                Navigator.pop(ctx);
                setState(() {
                  for (final m in _messages) {
                    final id = (m['id'] ?? '').toString();
                    if (id.isNotEmpty) _locallyDeletedIds.add(id);
                  }
                  _messages.clear();
                  _replyTarget = null;
                  _selectedIndices.clear();
                  _selectionMode = false;
                });
                unawaited(_saveChatPreferences());
                widget.onMessagesUpdated(widget.threadKey, _messages);
                widget.onNotice('تم مسح المحادثة المحلية');
              },
              child: const Text('مسح', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  void _openChatSettings() {
    final titleText =
        widget.peerName.isNotEmpty ? widget.peerName : widget.peerId;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        _peerAvatar(titleText, radius: 22),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                titleText,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold),
                              ),
                              if (widget.peerId.isNotEmpty)
                                Text(widget.peerId,
                                    style: const TextStyle(
                                        color: _accentCyan, fontSize: 12)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(color: Colors.white12, height: 1),
                  ListTile(
                    leading: const Icon(Icons.timer_outlined, color: _accentCyan),
                    title: const Text('رسائل ذاتية الاختفاء',
                        style: TextStyle(color: Colors.white)),
                    subtitle: Text(
                      _destructSeconds == 0
                          ? 'متوقف'
                          : '$_destructSeconds ثانية',
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _openDestructPicker();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.palette, color: _accentAmber),
                    title: const Text('لون الفقاعة',
                        style: TextStyle(color: Colors.white)),
                    trailing: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: _myBubbleColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _openBubbleColorPicker();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.wallpaper, color: _accentCyan),
                    title: const Text('خلفية المحادثة',
                        style: TextStyle(color: Colors.white)),
                    trailing: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: Color(_wallpaperColor),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _openWallpaperPicker();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.text_fields, color: _accentCyan),
                    title: const Text('حجم الخط',
                        style: TextStyle(color: Colors.white)),
                    subtitle: Text('${(_fontScale * 100).round()}%',
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 11)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _openFontSizePicker();
                    },
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_off,
                        color: _accentAmber),
                    title: const Text('كتم الإشعارات',
                        style: TextStyle(color: Colors.white)),
                    value: _muted,
                    activeColor: _accentAmber,
                    onChanged: (v) {
                      setSheetState(() => _muted = v);
                      setState(() {});
                      unawaited(_saveChatPreferences());
                      widget.onNotice(v ? 'تم كتم المحادثة' : 'تم إلغاء الكتم');
                    },
                  ),
                  SwitchListTile(
                    secondary:
                        const Icon(Icons.push_pin, color: _accentAmber),
                    title: const Text('تثبيت المحادثة',
                        style: TextStyle(color: Colors.white)),
                    value: _pinnedChat,
                    activeColor: _accentAmber,
                    onChanged: (v) {
                      setSheetState(() => _pinnedChat = v);
                      setState(() {});
                      unawaited(_saveChatPreferences());
                      widget.onNotice(
                          v ? 'تم تثبيت المحادثة' : 'تم إلغاء التثبيت');
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.search, color: _accentCyan),
                    title: const Text('البحث في المحادثة',
                        style: TextStyle(color: Colors.white)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      setState(() => _searching = true);
                    },
                  ),
                  ListTile(
                    leading:
                        const Icon(Icons.cleaning_services, color: _accentRed),
                    title: const Text('مسح المحادثة المحلية',
                        style: TextStyle(color: _accentRed)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _confirmClearLocal();
                    },
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _quickActionChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
    Color activeColor = _accentCyan,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? activeColor.withOpacity(0.18) : _cardDark,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? activeColor.withOpacity(0.6) : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: active ? activeColor : Colors.white70),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: active ? activeColor : Colors.white70,
                fontSize: 11.5,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageBubble(Map<String, dynamic> m, int originalIndex) {
    final fromMe = (m['fromId'] ?? '').toString().toUpperCase() ==
        widget.accountId.toUpperCase();
    final replyQuote = (m['replyToText'] ?? '').toString().trim();
    final isPinned = m['pinned'] == true;
    final reaction = (m['reaction'] ?? '').toString();
    final isEdited = m['edited'] == true;
    final isSelected = _selectedIndices.contains(originalIndex);
    final status = (m['status'] ?? 'sent').toString();
    final msgId = (m['id'] ?? '').toString();
    final isHighlighted = msgId.isNotEmpty && msgId == _highlightedMsgId;
    final expiresAtMs = m['expiresAtMs'];
    final remainingSec = (expiresAtMs is int && expiresAtMs > 0)
        ? ((expiresAtMs - DateTime.now().millisecondsSinceEpoch) / 1000)
            .ceil()
            .clamp(0, 999999)
        : 0;
    final viaMesh = (m['via'] ?? '').toString() == 'mesh';

    return Dismissible(
      key: ValueKey(msgId.isNotEmpty ? msgId : 'idx_$originalIndex'),
      direction: _selectionMode
          ? DismissDirection.none
          : DismissDirection.startToEnd,
      confirmDismiss: (_) async {
        unawaited(_openReplyPicker(m));
        return false;
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        child: const Icon(Icons.reply, color: _accentCyan),
      ),
      child: Align(
        alignment: fromMe ? Alignment.centerLeft : Alignment.centerRight,
        child: GestureDetector(
          onDoubleTap: _selectionMode
              ? null
              : () {
                  unawaited(
                    _setReaction(m, msgId, reaction == '❤️' ? '' : '❤️'),
                  );
                },
          onLongPress: () {
            if (_selectionMode) {
              setState(() {
                if (_selectedIndices.contains(originalIndex)) {
                  _selectedIndices.remove(originalIndex);
                } else {
                  _selectedIndices.add(originalIndex);
                }
              });
            } else {
              unawaited(_showMessageActions(m, originalIndex));
            }
          },
          onTap: _selectionMode
              ? () {
                  setState(() {
                    if (_selectedIndices.contains(originalIndex)) {
                      _selectedIndices.remove(originalIndex);
                      if (_selectedIndices.isEmpty) _selectionMode = false;
                    } else {
                      _selectedIndices.add(originalIndex);
                    }
                  });
                }
              : null,
          child: Column(
            crossAxisAlignment:
                fromMe ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.78,
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                decoration: BoxDecoration(
                  gradient: isSelected
                      ? LinearGradient(
                          colors: [
                            _accentCyan.withOpacity(0.45),
                            _myBubbleColor.withOpacity(0.45),
                          ],
                        )
                      : (fromMe
                          ? LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                _myBubbleColor.withOpacity(0.92),
                                _myBubbleColor.withOpacity(0.55),
                              ],
                            )
                          : LinearGradient(
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                              colors: [
                                Colors.white.withOpacity(0.11),
                                _cardDark.withOpacity(0.88),
                              ],
                            )),
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(fromMe ? 4 : 18),
                    bottomRight: Radius.circular(fromMe ? 18 : 4),
                  ),
                  border: Border.all(
                    color: isHighlighted
                        ? _accentGreen
                        : (isSelected
                            ? _accentCyan
                            : (isPinned
                                ? _accentAmber.withOpacity(0.8)
                                : (fromMe
                                    ? Colors.white.withOpacity(0.28)
                                    : Colors.white.withOpacity(0.12)))),
                    width: (isHighlighted || isSelected) ? 2 : 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: fromMe
                          ? _myBubbleColor.withOpacity(0.26)
                          : Colors.black.withOpacity(0.28),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (replyQuote.isNotEmpty)
                      GestureDetector(
                        onTap: () => _jumpToMessage(replyQuote),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black26,
                            borderRadius: BorderRadius.circular(8),
                            border: const Border(
                              right: BorderSide(color: _accentCyan, width: 2.5),
                            ),
                          ),
                          child: Text(
                            replyQuote,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 11),
                          ),
                        ),
                      ),
                    Text(
                      (m['text'] ?? '').toString(),
                      style: TextStyle(
                          color: Colors.white, fontSize: 13.5 * _fontScale),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isPinned) ...[
                          const Icon(Icons.push_pin,
                              size: 11, color: _accentAmber),
                          const SizedBox(width: 4),
                        ],
                        if (viaMesh) ...[
                          const Icon(Icons.wifi_tethering,
                              size: 11, color: _accentGreen),
                          const SizedBox(width: 3),
                        ],
                        if (remainingSec > 0) ...[
                          const Icon(Icons.timer, size: 11, color: _accentCyan),
                          const SizedBox(width: 2),
                          Text('${remainingSec}s • ',
                              style: const TextStyle(
                                  color: _accentCyan, fontSize: 9.5)),
                        ],
                        if (isEdited) ...[
                          const Text('معدّلة • ',
                              style: TextStyle(
                                  color: Colors.white38, fontSize: 10)),
                        ],
                        Text(
                          (m['time'] ?? '').toString(),
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 10.5),
                        ),
                        if (fromMe) ...[
                          const SizedBox(width: 4),
                          _statusIcon(status),
                        ],
                        GestureDetector(
                          onTap: () =>
                              unawaited(_showMessageActions(m, originalIndex)),
                          child: const Padding(
                            padding: EdgeInsets.only(right: 6),
                            child: Icon(
                              Icons.add_reaction_outlined,
                              size: 13,
                              color: Colors.white60,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (reaction.isNotEmpty)
                Transform.translate(
                  offset: const Offset(0, -6),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: _surfaceDark,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white24),
                    ),
                    child:
                        Text(reaction, style: const TextStyle(fontSize: 14)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildGlassAppBar(String titleText) {
    return PreferredSize(
      preferredSize: const Size.fromHeight(68),
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            decoration: BoxDecoration(
              color: _surfaceDark.withOpacity(0.75),
              border: const Border(
                bottom: BorderSide(color: Colors.white12, width: 0.8),
              ),
            ),
            child: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.arrow_forward, color: Colors.white),
                onPressed: () => Navigator.pop(context),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        colors: [
                          _accentCyan,
                          _myBubbleColor,
                          const Color(0xFFFF2E93),
                        ],
                      ),
                    ),
                    child: _peerAvatar(titleText, radius: 19),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                titleText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            if (_muted) ...[
                              const SizedBox(width: 6),
                              const Icon(Icons.notifications_off,
                                  size: 14, color: _accentAmber),
                            ],
                            if (_pinnedChat) ...[
                              const SizedBox(width: 4),
                              const Icon(Icons.push_pin,
                                  size: 14, color: _accentAmber),
                            ],
                          ],
                        ),
                        Text(
                          _peerTyping
                              ? 'يكتب الآن...'
                              : (widget.peerId.isNotEmpty ? widget.peerId : ''),
                          style: TextStyle(
                            color: _peerTyping
                                ? _accentGreen
                                : _accentCyan.withOpacity(0.9),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  icon: Icon(
                    _searching ? Icons.search_off : Icons.search,
                    color: _accentCyan,
                  ),
                  onPressed: () {
                    setState(() {
                      _searching = !_searching;
                      if (!_searching) {
                        _searchQuery = '';
                        _searchCtrl.clear();
                      }
                    });
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.more_vert, color: Colors.white70),
                  onPressed: _openChatSettings,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final blockedNow = widget.isBlockedCheck();
    final titleText =
        widget.peerName.isNotEmpty ? widget.peerName : widget.peerId;
    final q = _searchQuery.trim().toLowerCase();

    final visibleEntries = <MapEntry<int, Map<String, dynamic>>>[];
    for (int i = 0; i < _messages.length; i++) {
      final m = _messages[i];
      final txt = (m['text'] ?? '').toString().toLowerCase();
      if (q.isEmpty || txt.contains(q)) {
        visibleEntries.add(MapEntry(i, m));
      }
    }

    final pinnedList = _messages.where((m) => m['pinned'] == true).toList();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: Color(_wallpaperColor),
        resizeToAvoidBottomInset: true,
        appBar: _selectionMode
            ? AppBar(
                backgroundColor: _surfaceDark,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () {
                    setState(() {
                      _selectionMode = false;
                      _selectedIndices.clear();
                    });
                  },
                ),
                title: Text('${_selectedIndices.length} محددة',
                    style: const TextStyle(color: Colors.white, fontSize: 15)),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.delete, color: _accentRed),
                    tooltip: 'حذف المحدد',
                    onPressed: _selectedIndices.isEmpty
                        ? null
                        : () => unawaited(_deleteSelectedMessages()),
                  ),
                ],
              )
            : _buildGlassAppBar(titleText),
        body: Stack(
          children: [
            SafeArea(
              top: false,
              child: Column(
                children: [
                  Container(
                    color: _surfaceDark.withOpacity(0.92),
                    padding: const EdgeInsets.fromLTRB(10, 5, 10, 8),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _quickActionChip(
                            icon: _muted
                                ? Icons.notifications_off
                                : Icons.notifications_none,
                            label: _muted ? 'مكتوم' : 'كتم',
                            active: _muted,
                            activeColor: _accentAmber,
                            onTap: () {
                              setState(() => _muted = !_muted);
                              unawaited(_saveChatPreferences());
                              widget.onNotice(
                                  _muted ? 'تم كتم المحادثة' : 'تم إلغاء الكتم');
                            },
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.push_pin,
                            label: _pinnedChat ? 'مثبّت' : 'تثبيت',
                            active: _pinnedChat,
                            activeColor: _accentAmber,
                            onTap: () {
                              setState(() => _pinnedChat = !_pinnedChat);
                              unawaited(_saveChatPreferences());
                              widget.onNotice(_pinnedChat
                                  ? 'تم تثبيت المحادثة'
                                  : 'تم إلغاء التثبيت');
                            },
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.timer_outlined,
                            label: _destructSeconds == 0
                                ? 'مؤقت'
                                : '${_destructSeconds}s',
                            active: _destructSeconds > 0,
                            activeColor: _accentCyan,
                            onTap: _openDestructPicker,
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.palette,
                            label: 'الفقاعة',
                            onTap: _openBubbleColorPicker,
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.wallpaper,
                            label: 'الخلفية',
                            onTap: _openWallpaperPicker,
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.text_fields,
                            label: '${(_fontScale * 100).round()}%',
                            onTap: _openFontSizePicker,
                          ),
                          const SizedBox(width: 6),
                          _quickActionChip(
                            icon: Icons.search,
                            label: 'بحث',
                            active: _searching,
                            onTap: () {
                              setState(() {
                                _searching = !_searching;
                                if (!_searching) {
                                  _searchQuery = '';
                                  _searchCtrl.clear();
                                }
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_searching)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (v) => setState(() => _searchQuery = v),
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'ابحث داخل هذه المحادثة...',
                          hintStyle: const TextStyle(color: Colors.white38),
                          prefixIcon:
                              const Icon(Icons.search, color: Colors.white54),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear,
                                      color: Colors.white54, size: 18),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                )
                              : null,
                          filled: true,
                          fillColor: _cardDark,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                  if (pinnedList.isNotEmpty)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: _accentAmber.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                        border:
                            Border.all(color: _accentAmber.withOpacity(0.35)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.push_pin,
                              size: 14, color: _accentAmber),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'مثبّت: ${(pinnedList.last['text'] ?? '').toString()}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: _accentAmber,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                          Text('${pinnedList.length}',
                              style: const TextStyle(
                                  color: _accentAmber,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  if (blockedNow)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      color: _accentRed.withOpacity(0.18),
                      child: const Text(
                        'المراسلة متوقفة بسبب الحظر المتبادل',
                        style: TextStyle(
                            color: _accentRed,
                            fontSize: 12,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  Expanded(
                    child: visibleEntries.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.chat_bubble_outline,
                                    size: 48, color: Colors.white24),
                                const SizedBox(height: 12),
                                Text(
                                  q.isNotEmpty
                                      ? 'لا توجد رسائل مطابقة للبحث'
                                      : 'لا توجد رسائل سابقة مع هذا الحساب',
                                  style: const TextStyle(
                                      color: Colors.white38, fontSize: 13),
                                ),
                              ],
                            ),
                          )
                        : ListView.separated(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
                            itemCount: visibleEntries.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, idx) {
                              final pair = visibleEntries[idx];
                              return _buildMessageBubble(pair.value, pair.key);
                            },
                          ),
                  ),
                  if (_replyTarget != null)
                    Container(
                      color: _cardDark,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: Row(
                        children: [
                          const Icon(Icons.reply,
                              size: 16, color: _accentCyan),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'رد على: ${(_replyTarget?['text'] ?? '').toString()}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 12),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                size: 16, color: Colors.white54),
                            onPressed: () =>
                                setState(() => _replyTarget = null),
                          ),
                        ],
                      ),
                    ),
                  Container(
                    margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: _surfaceDark.withOpacity(0.92),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: Colors.white12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.35),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _inputCtrl,
                            enabled:
                                !blockedNow && !_sending && !_selectionMode,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => unawaited(_sendNow()),
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 13.5 * _fontScale),
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              hintText: blockedNow
                                  ? 'المراسلة متوقفة'
                                  : 'اكتب رسالتك...',
                              hintStyle:
                                  const TextStyle(color: Colors.white38),
                              border: InputBorder.none,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                _myBubbleColor,
                                _accentCyan.withOpacity(0.85),
                              ],
                            ),
                            borderRadius: BorderRadius.circular(18),
                            boxShadow: [
                              BoxShadow(
                                color: _myBubbleColor.withOpacity(0.45),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              shadowColor: Colors.transparent,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 10),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(18),
                              ),
                            ),
                            onPressed:
                                (blockedNow || _sending || _selectionMode)
                                    ? null
                                    : () => unawaited(_sendNow()),
                            child: _sending
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text(
                                    'إرسال',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12.5,
                                    ),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_inAppBannerBody != null)
              Positioned(
                top: 10,
                left: 12,
                right: 12,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () {
                      _bannerTimer?.cancel();
                      setState(() {
                        _inAppBannerTitle = null;
                        _inAppBannerBody = null;
                        _inAppBannerError = false;
                      });
                      _scrollToBottom();
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 11),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: _inAppBannerError
                                  ? [
                                      _accentRed.withOpacity(0.92),
                                      const Color(0xFF4A0E1C).withOpacity(0.92),
                                    ]
                                  : [
                                      _surfaceDark.withOpacity(0.92),
                                      _myBubbleColor.withOpacity(0.55),
                                    ],
                            ),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: _inAppBannerError
                                  ? _accentRed.withOpacity(0.7)
                                  : _accentCyan.withOpacity(0.55),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.4),
                                blurRadius: 14,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(7),
                                decoration: BoxDecoration(
                                  color: Colors.white.withOpacity(0.14),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  _inAppBannerError
                                      ? Icons.error_outline
                                      : Icons.notifications_active,
                                  size: 18,
                                  color: _inAppBannerError
                                      ? Colors.white
                                      : _accentCyan,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _inAppBannerTitle ?? 'إشعار',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _inAppBannerBody ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(Icons.close,
                                  size: 16, color: Colors.white60),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
