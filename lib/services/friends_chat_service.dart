import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'account_service.dart';

class SecurityConfig {
  static const int maxAvatarBytes = 2 * 1024 * 1024;
}

typedef RemoteAccountLookup = Future<RegisteredAccountEntry?> Function(
  String query, {
  bool strict,
});

typedef RemoteAccountSync = Future<List<RegisteredAccountEntry>> Function();

enum MessageStatus {
  sending,
  sent,
  delivered,
  read,
}

MessageStatus _parseMessageStatus(dynamic raw) {
  final val = (raw ?? '').toString().trim().toLowerCase();
  switch (val) {
    case 'sending':
      return MessageStatus.sending;
    case 'delivered':
      return MessageStatus.delivered;
    case 'read':
      return MessageStatus.read;
    case 'sent':
    default:
      return MessageStatus.sent;
  }
}

String messageStatusLabel(MessageStatus status) {
  switch (status) {
    case MessageStatus.sending:
      return 'جاري الإرسال';
    case MessageStatus.sent:
      return 'تم الإرسال';
    case MessageStatus.delivered:
      return 'تم التسليم';
    case MessageStatus.read:
      return 'تمت القراءة';
  }
}

String _cleanBase64Avatar(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  final commaIdx = value.indexOf(',');
  if (value.startsWith('data:') && commaIdx != -1) {
    value = value.substring(commaIdx + 1).trim();
  }
  return value.replaceAll(RegExp(r'\s+'), '');
}

Uint8List? _tryDecodeAvatarBytes(String? rawBase64) {
  final cleaned = _cleanBase64Avatar(rawBase64 ?? '');
  if (cleaned.isEmpty) return null;
  try {
    final bytes = base64Decode(cleaned);
    if (bytes.isEmpty || bytes.length > SecurityConfig.maxAvatarBytes) {
      return null;
    }
    return Uint8List.fromList(bytes);
  } catch (_) {
    return null;
  }
}

class RegisteredAccountEntry {
  final String userId;
  final String displayName;
  final String avatarBase64;
  final String source;
  final String lastSyncedIso;

  const RegisteredAccountEntry({
    required this.userId,
    required this.displayName,
    this.avatarBase64 = '',
    this.source = 'local',
    this.lastSyncedIso = '',
  });

  RegisteredAccountEntry copyWith({
    String? userId,
    String? displayName,
    String? avatarBase64,
    String? source,
    String? lastSyncedIso,
  }) {
    return RegisteredAccountEntry(
      userId: userId ?? this.userId,
      displayName: displayName ?? this.displayName,
      avatarBase64: avatarBase64 ?? this.avatarBase64,
      source: source ?? this.source,
      lastSyncedIso: lastSyncedIso ?? this.lastSyncedIso,
    );
  }

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'displayName': displayName,
        'avatarBase64': avatarBase64,
        'source': source,
        'lastSyncedIso': lastSyncedIso,
      };

  static RegisteredAccountEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id =
        (raw['userId'] ?? raw['id'] ?? '').toString().trim().toUpperCase();
    final name = (raw['displayName'] ?? raw['name'] ?? '').toString().trim();
    if (id.isEmpty || name.isEmpty) return null;

    final rawAvatar = _cleanBase64Avatar(
      (raw['avatarBase64'] ?? raw['avatar'] ?? '').toString(),
    );
    final validAvatar =
        _tryDecodeAvatarBytes(rawAvatar) != null ? rawAvatar : '';

    return RegisteredAccountEntry(
      userId: id,
      displayName: name,
      avatarBase64: validAvatar,
      source: (raw['source'] ?? 'local').toString().trim(),
      lastSyncedIso: (raw['lastSyncedIso'] ?? '').toString().trim(),
    );
  }
}

class FriendRequestEntry {
  final String id;
  final String fromUserId;
  final String fromName;
  final String toUserId;
  final String toName;
  final String timestampIso;

  const FriendRequestEntry({
    required this.id,
    required this.fromUserId,
    required this.fromName,
    required this.toUserId,
    required this.toName,
    required this.timestampIso,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'fromUserId': fromUserId,
        'fromName': fromName,
        'toUserId': toUserId,
        'toName': toName,
        'timestampIso': timestampIso,
      };

  static FriendRequestEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final fromId = (raw['fromUserId'] ?? '').toString().trim().toUpperCase();
    final toId = (raw['toUserId'] ?? '').toString().trim().toUpperCase();
    if (fromId.isEmpty || toId.isEmpty) return null;
    final id = (raw['id'] ?? '').toString().trim();
    return FriendRequestEntry(
      id: id.isNotEmpty
          ? id
          : 'req_${fromId}_${toId}_${DateTime.now().microsecondsSinceEpoch}',
      fromUserId: fromId,
      fromName: (raw['fromName'] ?? fromId).toString().trim(),
      toUserId: toId,
      toName: (raw['toName'] ?? toId).toString().trim(),
      timestampIso:
          (raw['timestampIso'] ?? DateTime.now().toIso8601String()).toString(),
    );
  }
}

class AccountVerificationResult {
  final bool exists;
  final String message;
  final RegisteredAccountEntry? account;

