import 'package:flutter/material.dart';
import '../models/trusted_contact.dart';
import '../models/user_account.dart';
import '../services/contacts_service.dart';
import '../services/friend_requests_service.dart';

class ContactsScreen extends StatefulWidget {
  final UserAccount currentAccount;

  const ContactsScreen({
    super.key,
    required this.currentAccount,
  });

  @override
  State createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State {
  final TextEditingController _friendIdController = TextEditingController();
  final TextEditingController _friendNameController = TextEditingController();
  final TextEditingController _lookupController = TextEditingController();
  final TextEditingController _hiddenMsgController = TextEditingController();

  List _contacts = const [];
  final List _hiddenInbox = [];
  final Set _blockedIds = {};

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isSearching = false;
  String? _errorText;
  String? _lookupNotFoundText;
  String? _actionStatusText;
  Map? _foundAccount;

  @override
  void initState() {
    super.initState();
    _loadContacts();
  }

  Future _loadContacts() async {
    setState(() => _isLoading = true);
    final list = await ContactsService.instance.loadContacts(
      widget.currentAccount.userId,
    );
    if (!mounted) return;
    setState(() {
      _contacts = list;
      _isLoading = false;
    });
  }

  Future _handleLookupAccount() async {
    final query = _lookupController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _foundAccount = null;
        _lookupNotFoundText = 'لا يوجد حساب';
        _actionStatusText = null;
      });
      return;
    }

    setState(() {
      _isSearching = true;
      _lookupNotFoundText = null;
      _actionStatusText = null;
    });

    final account =
        await FriendRequestsService.instance.findAccountByNameOrId(query);

    if (!mounted) return;
    if (account == null || account is! Map) {
      setState(() {
        _isSearching = false;
        _foundAccount = null;
        _lookupNotFoundText = 'لا يوجد حساب';
      });
      return;
    }

    setState(() {
      _isSearching = false;
      _foundAccount = Map.from(account);
      _lookupNotFoundText = null;
      _friendIdController.text = (account['userId'] ?? '').toString();
      _friendNameController.text = (account['displayName'] ?? '').toString();
    });
  }

  Future _handleSendRequestFromCard() async {
    final acc = _foundAccount;
    if (acc == null) return;

    final targetId = (acc['userId'] ?? '').toString().trim();
    final targetName = (acc['displayName'] ?? '').toString().trim();
    if (targetId.isEmpty) return;

    if (_blockedIds.contains(targetId.toUpperCase())) {
      setState(() => _actionStatusText = 'هذا الحساب محظور حالياً');
      return;
    }

    final res = await FriendRequestsService.instance.sendFriendRequest(
      targetUserId: targetId,
      suggestedName: targetName,
    );
    if (!mounted) return;

    if (res is Map && res['ok'] == true) {
      setState(() {
        _actionStatusText = 'تم إرسال طلب صداقة إلى $targetName ($targetId)';
      });
    } else {
      setState(() {
        _actionStatusText = (res is Map ? res['reason'] : null)?.toString() ??
            'لا يوجد حساب';
      });
    }
  }

  Future _handleSendHiddenMessageFromCard() async {
    final acc = _foundAccount;
    if (acc == null) return;

    final targetId = (acc['userId'] ?? '').toString().trim().toUpperCase();
    final targetName = (acc['displayName'] ?? targetId).toString().trim();
    final avatarUrl = (acc['avatarUrl'] ?? '').toString().trim();
    final text = _hiddenMsgController.text.trim().isNotEmpty
        ? _hiddenMsgController.text.trim()
        : 'طلب رسالة من ${widget.currentAccount.displayName}';

    if (_blockedIds.contains(targetId)) {
      setState(() => _actionStatusText = 'لا يمكن إرسال رسالة لحساب محظور');
      return;
    }

    _hiddenInbox.insert(0, {
      'toUserId': targetId,
      'toUserName': targetName,
      'avatarUrl': avatarUrl,
      'message': text,
      'box': 'hidden_requests',
    });
    _hiddenMsgController.clear();

    setState(() {
      _actionStatusText =
          'تم إرسال الرسالة إلى الصندوق المخفي (طلبات الرسائل) لـ $targetName';
    });
  }

  void _handleBlockAccountFromCard() {
    final acc = _foundAccount;
    if (acc == null) return;

    final targetId = (acc['userId'] ?? '').toString().trim().toUpperCase();
    final targetName = (acc['displayName'] ?? targetId).toString().trim();
    if (targetId.isEmpty) return;

    setState(() {
      _blockedIds.add(targetId);
      _actionStatusText = 'تم حظر الحساب: $targetName ($targetId)';
    });
  }

  Future _handleSaveContact() async {
    final friendId = _friendIdController.text.trim().toUpperCase();
    final friendName = _friendNameController.text.trim();

    if (friendId.isEmpty) {
      setState(() => _errorText = 'يرجى إدخال معرّف الصديق (مثال: NS-XXXXXX)');
      return;
    }
    if (friendId == widget.currentAccount.userId.toUpperCase()) {
      setState(() => _errorText = 'لا يمكنك إضافة معرّف حسابك كصديق');
      return;
    }
    if (friendName.isEmpty) {
      setState(() => _errorText = 'يرجى إدخال اسم واضح للصديق');
      return;
    }

    setState(() {
      _isSaving = true;
      _errorText = null;
    });

    try {
      final updated = await ContactsService.instance.addOrUpdateContact(
        ownerUserId: widget.currentAccount.userId,
        friendId: friendId,
        displayName: friendName,
        isTrusted: true,
      );
      if (!mounted) return;
      _friendIdController.clear();
      _friendNameController.clear();
      setState(() {
        _contacts = updated;
        _isSaving = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorText = 'تعذّر حفظ الصديق، حاول مرة أخرى';
      });
    }
  }

  Future _handleRemoveContact(String friendId) async {
    final updated = await ContactsService.instance.removeContact(
      ownerUserId: widget.currentAccount.userId,
      friendId: friendId,
    );
    if (!mounted) return;
    setState(() => _contacts = updated);
  }

  String _formatDistance(double? meters) {
    if (meters == null) return 'غير مرصود بعد';
    if (meters < 1000) {
      return '${meters.toStringAsFixed(0)} م';
    }
    return '${(meters / 1000).toStringAsFixed(2)} كم';
  }

  Widget _buildAvatar(String avatarUrl, String label) {
    final cleanUrl = avatarUrl.trim();
    final initial =
        label.trim().isNotEmpty ? label.trim().characters.first : 'م';
    if (cleanUrl.isNotEmpty && cleanUrl.startsWith('http')) {
      return CircleAvatar(
        radius: 26,
        backgroundColor: const Color(0xFF263238),
        backgroundImage: NetworkImage(cleanUrl),
        onBackgroundImageError: (_, __) {},
        child: const SizedBox.shrink(),
      );
    }
    return CircleAvatar(
      radius: 26,
      backgroundColor: const Color(0xFF1E88E5),
      child: Text(
        initial,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _friendIdController.dispose();
    _friendNameController.dispose();
    _lookupController.dispose();
    _hiddenMsgController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E1E1E),
          foregroundColor: Colors.white,
          title: const Text(
            'الأصدقاء الموثوقون',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'حسابك: ${widget.currentAccount.displayName}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      'معرّفك الخاص: ${widget.currentAccount.userId}',
                      style: const TextStyle(
                        color: Color(0xFF1E88E5),
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'البحث عن حساب (بالاسم أو المعرّف)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _lookupController,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'اسم الحساب أو المعرّف',
                        hintText: 'مثال: NS-7122 أو اسم المستخدم',
                        labelStyle: const TextStyle(color: Colors.white70),
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: const Color(0xFF121212),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    ElevatedButton(
                      onPressed: _isSearching ? null : _handleLookupAccount,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1E88E5),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: _isSearching
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'بحث عن الحساب',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                    if (_lookupNotFoundText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _lookupNotFoundText!,
                        style: const TextStyle(
                          color: Color(0xFFEF5350),
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                    if (_foundAccount != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF121212),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                _buildAvatar(
                                  (_foundAccount!['avatarUrl'] ?? '')
                                      .toString(),
                                  (_foundAccount!['displayName'] ?? '')
                                      .toString(),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        (_foundAccount!['displayName'] ?? '')
                                            .toString(),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'المعرّف: ${(_foundAccount!['userId'] ?? '').toString()}',
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _hiddenMsgController,
                              style: const TextStyle(color: Colors.white),
                              decoration: InputDecoration(
                                hintText:
                                    'اكتب رسالة تذهب للصندوق المخفي (طلبات الرسائل)...',
                                hintStyle:
                                    const TextStyle(color: Colors.white38),
                                filled: true,
                                fillColor: const Color(0xFF1E1E1E),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                ElevatedButton(
                                  onPressed: _handleSendRequestFromCard,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF1E88E5),
                                    foregroundColor: Colors.white,
                                  ),
                                  child: const Text('إرسال طلب صداقة'),
                                ),
                                ElevatedButton(
                                  onPressed: _handleSendHiddenMessageFromCard,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF2E7D32),
                                    foregroundColor: Colors.white,
                                  ),
                                  child: const Text('إرسال رسالة'),
                                ),
                                ElevatedButton(
                                  onPressed: _handleBlockAccountFromCard,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFFC62828),
                                    foregroundColor: Colors.white,
                                  ),
                                  child: const Text('حظر'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (_actionStatusText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _actionStatusText!,
                        style: const TextStyle(
                          color: Colors.amber,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E1E),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'إضافة أو تحديث صديق',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _friendIdController,
                      style: const TextStyle(color: Colors.white),
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        labelText: 'معرّف الصديق',
                        hintText: 'مثال: NS-A1B2C3',
                        labelStyle: const TextStyle(color: Colors.white70),
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: const Color(0xFF121212),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _friendNameController,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'اسم الصديق',
                        hintText: 'مثال: أختي أو صديق',
                        labelStyle: const TextStyle(color: Colors.white70),
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: const Color(0xFF121212),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    if (_errorText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _errorText!,
                        style: const TextStyle(
                          color: Color(0xFFD32F2F),
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: _isSaving ? null : _handleSaveContact,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1E88E5),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: _isSaving
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'حفظ الصديق',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'قائمة الأصدقاء',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              if (_isLoading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: CircularProgressIndicator(color: Color(0xFF1E88E5)),
                  ),
                )
              else if (_contacts.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1E1E),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'لا يوجد أصدقاء مضافون بعد. أضف معرّف صديقك للظهور والمتابعة في الرادار.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70),
                  ),
                )
              else
                ..._contacts.map(
                  (contact) => Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const CircleAvatar(
                          backgroundColor: Color(0xFF1E88E5),
                          child: Icon(Icons.person, color: Colors.white),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                contact.displayName,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'المعرّف: ${contact.friendId}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'الرادار: ${_formatDistance(contact.lastKnownDistanceMeters)}',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.delete_outline,
                            color: Color(0xFFD32F2F),
                          ),
                          onPressed: () => _handleRemoveContact(contact.friendId),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
