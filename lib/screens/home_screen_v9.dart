import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_fonts/google_fonts.dart';
import 'radar_screen.dart';
import '../upload_screen.dart'; // ✅ المسار الصحيح

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});

  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  List<Map<String, dynamic>> _allPosts = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _fetchPosts();
  }

  Future<void> _fetchPosts() async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('announcements')
          .orderBy('createdAt', descending: true)
          .get();

      final fetchedPosts = snapshot.docs.map((doc) {
        final data = doc.data();
        return {
          'id': doc.id,
          'image': data['image_base64'],
          'content': data['content'] ?? '',
          'likes': data['likes'] ?? 0,
          'comments': data['comments'] ?? 0,
          'text_color': data['text_color'],
          'font_size': data['font_size'],
          'text_dx': data['text_dx'],
          'text_dy': data['text_dy'],
        };
      }).toList();

      if (mounted) {
        setState(() {
          _allPosts = fetchedPosts;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('المنصة الإعلامية'),
        actions: [
          // زر الرادار
          IconButton(
            icon: const Icon(Icons.radar),
            onPressed: () {
              Navigator.push(context, MaterialPageRoute(builder: (context) => const RadarScreen()));
            },
          ),
          // زر النشر (+)
          IconButton(
            icon: const Icon(Icons.add, color: Colors.cyanAccent),
            onPressed: () {
              Navigator.push(context, MaterialPageRoute(builder: (context) => const UploadScreen())).then((_) => _fetchPosts());
            },
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : PageView.builder(
              scrollDirection: Axis.vertical,
              itemCount: _allPosts.length,
              itemBuilder: (context, index) {
                final post = _allPosts[index];
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // 1. عرض الصورة
                    Image.memory(
                      base64Decode(post['image']),
                      fit: BoxFit.cover,
                    ),
                    // 2. عرض النص فوق الصورة
                    Positioned(
                      left: post['text_dx'] ?? 100,
                      top: post['text_dy'] ?? 200,
                      child: Text(
                        post['content'],
                        style: GoogleFonts.cairo(
                          color: post['text_color'] != null ? Color(post['text_color']) : Colors.white,
                          fontSize: (post['font_size'] ?? 24.0).toDouble(),
                          fontWeight: FontWeight.bold,
                          shadows: const [Shadow(color: Colors.black, blurRadius: 10)],
                        ),
                      ),
                    ),
                    // 3. أزرار التفاعل
                    Positioned(
                      bottom: 20, right: 16,
                      child: Column(
                        children: [
                          _buildActionButton(Icons.favorite, post['likes'].toString()),
                          const SizedBox(height: 16),
                          _buildActionButton(Icons.comment, post['comments'].toString()),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }

  Widget _buildActionButton(IconData icon, String label) {
    return Column(
      children: [
        Icon(icon, color: Colors.white, size: 35, shadows: const [Shadow(color: Colors.black, blurRadius: 5)]),
        const SizedBox(height: 4),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
      ],
    );
  }
}
