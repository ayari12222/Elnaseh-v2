import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PeerChatScreen extends StatefulWidget {
  final String accountId;
  final String accountName;
  final String peerName;
  final String peerId;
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
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const Color _accentAmber = Color(0xFFFFB300);
  static const Color _accentGreen = Color(0xFF2ECC71);

  // ===== لوحة ألوان الفقاعات =====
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

  // ===== خلفيات المحادثة =====
  static const List<int> _wallpaperColors = [
    0xFF121212,
    0xFF0D1B2A,
    0xFF1B1B2F,
    0xFF1E1E1E,
    0xFF0F2027,
    0xFF2C003E,
  ];

  // ===== الإيموجي للتفاعلات =====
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

  // ===== الحالات =====
  final TextEditingController _inputCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final List<Map<String, dynamic>> _messages = [];

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _chatSub;

  Map<String, dynamic>? _replyTarget;
  Color _myBubbleColor = _bubblePalette[0];
  int _wallpaperColor = _wallpaperColors[0];
  bool _searching = false;
  String _searchQuery = '';
  bool _sending = false;
  bool _muted = false;
  bool _pinnedChat = false;
  double _fontScale = 1.0;
  final Set<String> _locallyPinnedIds = {};
  final Set<String> _locallyDeletedIds = {};
  bool _selectionMode = false;
  final Set<int> _selectedIndices = {};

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (final m in widget.initialLocalMessages) {
      final copy = Map<String, dynamic>.from(m);
      final id = (copy['id'] ?? '').toString();
      if (id.isNotEmpty) {
        if (copy['pinned'] == true) _locallyPinnedIds.add(id);
        if (copy['deletedForMe'] == true) _locallyDeletedIds.add(id);
      }
      _messages.add(copy);
    }
    unawaited(_loadChatPreferences());
    _startChatStream();
    _scrollToBottom();
  }

  Future<void> _loadChatPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final colorValue = prefs.getInt('${_prefsPrefix}bubbleColor');
      final wallpaperValue = prefs.getInt('${_prefsPrefix}wallpaper');
      final muted = prefs.getBool('${_prefsPrefix}muted') ?? false;
      final pinned = prefs.getBool('${_prefsPrefix}pinned') ?? false;
      final fontScale = prefs.getDouble('${_prefsPrefix}fontScale') ?? 1.0;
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
      unawaited(_chatSub?.cancel());
      _chatSub = null;
    } else if (state == AppLifecycleState.resumed) {
      if (_chatSub == null && _canUseCloud) {
        _startChatStream();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_chatSub?.cancel());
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
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _startChatStream() {
    if (!_canUseCloud) return;
    _chatSub?.cancel();
    _chatSub = FirebaseFirestore.instance
        .collection('elnaseh_chats')
        .doc(_threadId)
        .collection('messages')
        .orderBy('createdAt', descending: false)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;

      final synced = <Map<String, dynamic>>[];
      for (final d in snap.docs) {
        if (_locallyDeletedIds.contains(d.id)) continue;
        final m = d.data();
        synced.add({
          'id': d.id,
          'text': (m['text'] ?? '').toString(),
          'fromId': (m['fromId'] ?? '').toString(),
          'fromName': (m['fromName'] ?? '').toString(),
          'time': (m['timeLabel'] ?? '').toString(),
          'replyToText': (m['replyToText'] ?? '').toString(),
          'pinned': _locallyPinnedIds.contains(d.id) || (m['pinned'] == true),
          'reaction': (m['reaction'] ?? '').toString(),
          'edited': m['edited'] == true,
          'deletedForMe': false,
        });
      }

      final localOnly = <Map<String, dynamic>>[];
      for (final m in _messages) {
        final id = (m['id'] ?? '').toString();
        final isLocal = id.isEmpty || id.startsWith('local_');
        if (isLocal && !_locallyDeletedIds.contains(id)) {
          localOnly.add(m);
        }
      }

      setState(() {
        _messages
          ..clear()
          ..addAll(synced)
          ..addAll(localOnly);
        _selectedIndices.removeWhere((i) => i >= _messages.length);
      });
      widget.onMessagesUpdated(widget.threadKey, _messages);
      _scrollToBottom();
    }, onError: (Object e) {
      debugPrint('PeerChatScreen stream error: $e');
    });
  }

  void _appendLocalEntry(Map<String, dynamic> entry) {
    if (!mounted) return;
    setState(() {
      _messages.add(entry);
      _replyTarget = null;
    });
    widget.onMessagesUpdated(widget.threadKey, _messages);
  }

  Future<void> _sendNow() async {
    if (_sending) return;
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;

    if (widget.isBlockedCheck()) {
      widget.onNotice('المراسلة متوقفة بسبب الحظر المتبادل', isError: true);
      if (mounted) setState(() {});
      return;
    }

    setState(() => _sending = true);
    final timeLabel = TimeOfDay.now().format(context);
    final replyText = (_replyTarget?['text'] ?? '').toString().trim();
    final localId = 'local_${DateTime.now().microsecondsSinceEpoch}';

    final entry = <String, dynamic>{
      'id': localId,
      'text': text,
      'fromId': widget.accountId,
      'fromName': widget.accountName,
      'time': timeLabel,
      'replyToText': replyText,
      'pinned': false,
      'reaction': '',
      'edited': false,
      'deletedForMe': false,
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
            'text': text,
            'fromId': widget.accountId,
            'fromName': widget.accountName,
            'timeLabel': timeLabel,
            'replyToText': replyText,
            'pinned': false,
            'reaction': '',
            'edited': false,
            'createdAt': FieldValue.serverTimestamp(),
          }).timeout(const Duration(seconds: 5));
          sentCloud = true;
        } catch (e) {
          debugPrint('PeerChatScreen cloud send error: $e');
        }
      }

      if (!sentCloud && widget.onSendMeshMessage != null) {
        try {
          sentMesh = await widget.onSendMeshMessage!(
            peerId: widget.peerId,
            peerName: widget.peerName,
            text: text,
          );
        } catch (meshErr) {
          debugPrint('PeerChatScreen mesh send error: $meshErr');
        }
      }

      if (!sentCloud) {
        _appendLocalEntry(entry);
      } else {
        if (mounted && _replyTarget != null) {
          setState(() => _replyTarget = null);
        }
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

  // ===== قائمة الإجراءات =====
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
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 8),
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
                          _setReaction(msg, msgId, isSelected ? '' : emoji);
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
                  title: const Text('رد على الرسالة',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    setState(
                        () => _replyTarget = Map<String, dynamic>.from(msg));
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
                  leading: const Icon(Icons.translate, color: _accentCyan),
                  title: const Text('ترجمة (تجريبي)',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _showTranslationDialog(text);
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
                  title: const Text('حذف',
                      style: TextStyle(color: _accentRed)),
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
            .update({'reaction': emoji})
            .timeout(const Duration(seconds: 4));
      } catch (e) {
        debugPrint('_setReaction cloud error: $e');
      }
    }

    widget.onNotice(
        emoji.isEmpty ? 'تم إزالة التفاعل' : 'تم إضافة التفاعل $emoji');
  }

  // ===== حذف رسالة مع تأكيد =====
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
              child: const Text('إلغاء',
                  style: TextStyle(color: Colors.white54)),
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

  // ===== حذف رسائل محددة (تحديد متعدد) =====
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
              child: const Text('إلغاء',
                  style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child: const Text('لدي فقط',
                  style: TextStyle(color: _accentAmber)),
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

      if (result == 'everyone' && fromMe && _canUseCloud &&
          id.isNotEmpty && !id.startsWith('local_')) {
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

  Future<void> _showTranslationDialog(String text) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text('ترجمة (تجريبي)',
              style: TextStyle(color: Colors.white, fontSize: 15)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('النص الأصلي:',
                  style: TextStyle(color: Colors.white54, fontSize: 11)),
              const SizedBox(height: 4),
              Text(text,
                  style: const TextStyle(color: Colors.white, fontSize: 13)),
              const SizedBox(height: 12),
              const Divider(color: Colors.white12),
              const SizedBox(height: 8),
              const Text(
                'ملاحظة: الترجمة الفعلية تتطلب دمج API ترجمة خارجي (مثل Google Translate).',
                style: TextStyle(color: _accentAmber, fontSize: 11),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق',
                  style: TextStyle(color: _accentCyan)),
            ),
          ],
        ),
      ),
    );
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
            'الرسالة:\n"$text"\n\nالتحويل الفعلي يتطلب اختيار محادثة أخرى. يمكنك نسخ النص واستخدامه في محادثة أخرى.',
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (ctx.mounted) Navigator.pop(ctx);
                widget.onNotice('تم نسخ النص للتحويل');
              },
              child: const Text('نسخ',
                  style: TextStyle(color: _accentCyan)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق',
                  style: TextStyle(color: Colors.white54)),
            ),
          ],
        ),
      ),
    );
  }

  // ===== منتقي الألوان =====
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

  // ===== إعدادات المحادثة =====
  void _openChatSettings() {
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
                        widget.avatarBuilder != null
                            ? widget.avatarBuilder!(widget.peerName.isNotEmpty
                                ? widget.peerName
                                : widget.peerId)
                            : _defaultAvatar(widget.peerName.isNotEmpty
                                ? widget.peerName
                                : widget.peerId),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.peerName.isNotEmpty
                                    ? widget.peerName
                                    : widget.peerId,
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
              child: const Text('إلغاء',
                  style: TextStyle(color: Colors.white54)),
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
              child: const Text('مسح',
                  style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _defaultAvatar(String label) {
    final initial =
        label.trim().isNotEmpty ? label.trim().characters.first : '?';
    return CircleAvatar(
      radius: 20,
      backgroundColor: _myBubbleColor.withOpacity(0.28),
      child: Text(initial,
          style: const TextStyle(
              color: Colors.white, fontWeight: FontWeight.bold)),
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

    return Align(
      alignment: fromMe ? Alignment.centerLeft : Alignment.centerRight,
      child: GestureDetector(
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
              padding: const EdgeInsets.symmetric(
                  horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: isSelected
                    ? _accentCyan.withOpacity(0.28)
                    : (fromMe
                        ? _myBubbleColor.withOpacity(0.32)
                        : _cardDark),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isSelected
                      ? _accentCyan
                      : (isPinned
                          ? _accentAmber.withOpacity(0.6)
                          : (fromMe
                              ? _myBubbleColor.withOpacity(0.55)
                              : Colors.white12)),
                  width: isSelected ? 2 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (replyQuote.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.circular(8),
                        border: const Border(
                          right:
                              BorderSide(color: _accentCyan, width: 2.5),
                        ),
                      ),
                      child: Text(replyQuote,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11)),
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
                      if (isEdited) ...[
                        const Text('معدّلة • ',
                            style: TextStyle(
                                color: Colors.white38, fontSize: 10)),
                      ],
                      Text(
                        (m['time'] ?? '').toString(),
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 10.5),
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
                  child: Text(reaction,
                      style: const TextStyle(fontSize: 14)),
                ),
              ),
          ],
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
                    style: const TextStyle(
                        color: Colors.white, fontSize: 15)),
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
            : AppBar(
                backgroundColor: _surfaceDark,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.arrow_forward,
                      color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
                title: Row(
                  children: [
                    widget.avatarBuilder != null
                        ? widget.avatarBuilder!(titleText)
                        : _defaultAvatar(titleText),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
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
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold),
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
                          if (widget.peerId.isNotEmpty)
                            Text(widget.peerId,
                                style: const TextStyle(
                                    color: _accentCyan, fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    icon: Icon(
                        _searching ? Icons.search_off : Icons.search,
                        color: _accentCyan),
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
        body: SafeArea(
          top: false,
          child: Column(
            children: [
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
                      prefixIcon: const Icon(Icons.search,
                          color: Colors.white54),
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
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                      const Icon(Icons.reply, size: 16, color: _accentCyan),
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
                color: _surfaceDark,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _inputCtrl,
                        enabled: !blockedNow && !_sending && !_selectionMode,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => unawaited(_sendNow()),
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 13.5 * _fontScale),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: blockedNow
                              ? 'المراسلة متوقفة'
                              : 'اكتب رسالتك...',
                          hintStyle:
                              const TextStyle(color: Colors.white38),
                          filled: true,
                          fillColor: _cardDark,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _myBubbleColor,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: (blockedNow || _sending || _selectionMode)
                          ? null
                          : () => unawaited(_sendNow()),
                      child: _sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : const Text('إرسال',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12.5)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
