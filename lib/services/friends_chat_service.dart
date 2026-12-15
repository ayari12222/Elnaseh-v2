import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class ChatMessageEntry {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final String timestampIso;
  final bool isOutgoing;
  final bool isHiddenRequest;
  final String? replyToSender;
  final String? replyToText;

  const ChatMessageEntry({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.timestampIso,
    required this.isOutgoing,
    this.isHiddenRequest = false,
    this.replyToSender,
    this.replyToText,
  });

  Map toJson() {
    return {
      'id': id,
      'senderId': senderId,
      'senderName': senderName,
      'receiverId': receiverId,
      'text': text,
      'timestampIso': timestampIso,
      'isOutgoing': isOutgoing,
      'isHiddenRequest': isHiddenRequest,
      'replyToSender': replyToSender,
      'replyToText': replyToText,
    };
  }

  static ChatMessageEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final text = (raw['text'] ?? '').toString();
    if (id.isEmpty && text.isEmpty) return null;
    return ChatMessageEntry(
      id: id.isNotEmpty ? id : 'msg_${DateTime.now().microsecondsSinceEpoch}',
      senderId: (raw['senderId'] ?? '').toString().trim().toUpperCase(),
      senderName: (raw['senderName'] ?? '').toString().trim(),
      receiverId: (raw['receiverId'] ?? '').toString().trim().toUpperCase(),
      text: text,
      timestampIso: (raw['timestampIso'] ?? DateTime.now().toIso8601String())
          .toString(),
      isOutgoing: (raw['isOutgoing'] as bool?) ?? false,
      isHiddenRequest: (raw['isHiddenRequest'] as bool?) ?? false,
      replyToSender: raw['replyToSender']?.toString(),
      replyToText: raw['replyToText']?.toString(),
    );
  }
}

class FriendsChatService {
  FriendsChatService._();
  static final FriendsChatService instance = FriendsChatService._();

  final StreamController _changesController = StreamController.broadcast();
  Stream get onChanges => _changesController.stream;

  final List<ChatMessageEntry> _messages = [];
  final List<ChatMessageEntry> _hiddenInbox = [];
  final Set<String> _blockedIds = {};
  bool _loaded = false;

  List<ChatMessageEntry> get hiddenInbox => List.unmodifiable(_hiddenInbox);
  List<String> get blockedIds => List.unmodifiable(_blockedIds);

  Future<File> _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_friends_chat_store.json');
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _storageFile();
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;

      _messages.clear();
      final rawMsgs = decoded['messages'];
      if (rawMsgs is List) {
        for (final item in rawMsgs) {
          final parsed = ChatMessageEntry.fromJson(item);
          if (parsed != null) _messages.add(parsed);
        }
      }

      _hiddenInbox.clear();
      final rawHidden = decoded['hiddenInbox'];
      if (rawHidden is List) {
        for (final item in rawHidden) {
          final parsed = ChatMessageEntry.fromJson(item);
          if (parsed != null) _hiddenInbox.add(parsed);
        }
      }

