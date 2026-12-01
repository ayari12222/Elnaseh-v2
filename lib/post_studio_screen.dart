import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:screenshot/screenshot.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:cloudinary_public/cloudinary_public.dart';

class PostStudioScreen extends StatefulWidget {
  const PostStudioScreen({super.key});
  @override
  State<PostStudioScreen> createState() => _PostStudioScreenState();
}

class TextLayer {
  String text;
  Color color;
  Color backgroundColor;
  double fontSize;
  String font;
  bool isBold;
  Offset position;
  TextAlign textAlign;
  bool hasShadow;
  bool hasGlow;
  TextLayer({
    required this.text,
    this.color = Colors.white,
    this.backgroundColor = Colors.transparent,
    this.fontSize = 24.0,
    this.font = 'Cairo',
    this.isBold = true,
    required this.position,
    this.textAlign = TextAlign.center,
    this.hasShadow = true,
    this.hasGlow = false,
  });
}

class _PostStudioScreenState extends State<PostStudioScreen> {
  File? _selectedImage;
  final ScreenshotController _screenshotController = ScreenshotController();
  final List<TextLayer> _textLayers = [];
  int _activeTextIndex = -1;
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocusNode = FocusNode();
  final List<String> _fonts = ['Cairo', 'Tajawal', 'Almarai', 'Changa', 'Amiri'];
  bool _isUploading = false;
  bool _isEditingText = false;

  @override
  void initState() {
    super.initState();
    _textFocusNode.addListener(() => setState(() => _isEditingText = _textFocusNode.hasFocus));
    _checkDraft();
  }

  @override
  void dispose() {
    _textController.dispose();
    _textFocusNode.dispose();
    super.dispose();
  }

  Future<void> _autoSaveDraft() async {
    if (_selectedImage == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('studio_draft_image', _selectedImage!.path);
    await prefs.setString('studio_draft_text', _textController.text);
  }

  Future<void> _checkDraft() async {
    final prefs = await SharedPreferences.getInstance();
    final String? path = prefs.getString('studio_draft_image');
    final String? text = prefs.getString('studio_draft_text');
    if (path != null && File(path).existsSync()) {
      setState(() {
        _selectedImage = File(path);
        _textController.text = text ?? '';
        if (_textController.text.isNotEmpty) {
          _textLayers.add(TextLayer(text: _textController.text, position: const Offset(100, 250)));
          _activeTextIndex = 0;
        }
      });
    }
  }

  Future<void> _saveDraft() async {
    if (_selectedImage == null) return;
    await _autoSaveDraft();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('✅ Brouillon enregistré'), backgroundColor: Colors.green),
      );
    }
  }

  Future<void> _clearDraft() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('studio_draft_image');
    await prefs.remove('studio_draft_text');
  }

  Future<void> _pickImage() async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.gallery);
    if (image != null) {
      setState(() {
        _selectedImage = File(image.path);
        if (_textLayers.isEmpty) _addNewText();
      });
      await _autoSaveDraft();
    }
  }

  void _addNewText() {
    setState(() {
      _textLayers.add(TextLayer(text: '', position: const Offset(100, 250)));
      _activeTextIndex = _textLayers.length - 1;
      _textController.text = '';
      _textFocusNode.requestFocus();
    });
    _autoSaveDraft();
  }

  void _updateActiveText() {
    if (_activeTextIndex >= 0 && _activeTextIndex < _textLayers.length) {
      setState(() => _textLayers[_activeTextIndex].text = _textController.text);
      _autoSaveDraft();
    }
  }

  Future<void> _publishPost() async {
    if (_selectedImage == null) return;
    FocusScope.of(context).unfocus();
    setState(() => _activeTextIndex = -1);
    await Future.delayed(const Duration(milliseconds: 300));
    setState(() => _isUploading = true);

    try {
      final Uint8List? imageBytes = await _screenshotController.capture();
      if (imageBytes == null) throw Exception("فشل التقاط الصورة");

      final String fileName = 'post_${DateTime.now().millisecondsSinceEpoch}.png';

      // تحويل Uint8List إلى ByteData لتتوافق مع مكتبة cloudinary_public
      final ByteData byteData = ByteData.sublistView(imageBytes);

      final cloudinary = CloudinaryPublic('smk6o3y2', 'unsigned_preset', cache: false);
      final CloudinaryResponse response = await cloudinary.uploadFile(
        CloudinaryFile.fromByteData(
          byteData,
          identifier: fileName,
          folder: 'posts',
        ),
      );

      final String downloadUrl = response.secureUrl;
      final String allText = _textLayers.map((layer) => layer.text).where((t) => t.trim().isNotEmpty).join('\n');

      // حفظ المنشور في قاعدة بيانات Firestore
      await FirebaseFirestore.instance.collection('posts').add({
        'imageUrl': downloadUrl,
        'text': allText,
        'createdAt': FieldValue.serverTimestamp(),
      });

      await _clearDraft();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('✅ تم نشر المنشور بنجاح!'), backgroundColor: Colors.green),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ حدث خطأ أثناء النشر: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: const Text('استوديو النشر', style: TextStyle(color: Colors.white)),
        actions: [
          if (_selectedImage != null) ...[
            IconButton(
              icon: const Icon(Icons.save_outlined),
              tooltip: 'حفظ كمسودة',
              onPressed: _isUploading ? null : _saveDraft,
            ),
            IconButton(
              icon: const Icon(Icons.text_fields),
              tooltip: 'إضافة نص',
              onPressed: _isUploading ? null : _addNewText,
            ),
            TextButton(
              onPressed: _isUploading ? null : _publishPost,
              child: _isUploading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                    )
                  : const Text('نشر', style: TextStyle(color: Colors.blueAccent, fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: _selectedImage == null
                  ? ElevatedButton.icon(
                      onPressed: _pickImage,
                      icon: const Icon(Icons.add_photo_alternate),
                      label: const Text('اختر صورة من المعرض'),
                    )
                  : Screenshot(
                      controller: _screenshotController,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Image.file(_selectedImage!, fit: BoxFit.contain),
                          ...List.generate(_textLayers.length, (index) {
                            final layer = _textLayers[index];
                            final bool isSelected = index == _activeTextIndex;
                            return Positioned(
                              left: layer.position.dx,
                              top: layer.position.dy,
                              child: GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _activeTextIndex = index;
                                    _textController.text = layer.text;
                                    _textFocusNode.requestFocus();
                                  });
                                },
                                onPanUpdate: (details) {
                                  setState(() {
                                    layer.position += details.delta;
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: layer.backgroundColor,
                                    borderRadius: BorderRadius.circular(8),
                                    border: isSelected ? Border.all(color: Colors.blueAccent, width: 1.5) : null,
                                  ),
                                  child: Text(
                                    layer.text.isEmpty ? 'اكتب هنا...' : layer.text,
                                    textAlign: layer.textAlign,
                                    style: GoogleFonts.getFont(
                                      layer.font,
                                      color: layer.color,
                                      fontSize: layer.fontSize,
