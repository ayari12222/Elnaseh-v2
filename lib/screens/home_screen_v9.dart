import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'radar_screen.dart';
import 'upload_screen.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});
  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  int _currentIndex = 0;
  String _selectedCategory = 'الكل';
  final PageController _pageController = PageController();
  bool _isSosActive = false;
  final AudioPlayer _audioPlayer = AudioPlayer();
  List<Map<String, dynamic>> _localPosts = [];
  List<String> _categories = ['الكل', 'عاجل', 'معلومات', 'تحذير'];

  @override
  void initState() {
    super.initState();
    _loadLocalPosts();
  }

  Future<void> _loadLocalPosts() async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> savedPosts = prefs.getStringList('local_posts') ?? [];
    setState(() {
      _localPosts = savedPosts.map((e) => jsonDecode(e) as Map<String, dynamic>).toList();
      _localPosts.sort((a, b) => b['createdAt'].compareTo(a['createdAt']));
    });
  }

  Future<void> _toggleSos() async {
    if (!_isSosActive) {
      try { await TorchLight.enableTorch(); } catch (e) {}
      try { await _audioPlayer.play(UrlSource('https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3')); } catch (e) {}
      setState(() => _isSosActive = true);
    } else {
      try { await TorchLight.disableTorch(); } catch (e) {}
      try { await _audioPlayer.stop(); } catch (e) {}
      setState(() => _isSosActive = false);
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
          itemBuilder: (context) => _categories.map((cat) => PopupMenuItem(value: cat, child: Text(cat))).toList(),
        ),
        title: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildCircleIcon(Icons.shield, Colors.blueAccent, () {}),
            _buildCircleIcon(Icons.warning, Colors.redAccent, _toggleSos),
            _buildCircleIcon(Icons.radar, Colors.white, () { Navigator.push(context, MaterialPageRoute(builder: (context) => const RadarScreen())); }),
            _buildCircleIcon(FontAwesomeIcons.bluetoothB, Colors.blue, () {}),
            _buildCircleIcon(Icons.notifications, Colors.white, () {}),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_circle, color: Colors.cyanAccent, size: 30),
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (context) => const UploadScreen()));
              _loadLocalPosts(); // إعادة تحميل المنشورات بعد النشر
            },
          ),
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
          _localPosts.isEmpty
              ? const Center(child: Text('لا توجد منشورات. اضغط + للإضافة.', style: TextStyle(color: Colors.white)))
              : PageView.builder(
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  itemCount: _localPosts.length,
                  itemBuilder: (context, index) {
                    final post = _localPosts[index];
                    return _buildPost(post);
                  },
                ),
          Positioned(
            left: 20,
            top: 0,
            bottom: 0,
            child: Center(
              child: FloatingActionButton(
                onPressed: _toggleSos,
                backgroundColor: _isSosActive ? Colors.green : const Color(0xFFD32F2F),
                child: Container(
                  width: 70, height: 70,
                  decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: _isSosActive ? [Colors.greenAccent, Colors.green] : [Colors.redAccent, const Color(0xFFB71C1C)])),
                  child: Center(child: Text(_isSosActive ? 'إيقاف' : 'SOS', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 20))),
                ),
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
        decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [color.withOpacity(0.6), Colors.black.withOpacity(0.8)]), border: Border.all(color: Colors.white.withOpacity(0.3))),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }

  Widget _buildPost(Map<String, dynamic> post) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // عرض الصورة
        if (post['imagePath'] != null)
          Image.file(File(post['imagePath']), fit: BoxFit.cover)
        else
          Container(color: Colors.black),

        // التدرج اللوني (لتحسين قراءة النص)
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.center,
              colors: [Colors.black.withOpacity(0.8), Colors.transparent],
            ),
          ),
        ),

        // النص
        Positioned(
          bottom: 20,
          left: 16,
          right: 80,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(4)),
                child: Text(post['tag'] ?? 'عام', style: const TextStyle(color: Colors.white, fontSize: 12)),
              ),
              const SizedBox(height: 8),
              Text('الناصح الرسمي', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
              const SizedBox(height: 8),
              Text(post['text'] ?? '', style: const TextStyle(color: Colors.white, fontSize: 16)),
            ],
          ),
        ),

        // أزرار التفاعل
        Positioned(
          bottom: 20,
          right: 16,
          child: Column(
            children: [
              _buildActionButton(Icons.favorite, '0', Colors.red),
              const SizedBox(height: 16),
              _buildActionButton(Icons.comment, '0', Colors.white),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => Share.share(post['text'] ?? ''),
                child: _buildActionButton(Icons.share, 'مشاركة', Colors.white),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionButton(IconData icon, String label, Color color) {
    return Column(
      children: [
        Icon(icon, color: color, size: 32),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
      ],
    );
  }
}
