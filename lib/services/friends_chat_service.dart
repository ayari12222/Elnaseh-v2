import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class ChatMessageModel {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final String createdAtIso;
  final bool isOutgoing;
  final bool isHiddenRequest;
  final String? replyToSender;
  final String? replyToText;

  const ChatMessageModel({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.createdAtIso,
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
      'createdAtIso': createdAtIso,
      'isOutgoing': isOutgoing,
      'isHiddenRequest': isHiddenRequest,
      'replyToSender': replyToSender,
      'replyToText': replyToText,
    };
  }

  static ChatMessageModel? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final text = (raw['text'] ?? '').toString();
    if (id.isEmpty && text.isEmpty) return null;
    return ChatMessageModel(
      id: id.isNotEmpty ? id : 'm_${DateTime.now().microsecondsSinceEpoch}',
      senderId: (raw['senderId'] ?? '').toString().trim().toUpperCase(),
      senderName: (raw['senderName'] ?? '').toString().trim(),
      receiverId: (raw['receiverId'] ?? '').toString().trim().toUpperCase(),
      text: text,
      createdAtIso: (raw['createdAtIso'] ?? DateTime.now().toIso8601String())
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
  final List _hiddenInbox = [];
  final Set _blockedUserIds = {};
  bool _initialized = false;

  List get hiddenInbox => List.unmodifiable(_hiddenInbox);
  List get blockedUserIds => List.unmodifiable(_blockedUserIds);

  Future _storeFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_friends_chat.json');
  }

  Future ensureLoaded() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final file = await _storeFile();
      if (!await file.exists()) return;
      final content = await file.readAsString();
      if (content.trim().isEmpty) return;
      final decoded = jsonDecode(content);
      if (decoded is! Map) return;

      _messages.clear();
      final rawMsgs = decoded['messages'];
      if (rawMsgs is List) {
        for (final item in rawMsgs) {
          final parsed = ChatMessageModel.fromJson(item);
          if (parsed != null) _messages.add(parsed);
        }
      }

      _hiddenInbox.clear();
      final rawHidden = decoded['hiddenInbox'];
      if (rawHidden is List) {
        for (final item in rawHidden) {
          final parsed = ChatMessageModel.fromJson(item);
          if (parsed != null) _hiddenInbox.add(parsed);
        }
      }

      _blockedUserIds.clear();
      final rawBlocked = decoded['blockedUserIds'];
      if (rawBlocked is List) {
        for (final id in rawBlocked) {
          final clean = (id ?? '').toString().trim().toUpperCase();
          if (clean.isNotEmpty) _blockedUserIds.add(clean);
        }
      }
    } catch (_) {}
  }

  Future _saveAll() async {
    try {
      final file = await _storeFile();
      final data = {
        'messages':
            _messages.map((m) => (m as ChatMessageModel).toJson()).toList(),
        'hiddenInbox':
            _hiddenInbox.map((m) => (m as ChatMessageModel).toJson()).toList(),
        'blockedUserIds': _blockedUserIds.toList(),
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {}
    if (!_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  bool isBlocked(String userId) {
    return _blockedUserIds.contains(userId.trim().toUpperCase());
  }

  Future blockUser(String userId) async {
    await ensureLoaded();
    final clean = userId.trim().toUpperCase();
    if (clean.isEmpty) return;
    _blockedUserIds.add(clean);
    _hiddenInbox.removeWhere(
      (m) => (m as ChatMessageModel).senderId.toUpperCase() == clean,
    );
    await _saveAll();
  }

  Future unblockUser(String userId) async {
    await ensureLoaded();
    final clean = userId.trim().toUpperCase();
    if (clean.isEmpty) return;
    _blockedUserIds.remove(clean);
    await _saveAll();
  }

  List getConversation({
    required String ownerUserId,
    required String friendUserId,
  }) {
    final a = ownerUserId.trim().toUpperCase();
    final b = friendUserId.trim().toUpperCase();
    if (a.isEmpty || b.isEmpty) return const [];
    return _messages.where((item) {
      final msg = item as ChatMessageModel;
      final match = (msg.senderId == a && msg.receiverId == b) ||
          (msg.senderId == b && msg.receiverId == a);
      return match && !msg.isHiddenRequest;
    }).toList();
  }

  Future sendMessage({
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
    if (_blockedUserIds.contains(targetId) || _blockedUserIds.contains(myId)) {
      return;
    }

    final entry = ChatMessageModel(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      senderId: myId,
      senderName: ownerName.trim().isNotEmpty ? ownerName.trim() : 'صاحب الحساب',
      receiverId: targetId,
      text: cleanText,
      createdAtIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: false,
      replyToSender: replyToSender,
      replyToText: replyToText,
    );
    _messages.add(entry);
    await _saveAll();
  }

  Future sendHiddenRequestMessage({
    required String senderId,
    required String senderName,
    required String receiverId,
    required String text,
  }) async {
    await ensureLoaded();
    final cleanText = text.trim();
    final fromId = senderId.trim().toUpperCase();
    final toId = receiverId.trim().toUpperCase();
    if (cleanText.isEmpty || toId.isEmpty) return;
    if (_blockedUserIds.contains(fromId) || _blockedUserIds.contains(toId)) {
      return;
    }

    final entry = ChatMessageModel(
      id: 'hidden_${DateTime.now().microsecondsSinceEpoch}',
      senderId: fromId,
      senderName: senderName.trim().isNotEmpty ? senderName.trim() : fromId,
      receiverId: toId,
      text: cleanText,
      createdAtIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: true,
    );
    _hiddenInbox.insert(0, entry);
    await _saveAll();
  }

  Future acceptHiddenMessage(ChatMessageModel item) async {
    await ensureLoaded();
    _hiddenInbox.removeWhere((m) => (m as ChatMessageModel).id == item.id);
    _messages.add(
      ChatMessageModel(
        id: item.id,
        senderId: item.senderId,
        senderName: item.senderName,
        receiverId: item.receiverId,
        text: item.text,
        createdAtIso: item.createdAtIso,
        isOutgoing: false,
        isHiddenRequest: false,
      ),
    );
    await _saveAll();
  }
}

class FriendChatScreen extends StatefulWidget {
  final Map chatSession;

  const FriendChatScreen({
    super.key,
    this.chatSession = const {},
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

  final TextEditingController _msgCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  String _ownerUserId = 'NS-6844';
  String _ownerName = 'صاحب الحساب';
  String _friendUserId = '';
  String _friendName = 'صديق';
  String _openedPin = '';

  List _messages = [];
  ChatMessageModel? _replyTarget;
  StreamSubscription? _streamSub;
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
    _loadSessionData();
    _streamSub = FriendsChatService.instance.onChanges.listen((_) {
      if (!mounted) return;
      _reloadMessages();
    });
    _initChat();
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _loadSessionData() {
    final s = widget.chatSession;
    final oId = (s['ownerUserId'] ?? s['myUserId'] ?? '').toString().trim();
    final oName =
        (s['ownerName'] ?? s['myDisplayName'] ?? '').toString().trim();
    final fId = (s['friendUserId'] ?? s['friendId'] ?? s['id'] ?? '')
        .toString()
        .trim();
    final fName = (s['friendName'] ?? s['name'] ?? '').toString().trim();
    final pin = (s['openedPin'] ?? s['accountPin'] ?? '').toString().trim();

    if (oId.isNotEmpty) _ownerUserId = oId.toUpperCase();
    if (oName.isNotEmpty) _ownerName = oName;
    if (fId.isNotEmpty) _friendUserId = fId.toUpperCase();
    if (fName.isNotEmpty) _friendName = fName;
    if (pin.isNotEmpty) _openedPin = pin;
  }

  Future _initChat() async {
    await FriendsChatService.instance.ensureLoaded();
    _reloadMessages();
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  void _reloadMessages() {
    final list = FriendsChatService.instance.getConversation(
      ownerUserId: _effectiveOwnerUserId,
      friendUserId: _effectiveFriendUserId,
    );
    setState(() => _messages = list);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  String _replyHeaderText(ChatMessageModel item) {
    final senderLabel = item.isOutgoing ? _effectiveOwnerName : item.senderName;
    final cleanLabel =
        senderLabel.trim().isNotEmpty ? senderLabel.trim() : 'الرسالة';
    return 'رد على $cleanLabel';
  }

  Future _submitMessage() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;

    final replySender = _replyTarget != null
        ? (_replyTarget!.isOutgoing
            ? _effectiveOwnerName
            : _replyTarget!.senderName)
        : null;
    final replyText = _replyTarget?.text;

    _msgCtrl.clear();
    setState(() => _replyTarget = null);

    await FriendsChatService.instance.sendMessage(
      ownerUserId: _effectiveOwnerUserId,
      ownerName: _effectiveOwnerName,
      friendUserId: _effectiveFriendUserId,
      text: text,
      replyToSender: replySender,
      replyToText: replyText,
    );
    _reloadMessages();
  }

  @override
  Widget build(BuildContext context) {
    final isBlocked =
        FriendsChatService.instance.isBlocked(_effectiveFriendUserId);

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
                        'الرمز السري للجلسة: $_openedPin',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  Expanded(
                    child: _messages.isEmpty
                        ? const Center(
                            child: Text(
                              'لا توجد رسائل بعد، ابدأ المحادثة الآن',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13.5,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.all(14),
                            itemCount: _messages.length,
                            itemBuilder: (_, index) {
                              final msg = _messages[index] as ChatMessageModel;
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
                                    setState(() => _replyTarget = msg);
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
                  if (_replyTarget != null)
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
                                  _replyHeaderText(_replyTarget!),
                                  style: const TextStyle(
                                    color: _cyanAccent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                Text(
                                  _replyTarget!.text,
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
                                setState(() => _replyTarget = null),
                          ),
                        ],
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    color: _surfaceDark,
                    child: isBlocked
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
                                  controller: _msgCtrl,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                  ),
                                  onSubmitted: (_) =>
                                      unawaited(_submitMessage()),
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
                                  onPressed: () =>
                                      unawaited(_submitMessage()),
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