      _blockedIds.clear();
      final rawBlocked = decoded['blockedIds'];
      if (rawBlocked is List) {
        for (final b in rawBlocked) {
          final bid = (b ?? '').toString().trim().toUpperCase();
          if (bid.isNotEmpty) _blockedIds.add(bid);
        }
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final file = await _storageFile();
      final payload = {
        'messages': _messages.map((m) => m.toJson()).toList(),
        'hiddenInbox': _hiddenInbox.map((m) => m.toJson()).toList(),
        'blockedIds': _blockedIds.toList(),
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await file.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {}
    if (!_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  bool isBlocked(String userId) {
    return _blockedIds.contains(userId.trim().toUpperCase());
  }

  Future<void> blockUser(String userId) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    _blockedIds.add(cleanId);
    _hiddenInbox.removeWhere(
      (m) => m.senderId.toUpperCase() == cleanId,
    );
    await _persist();
  }

  Future<void> unblockUser(String userId) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    _blockedIds.remove(cleanId);
    await _persist();
  }

  List<ChatMessageEntry> messagesForPair({
    required String ownerUserId,
    required String friendUserId,
  }) {
    final a = ownerUserId.trim().toUpperCase();
    final b = friendUserId.trim().toUpperCase();
    if (a.isEmpty || b.isEmpty) return const [];
    return _messages.where((m) {
      final pairMatch = (m.senderId == a && m.receiverId == b) ||
          (m.senderId == b && m.receiverId == a);
      return pairMatch && !m.isHiddenRequest;
    }).toList();
  }

  Future<void> sendDirectMessage({
    required String ownerUserId,
    required String ownerName,
    required String friendUserId,
    required String text,
    String? replyToSender,
    String? replyToText,
  }) async {
    await ensureLoaded();
    final cleanText = text.trim();
    final targetId = friendUserId.trim().toUpperCase();
    final myId = ownerUserId.trim().toUpperCase();
    if (cleanText.isEmpty || targetId.isEmpty) return;
    if (_blockedIds.contains(targetId) || _blockedIds.contains(myId)) return;

    final entry = ChatMessageEntry(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      senderId: myId,
      senderName: ownerName.trim().isNotEmpty ? ownerName.trim() : 'صاحب الحساب',
      receiverId: targetId,
      text: cleanText,
      timestampIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: false,
      replyToSender: replyToSender,
      replyToText: replyToText,
    );
    _messages.add(entry);
    await _persist();
  }

  Future<void> sendToHiddenInbox({
    required String senderId,
    required String senderName,
    required String receiverId,
    required String text,
  }) async {
    await ensureLoaded();
    final cleanText = text.trim();
    final targetId = receiverId.trim().toUpperCase();
    final fromId = senderId.trim().toUpperCase();
    if (cleanText.isEmpty || targetId.isEmpty) return;
    if (_blockedIds.contains(fromId) || _blockedIds.contains(targetId)) return;

    final entry = ChatMessageEntry(
      id: 'hidden_${DateTime.now().microsecondsSinceEpoch}',
      senderId: fromId,
      senderName: senderName.trim().isNotEmpty ? senderName.trim() : fromId,
      receiverId: targetId,
      text: cleanText,
      timestampIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: true,
    );
    _hiddenInbox.insert(0, entry);
    await _persist();
  }

  Future<void> acceptHiddenRequest(ChatMessageEntry req) async {
    await ensureLoaded();
    _hiddenInbox.removeWhere((m) => m.id == req.id);
    _messages.add(
      ChatMessageEntry(
        id: req.id,
        senderId: req.senderId,
        senderName: req.senderName,
        receiverId: req.receiverId,
        text: req.text,
        timestampIso: req.timestampIso,
        isOutgoing: false,
        isHiddenRequest: false,
      ),
    );
    await _persist();
  }
}

class FriendChatScreenWidget extends StatefulWidget {
  final Map session;
  final dynamic friend;
  final String? ownerUserId;
  final String? ownerName;
  final String? friendUserId;
  final String? friendName;
  final String? openedPin;
  final dynamic allowMessages;
  final bool? messagesFromFriendsOnly;
  final List<dynamic>? blockedUsers;

  const FriendChatScreenWidget({
    super.key,
    this.session = const {},
    this.friend,
    this.ownerUserId,
    this.ownerName,
    this.friendUserId,
    this.friendName,
    this.openedPin,
    this.allowMessages,
    this.messagesFromFriendsOnly,
    this.blockedUsers,
  });

