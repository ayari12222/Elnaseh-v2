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

  final List _messages = [];
  final List _hiddenRequests = [];
  final Set _blockedIds = {};
  bool _loaded = false;

  List get hiddenRequests => List.unmodifiable(_hiddenRequests);
  List get blockedIds => List.unmodifiable(_blockedIds);

  Future _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_chats_store.json');
  }

  Future ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _storageFile();
      if (!await f.exists()) return;
      final raw = await f.readAsString();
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

      _hiddenRequests.clear();
      final rawHidden = decoded['hiddenRequests'];
      if (rawHidden is List) {
        for (final item in rawHidden) {
          final parsed = ChatMessageEntry.fromJson(item);
          if (parsed != null) _hiddenRequests.add(parsed);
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

  Future _persist() async {
    try {
      final f = await _storageFile();
      final payload = {
        'messages': _messages.map((m) => (m as ChatMessageEntry).toJson()).toList(),
        'hiddenRequests':
            _hiddenRequests.map((m) => (m as ChatMessageEntry).toJson()).toList(),
        'blockedIds': _blockedIds.toList(),
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await f.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {}
    if (!_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  Future blockUser(String userId) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    _blockedIds.add(cleanId);
    _hiddenRequests.removeWhere(
      (m) => (m as ChatMessageEntry).senderId.toUpperCase() == cleanId,
    );
    await _persist();
  }

  Future unblockUser(String userId) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    _blockedIds.remove(cleanId);
    await _persist();
  }

  bool isBlocked(String userId) {
    return _blockedIds.contains(userId.trim().toUpperCase());
  }

  List messagesForPair({
    required String ownerUserId,
    required String friendUserId,
  }) {
    final a = ownerUserId.trim().toUpperCase();
    final b = friendUserId.trim().toUpperCase();
    if (a.isEmpty || b.isEmpty) return const [];
    return _messages.where((item) {
      final m = item as ChatMessageEntry;
      final pairMatch =
          (m.senderId == a && m.receiverId == b) ||
          (m.senderId == b && m.receiverId == a);
      return pairMatch && !m.isHiddenRequest;
    }).toList();
  }

  Future sendDirectMessage({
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
    if (cleanText.isEmpty || targetId.isEmpty) return;
    if (_blockedIds.contains(targetId)) return;

    final entry = ChatMessageEntry(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      senderId: ownerUserId.trim().toUpperCase(),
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

  Future sendToHiddenInbox({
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
      id: 'req_${DateTime.now().microsecondsSinceEpoch}',
      senderId: fromId,
      senderName: senderName.trim().isNotEmpty ? senderName.trim() : fromId,
      receiverId: targetId,
      text: cleanText,
      timestampIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: true,
    );
    _hiddenRequests.insert(0, entry);
    await _persist();
  }

  Future acceptHiddenRequest(ChatMessageEntry req) async {
    await ensureLoaded();
    _hiddenRequests.removeWhere((m) => (m as ChatMessageEntry).id == req.id);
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

class FriendChatScreen extends StatefulWidget {
  final Map sessionArgs;

  const FriendChatScreen({
    super.key,
    this.sessionArgs = const {},
  });

  @override
  State createState() => _FriendChatScreenState();
}

class _FriendChatScreenState extends State {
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

  List _thread = [];
  ChatMessageEntry? _replyingTo;
  StreamSubscription? _sub;
  bool _loading = true;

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
    final args = widget.sessionArgs;
    final oId = (args['ownerUserId'] ?? args['myUserId'] ?? '').toString().trim();
    final oName =
        (args['ownerName'] ?? args['myDisplayName'] ?? '').toString().trim();
    final fId = (args['friendUserId'] ?? args['friendId'] ?? args['id'] ?? '')
        .toString()
        .trim();
    final fName =
        (args['friendName'] ?? args['name'] ?? '').toString().trim();
    final pin =
        (args['openedPin'] ?? args['accountPin'] ?? '').toString().trim();

    if (oId.isNotEmpty) _ownerUserId = oId.toUpperCase();
    if (oName.isNotEmpty) _ownerName = oName;
    if (fId.isNotEmpty) _friendUserId = fId.toUpperCase();
    if (fName.isNotEmpty) _friendName = fName;
    if (pin.isNotEmpty) _openedPin = pin;
  }

  Future _initStore() async {
    await FriendsChatService.instance.ensureLoaded();
    _refreshThread();
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  void _refreshThread() {
    final items = FriendsChatService.instance.messagesForPair(
      ownerUserId: _ownerUserId,
      friendUserId: _friendUserId,
    );
    setState(() => _thread = items);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  Future _sendMessage() async {
    final txt = _inputCtrl.text.trim();
    if (txt.isEmpty) return;

    final replySender = _replyingTo != null
        ? (_replyingTo!.isOutgoing ? _ownerName : _replyingTo!.senderName)
        : null;
    final replyText = _replyingTo?.text;

    _inputCtrl.clear();
    setState(() => _replyingTo = null);

    await FriendsChatService.instance.sendDirectMessage(
      ownerUserId: _ownerUserId,
      ownerName: _ownerName,
      friendUserId: _friendUserId,
      text: txt,
      replyToSender: replySender,
      replyToText: replyText,
    );
    _refreshThread();
  }

  String _formatReplyLabel(ChatMessageEntry target) {
    final who = target.isOutgoing ? _ownerName : target.senderName;
    final labelName = who.trim().isNotEmpty ? who.trim() : 'الرسالة';
    return 'رد على $labelName';
  }

  @override
  Widget build(BuildContext context) {
    final blockedNow = FriendsChatService.instance.isBlocked(_friendUserId);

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
                _friendName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                _friendUserId.isNotEmpty
                    ? '$_friendUserId • $_ownerUserId'
                    : _ownerUserId,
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
                              final msg = _thread[index] as ChatMessageEntry;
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
                    child: blockedNow
                        ? const Padding(
                            padding: EdgeInsets.all(8),
                            child: Text(
                              'هذا الحساب محظور ولا يمكن المراسلة',
                              textAlign: TextAlign.center,
                              style: TextStyle(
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
