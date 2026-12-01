import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'radar_screen.dart';       
import '../post_studio_screen.dart'; 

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
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<String> _dynamicCategories = ['الكل'];
  
  bool _isAdmin = false;
  final String _adminCode = "ELNASEH2026";

  @override
  void initState() {
    super.initState();
    _fetchCategories();
  }

  Future<void> _fetchCategories() async {
    try {
      QuerySnapshot snapshot = await _firestore.collection('categories').orderBy('createdAt').get();
      List<String> fetchedCats = ['الكل'];
      for (var doc in snapshot.docs) fetchedCats.add(doc['name']);
      setState(() => _dynamicCategories = fetchedCats);
    } catch (e) { print("Error: $e"); }
  }

  void _showAdminLoginDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('🔐 دخول الناشرين', style: TextStyle(color: Colors.cyanAccent)),
        content: TextField(
          controller: controller,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(hintText: 'أدخل الرمز السري'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () {
              if (controller.text.trim() == _adminCode) {
                setState(() => _isAdmin = true);
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('✅ تم تفعيل وضع النشر!'), backgroundColor: Colors.green),
                );
              } else {
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('❌ رمز خاطئ!'), backgroundColor: Colors.red),
                );
              }
            },
            child: const Text('دخول'),
          ),
        ],
      ),
    );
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

  void _showComments(Map<String, dynamic> post) {
    final TextEditingController _commentController = TextEditingController();
    List<dynamic> comments = post['comments_list'] ?? [];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
              child: Container(
                height: MediaQuery.of(context).size.height * 0.6,
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const Text('التعليقات', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                    const Divider(color: Colors.grey),
                    Expanded(
                      child: comments.isEmpty
                          ? const Center(child: Text('لا توجد تعليقات بعد', style: TextStyle(color: Colors.grey)))
                          : ListView.builder(
                              itemCount: comments.length,
                              itemBuilder: (context, index) {
                                return ListTile(
                                  leading: const Icon(Icons.person, color: Colors.cyanAccent),
                                  title: Text(comments[index], style: const TextStyle(color: Colors.white)),
                                );
                              },
                            ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _commentController,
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
                            if (_commentController.text.trim().isNotEmpty) {
                              await FirebaseFirestore.instance.collection('announcements').doc(post['id']).update({
                                'comments_list': FieldValue.arrayUnion([_commentController.text.trim()]),
                                'comments': FieldValue.increment(1),
                              });
                              setState(() {
                                comments.add(_commentController.text.trim());
                                _commentController.clear();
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E1E1E),
        leading: PopupMenuButton<String>(
          icon: const Icon(Icons.menu, color: Colors.white),
          onSelected: (value) => setState(() => _selectedCategory = value),
          itemBuilder: (context) => _dynamicCategories.map((cat) => PopupMenuItem(value: cat, child: Text(cat))).toList(),
        ),
        title: GestureDetector(
          onLongPress: _showAdminLoginDialog,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildCircleIcon(Icons.shield, Colors.blueAccent, () {}),
              _buildCircleIcon(Icons.warning, Colors.redAccent, _toggleSos),
              _buildCircleIcon(Icons.radar, Colors.white, () { Navigator.push(context, MaterialPageRoute(builder: (context) => const RadarScreen())); }),
              _buildCircleIcon(FontAwesomeIcons.bluetoothB, Colors.blue, () {}),
              _buildCircleIcon(Icons.notifications, Colors.white, () {}),
            ],
          ),
        ),
        actions: [
          if (_isAdmin) 
            IconButton(
              icon: const Icon(Icons.add_circle, color: Colors.cyanAccent, size: 30),
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(builder: (context) => const PostStudioScreen()));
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
          StreamBuilder<QuerySnapshot>(
            stream: _selectedCategory == 'الكل'
                ? _firestore.collection('announcements').orderBy('created_at', descending: true).snapshots()
                : _firestore.collection('announcements').where('tag', isEqualTo: _selectedCategory).orderBy('created_at', descending: true).snapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator(color: Colors.cyanAccent));
              if (!snapshot.hasData || snapshot.data!.docs.isEmpty) return const Center(child: Text('لا توجد منشورات', style: TextStyle(color: Colors.white)));
              var posts = snapshot.data!.docs;
              return PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                itemCount: posts.length,
                itemBuilder: (context, index) {
                  var post = posts[index].data() as Map<String, dynamic>;
                  post['id'] = posts[index].id;
                  return _buildPost(post);
                },
              );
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
        if (post['image_url'] != null && post['image_url'].toString().isNotEmpty)
          Image.network(
            post['image_url'],
            fit: BoxFit.cover,
          )
        else
          Container(color: Colors.black),
        
        Positioned(
          bottom: 20, right: 16,
          child: Column(
            children: [
              GestureDetector(
                onTap: () async {
                  await FirebaseFirestore.instance.collection('announcements').doc(post['id']).update({'likes': (post['likes'] ?? 0) + 1});
                  setState(() {});
                },
                child: _buildActionButton(Icons.favorite, (post['likes'] ?? 0).toString(), Colors.red),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => _showComments(post),
                child: _buildActionButton(Icons.comment, (post['comments'] ?? 0).toString(), Colors.white),
              ),
              const SizedBox(height: 16),
              GestureDetector(onTap: () => Share.share(post['content'] ?? ''), child: _buildActionButton(Icons.share, 'مشاركة', Colors.white)),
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
          decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.5), blurRadius: 10, spreadRadius: 2, offset: const Offset(0, 4))]),
          child: Icon(icon, color: color, size: 35, shadows: [Shadow(color: Colors.black.withOpacity(0.8), blurRadius: 5)]),
        ),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold, shadows: [Shadow(color: Colors.black, blurRadius: 5)])),
      ],
    );
  }
}
