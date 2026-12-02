import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'radar_screen.dart';
import '../post_studio_screen.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});
  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  static const String _sosSoundAsset = 'war-alarm-sound-long.mp3';
  static const String _radioFreqsKey = 'elnaseh_user_radio_freqs_v1';
  static const String _activeRadioIndexKey = 'elnaseh_active_radio_idx_v1';
  static const String _postDraftKey = 'elnaseh_post_draft_v1';

  int _currentIndex = 0;
  String _selectedCategory = 'الكل';
  final PageController _pageController = PageController();
  bool _isSosActive = false;
  bool _isFlashOn = false;
  bool _isTogglingSos = false;
  bool _isRadioActive = false;
  bool _hasSavedDraft = false;

  List<String> _radioFrequencies = ['88.5 FM', '94.2 FM', '101.8 FM'];
  int _activeRadioIndex = 0;

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final AudioPlayer _audioPlayer = AudioPlayer();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<String> _dynamicCategories = ['الكل'];

  bool _isAdmin = false;
  final String _adminCode = "Abiromri2014";

  @override
  void initState() {
    super.initState();
    _fetchCategories();
    _loadRadioSettings();
    _checkDraftStatus();
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    _pageController.dispose();
    _audioPlayer.dispose();
    TorchLight.disableTorch().catchError((_) {});
    Vibration.cancel().catchError((_) {});
    super.dispose();
  }

  Future<void> _checkDraftStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawDraft = prefs.getString(_postDraftKey);
      bool found = false;
      if (rawDraft != null && rawDraft.trim().isNotEmpty) {
        final decoded = jsonDecode(rawDraft);
        if (decoded is Map) {
          final content = (decoded['content'] ?? '').toString().trim();
          final title = (decoded['title'] ?? '').toString().trim();
          final imageUrl = (decoded['image_url'] ?? '').toString().trim();
          found = content.isNotEmpty || title.isNotEmpty || imageUrl.isNotEmpty;
        }
      }
      if (mounted) {
        setState(() => _hasSavedDraft = found);
      }
    } catch (_) {}
  }

  Future<void> _openPostStudio() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const PostStudioScreen()),
    );
    await _checkDraftStatus();
  }

  Future<void> _deletePost(Map<String, dynamic> post) async {
    final String? postId = post['id']?.toString();
    if (postId == null || postId.isEmpty) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text(
            'حذف المنشور',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'هل أنت متأكد من حذف هذا المنشور نهائياً؟',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD32F2F),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    try {
      await _firestore.collection('announcements').doc(postId).delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('🗑️ تم حذف المنشور بنجاح'),
            backgroundColor: Color(0xFF1E1E1E),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('تعذر حذف المنشور: $e'),
            backgroundColor: const Color(0xFFD32F2F),
          ),
        );
      }
    }
  }

  Future<void> _loadRadioSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedList = prefs.getStringList(_radioFreqsKey);
      final savedIndex = prefs.getInt(_activeRadioIndexKey);
      if (mounted) {
        setState(() {
          if (savedList != null && savedList.length == 3) {
            _radioFrequencies = savedList;
          }
          if (savedIndex != null && savedIndex >= 0 && savedIndex < 3) {
            _activeRadioIndex = savedIndex;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _saveRadioSettings(List<String> freqs, int activeIdx) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_radioFreqsKey, freqs);
      await prefs.setInt(_activeRadioIndexKey, activeIdx);
    } catch (_) {}
  }

  Future<void> _fetchCategories() async {
    try {
      final QuerySnapshot snapshot =
          await _firestore.collection('categories').orderBy('createdAt').get();
      final List<String> fetchedCats = ['الكل'];
      for (var doc in snapshot.docs) {
        final data = doc.data() as Map<String, dynamic>?;
        if (data != null && data['name'] != null) {
          fetchedCats.add(data['name'].toString());
        }
      }
      if (mounted) {
        setState(() => _dynamicCategories = fetchedCats);
      }
    } catch (e) {
      debugPrint("Categories Error: $e");
    }
  }

  void _showAdminLoginDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          '🔐 دخول الناشرين',
          style: TextStyle(color: Colors.cyanAccent),
        ),
        content: TextField(
          controller: controller,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(hintText: 'أدخل الرمز السري'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (controller.text.trim() == _adminCode) {
                setState(() => _isAdmin = true);
                Navigator.pop(ctx);
                await _checkDraftStatus();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('✅ تم تفعيل وضع النشر والحذف!'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              } else {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('❌ رمز خاطئ!'),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            },
            child: const Text('دخول'),
          ),
        ],
      ),
    );
  }

  void _startFlashLoop() {
    _flashTimer?.cancel();
    _flashTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (!_isSosActive) return;
      try {
        if (_isFlashOn) {
          await TorchLight.disableTorch();
          _isFlashOn = false;
        } else {
          await TorchLight.enableTorch();
          _isFlashOn = true;
        }
      } catch (_) {}
    });
  }

  Future<void> _pulseVibration() async {
    if (!_isSosActive) return;
    try {
      await Vibration.vibrate(duration: 850);
    } catch (_) {}
  }

  void _startVibrationLoop() {
    _vibrationTimer?.cancel();
    _pulseVibration();
    _vibrationTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
      if (!_isSosActive) return;
      _pulseVibration();
    });
  }

  Future<void> _toggleSos() async {
    if (_isTogglingSos) return;
    _isTogglingSos = true;

    try {
      if (!_isSosActive) {
        if (mounted) setState(() => _isSosActive = true);

        try {
          await _audioPlayer.stop();
          await _audioPlayer.setReleaseMode(ReleaseMode.loop);
          await _audioPlayer.setVolume(1.0);
          await _audioPlayer.play(AssetSource(_sosSoundAsset));
        } catch (_) {}

        _startVibrationLoop();
        _startFlashLoop();
      } else {
        _flashTimer?.cancel();
        _flashTimer = null;

        _vibrationTimer?.cancel();
        _vibrationTimer = null;

        try {
          await _audioPlayer.stop();
        } catch (_) {}

        try {
          await Vibration.cancel();
        } catch (_) {}

        try {
          await TorchLight.disableTorch();
        } catch (_) {}

        _isFlashOn = false;

        if (mounted) setState(() => _isSosActive = false);
      }
    } finally {
      _isTogglingSos = false;
    }
  }

  void _openRadioModal() {
    final controllers = List.generate(
      3,
      (i) => TextEditingController(text: _radioFrequencies[i]),
    );
    int tempSelected = _activeRadioIndex;
    bool tempActive = _isRadioActive;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  18,
                  18,
                  18,
                  MediaQuery.of(context).viewInsets.bottom + 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.radio, color: Color(0xFF1E88E5), size: 26),
                            SizedBox(width: 8),
                            Text(
                              'اختيار الإذاعات / الموجات (3)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        Switch(
                          value: tempActive,
                          activeColor: const Color(0xFF1E88E5),
                          onChanged: (val) => setModalState(() => tempActive = val),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'اكتب اسم الإذاعة أو الموجة واختر الإذاعة التي تريد أن تظهر لك:',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                    const SizedBox(height: 14),
                    ...List.generate(3, (index) {
                      final isChosen = tempSelected == index;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF121212),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isChosen
                                ? const Color(0xFF1E88E5)
                                : Colors.white12,
                            width: isChosen ? 1.6 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Radio<int>(
                              value: index,
                              groupValue: tempSelected,
                              activeColor: const Color(0xFF1E88E5),
                              onChanged: (val) {
                                if (val != null) {
                                  setModalState(() {
                                    tempSelected = val;
                                    tempActive = true;
                                  });
                                }
                              },
                            ),
                            Text(
                              'إذاعة ${index + 1}',
                              style: TextStyle(
                                color: isChosen
                                    ? const Color(0xFF1E88E5)
                                    : Colors.white70,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: controllers[index],
                                onChanged: (_) {
                                  if (!tempActive) {
                                    setModalState(() {
                                      tempSelected = index;
                                      tempActive = true;
                                    });
                                  }
                                },
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                                decoration: const InputDecoration(
                                  isDense: true,
                                  hintText: 'اكتب اسم الإذاعة أو الموجة...',
                                  hintStyle: TextStyle(color: Colors.white38),
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1E88E5),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.check_circle),
                        label: const Text(
                          'حفظ الاختيار',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: () async {
                          final updated = List.generate(3, (i) {
                            final txt = controllers[i].text.trim();
                            return txt.isEmpty ? _radioFrequencies[i] : txt;
                          });
                          setState(() {
                            _radioFrequencies = updated;
                            _activeRadioIndex = tempSelected;
                            _isRadioActive = tempActive;
                          });
                          await _saveRadioSettings(updated, tempSelected);
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  tempActive
                                      ? '📻 الإذاعة المختارة: ${updated[tempSelected]}'
                                      : '📻 تم حفظ الإذاعات الـ 3',
                                ),
                                backgroundColor: const Color(0xFF1E88E5),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showComments(Map<String, dynamic> post) {
    final TextEditingController commentController = TextEditingController();
    final List<dynamic> comments = List<dynamic>.from(post['comments_list'] ?? []);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: Container(
                height: MediaQuery.of(context).size.height * 0.6,
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text(
                      'التعليقات',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Divider(color: Colors.grey),
                    Expanded(
                      child: comments.isEmpty
                          ? const Center(
                              child: Text(
                                'لا توجد تعليقات بعد',
                                style: TextStyle(color: Colors.grey),
                              ),
                            )
                          : ListView.builder(
                              itemCount: comments.length,
                              itemBuilder: (context, index) {
                                return ListTile(
                                  leading: const Icon(
                                    Icons.person,
                                    color: Colors.cyanAccent,
                                  ),
                                  title: Text(
                                    comments[index].toString(),
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                );
                              },
                            ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: commentController,
                            style: const TextStyle(color: Colors.white),
                            decoration: const InputDecoration(
                              hintText: 'أضف تعليقاً...',
                              hintStyle: TextStyle(color: Colors.grey),
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: Color(0xFF121212),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.send, color: Colors.cyanAccent),
                          onPressed: () async {
                            final text = commentController.text.trim();
                            if (text.isNotEmpty) {
                              await _firestore
                                  .collection('announcements')
                                  .doc(post['id'])
                                  .update({
                                'comments_list': FieldValue.arrayUnion([text]),
                                'comments': FieldValue.increment(1),
                              });
                              setModalState(() {
                                comments.add(text);
                                commentController.clear();
                              });
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Uint8List? _decodeBase64Image(dynamic rawImage) {
    if (rawImage == null) return null;
    final String str = rawImage.toString().trim();
    if (str.isEmpty) return null;
    try {
      final String cleanBase64 = str.contains(',') ? str.split(',').last : str;
      return base64Decode(cleanBase64);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E1E1E),
        leading: PopupMenuButton<String>(
          icon: const Icon(Icons.menu, color: Colors.white),
          onSelected: (value) => setState(() => _selectedCategory = value),
          itemBuilder: (context) => _dynamicCategories
              .map((cat) => PopupMenuItem(value: cat, child: Text(cat)))
              .toList(),
        ),
        title: GestureDetector(
          onLongPress: _showAdminLoginDialog,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildCircleIcon(Icons.shield, Colors.blueAccent, () {}),
              _buildCircleIcon(Icons.warning, Colors.redAccent, _toggleSos),
              _buildCircleIcon(Icons.radar, Colors.white, () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (context) => const RadarScreen()),
                );
              }),
              _buildCircleIcon(FontAwesomeIcons.bluetoothB, Colors.blue, () {}),
              _buildCircleIcon(Icons.notifications, Colors.white, () {}),
            ],
          ),
        ),
        actions: [
          if (_isAdmin) ...[
            IconButton(
              tooltip: 'المسودة',
              icon: Icon(
                Icons.drafts,
                color: _hasSavedDraft ? Colors.amberAccent : Colors.white70,
                size: 26,
              ),
              onPressed: _openPostStudio,
            ),
            IconButton(
              tooltip: 'نشر جديد',
              icon: const Icon(
                Icons.add_circle,
                color: Colors.cyanAccent,
                size: 30,
              ),
              onPressed: _openPostStudio,
            ),
          ],
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
        backgroundColor: const Color(0xFF1E1E1E),
        selectedItemColor: const Color(0xFF1E88E5),
        unselectedItemColor: Colors.grey,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.campaign), label: 'المنشورات'),
          BottomNavigationBarItem(icon: Icon(Icons.chat), label: 'الدردشة'),
          BottomNavigationBarItem(icon: Icon(Icons.devices), label: 'الأجهزة'),
        ],
      ),
      body: Stack(
        children: [
          StreamBuilder<QuerySnapshot>(
            stream: _firestore
                .collection('announcements')
                .orderBy('created_at', descending: true)
                .snapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: Colors.cyanAccent),
                );
              }
              if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                return const Center(
                  child: Text(
                    'لا توجد منشورات',
                    style: TextStyle(color: Colors.white),
                  ),
                );
              }

              final filteredDocs = snapshot.data!.docs.where((doc) {
                if (_selectedCategory == 'الكل') return true;
                final data = doc.data() as Map<String, dynamic>;
                return (data['tag'] ?? 'الكل').toString() == _selectedCategory;
              }).toList();

              if (filteredDocs.isEmpty) {
                return const Center(
                  child: Text(
                    'لا توجد منشورات في هذا القسم',
                    style: TextStyle(color: Colors.white),
                  ),
                );
              }

              return PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                itemCount: filteredDocs.length,
                itemBuilder: (context, index) {
                  final post =
                      filteredDocs[index].data() as Map<String, dynamic>;
                  post['id'] = filteredDocs[index].id;
                  return _buildPost(post);
                },
              );
            },
          ),
          if (_isRadioActive)
            Positioned(
              top: 10,
              left: 86,
              right: 72,
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: GestureDetector(
                  onTap: _openRadioModal,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E).withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: const Color(0xFF1E88E5),
                        width: 1.2,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.radio,
                          color: Colors.cyanAccent,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'الإذاعة المختارة: ${_radioFrequencies[_activeRadioIndex]}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () => setState(() => _isRadioActive = false),
                          child: const Icon(
                            Icons.close,
                            color: Colors.white70,
                            size: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            left: 14,
            top: 0,
            bottom: 0,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FloatingActionButton(
                    heroTag: 'sos_btn',
                    onPressed: _toggleSos,
                    backgroundColor:
                        _isSosActive ? Colors.green : const Color(0xFFD32F2F),
                    child: Container(
                      width: 70,
                      height: 70,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: _isSosActive
                              ? [Colors.greenAccent, Colors.green]
                              : [Colors.redAccent, const Color(0xFFB71C1C)],
                        ),
                      ),
                      child: Center(
                        child: Text(
                          _isSosActive ? 'إيقاف' : 'SOS',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                            fontSize: 20,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  GestureDetector(
                    onTap: _openRadioModal,
                    child: Container(
                      width: 58,
                      height: 58,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isRadioActive
                            ? const Color(0xFF1E88E5)
                            : const Color(0xFF1E1E1E),
                        border: Border.all(
                          color: _isRadioActive
                              ? Colors.cyanAccent
                              : Colors.white24,
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.55),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.radio,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _isRadioActive
                                ? _radioFrequencies[_activeRadioIndex]
                                : 'راديو',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCircleIcon(IconData icon, Color color, VoidCallback onPressed) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: [
              color.withValues(alpha: 0.6),
              Colors.black.withValues(alpha: 0.8),
            ],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }

  Widget _buildPost(Map<String, dynamic> post) {
    final Uint8List? base64Bytes = _decodeBase64Image(post['image']);
    final String imageUrl = (post['image_url'] ?? '').toString().trim();

    Widget rawImage;
    if (imageUrl.isNotEmpty) {
      rawImage = Image.network(
        imageUrl,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => base64Bytes != null
            ? Image.memory(
                base64Bytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                filterQuality: FilterQuality.high,
              )
            : const Icon(Icons.broken_image, color: Colors.white54, size: 48),
      );
    } else if (base64Bytes != null) {
      rawImage = Image.memory(
        base64Bytes,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.high,
      );
    } else {
      rawImage = const Icon(
        Icons.image_not_supported,
        color: Colors.white38,
        size: 48,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0xFF121212)),
        Padding(
          padding: const EdgeInsets.fromLTRB(86, 8, 68, 8),
          child: SizedBox.expand(child: rawImage),
        ),
        Positioned(
          bottom: 20,
          right: 14,
          child: Column(
            children: [
              GestureDetector(
                onTap: () async {
                  await _firestore
                      .collection('announcements')
                      .doc(post['id'])
                      .update({'likes': FieldValue.increment(1)});
                },
                child: _buildActionButton(
                  Icons.favorite,
                  (post['likes'] ?? 0).toString(),
                  Colors.red,
                ),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => _showComments(post),
                child: _buildActionButton(
                  Icons.comment,
                  (post['comments'] ?? 0).toString(),
                  Colors.white,
                ),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => Share.share(post['content'] ?? ''),
                child: _buildActionButton(Icons.share, 'مشاركة', Colors.white),
              ),
              if (_isAdmin) ...[
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: () => _deletePost(post),
                  child: _buildActionButton(
                    Icons.delete_forever,
                    'حذف',
                    Colors.redAccent,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionButton(IconData icon, String label, Color color) {
    return Column(
      children: [
        Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 10,
                spreadRadius: 2,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(
            icon,
            color: color,
            size: 35,
            shadows: const [Shadow(color: Colors.black, blurRadius: 5)],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.bold,
            shadows: [Shadow(color: Colors.black, blurRadius: 5)],
          ),
        ),
      ],
    );
  }
}