  const AccountVerificationResult({
    required this.exists,
    required this.message,
    this.account,
  });
}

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
  final MessageStatus status;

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
    this.status = MessageStatus.sent,
  });

  ChatMessageEntry copyWith({
    String? id,
    String? senderId,
    String? senderName,
    String? receiverId,
    String? text,
    String? timestampIso,
    bool? isOutgoing,
    bool? isHiddenRequest,
    String? replyToSender,
    String? replyToText,
    MessageStatus? status,
  }) {
    return ChatMessageEntry(
      id: id ?? this.id,
      senderId: senderId ?? this.senderId,
      senderName: senderName ?? this.senderName,
      receiverId: receiverId ?? this.receiverId,
      text: text ?? this.text,
      timestampIso: timestampIso ?? this.timestampIso,
      isOutgoing: isOutgoing ?? this.isOutgoing,
      isHiddenRequest: isHiddenRequest ?? this.isHiddenRequest,
      replyToSender: replyToSender ?? this.replyToSender,
      replyToText: replyToText ?? this.replyToText,
      status: status ?? this.status,
    );
  }

  Map<String, dynamic> toJson() => {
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
        'status': status.name,
      };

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
      status: _parseMessageStatus(raw['status']),
    );
  }
}

class FriendsChatService {
  FriendsChatService._();
  static final FriendsChatService instance = FriendsChatService._();

  static const String _storeFileName = 'elnaseh_friends_chat_store.json';

  final StreamController<void> _changesController =
      StreamController<void>.broadcast();
  Stream<void> get onChanges => _changesController.stream;

  final StreamController<Map<String, bool>> _typingController =
      StreamController<Map<String, bool>>.broadcast();
  Stream<Map<String, bool>> get typingStream => _typingController.stream;

  final Map<String, bool> _typingState = {};
  final List<ChatMessageEntry> _messages = [];
  final List<ChatMessageEntry> _hiddenInbox = [];
  final Set<String> _blockedIds = {};
  final Map<String, RegisteredAccountEntry> _registeredAccounts = {};
  final List<FriendRequestEntry> _outgoingRequests = [];

  RemoteAccountLookup? _remoteLookup;
  RemoteAccountSync? _remoteSync;

  bool _loaded = false;
  Future<void>? _loadingFuture;
  Future<void> _persistQueue = Future<void>.value();
  bool _disposed = false;

  List<ChatMessageEntry> get hiddenInbox => List.unmodifiable(_hiddenInbox);
  List<String> get blockedIds => List.unmodifiable(_blockedIds);
  List<RegisteredAccountEntry> get registeredAccounts =>
      List.unmodifiable(_registeredAccounts.values);
  List<FriendRequestEntry> get outgoingRequests =>
      List.unmodifiable(_outgoingRequests);

  void configureRemoteDirectory({
    RemoteAccountLookup? lookup,
    RemoteAccountSync? sync,
  }) {
    _remoteLookup = lookup;
    _remoteSync = sync;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (!_changesController.isClosed) {
      unawaited(_changesController.close());
    }
    if (!_typingController.isClosed) {
      unawaited(_typingController.close());
    }
    _typingState.clear();
  }

  void setTyping({required String userId, required bool isTyping}) {
    if (_disposed) return;
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    final current = _typingState[cleanId] ?? false;
    if (current == isTyping) return;
    _typingState[cleanId] = isTyping;
    if (!_typingController.isClosed) {
      _typingController.add(Map<String, bool>.from(_typingState));
    }
  }

  bool isUserTyping(String userId) {
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return false;
    return _typingState[cleanId] ?? false;
  }

  String _normalizeText(String value, {bool strict = false}) {
    final base = value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (strict) return base;
    return base
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه');
  }

