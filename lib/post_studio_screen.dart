import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class UploadScreen extends StatefulWidget {
  const UploadScreen({super.key});

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  final ImagePicker _picker = ImagePicker();
  File? _imageFile;
  final TextEditingController _textController = TextEditingController();
  String _selectedCategory = 'عاجل';
  bool _isUploading = false;
  bool _isEditingText = false; // حالة تحرير النص

  // إعدادات النص
  Color _textColor = Colors.white;
  Color _textBgColor = Colors.transparent;
  double _fontSize = 24.0;
  String _fontFamily = 'Cairo';
  bool _isBold = true;
  bool _hasShadow = true;
  bool _hasGlow = false;
  TextAlign _textAlign = TextAlign.center;
  Offset _textPosition = const Offset(100, 250);

  final List<String> _fonts = ['Cairo', 'Tajawal', 'Almarai', 'Changa', 'Amiri'];
  final List<String> _availableCategories = ['عاجل', 'معلومات', 'تحذير'];
  final List<Map<String, dynamic>> _styles = [
    {'name': 'Classic', 'color': Colors.white, 'bg': Colors.transparent, 'shadow': true},
    {'name': 'Elegance', 'color': Colors.amber, 'bg': Colors.transparent, 'shadow': true},
    {'name': 'Neon', 'color': Colors.cyanAccent, 'bg': Colors.transparent, 'shadow': false, 'glow': true},
    {'name': 'Retro', 'color': Colors.redAccent, 'bg': Colors.yellow, 'shadow': false},
  ];

  Future<void> _pickImage(ImageSource source) async {
    final XFile? pickedFile = await _picker.pickImage(source: source, imageQuality: 80);
    if (pickedFile != null) {
      setState(() => _imageFile = File(pickedFile.path));
    }
  }

  Future<String> _imageToBase64(File imageFile) async {
    final bytes = await imageFile.readAsBytes();
    return base64Encode(bytes);
  }

  Future<void> _publishPost() async {
    if (_imageFile == null) {
      _showError('الرجاء اختيار صورة أولاً');
      return;
    }
    if (_textController.text.trim().isEmpty) {
      _showError('الرجاء كتابة نص المنشور');
      return;
    }

    setState(() => _isUploading = true);

    try {
      final String base64Image = await _imageToBase64(_imageFile!);

      await FirebaseFirestore.instance.collection('announcements').add({
        'title': 'الناصح الرسمي',
        'content': _textController.text.trim(),
        'image_base64': base64Image,
        'tag': _selectedCategory,
        'likes': 0,
        'comments': 0,
        'createdAt': FieldValue.serverTimestamp(),
        'type': 'image',
        'text_color': _textColor.value,
        'text_bg_color': _textBgColor.value,
        'font_size': _fontSize,
        'font_family': _fontFamily,
        'is_bold': _isBold,
        'has_shadow': _hasShadow,
        'has_glow': _hasGlow,
        'text_align': _textAlign.index,
        'text_dx': _textPosition.dx,
        'text_dy': _textPosition.dy,
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم النشر بنجاح'), backgroundColor: Colors.green),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      _showError('فشل النشر: $e');
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }

  void _showColorPicker({required bool isBackground}) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text(isBackground ? 'Couleur de fond' : 'Couleur du texte', style: const TextStyle(color: Colors.white)),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: isBackground ? _textBgColor : _textColor,
            onColorChanged: (color) => setState(() {
              if (isBackground) {
                _textBgColor = color;
              } else {
                _textColor = color;
              }
            }),
            pickerAreaHeightPercent: 0.7,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Fermer', style: TextStyle(color: Colors.cyanAccent))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // 1. الصورة (خلفية كاملة)
          if (_imageFile != null)
            Positioned.fill(
              child: Image.file(_imageFile!, fit: BoxFit.cover),
            )
          else
            const Center(child: Text('Choisissez une image', style: TextStyle(color: Colors.white))),

          // 2. النص (قابل للسحب)
          if (_imageFile != null)
            Positioned(
              left: _textPosition.dx,
              top: _textPosition.dy,
              child: GestureDetector(
                onPanUpdate: (details) => setState(() {
                  _textPosition = Offset(_textPosition.dx + details.delta.dx, _textPosition.dy + details.delta.dy);
                }),
                onTap: () => setState(() => _isEditingText = true),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  decoration: BoxDecoration(
                    color: _textBgColor,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    _textController.text.isEmpty ? 'Écrivez ici...' : _textController.text,
                    textAlign: _textAlign,
                    style: GoogleFonts.getFont(
                      _fontFamily,
                      color: _textColor,
                      fontSize: _fontSize,
                      fontWeight: _isBold ? FontWeight.bold : FontWeight.normal,
                      shadows: _hasGlow
                          ? [Shadow(color: _textColor, blurRadius: 20)]
                          : (_hasShadow ? [const Shadow(color: Colors.black, blurRadius: 10)] : []),
                    ),
                  ),
                ),
              ),
            ),

          // 3. شريط الأدوات العلوي (مثل تيك توك)
          Positioned(
            top: 40,
            left: 20,
            right: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(context)),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.text_fields, color: Colors.white),
                      onPressed: () => setState(() => _isEditingText = !_isEditingText),
                    ),
                    IconButton(icon: const Icon(Icons.color_lens, color: Colors.white), onPressed: () => _showColorPicker(isBackground: false)),
                    IconButton(icon: const Icon(Icons.format_color_fill, color: Colors.white), onPressed: () => _showColorPicker(isBackground: true)),
                    IconButton(icon: const Icon(Icons.auto_awesome, color: Colors.white), onPressed: () => setState(() => _hasGlow = !_hasGlow)),
                    IconButton(icon: const Icon(Icons.format_align_center, color: Colors.white), onPressed: () { // ✅ تم الإصلاح
                      setState(() {
                        if (_textAlign == TextAlign.center) {
                          _textAlign = TextAlign.right;
                        } else if (_textAlign == TextAlign.right) {
                          _textAlign = TextAlign.left;
                        } else {
                          _textAlign = TextAlign.center;
                        }
                      });
                    }),
                  ],
                ),
                TextButton(
                  onPressed: _isUploading ? null : _publishPost,
                  child: _isUploading
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('Terminé', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),

          // 4. شريط الأدوات العمودي على اليمين (مثل تيك توك)
          Positioned(
            right: 10,
            top: 150,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildToolButton(
                  icon: Icons.text_fields,
                  color: Colors.white,
                  onPressed: () => setState(() => _isEditingText = !_isEditingText),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.image,
                  color: Colors.white,
                  onPressed: () => _pickImage(ImageSource.gallery),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.color_lens,
                  color: _textColor,
                  onPressed: () => _showColorPicker(isBackground: false),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.format_color_fill,
                  color: _textBgColor == Colors.transparent ? Colors.white : _textBgColor,
                  onPressed: () => _showColorPicker(isBackground: true),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.add_circle_outline,
                  color: Colors.white,
                  onPressed: () => setState(() => _fontSize += 2),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.remove_circle_outline,
                  color: Colors.white,
                  onPressed: () => setState(() => _fontSize -= 2),
                ),
                const SizedBox(height: 10),
                _buildToolButton(
                  icon: Icons.auto_awesome,
                  color: _hasGlow ? Colors.cyanAccent : Colors.white,
                  onPressed: () => setState(() => _hasGlow = !_hasGlow),
                ),
              ],
            ),
          ),

          // 5. شريط الأنماط (Classic, Elegance, Neon, Retro) في الأسفل
          Positioned(
            bottom: 20,
            left: 20,
            right: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: _styles.map((style) {
                return InkWell(
                  onTap: () {
                    setState(() {
                      _textColor = style['color'];
                      _textBgColor = style['bg'];
                      _hasShadow = style['shadow'] ?? false;
                      _hasGlow = style['glow'] ?? false;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.white),
                    ),
                    child: Text(style['name'], style: const TextStyle(color: Colors.white, fontSize: 12)),
                  ),
                );
              }).toList(),
            ),
          ),

          // 6. حقل النص (يظهر فقط عند تحرير النص)
          if (_isEditingText)
            Positioned(
              bottom: 100,
              left: 16,
              right: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: TextField(
                  controller: _textController,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white),
                  textAlign: TextAlign.center,
                  onChanged: (val) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: 'Écrivez votre texte ici...',
                    hintStyle: TextStyle(color: Colors.grey),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolButton({required IconData icon, required Color color, required VoidCallback onPressed}) {
    return FloatingActionButton(
      mini: true,
      backgroundColor: Colors.black54,
      onPressed: onPressed,
      child: Icon(icon, color: color, size: 24),
    );
  }
}
