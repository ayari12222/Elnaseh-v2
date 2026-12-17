import 'dart:async';

/// نموذج الرسالة داخل Mesh
class MeshMessage {
  final String type;
  final String fromId;
  final String fromName;
  final String text;
  final String timestamp;
  final String? messageId;

  const MeshMessage({
    required this.type,
    required this.fromId,
    required this.fromName,
    required this.text,
    required this.timestamp,
    this.messageId,
  });

  Map<String, dynamic> toMap() => {
        'type': type,
        'fromId': fromId,
        'fromName': fromName,
        'text': text,
        'timestamp': timestamp,
        if (messageId != null) 'messageId': messageId,
      };
}

/// خدمة Mesh — نسخة هيكلية متوافقة مع بقية الكود
class MeshService {
  MeshService._();
  static final MeshService instance = MeshService._();

  final _messagesController = StreamController<MeshMessage>.broadcast();
  final _chatController = StreamController<MeshMessage>.broadcast();

  bool _running = false;
  String _accountId = '';
  String _accountName = '';

  Stream<MeshMessage> get messages => _messagesController.stream;
  Stream<MeshMessage> get chatMessages => _chatController.stream;
  bool get isRunning => _running;

  Future<void> updateIdentity({
    required String accountId,
    required String accountName,
  }) async {
    _accountId = accountId;
    _accountName = accountName;
  }

  Future<void> start() async {
    if (_running) return;
    _running = true;
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
  }

  Future<void> broadcastPresence() async {
    if (!_running) return;
  }

  Future<bool> sendChat({
    required String peerId,
    required String peerName,
    required String text,
    String? messageId,
  }) async {
    if (!_running) return false;
    return true;
  }

  Future<bool> sendFriendRequest({
    required String peerId,
    required String peerName,
  }) async {
    if (!_running) return false;
    return true;
  }

  void dispose() {
    _messagesController.close();
    _chatController.close();
  }
}
