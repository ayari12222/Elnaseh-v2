import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/friend_direct_message.dart';
import '../models/trusted_contact.dart';
import '../services/friends_chat_service.dart';

class FriendsChatScreen extends StatefulWidget {
  final String ownerUserId;
  final String ownerName;
  final TrustedContact friend;
  final bool allowMessages;
  final bool messagesFromFriendsOnly;
  final List<String> blockedUsers;

  const FriendsChatScreen({
    super.key,
    required this.ownerUserId,
    required this.ownerName,
    required this.friend,
    this.allowMessages = true,
    this.messagesFromFriendsOnly = false,
    this.blockedUsers = const [],
  });

  @override
  State<FriendsChatScreen> createState() => _FriendsChatScreenState();
}

class _FriendsChatScreenState extends State<FriendsChatScreen> {
  // ─── Design Tokens ───
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);
  static const List<String> _quickEmojis = ['❤️', '😂', '😭', '👍', '😡', '🤔'];
  static const List<int> _bubbleColors = [
    0xFF1E88E5,
    0xFF6A1B9A,
    0xFF00838F,
    0xFF2E7D32,
  ];

  // ─── Controllers ───
  final TextEditingController _msgCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  // ─── State ───
  List<FriendDirectMessage> _localMessages = const [];
  FriendDirectMessage? _replyingTo;
  int _lastRenderedCount = 0;
  int _bubbleColorValue = 0xFF1E88E5;
  bool _muted = false;
  bool _pinnedTop = false;
  bool _searching = false;
  String _searchQuery = '';
  bool _isSending = false;
  String? _restrictionMessage;
  StreamSubscription<String>? _threadSub;

  @override
  void initState() {
    super.initState();
    _recomputeRestriction();
    _loadCached();
    _loadThreadPrefs();
    _markAsRead();
    _retryPending();

    _threadSub =
        FriendsChatService.instance.onThreadUpdated.listen((threadId) {
      final myThread = FriendsChatService.instance.buildThreadId(
        widget.ownerUserId,
        widget.friend.friendId,
      );
      if (threadId == myThread && mounted) _loadCached();
    });
  }

  @override
  void dispose() {
    _threadSub?.cancel();
    _msgCtrl.dispose();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  // ─── Init Helpers ───

  void _recomputeRestriction() {
    _restrictionMessage = FriendsChatService.instance.validateSendConditions(
      text: 'check',
      friend: widget.friend,
      allowMessages: widget.allowMessages,
      messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
      blockedUsers: widget.blockedUsers,
    );
  }

  Future<void> _markAsRead() async {
    await FriendsChatService.instance.markIncomingAsRead(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
  }

  Future<void> _retryPending() async {
    await FriendsChatService.instance.retryPendingMessages(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
      ownerName: widget.ownerName,
      friendName: widget.friend.displayName,
    );
  }

  Future<void> _loadThreadPrefs() async {
    final prefs = await FriendsChatService.instance.loadThreadPreferences(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
    if (!mounted) return;
    setState(() {
      _bubbleColorValue =
          (prefs['bubbleColor'] as int?) ?? _bubbleColorValue;
      _muted = prefs['muted'] == true;
      _pinnedTop = prefs['pinnedTop'] == true;
    });
  }

  Future<void> _updateThreadPrefs({
    int? bubbleColor,
    bool? muted,
    bool? pinnedTop,
  }) async {
    final nextColor = bubbleColor ?? _bubbleColorValue;
    final nextMuted = muted ?? _muted;
    final nextPinned = pinnedTop ?? _pinnedTop;
    setState(() {
      _bubbleColorValue = nextColor;
      _muted = nextMuted;
      _pinnedTop = nextPinned;
    });
    await FriendsChatService.instance.saveThreadPreferences(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
      bubbleColor: nextColor,
      muted: nextMuted,
      pinnedTop: nextPinned,
    );
  }

  Future<void> _loadCached() async {
    final msgs = await FriendsChatService.instance.loadLocalMessages(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
    if (!mounted) return;
    setState(() {
      _localMessages = msgs.where((m) => !m.isDeletedForMe).toList();
    });
    _scheduleScrollToBottom();
  }

  void _scheduleScrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent + 140,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    });
  }

  // ─── Formatting ───

  String _formatDateBadge(DateTime dt) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(dt.year, dt.month, dt.day);
    if (msgDay == today) return 'اليوم';
    if (msgDay == today.subtract(const Duration(days: 1))) return 'أمس';
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _showNotice(String text, {Color bg = _cardDark}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: bg),
    );
  }

  // ─── Dropdown Menu ───

  Future<void> _openThreadDropdownMenu() async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.account_circle,
                        size: 56,
                        color: _accentCyan,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.friend.displayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        widget.friend.friendId,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _QuickActionCircle(
                            icon: Icons.person_outline,
                            label: 'الملف',
                            onTap: () {
                              Navigator.pop(ctx);
                              _showNotice(
                                  '${widget.friend.displayName} • ${widget.friend.friendId}');
                            },
                          ),
                          _QuickActionCircle(
                            icon: Icons.search,
                            label: 'بحث',
                            onTap: () {
                              Navigator.pop(ctx);
                              setState(() => _searching = !_searching);
                            },
                          ),
                        ],
                      ),
                      const Divider(color: Colors.white12, height: 22),
                      ListTile(
                        leading: const Icon(Icons.palette, color: _accentCyan),
                        title: const Text(
                          'لون فقاعة الدردشة',
                          style: TextStyle(color: Colors.white),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: _bubbleColors.map((cVal) {
                              final isSelected = _bubbleColorValue == cVal;
                              return GestureDetector(
                                onTap: () async {
                                  await _updateThreadPrefs(bubbleColor: cVal);
                                  setSheetState(() {});
                                },
                                child: Container(
                                  margin: const EdgeInsets.only(left: 10),
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: Color(cVal),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      SwitchListTile(
                        value: _muted,
                        activeThumbColor: _accentCyan,
                        secondary: const Icon(
                          Icons.notifications_off_outlined,
                          color: _accentCyan,
                        ),
                        title: const Text(
                          'كتم الرسائل',
                          style: TextStyle(color: Colors.white),
                        ),
                        onChanged: (val) async {
                          await _updateThreadPrefs(muted: val);
                          setSheetState(() {});
                        },
                      ),
                      SwitchListTile(
                        value: _pinnedTop,
                        activeThumbColor: _accentCyan,
                        secondary: const Icon(
                          Icons.push_pin_outlined,
                          color: _accentCyan,
                        ),
                        title: const Text(
                          'تثبيت في الأعلى',
                          style: TextStyle(color: Colors.white),
                        ),
                        onChanged: (val) async {
                          await _updateThreadPrefs(pinnedTop: val);
                          setSheetState(() {});
                        },
                      ),
                      ListTile(
                        leading: const Icon(
                          Icons.flag_outlined,
                          color: _sosRed,
                        ),
                        title: const Text(
                          'إبلاغ',
                          style: TextStyle(
                            color: _sosRed,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          _showNotice('تم تسجيل ملاحظة الإبلاغ لهذه المحادثة');
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  // ─── Send ───

  Future<void> _handleSend() async {
    final text = _msgCtrl.text.trim();
    if (_isSending) return;

    final reason = FriendsChatService.instance.validateSendConditions(
      text: text,
      friend: widget.friend,
      allowMessages: widget.allowMessages,
      messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
      blockedUsers: widget.blockedUsers,
    );

    if (reason != null) {
      _showNotice(reason, bg: _sosRed);
      return;
    }

    final currentReply = _replyingTo;
    setState(() => _isSending = true);
    try {
      final ok = await FriendsChatService.instance.sendMessageToFriend(
        ownerUserId: widget.ownerUserId,
        ownerName: widget.ownerName,
        friend: widget.friend,
        text: text,
        allowMessages: widget.allowMessages,
        messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
        blockedUsers: widget.blockedUsers,
        cachedMessages: _localMessages,
        replyTo: currentReply,
      );

      if (!mounted) return;
      if (!ok) {
        _showNotice(
          'تعذر إرسال الرسالة، تحقق من إعدادات المحادثة',
          bg: _sosRed,
        );
        return;
      }

      _msgCtrl.clear();
      setState(() => _replyingTo = null);
      await _loadCached();
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  // ─── Message Actions ───

  Future<void> _openMessageActionSheet(FriendDirectMessage msg) async {
    if (!mounted) return;
    final currentReaction = msg.reaction;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!msg.isUnsent) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: _bgDark,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: _quickEmojis.map((emoji) {
                          final selected = currentReaction == emoji;
                          return GestureDetector(
                            onTap: () async {
                              Navigator.pop(ctx);
                              await FriendsChatService.instance
                                  .setMessageReaction(
                                ownerUserId: widget.ownerUserId,
                                friendUserId: widget.friend.friendId,
                                messageId: msg.id,
                                reaction: selected ? null : emoji,
                              );
                              await _loadCached();
                            },
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: selected
                                    ? Color(_bubbleColorValue)
                                        .withValues(alpha: 0.35)
                                    : Colors.transparent,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                emoji,
                                style: const TextStyle(fontSize: 22),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (!msg.isUnsent)
                    ListTile(
                      leading: const Icon(Icons.reply, color: _accentCyan),
                      title: const Text(
                        'رد',
                        style: TextStyle(color: Colors.white),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() => _replyingTo = msg);
                      },
                    ),
                  if (!msg.isUnsent && msg.text.trim().isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.copy, color: _accentCyan),
                      title: const Text(
                        'نسخ',
                        style: TextStyle(color: Colors.white),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await Clipboard.setData(ClipboardData(text: msg.text));
                        _showNotice('تم نسخ الرسالة');
                      },
                    ),
                  if (!msg.isUnsent)
                    ListTile(
                      leading: Icon(
                        msg.isPinned
                            ? Icons.push_pin
                            : Icons.push_pin_outlined,
                        color: _accentCyan,
                      ),
                      title: Text(
                        msg.isPinned ? 'إلغاء التثبيت' : 'تثبيت',
                        style: const TextStyle(color: Colors.white),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await FriendsChatService.instance.togglePinMessage(
                          ownerUserId: widget.ownerUserId,
                          friendUserId: widget.friend.friendId,
                          messageId: msg.id,
                          nextPinned: !msg.isPinned,
                        );
                        await _loadCached();
                      },
                    ),
                  ListTile(
                    leading: const Icon(
                      Icons.delete_outline,
                      color: Colors.orangeAccent,
                    ),
                    title: const Text(
                      'حذف لي',
                      style: TextStyle(color: Colors.white),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await FriendsChatService.instance.deleteMessageForMe(
                        ownerUserId: widget.ownerUserId,
                        friendUserId: widget.friend.friendId,
                        messageId: msg.id,
                      );
                      await _loadCached();
                      _showNotice('تم حذف الرسالة من جهازك');
                    },
                  ),
                  if (msg.isOutgoing && !msg.isUnsent)
                    ListTile(
                      leading: const Icon(Icons.undo_rounded, color: _sosRed),
                      title: const Text(
                        'سحب الرسالة',
                        style: TextStyle(
                          color: _sosRed,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await FriendsChatService.instance.unsendMessage(
                          ownerUserId: widget.ownerUserId,
                          friendUserId: widget.friend.friendId,
                          messageId: msg.id,
                        );
                        await _loadCached();
                        _showNotice('تم سحب الرسالة');
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ─── Build ───

  @override
  Widget build(BuildContext context) {
    final activeBubbleColor = Color(_bubbleColorValue);
    final activeRestriction = _restrictionMessage;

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
              Row(
                children: [
                  Flexible(
                    child: Text(
                      widget.friend.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_muted) ...[
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.notifications_off,
                      color: Colors.white54,
                      size: 14,
                    ),
                  ],
                  if (_pinnedTop) ...[
                    const SizedBox(width: 4),
                    const Icon(Icons.push_pin, color: _accentCyan, size: 14),
                  ],
                ],
              ),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: activeRestriction == null
                          ? Colors.lightGreenAccent
                          : Colors.amberAccent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      'معرف الصديق: ${widget.friend.friendId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _accentCyan,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.more_vert, color: Colors.white),
              onPressed: _openThreadDropdownMenu,
            ),
          ],
        ),
        body: Column(
          children: [
            if (_searching)
              Container(
                color: _surfaceDark,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (val) =>
                      setState(() => _searchQuery = val.trim().toLowerCase()),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'ابحث داخل هذه المحادثة...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    prefixIcon: const Icon(Icons.search, color: _accentCyan),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.close, color: Colors.white54),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {
                          _searching = false;
                          _searchQuery = '';
                        });
                      },
                    ),
                    filled: true,
                    fillColor: _cardDark,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            if (activeRestriction != null)
              Container(
                width: double.infinity,
                color: _sosRed.withValues(alpha: 0.18),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      color: Colors.amberAccent,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        activeRestriction,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: StreamBuilder<List<FriendDirectMessage>>(
                stream: FriendsChatService.instance.watchCloudMessages(
                  ownerUserId: widget.ownerUserId,
                  friendUserId: widget.friend.friendId,
                ),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    debugPrint('Stream error: ${snapshot.error}');
                  }

                  final rawList =
                      (snapshot.hasData && snapshot.data!.isNotEmpty)
                          ? snapshot.data!
                          : _localMessages;
                  final messages = rawList.where((m) {
                    if (m.isDeletedForMe) return false;
                    if (_searchQuery.isEmpty) return true;
                    return m.text.toLowerCase().contains(_searchQuery);
                  }).toList();

                  if (messages.length != _lastRenderedCount) {
                    _lastRenderedCount = messages.length;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _scheduleScrollToBottom();
                    });
                  }

                  final pinnedMsg =
                      messages.cast<FriendDirectMessage?>().lastWhere(
                            (m) => m != null && m.isPinned && !m.isUnsent,
                            orElse: () => null,
                          );

                  if (messages.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: _cardDark,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _accentCyan.withValues(alpha: 0.35),
                                ),
                              ),
                              child: const Icon(
                                Icons.forum_outlined,
                                color: _accentCyan,
                                size: 34,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'لا توجد نتائج مطابقة للبحث'
                                  : 'ابدأ المحادثة مع ${widget.friend.displayName}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'جرّب كلمة أخرى للبحث'
                                  : 'اضغط مطولاً على أي رسالة للتفاعل أو الرد أو النسخ',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  return Column(
                    children: [
                      if (pinnedMsg != null)
                        Container(
                          width: double.infinity,
                          color: _cardDark,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.push_pin,
                                color: _accentCyan,
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'مثبت: ${pinnedMsg.text}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () async {
                                  await FriendsChatService.instance
                                      .togglePinMessage(
                                    ownerUserId: widget.ownerUserId,
                                    friendUserId: widget.friend.friendId,
                                    messageId: pinnedMsg.id,
                                    nextPinned: false,
                                  );
                                  await _loadCached();
                                },
                                child: const Icon(
                                  Icons.close,
                                  color: Colors.white54,
                                  size: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: ListView.builder(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                          itemCount: messages.length,
                          itemBuilder: (context, index) {
                            final m = messages[index];
                            final outgoing = m.isOutgoing;
                            final showDateChip = index == 0 ||
                                !_isSameDay(
                                    messages[index - 1].sentAt, m.sentAt);
                            final hasQuote = !m.isUnsent &&
                                m.replyToText != null &&
                                m.replyToText!.trim().isNotEmpty;

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (showDateChip)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 8),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _cardDark,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border: Border.all(
                                              color: Colors.white12),
                                        ),
                                        child: Text(
                                          _formatDateBadge(m.sentAt),
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Align(
                                  alignment: outgoing
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onLongPress: () =>
                                        _openMessageActionSheet(m),
                                    onDoubleTap: m.isUnsent
                                        ? null
                                        : () async {
                                            await FriendsChatService.instance
                                                .toggleMessageLike(
                                              ownerUserId: widget.ownerUserId,
                                              friendUserId:
                                                  widget.friend.friendId,
                                              messageId: m.id,
                                              nextLiked: !m.isLiked,
                                            );
                                            await _loadCached();
                                          },
                                    child: Column(
                                      crossAxisAlignment: outgoing
                                          ? CrossAxisAlignment.start
                                          : CrossAxisAlignment.end,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 4),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 10,
                                          ),
                                          constraints: BoxConstraints(
                                            maxWidth: MediaQuery.of(context)
                                                    .size
                                                    .width *
                                                0.76,
                                          ),
                                          decoration: BoxDecoration(
                                            color: m.isUnsent
                                                ? _cardDark.withValues(
                                                    alpha: 0.65)
                                                : (outgoing
                                                    ? activeBubbleColor
                                                    : _cardDark),
                                            borderRadius: BorderRadius.only(
                                              topLeft:
                                                  const Radius.circular(18),
                                              topRight:
                                                  const Radius.circular(18),
                                              bottomLeft: outgoing
                                                  ? const Radius.circular(18)
                                                  : const Radius.circular(4),
                                              bottomRight: outgoing
                                                  ? const Radius.circular(4)
                                                  : const Radius.circular(18),
                                            ),
                                            border: Border.all(
                                              color: outgoing
                                                  ? _accentCyan.withValues(
                                                      alpha: 0.45)
                                                  : Colors.white12,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (hasQuote)
                                                Container(
                                                  margin: const EdgeInsets.only(
                                                      bottom: 6),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.black
                                                        .withValues(alpha: 0.25),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            10),
                                                    border: Border(
                                                      right: BorderSide(
                                                        color: outgoing
                                                            ? Colors.white70
                                                            : _accentCyan,
                                                        width: 3,
                                                      ),
                                                    ),
                                                  ),
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      if (m.replyToSender !=
                                                          null)
                                                        Text(
                                                          m.replyToSender!,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 11,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      Text(
                                                        m.replyToText!,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              Text(
                                                m.isUnsent
                                                    ? 'تم سحب الرسالة'
                                                    : m.text,
                                                style: TextStyle(
                                                  color: m.isUnsent
                                                      ? Colors.white54
                                                      : Colors.white,
                                                  fontStyle: m.isUnsent
                                                      ? FontStyle.italic
                                                      : FontStyle.normal,
                                                  fontSize: 14,
                                                  height: 1.42,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (m.isPinned &&
                                                      !m.isUnsent) ...[
                                                    const Icon(
                                                      Icons.push_pin,
                                                      size: 12,
                                                      color: Colors.white70,
                                                    ),
                                                    const SizedBox(width: 4),
                                                  ],
                                                  if (m.isPendingSync &&
                                                      !m.isUnsent) ...[
                                                    const Icon(
                                                      Icons.cloud_upload_outlined,
                                                      size: 12,
                                                      color: Colors.amberAccent,
                                                    ),
                                                    const SizedBox(width: 4),
                                                  ],
                                                  Text(
                                                    '${m.sentAt.hour.toString().padLeft(2, '0')}:${m.sentAt.minute.toString().padLeft(2, '0')}',
                                                    style: const TextStyle(
                                                      color: Colors.white70,
                                                      fontSize: 10,
                                                    ),
                                                  ),
                                                  if (outgoing) ...[
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      m.isRead ? 'Vu' : '✓',
                                                      style: TextStyle(
                                                        color: m.isRead
                                                            ? Colors.white
                                                            : Colors.white70,
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!m.isUnsent &&
                                            m.reaction != null &&
                                            m.reaction!.isNotEmpty)
                                          Container(
                                            margin: const EdgeInsets.only(
                                                bottom: 4),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: _cardDark,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                  color: Colors.white12),
                                            ),
                                            child: Text(
                                              m.reaction!,
                                              style:
                                                  const TextStyle(fontSize: 13),
                                            ),
                                          ),
                                        const SizedBox(height: 6),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (_replyingTo != null)
              Container(
                color: _cardDark,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    Container(width: 3, height: 32, color: _accentCyan),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'رد على ${_replyingTo!.isOutgoing ? widget.ownerName : _replyingTo!.senderName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _accentCyan,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            _replyingTo!.isUnsent
                                ? 'تم سحب الرسالة'
                                : _replyingTo!.text,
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
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _replyingTo = null),
                      child: const Icon(
                        Icons.close,
                        color: Colors.white54,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
            Container(
              color: _surfaceDark,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _msgCtrl,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _handleSend(),
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Message...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: _cardDark,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    backgroundColor: activeRestriction == null
                        ? activeBubbleColor
                        : Colors.white24,
                    child: IconButton(
                      icon: _isSending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.send,
                              color: Colors.white,
                              size: 18,
                            ),
                      onPressed: _isSending ? null : _handleSend,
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

class _QuickActionCircle extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _QuickActionCircle({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: const BoxDecoration(
              color: Color(0xFF121212),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: const Color(0xFF00E5FF), size: 20),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