  Future<File> _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/$_storeFileName');
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    _loadingFuture ??= _doLoad();
    return _loadingFuture!;
  }

  Future<void> _doLoad() async {
    try {
      final file = await _storageFile();
      if (!await file.exists()) {
        _loaded = true;
        return;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        _loaded = true;
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _loaded = true;
        return;
      }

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

      _registeredAccounts.clear();
      final rawAccounts = decoded['registeredAccounts'];
      if (rawAccounts is List) {
        for (final acc in rawAccounts) {
          final parsedAcc = RegisteredAccountEntry.fromJson(acc);
          if (parsedAcc != null) {
            _registeredAccounts[parsedAcc.userId] = parsedAcc;
          }
        }
      }

      _outgoingRequests.clear();
      final rawReqs = decoded['outgoingRequests'];
      if (rawReqs is List) {
        for (final req in rawReqs) {
          final parsedReq = FriendRequestEntry.fromJson(req);
          if (parsedReq != null) {
            _outgoingRequests.add(parsedReq);
          }
        }
      }
    } catch (_) {
    } finally {
      _loaded = true;
    }
  }

  Future<void> _persist() {
    if (_disposed) return Future.value();
    final completer = Completer<void>();
    _persistQueue = _persistQueue.then((_) async {
      if (_disposed) {
        if (!completer.isCompleted) completer.complete();
        return;
      }
      try {
        final file = await _storageFile();
        final tempFile = File('${file.path}.tmp');
        final payload = {
          'messages': _messages.map((m) => m.toJson()).toList(),
          'hiddenInbox': _hiddenInbox.map((m) => m.toJson()).toList(),
          'blockedIds': _blockedIds.toList(),
          'registeredAccounts':
              _registeredAccounts.values.map((a) => a.toJson()).toList(),
          'outgoingRequests':
              _outgoingRequests.map((r) => r.toJson()).toList(),
          'updatedAt': DateTime.now().toIso8601String(),
        };
        final encoded = jsonEncode(payload);
        await tempFile.writeAsString(encoded, flush: true);
        await tempFile.rename(file.path);
      } catch (_) {
        try {
          final file = await _storageFile();
          final payload = {
            'messages': _messages.map((m) => m.toJson()).toList(),
            'hiddenInbox': _hiddenInbox.map((m) => m.toJson()).toList(),
            'blockedIds': _blockedIds.toList(),
            'registeredAccounts':
                _registeredAccounts.values.map((a) => a.toJson()).toList(),
            'outgoingRequests':
                _outgoingRequests.map((r) => r.toJson()).toList(),
            'updatedAt': DateTime.now().toIso8601String(),
          };
          await file.writeAsString(jsonEncode(payload), flush: true);
        } catch (_) {}
      }
      if (!_changesController.isClosed) {
        _changesController.add(null);
      }
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  RegisteredAccountEntry _mergeAccountEntry(
    RegisteredAccountEntry? existing,
    RegisteredAccountEntry incoming,
  ) {
    final cleanIncomingAvatar = _cleanBase64Avatar(incoming.avatarBase64);
    final validIncomingAvatar =
        _tryDecodeAvatarBytes(cleanIncomingAvatar) != null
            ? cleanIncomingAvatar
            : '';
    final existingAvatar = existing?.avatarBase64 ?? '';
    final chosenAvatar =
        validIncomingAvatar.isNotEmpty ? validIncomingAvatar : existingAvatar;

    return RegisteredAccountEntry(
      userId: incoming.userId.trim().toUpperCase(),
      displayName: incoming.displayName.trim().isNotEmpty
          ? incoming.displayName.trim()
          : (existing?.displayName ?? incoming.userId.trim().toUpperCase()),
      avatarBase64: chosenAvatar,
      source: incoming.source.trim().isNotEmpty
          ? incoming.source.trim()
          : (existing?.source ?? 'local'),
      lastSyncedIso: incoming.lastSyncedIso.trim().isNotEmpty
          ? incoming.lastSyncedIso.trim()
          : DateTime.now().toIso8601String(),
    );
  }

  Future<RegisteredAccountEntry?> syncFromAccountService() async {
    await ensureLoaded();
    try {
      final acc = AccountService.instance.currentAccount ??
          await AccountService.instance.loadExistingAccount();
      if (acc == null) return null;
      final cleanId = acc.userId.trim().toUpperCase();
      final cleanName = acc.displayName.trim();
      if (cleanId.isEmpty || cleanName.isEmpty) return null;

      final cleanAvatar = _cleanBase64Avatar(acc.avatarBase64);
      final validAvatar =
          _tryDecodeAvatarBytes(cleanAvatar) != null ? cleanAvatar : '';

      final current = _registeredAccounts[cleanId];
      final merged = _mergeAccountEntry(
        current,
        RegisteredAccountEntry(
          userId: cleanId,
          displayName: cleanName,
          avatarBase64: validAvatar,
          source: 'account_service',
          lastSyncedIso: DateTime.now().toIso8601String(),
        ),
      );

      final changed = current == null ||
          current.displayName != merged.displayName ||
          current.avatarBase64 != merged.avatarBase64;
      _registeredAccounts[cleanId] = merged;
      if (changed) {
        await _persist();
      }
      return merged;
    } catch (_) {
      return null;
    }
  }

  Future<void> registerKnownAccount({
    required String userId,
    required String displayName,
    String avatarBase64 = '',
    String source = 'mesh',
  }) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    final cleanName = displayName.trim();
    if (cleanId.isEmpty || cleanName.isEmpty) return;

    final current = _registeredAccounts[cleanId];
    final merged = _mergeAccountEntry(
      current,
      RegisteredAccountEntry(
        userId: cleanId,
        displayName: cleanName,
        avatarBase64: _cleanBase64Avatar(avatarBase64),
        source: source,
        lastSyncedIso: DateTime.now().toIso8601String(),
      ),
    );

    final changed = current == null ||
        current.displayName != merged.displayName ||
        current.avatarBase64 != merged.avatarBase64;
    _registeredAccounts[cleanId] = merged;
    if (changed) {
      await _persist();
    }
  }

  Future<void> syncKnownAccounts(
    Iterable<Map<String, dynamic>> accounts, {
    String defaultSource = 'mesh',
  }) async {
    await ensureLoaded();
    var changed = false;
    for (final raw in accounts) {
      final parsed = RegisteredAccountEntry.fromJson({
        ...raw,
        'source': (raw['source'] ?? defaultSource).toString(),
        'lastSyncedIso': DateTime.now().toIso8601String(),
      });
      if (parsed != null) {
        final current = _registeredAccounts[parsed.userId];
        final merged = _mergeAccountEntry(current, parsed);
        if (current == null ||
            current.displayName != merged.displayName ||
            current.avatarBase64 != merged.avatarBase64) {
          _registeredAccounts[parsed.userId] = merged;
          changed = true;
        }
      }
    }
    if (changed) {
      await _persist();
    }
  }

  Future<void> syncFromRemoteDirectory() async {
    await ensureLoaded();
    final syncFn = _remoteSync;
    if (syncFn == null) return;
    try {
      final items = await syncFn();
      var changed = false;
      for (final item in items) {
        final id = item.userId.trim().toUpperCase();
        final name = item.displayName.trim();
        if (id.isEmpty || name.isEmpty) continue;
        final current = _registeredAccounts[id];
        final merged = _mergeAccountEntry(
          current,
          item.copyWith(
            userId: id,
            displayName: name,
            source: item.source.isNotEmpty ? item.source : 'remote',
            lastSyncedIso: DateTime.now().toIso8601String(),
          ),
        );
        if (current == null ||
            current.displayName != merged.displayName ||
            current.avatarBase64 != merged.avatarBase64) {
          _registeredAccounts[id] = merged;
          changed = true;
        }
      }
      if (changed) {
        await _persist();
      }
    } catch (_) {}
  }

  RegisteredAccountEntry? _findLocalAccount(
    String query, {
    bool strict = false,
  }) {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return null;

    final upperId = cleanQuery.toUpperCase();
    if (_registeredAccounts.containsKey(upperId)) {
      return _registeredAccounts[upperId];
    }

    final normQuery = _normalizeText(cleanQuery, strict: strict);
    for (final acc in _registeredAccounts.values) {
      if (acc.userId.toUpperCase() == upperId ||
          _normalizeText(acc.displayName, strict: strict) == normQuery) {
        return acc;
      }
    }
    return null;
  }

  Future<AccountVerificationResult> verifyAccount(
    String query, {
    bool strict = false,
  }) async {
    await ensureLoaded();
    await syncFromAccountService();

    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) {
      return const AccountVerificationResult(
        exists: false,
        message: 'الحساب غير موجود',
      );
    }

    final localMatch = _findLocalAccount(cleanQuery, strict: strict);
    if (localMatch != null) {
      return AccountVerificationResult(
        exists: true,
        message: 'تم العثور على الحساب',
        account: localMatch,
      );
    }

    final lookupFn = _remoteLookup;
    if (lookupFn != null) {
      try {
        final remoteAccount = await lookupFn(cleanQuery, strict: strict);
        if (remoteAccount != null) {
          final id = remoteAccount.userId.trim().toUpperCase();
          final name = remoteAccount.displayName.trim();
          if (id.isNotEmpty && name.isNotEmpty) {
            final merged = _mergeAccountEntry(
              _registeredAccounts[id],
              remoteAccount.copyWith(
                userId: id,
                displayName: name,
                source: remoteAccount.source.isNotEmpty
                    ? remoteAccount.source
                    : 'remote',
                lastSyncedIso: DateTime.now().toIso8601String(),
              ),
            );
            _registeredAccounts[id] = merged;
            await _persist();
            return AccountVerificationResult(
              exists: true,
              message: 'تم العثور على الحساب',
              account: merged,
            );
          }
        }
      } catch (_) {}
    }

    return const AccountVerificationResult(
      exists: false,
      message: 'الحساب غير موجود',
    );
  }

  bool hasPendingRequestTo(String targetUserId) {
    final cleanId = targetUserId.trim().toUpperCase();
    if (cleanId.isEmpty) return false;
    return _outgoingRequests.any((r) => r.toUserId == cleanId);
  }

  FriendRequestEntry? outgoingRequestFor(String targetUserId) {
    final cleanId = targetUserId.trim().toUpperCase();
    if (cleanId.isEmpty) return null;
    for (final req in _outgoingRequests) {
      if (req.toUserId == cleanId) return req;
    }
    return null;
  }

  Future<String> sendFriendRequestToVerified({
    required String ownerUserId,
    required String ownerName,
    required String queryOrId,
  }) async {
    await ensureLoaded();
    final syncedOwner = await syncFromAccountService();
    final effectiveOwnerId = ownerUserId.trim().isNotEmpty
        ? ownerUserId.trim().toUpperCase()
        : (syncedOwner?.userId ?? '');
    final effectiveOwnerName = ownerName.trim().isNotEmpty
        ? ownerName.trim()
        : (syncedOwner?.displayName ?? 'صاحب الحساب');

    final check = await verifyAccount(queryOrId);
    if (!check.exists || check.account == null) {
      return 'الحساب غير موجود';
    }

    final target = check.account!;
    if (effectiveOwnerId.isNotEmpty && effectiveOwnerId == target.userId) {
      return 'لا يمكنك إرسال طلب صداقة لحسابك نفسه';
    }
    if (_blockedIds.contains(target.userId)) {
      return 'هذا الحساب محظور';
    }
    if (hasPendingRequestTo(target.userId)) {
      return 'تم إرسال طلب الصداقة سابقاً';
    }

    _outgoingRequests.insert(
      0,
      FriendRequestEntry(
        id: 'req_${target.userId}_${DateTime.now().microsecondsSinceEpoch}',
        fromUserId: effectiveOwnerId.isNotEmpty ? effectiveOwnerId : 'OWNER',
        fromName: effectiveOwnerName,
        toUserId: target.userId,
        toName: target.displayName,
        timestampIso: DateTime.now().toIso8601String(),
      ),
    );
    await _persist();
    return 'تم إرسال طلب الصداقة إلى ${target.displayName}';
  }

  Future<String> cancelOutgoingRequest(String targetUserId) async {
    await ensureLoaded();
    final cleanId = targetUserId.trim().toUpperCase();
    if (cleanId.isEmpty) return 'تعذر إلغاء الطلب';
    final before = _outgoingRequests.length;
    _outgoingRequests.removeWhere((r) => r.toUserId == cleanId);
    if (_outgoingRequests.length != before) {
      await _persist();
      return 'تم إلغاء طلب الصداقة';
    }
    return 'لا يوجد طلب صداقة مرسل لهذا الحساب';
  }

  bool isBlocked(String userId) {
    return _blockedIds.contains(userId.trim().toUpperCase());
  }

  Future<void> blockUser(String userId) async {
    await ensureLoaded();
    final cleanId = userId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    _blockedIds.add(cleanId);
    _outgoingRequests.removeWhere((r) => r.toUserId == cleanId);
    _hiddenInbox.removeWhere((m) => m.senderId.toUpperCase() == cleanId);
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
    DateTime? since,
  }) {
    final a = ownerUserId.trim().toUpperCase();
    final b = friendUserId.trim().toUpperCase();
    if (a.isEmpty || b.isEmpty) return const [];
    return _messages.where((m) {
      final pairMatch = (m.senderId == a && m.receiverId == b) ||
          (m.senderId == b && m.receiverId == a);
      if (!pairMatch || m.isHiddenRequest) return false;
      if (since != null) {
        final msgTime = DateTime.tryParse(m.timestampIso);
        if (msgTime != null && msgTime.isBefore(since)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> updateMessageStatus({
    required String messageId,
    required MessageStatus status,
  }) async {
    await ensureLoaded();
    final idx = _messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;
    _messages[idx] = _messages[idx].copyWith(status: status);
    await _persist();
  }

  Future<void> deleteMessage(String messageId) async {
    await ensureLoaded();
    final cleanId = messageId.trim();
    if (cleanId.isEmpty) return;
    final beforeMsgs = _messages.length;
    final beforeHidden = _hiddenInbox.length;
    _messages.removeWhere((m) => m.id == cleanId);
    _hiddenInbox.removeWhere((m) => m.id == cleanId);
    if (_messages.length != beforeMsgs || _hiddenInbox.length != beforeHidden) {
      await _persist();
    }
  }

  Future<void> clearThread({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    await ensureLoaded();
    final a = ownerUserId.trim().toUpperCase();
    final b = friendUserId.trim().toUpperCase();
    if (a.isEmpty || b.isEmpty) return;
    final before = _messages.length;
    _messages.removeWhere((m) {
      final pairMatch = (m.senderId == a && m.receiverId == b) ||
          (m.senderId == b && m.receiverId == a);
      return pairMatch && !m.isHiddenRequest;
    });
    if (_messages.length != before) {
      await _persist();
    }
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
    final syncedOwner = await syncFromAccountService();
    final cleanText = text.trim();
    final targetId = friendUserId.trim().toUpperCase();
    final myId = ownerUserId.trim().isNotEmpty
        ? ownerUserId.trim().toUpperCase()
        : (syncedOwner?.userId ?? '');
    final myName = ownerName.trim().isNotEmpty
        ? ownerName.trim()
        : (syncedOwner?.displayName ?? 'صاحب الحساب');

    if (cleanText.isEmpty || targetId.isEmpty || myId.isEmpty) return;
    if (_blockedIds.contains(targetId) || _blockedIds.contains(myId)) return;

    final entry = ChatMessageEntry(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      senderId: myId,
      senderName: myName,
      receiverId: targetId,
      text: cleanText,
      timestampIso: DateTime.now().toIso8601String(),
      isOutgoing: true,
      isHiddenRequest: false,
      replyToSender: replyToSender,
      replyToText: replyToText,
      status: MessageStatus.sent,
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
    if (cleanText.isEmpty || targetId.isEmpty || fromId.isEmpty) return;
    if (_blockedIds.contains(fromId) || _blockedIds.contains(targetId)) return;

    final entry = ChatMessageEntry(
      id: 'hidden_${DateTime.now().microsecondsSinceEpoch}',
      senderId: fromId,
      senderName: senderName.trim().isNotEmpty ? senderName.trim() : fromId,
      receiverId: targetId,
      text: cleanText,
      timestampIso: DateTime.now().toIso8601String(),
      isOutgoing: false,
      isHiddenRequest: true,
      status: MessageStatus.delivered,
    );
    _hiddenInbox.insert(0, entry);
    await _persist();
  }

  Future<void> acceptHiddenRequest(
    ChatMessageEntry req, {
    String? currentOwnerId,
  }) async {
    await ensureLoaded();
    if (_blockedIds.contains(req.senderId.trim().toUpperCase())) {
      _hiddenInbox.removeWhere((m) => m.id == req.id);
      await _persist();
      return;
    }
    _hiddenInbox.removeWhere((m) => m.id == req.id);
    final cleanOwner = (currentOwnerId ?? '').trim().toUpperCase();
    final outgoingByOwner = cleanOwner.isNotEmpty
        ? req.senderId.trim().toUpperCase() == cleanOwner
        : req.isOutgoing;

    _messages.add(
      ChatMessageEntry(
        id: req.id,
        senderId: req.senderId,
        senderName: req.senderName,
        receiverId: req.receiverId,
        text: req.text,
        timestampIso: req.timestampIso,
        isOutgoing: outgoingByOwner,
        isHiddenRequest: false,
        replyToSender: req.replyToSender,
        replyToText: req.replyToText,
        status: MessageStatus.read,
      ),
    );
    await _persist();
  }

  Future<void> rejectHiddenRequest(String messageId) async {
    await ensureLoaded();
    final cleanId = messageId.trim();
    if (cleanId.isEmpty) return;
    final before = _hiddenInbox.length;
    _hiddenInbox.removeWhere((m) => m.id == cleanId);
    if (_hiddenInbox.length != before) {
      await _persist();
    }
  }
}

class HiddenInboxScreen extends StatefulWidget {
  final String ownerUserId;

  const HiddenInboxScreen({super.key, this.ownerUserId = ''});

  @override
  State<HiddenInboxScreen> createState() => _HiddenInboxScreenState();
}

class _HiddenInboxScreenState extends State<HiddenInboxScreen> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);

  StreamSubscription<void>? _sub;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _sub = FriendsChatService.instance.onChanges.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    await FriendsChatService.instance.ensureLoaded();
    await FriendsChatService.instance.syncFromAccountService();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _accept(ChatMessageEntry req) async {
    await FriendsChatService.instance.acceptHiddenRequest(
      req,
      currentOwnerId: widget.ownerUserId,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('تم قبول الرسالة ونقلها للمحادثة'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _reject(ChatMessageEntry req) async {
    await FriendsChatService.instance.rejectHiddenRequest(req.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('تم حذف الرسالة'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _block(ChatMessageEntry req) async {
    await FriendsChatService.instance.blockUser(req.senderId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تم حظر ${req.senderName}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = FriendsChatService.instance.hiddenInbox;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: const Text(
            'الوارد المخفي',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _royalBlue))
            : items.isEmpty
                ? const Center(
                    child: Text(
                      'لا توجد رسائل في الوارد المخفي',
                      style: TextStyle(color: Colors.white54, fontSize: 13.5),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(14),
                    itemCount: items.length,
                    itemBuilder: (_, idx) {
                      final req = items[idx];
                      final title = req.senderName.trim().isNotEmpty
                          ? req.senderName.trim()
                          : req.senderId;

                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _cardDark,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            if (req.senderId.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                req.senderId,
                                style: const TextStyle(
                                  color: _cyanAccent,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Text(
                              req.text,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton(
                                    onPressed: () => unawaited(_accept(req)),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: _royalBlue,
                                      foregroundColor: Colors.white,
                                    ),
                                    child: const Text('قبول'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton(
                                    onPressed: () => unawaited(_reject(req)),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white70,
                                      side: const BorderSide(
                                        color: Colors.white24,
                                      ),
                                    ),
                                    child: const Text('حذف'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton(
                                    onPressed: () => unawaited(_block(req)),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.redAccent,
                                      side: const BorderSide(
                                        color: Colors.redAccent,
                                      ),
                                    ),
                                    child: const Text('حظر'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}

class AccountLookupCard extends StatefulWidget {
  final String query;
  final String ownerUserId;
  final String ownerName;
  final void Function(String statusMessage)? onActionFeedback;

  const AccountLookupCard({
    super.key,
    required this.query,
    this.ownerUserId = '',
    this.ownerName = '',
    this.onActionFeedback,
  });

  @override
  State<AccountLookupCard> createState() => _AccountLookupCardState();
}

class _AccountLookupCardState extends State<AccountLookupCard> {
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);

  AccountVerificationResult? _result;
  bool _loading = true;
  bool _busy = false;
  String? _statusNote;
  String _resolvedOwnerId = '';
  String _resolvedOwnerName = '';

  @override
  void initState() {
    super.initState();
    unawaited(_runLookup());
  }

  @override
  void didUpdateWidget(covariant AccountLookupCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.ownerUserId != widget.ownerUserId ||
        oldWidget.ownerName != widget.ownerName) {
      unawaited(_runLookup());
    }
  }

  Future<void> _runLookup() async {
    if (!mounted) return;
    final synced = await FriendsChatService.instance.syncFromAccountService();
    _resolvedOwnerId = widget.ownerUserId.trim().isNotEmpty
        ? widget.ownerUserId.trim().toUpperCase()
        : (synced?.userId ?? '');
    _resolvedOwnerName = widget.ownerName.trim().isNotEmpty
        ? widget.ownerName.trim()
        : (synced?.displayName ?? '');

    final trimmed = widget.query.trim();
    if (trimmed.isEmpty) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _result = null;
        _statusNote = null;
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _loading = true;
      _statusNote = null;
    });

    final res = await FriendsChatService.instance.verifyAccount(trimmed);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _result = res;
    });
  }

  void _emitFeedback(String msg) {
    if (!mounted) return;
    setState(() => _statusNote = msg);
    widget.onActionFeedback?.call(msg);
  }

  Future<void> _handleFriendRequestAction(
    RegisteredAccountEntry acc,
    bool alreadySent,
  ) async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    try {
      final msg = alreadySent
          ? await FriendsChatService.instance.cancelOutgoingRequest(acc.userId)
          : await FriendsChatService.instance.sendFriendRequestToVerified(
              ownerUserId: _resolvedOwnerId,
              ownerName: _resolvedOwnerName,
              queryOrId: acc.userId,
            );
      _emitFeedback(msg);
    } catch (_) {
      _emitFeedback('حدث خطأ غير متوقع');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleBlockToggle(RegisteredAccountEntry acc) async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    try {
      final alreadyBlocked = FriendsChatService.instance.isBlocked(acc.userId);
      if (alreadyBlocked) {
        await FriendsChatService.instance.unblockUser(acc.userId);
        _emitFeedback('تم إلغاء حظر ${acc.displayName}');
      } else {
        await FriendsChatService.instance.blockUser(acc.userId);
        _emitFeedback('تم حظر ${acc.displayName}');
      }
    } catch (_) {
      _emitFeedback('حدث خطأ غير متوقع');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _buildAccountAvatar(RegisteredAccountEntry acc) {
    final initial = acc.displayName.trim().isNotEmpty
        ? acc.displayName.trim().characters.first
        : acc.userId.characters.first;
    final avatarBytes = _tryDecodeAvatarBytes(acc.avatarBase64);

    final fallbackWidget = CircleAvatar(
      radius: 24,
      backgroundColor: _royalBlue.withValues(alpha: 0.25),
      child: Text(
        initial,
        style: const TextStyle(
          color: _cyanAccent,
          fontWeight: FontWeight.bold,
          fontSize: 16,
        ),
      ),
    );

    if (avatarBytes == null) {
      return fallbackWidget;
    }

    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: _cyanAccent.withValues(alpha: 0.5)),
      ),
      child: ClipOval(
        child: Image.memory(
          avatarBytes,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => fallbackWidget,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.query.trim().isEmpty) return const SizedBox.shrink();

    if (_loading) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _cardDark,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
        ),
        child: const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: _royalBlue,
              ),
            ),
            SizedBox(width: 10),
            Text(
              'جاري التحقق من الحساب...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }

    final res = _result;
    if (res == null || !res.exists || res.account == null) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _cardDark,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
        ),
        child: const Text(
          'الحساب غير موجود',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.redAccent,
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }

    final acc = res.account!;
    final blocked = FriendsChatService.instance.isBlocked(acc.userId);
    final pendingSent =
        FriendsChatService.instance.hasPendingRequestTo(acc.userId);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cyanAccent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _buildAccountAvatar(acc),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      acc.displayName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      acc.userId,
                      style: const TextStyle(
                        color: _cyanAccent,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (pendingSent && !blocked)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _cyanAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _cyanAccent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: const Text(
                    'طلب صداقة مرسل',
                    style: TextStyle(
                      color: _cyanAccent,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: (_busy || blocked)
                      ? null
                      : () => unawaited(
                            _handleFriendRequestAction(acc, pendingSent),
                          ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: pendingSent ? Colors.white12 : _royalBlue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: Text(
                    pendingSent ? 'إلغاء الطلب' : 'طلب صداقة',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed:
                      _busy ? null : () => unawaited(_handleBlockToggle(acc)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor:
                        blocked ? _cyanAccent : Colors.redAccent,
                    side: BorderSide(
                      color: blocked ? _cyanAccent : Colors.redAccent,
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: Text(
                    blocked ? 'إلغاء الحظر' : 'حظر',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_statusNote != null && _statusNote!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _statusNote!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class FriendChatScreenWidget extends StatefulWidget {
  final Map<String, dynamic> session;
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
  State<FriendChatScreenWidget> createState() => _FriendChatScreenWidgetState();
}

Widget FriendsChatScreen({
  Key? key,
  Map<String, dynamic> session = const {},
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

  String _ownerUserId = '';
  String _ownerName = '';
  String _friendUserId = '';
  String _friendName = 'صديق';
  String _openedPin = '';
  bool _messagesAllowed = true;

  List<ChatMessageEntry> _thread = [];
  ChatMessageEntry? _replyingTo;
  StreamSubscription<void>? _sub;
  StreamSubscription<Map<String, bool>>? _typingSub;
  bool _friendTyping = false;
  bool _loading = true;

  String get _effectiveOwnerUserId => _ownerUserId.trim().toUpperCase();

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
    _typingSub = FriendsChatService.instance.typingStream.listen((map) {
      if (!mounted) return;
      final typing = _effectiveFriendUserId.isNotEmpty &&
          (map[_effectiveFriendUserId] ?? false);
      if (_friendTyping != typing) {
        setState(() => _friendTyping = typing);
      }
    });
    _inputCtrl.addListener(_onInputChanged);
    unawaited(_initStore());
  }

  void _onInputChanged() {
    if (_effectiveOwnerUserId.isEmpty) return;
    FriendsChatService.instance.setTyping(
      userId: _effectiveOwnerUserId,
      isTyping: _inputCtrl.text.trim().isNotEmpty,
    );
  }

  @override
  void dispose() {
    _inputCtrl.removeListener(_onInputChanged);
    if (_effectiveOwnerUserId.isNotEmpty) {
      FriendsChatService.instance.setTyping(
        userId: _effectiveOwnerUserId,
        isTyping: false,
      );
    }
    _sub?.cancel();
    _typingSub?.cancel();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  dynamic _readDynamicProp(dynamic obj, List<String> names) {
    if (obj == null) return null;
    for (final name in names) {
      try {
        final dyn = obj as dynamic;
        switch (name) {
          case 'id':
            final v = dyn.id;
            if (v != null) return v;
            break;
          case 'userId':
            final v = dyn.userId;
            if (v != null) return v;
            break;
          case 'code':
            final v = dyn.code;
            if (v != null) return v;
            break;
          case 'name':
            final v = dyn.name;
            if (v != null) return v;
            break;
          case 'displayName':
            final v = dyn.displayName;
            if (v != null) return v;
            break;
        }
      } catch (_) {}
    }
    return null;
  }

  void _hydrateSession() {
    final s = widget.session;
    final oId =
        (widget.ownerUserId ?? s['ownerUserId'] ?? s['myUserId'] ?? '')
            .toString()
            .trim();
    final oName =
        (widget.ownerName ?? s['ownerName'] ?? s['myDisplayName'] ?? '')
            .toString()
            .trim();

    String fId = (widget.friendUserId ??
            s['friendUserId'] ??
            s['friendId'] ??
            s['id'] ??
            '')
        .toString()
        .trim();
    String fName =
        (widget.friendName ?? s['friendName'] ?? s['name'] ?? '')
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
    } else if (widget.friend != null) {
      if (fId.isEmpty) {
        fId = (_readDynamicProp(widget.friend, ['id', 'userId', 'code']) ?? '')
            .toString()
            .trim();
      }
      if (fName.isEmpty) {
        fName =
            (_readDynamicProp(widget.friend, ['name', 'displayName']) ?? '')
                .toString()
                .trim();
      }
    }

    final pin =
        (widget.openedPin ?? s['openedPin'] ?? s['accountPin'] ?? '')
            .toString()
            .trim();

    if (oId.isNotEmpty) _ownerUserId = oId.toUpperCase();
    if (oName.isNotEmpty) _ownerName = oName;
    if (fId.isNotEmpty) _friendUserId = fId.toUpperCase();
    if (fName.isNotEmpty) _friendName = fName;
    if (pin.isNotEmpty) _openedPin = pin;

    if (widget.allowMessages is bool) {
      _messagesAllowed = widget.allowMessages as bool;
    } else if (s['allowMessages'] is bool) {
      _messagesAllowed = s['allowMessages'] as bool;
    } else {
      _messagesAllowed = true;
    }
  }

  Future<void> _initStore() async {
    await FriendsChatService.instance.ensureLoaded();
    final synced = await FriendsChatService.instance.syncFromAccountService();
    if (synced != null) {
      if (_ownerUserId.isEmpty) _ownerUserId = synced.userId;
      if (_ownerName.isEmpty) _ownerName = synced.displayName;
    }
    if (!mounted) return;
    setState(() => _loading = false);
    _refreshThread();
  }

  void _refreshThread() {
    if (!mounted) return;
    final items = FriendsChatService.instance.messagesForPair(
      ownerUserId: _effectiveOwnerUserId,
      friendUserId: _effectiveFriendUserId,
    );
    setState(() => _thread = items);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      if (maxExtent > 0) {
        unawaited(
          _scrollCtrl.animateTo(
            maxExtent,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  String _formatReplyLabel(ChatMessageEntry target) {
    final rawWho = target.isOutgoing ? _effectiveOwnerName : target.senderName;
    final cleanWho = rawWho.trim();
    final labelName = cleanWho.isNotEmpty
        ? cleanWho
        : (target.isOutgoing ? 'صاحب الحساب' : _effectiveFriendName);
    return 'رد على $labelName';
  }

  Future<void> _showMessageActions(ChatMessageEntry msg) async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.copy, color: _cyanAccent),
                  title: const Text(
                    'نسخ',
                    style: TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    unawaited(Clipboard.setData(ClipboardData(text: msg.text)));
                    Navigator.of(sheetCtx).pop();
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('تم نسخ النص'),
                          duration: Duration(seconds: 1),
                        ),
                      );
                    }
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.reply, color: _royalBlue),
                  title: const Text(
                    'رد',
                    style: TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    if (mounted) setState(() => _replyingTo = msg);
                  },
                ),
                ListTile(
                  leading:
                      const Icon(Icons.delete_outline, color: Colors.redAccent),
                  title: const Text(
                    'حذف الرسالة',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(
                      FriendsChatService.instance.deleteMessage(msg.id),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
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
    if (_effectiveOwnerUserId.isNotEmpty) {
      FriendsChatService.instance.setTyping(
        userId: _effectiveOwnerUserId,
        isTyping: false,
      );
    }
    if (mounted) setState(() => _replyingTo = null);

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

  Future<void> _confirmClearThread() async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text(
            'تفريغ المحادثة',
            style: TextStyle(color: Colors.white),
          ),
          content: const Text(
            'هل أنت متأكد من حذف جميع الرسائل في هذه المحادثة؟',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('إلغاء'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: const Text(
                'حذف',
                style: TextStyle(color: Colors.redAccent),
              ),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      await FriendsChatService.instance.clearThread(
        ownerUserId: _effectiveOwnerUserId,
        friendUserId: _effectiveFriendUserId,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final upperBlockedList = (widget.blockedUsers ?? const [])
        .map((e) => (e ?? '').toString().trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final blockedNow =
        FriendsChatService.instance.isBlocked(_effectiveFriendUserId) ||
            (_effectiveFriendUserId.isNotEmpty &&
                upperBlockedList.contains(_effectiveFriendUserId));
    final canChat = _messagesAllowed && !blockedNow;

    final subtitleText = _friendTyping
        ? 'يكتب الآن...'
        : (_effectiveFriendUserId.isNotEmpty && _effectiveOwnerUserId.isNotEmpty
            ? '$_effectiveFriendUserId - $_effectiveOwnerUserId'
            : (_effectiveFriendUserId.isNotEmpty
                ? _effectiveFriendUserId
                : _effectiveOwnerUserId));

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
              if (subtitleText.isNotEmpty)
                Text(
                  subtitleText,
                  style: const TextStyle(
                    color: _cyanAccent,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
          actions: [
            if (_effectiveFriendUserId.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.delete_sweep, color: Colors.white70),
                tooltip: 'تفريغ المحادثة',
                onPressed: () => unawaited(_confirmClearThread()),
              ),
          ],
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
                                  onLongPress: () =>
                                      unawaited(_showMessageActions(msg)),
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
                                            ? _cyanAccent
                                                .withValues(alpha: 0.3)
                                            : Colors.white12,
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (msg.replyToText != null &&
                                            msg.replyToText!
                                                .trim()
                                                .isNotEmpty)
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
                                        if (outgoing) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            messageStatusLabel(msg.status),
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 10,
                                            ),
                                          ),
                                        ],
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
                          const Icon(Icons.reply, color: _cyanAccent, size: 18),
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
                            onPressed: () {
                              if (mounted) setState(() => _replyingTo = null);
                            },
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
