import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

class UploadScreen extends StatefulWidget {
  const UploadScreen({super.key});

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  final ImagePicker _picker = ImagePicker();
  File? _imageFile;
  final TextEditingController _textController = TextEditingController();
  bool _isUploading = false;

  // إعدادات النص
  Color _textColor = Colors.white;
  Color _textBgColor = Colors.transparent;
  double _fontSize = 24.0;
  String _fontFamily = 'Cairo'; // الخط الافتراضي
  bool _isBold = true;
  bool _hasShadow = true;
  bool _hasGlow = false;
  TextAlign _textAlign = TextAlign.center;
  Offset _textPosition = const Offset(100, 250);

  // ✅ قائمة الأنماط (كل نمط يحتوي على خط، لون، وظل)
  final List<Map<String, dynamic>> _styles = [
    {
      'name': 'Classic',
      'font': 'Cairo',
      'color': Colors.white,
      'bg': Colors.transparent,
      'shadow': true,
    },
    {
      'name': 'Elegance',
      'font': 'Tajawal',
      'color': Colors.amber,
      'bg': Colors.transparent,
      'shadow': true,
    },
    {
      'name': 'Neon',
      'font': 'Almarai',
      'color': Colors.cyanAccent,
      'bg': Colors.transparent,
      'shadow': false,
      'glow': true,
    },
    {
      'name': 'Retro',
      'font': 'Changa',
      'color': Colors.redAccent,
      'bg': Colors.yellow,
      'shadow': false,
    },
    // ✅ إضافة أنماط جديدة
    {
      'name': 'Bold',
      'font': 'Amiri',
      'color': Colors.white,
      'bg': Colors.black,
      'shadow': false,
    },
    {
      'name': 'Elegant',
      'font': 'Lalezar',
      'color': Colors.black,
      'bg': Colors.white,
      'shadow': false,
    },
  ];

  @override
  void initState() {
    super.initState();
    _loadDraft();
  }

  Future<void> _pickImage(ImageSource source) async {
    final XFile? pickedFile = await _picker.pickImage(source: source, imageQuality: 80);
    if (pickedFile != null) {
      setState(() => _imageFile = File(pickedFile.path));
    }
  }

  Future<void> _saveDraft() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('draft_text', _textController.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('✅ تم حفظ المسودة'), backgroundColor: Colors.green),
      );
    }
  }

  Future<void> _loadDraft() async {
    final prefs = await SharedPreferences.getInstance();
    final draft = prefs.getString('draft_text');
    if (draft != null && draft.isNotEmpty) {
      _textController.text = draft;
      setState(() {});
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
        title: Text(isBackground ? 'لون الخلفية' : 'لون النص', style: const TextStyle(color: Colors.white)),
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
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إغلاق', style: TextStyle(color: Colors.cyanAccent))),
        ],
      ),
    );
  }

  // ✅ دالة تغيير النمط (تغير الخط، اللون، والظل)
  void _applyStyle(Map<String, dynamic> style) {
    setState(() {
      _fontFamily = style['font'];
      _textColor = style['color'];
      _textBgColor = style['bg'];
      _hasShadow = style['shadow'] ?? false;
      _hasGlow = style['glow'] ?? false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // 1. الصورة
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

          // 3. شريط الأدوات العلوي
          Positioned(
            top: 40, left: 20, right: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(icon: const Icon(Icons.close, color: Colors.white), onPressed: () => Navigator.pop(context)),
                Row(
                  children: [
                    IconButton(icon: const Icon(Icons.color_lens, color: Colors.white), onPressed: () => _showColorPicker(isBackground: false)),
                    IconButton(icon: const Icon(Icons.format_color_fill, color: Colors.white), onPressed: () => _showColorPicker(isBackground: true)),
                    IconButton(icon: const Icon(Icons.save, color: Colors.white), onPressed: _saveDraft),
                    IconButton(icon: const Icon(Icons.format_align_center, color: Colors.white), onPressed: () {
                      setState(() {
                        if (_textAlign == TextAlign.center) _textAlign = TextAlign.right;
                        else if (_textAlign == TextAlign.right) _textAlign = TextAlign.left;
                        else _textAlign = TextAlign.center;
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

          // 4. شريط الأدوات العمودي
          Positioned(
            right: 10, top: 150,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildToolButton(icon: Icons.text_fields, color: Colors.white, onPressed: () => setState(() {})),
                const SizedBox(height: 10),
                _buildToolButton(icon: Icons.image, color: Colors.white, onPressed: () => _pickImage(ImageSource.gallery)),
                const SizedBox(height: 10),
                _buildToolButton(icon: Icons.add_circle_outline, color: Colors.white, onPressed: () => setState(() => _fontSize += 2)),
                const SizedBox(height: 10),
                _buildToolButton(icon: Icons.remove_circle_outline, color: Colors.white, onPressed: () => setState(() => _fontSize = _fontSize > 10 ? _fontSize - 2 : 10)),
              ],
            ),
          ),

          // 5. شريط الأنماط في الأسفل (يعمل الآن)
          Positioned(
            bottom: 80, // رفعناه قليلاً فوق حقل الكتابة
            left: 10,
            right: 10,
            child: SizedBox(
              height: 50,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _styles.length,
                itemBuilder: (context, index) {
                  final style = _styles[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: InkWell(
                      onTap: () => _applyStyle(style), // ✅ عند الضغط يتم تطبيق النمط
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: _fontFamily == style['font'] ? Colors.cyanAccent : Colors.white24,
                            width: 2,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            style['name'],
                            style: TextStyle(
                              color: _fontFamily == style['font'] ? Colors.cyanAccent : Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          // 6. حقل الكتابة
          Positioned(
            bottom: 20, left: 16, right: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
              child: TextField(
                controller: _textController,
                maxLines: null,
                keyboardType: TextInputType.multiline,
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