  @override
  State<FriendChatScreenWidget> createState() =>
      _FriendChatScreenWidgetState();
}

Widget FriendsChatScreen({
  Key? key,
  Map session = const {},
  dynamic friend,
  String? ownerUserId,
  String? ownerName,
  String? friendUserId,
  String? friendName,
  String? openedPin,
  dynamic allowMessages,
  bool? messagesFromFriendsOnly,
  List<dynamic>? blockedUsers,
}) {
  return FriendChatScreenWidget(
    key: key,
    session: session,
    friend: friend,
    ownerUserId: ownerUserId,
    ownerName: ownerName,
    friendUserId: friendUserId,
    friendName: friendName,
    openedPin: openedPin,
    allowMessages: allowMessages,
    messagesFromFriendsOnly: messagesFromFriendsOnly,
    blockedUsers: blockedUsers,
  );
}

class _FriendChatScreenWidgetState extends State<FriendChatScreenWidget> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);

  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  String _ownerUserId = 'NS-6844';
  String _ownerName = 'صاحب الحساب';
  String _friendUserId = '';
  String _friendName = 'صديق';
  String _openedPin = '';
  bool _messagesAllowed = true;

  List<ChatMessageEntry> _thread = [];
  ChatMessageEntry? _replyingTo;
  StreamSubscription? _sub;
  bool _loading = true;

  String get _effectiveOwnerUserId =>
      _ownerUserId.trim().isNotEmpty ? _ownerUserId.trim().toUpperCase() : 'NS-6844';

  String get _effectiveOwnerName =>
      _ownerName.trim().isNotEmpty ? _ownerName.trim() : 'صاحب الحساب';

  String get _effectiveFriendUserId => _friendUserId.trim().toUpperCase();

  String get _effectiveFriendName =>
      _friendName.trim().isNotEmpty ? _friendName.trim() : 'صديق';

  @override
  void initState() {
    super.initState();
    _hydrateSession();
    _sub = FriendsChatService.instance.onChanges.listen((_) {
      if (!mounted) return;
      _refreshThread();
    });
    _initStore();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _hydrateSession() {
    final s = widget.session;
    final oId = (widget.ownerUserId ??
            s['ownerUserId'] ??
            s['myUserId'] ??
            '')
        .toString()
        .trim();
    final oName = (widget.ownerName ??
            s['ownerName'] ??
            s['myDisplayName'] ??
            '')
        .toString()
        .trim();

    String fId = (widget.friendUserId ??
            s['friendUserId'] ??
            s['friendId'] ??
            s['id'] ??
            '')
        .toString()
        .trim();
    String fName = (widget.friendName ??
            s['friendName'] ??
            s['name'] ??
            '')
        .toString()
        .trim();

    if (widget.friend is Map) {
      final fm = widget.friend as Map;
      if (fId.isEmpty) {
        fId = (fm['id'] ?? fm['userId'] ?? fm['code'] ?? '').toString().trim();
      }
      if (fName.isEmpty) {
        fName = (fm['name'] ?? fm['displayName'] ?? '').toString().trim();
      }
    }

    final pin = (widget.openedPin ??
            s['openedPin'] ??
            s['accountPin'] ??
            '')
        .toString()
        .trim();

    if (oId.isNotEmpty) _ownerUserId = oId.toUpperCase();
    if (oName.isNotEmpty) _ownerName = oName;
    if (fId.isNotEmpty) _friendUserId = fId.toUpperCase();
    if (fName.isNotEmpty) _friendName = fName;
    if (pin.isNotEmpty) _openedPin = pin;

    if (widget.allowMessages is bool) {
      _messagesAllowed = widget.allowMessages as bool;
    } else {
      _messagesAllowed = true;
    }
  }

  Future<void> _initStore() async {
    await FriendsChatService.instance.ensureLoaded();
    _refreshThread();
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  void _refreshThread() {
    if (!mounted) return;
    final items = FriendsChatService.instance.messagesForPair(
      ownerUserId: _effectiveOwnerUserId,
      friendUserId: _effectiveFriendUserId,
    );
    setState(() => _thread = items);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  String _formatReplyLabel(ChatMessageEntry target) {
    final who = target.isOutgoing ? _effectiveOwnerName : target.senderName;
    final labelName = who.trim().isNotEmpty ? who.trim() : 'الرسالة';
    return 'رد على $labelName';
  }

  Future<void> _sendMessage() async {
    if (!_messagesAllowed) return;
    final txt = _inputCtrl.text.trim();
    if (txt.isEmpty) return;

    final replySender = _replyingTo != null
        ? (_replyingTo!.isOutgoing
            ? _effectiveOwnerName
            : _replyingTo!.senderName)
        : null;
    final replyText = _replyingTo?.text;

    _inputCtrl.clear();
    setState(() => _replyingTo = null);

    await FriendsChatService.instance.sendDirectMessage(
      ownerUserId: _effectiveOwnerUserId,
      ownerName: _effectiveOwnerName,
      friendUserId: _effectiveFriendUserId,
      text: txt,
      replyToSender: replySender,
      replyToText: replyText,
    );
    _refreshThread();
  }

  @override
  Widget build(BuildContext context) {
    final blockedNow =
        FriendsChatService.instance.isBlocked(_effectiveFriendUserId) ||
            (widget.blockedUsers?.contains(_effectiveFriendUserId) ?? false);
    final canChat = _messagesAllowed && !blockedNow;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _effectiveFriendName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                _effectiveFriendUserId.isNotEmpty
                    ? '$_effectiveFriendUserId • $_effectiveOwnerUserId'
                    : _effectiveOwnerUserId,
                style: const TextStyle(
                  color: _cyanAccent,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _royalBlue))
            : Column(
                children: [
                  if (_openedPin.isNotEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      color: _surfaceDark,
                      child: Text(
                        'جلسة الحساب مفتوحة بالرمز: $_openedPin',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  Expanded(
                    child: _thread.isEmpty
                        ? const Center(
                            child: Text(
                              'ابدأ المحادثة الآن',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13.5,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.all(14),
                            itemCount: _thread.length,
                            itemBuilder: (_, index) {
                              final msg = _thread[index];
                              final outgoing = msg.isOutgoing;

                              return Align(
                                alignment: outgoing
                                    ? Alignment.centerRight
                                    : Alignment.centerLeft,
                                child: GestureDetector(
                                  onLongPress: () {
                                    Clipboard.setData(
                                      ClipboardData(text: msg.text),
                                    );
                                    setState(() => _replyingTo = msg);
                                  },
                                  child: Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    constraints: const BoxConstraints(
                                      maxWidth: 300,
                                    ),
                                    decoration: BoxDecoration(
                                      color: outgoing ? _royalBlue : _cardDark,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: outgoing
                                            ? _cyanAccent.withValues(alpha: 0.3)
                                            : Colors.white12,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (msg.replyToText != null &&
                                            msg.replyToText!.trim().isNotEmpty)
                                          Container(
                                            margin: const EdgeInsets.only(
                                              bottom: 6,
                                            ),
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: _bgDark.withValues(
                                                alpha: 0.45,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Text(
                                              msg.replyToText!,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                          ),
                                        Text(
                                          msg.text,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  if (_replyingTo != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      color: _cardDark,
                      child: Row(
                        children: [
                          const Icon(
                            Icons.reply,
                            color: _cyanAccent,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _formatReplyLabel(_replyingTo!),
                                  style: const TextStyle(
                                    color: _cyanAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  _replyingTo!.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.close,
                              color: Colors.white54,
                              size: 18,
                            ),
                            onPressed: () =>
                                setState(() => _replyingTo = null),
                          ),
                        ],
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    color: _surfaceDark,
                    child: !canChat
                        ? Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              blockedNow
                                  ? 'هذا الحساب محظور ولا يمكن المراسلة'
                                  : 'المراسلة متوقفة حالياً',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.redAccent,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          )
                        : Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _inputCtrl,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                  ),
                                  onSubmitted: (_) => unawaited(_sendMessage()),
                                  decoration: InputDecoration(
                                    hintText: 'اكتب رسالة...',
                                    hintStyle: const TextStyle(
                                      color: Colors.white38,
                                    ),
                                    filled: true,
                                    fillColor: _cardDark,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(20),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              CircleAvatar(
                                backgroundColor: _royalBlue,
                                child: IconButton(
                                  icon: const Icon(
                                    Icons.send,
                                    color: Colors.white,
                                    size: 19,
                                  ),
                                  onPressed: () => unawaited(_sendMessage()),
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
