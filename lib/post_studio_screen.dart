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
import 'package:permission_handler/permission_handler.dart'; // ✅ إضافة إذن المعرض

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
  List<TextLayer> _textLayers = [];
  int _activeTextIndex = -1;
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocusNode = FocusNode();
  final List<String> _fonts = ['Cairo', 'Tajawal', 'Almarai', 'Changa', 'Amiri'];
  bool _isUploading = false;

  @override
  void initState() {
    super.initState();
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
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✅ Brouillon enregistré'), backgroundColor: Colors.green));
  }

  Future<void> _clearDraft() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('studio_draft_image');
    await prefs.remove('studio_draft_text');
  }

  Future<void> _pickImage() async {
    // ✅ طلب إذن الوصول للمعرض
    var status = await Permission.photos.status;
    if (!status.isGranted) {
      status = await Permission.photos.request();
    }
    
    if (status.isGranted) {
      final ImagePicker picker = ImagePicker();
      final XFile? image = await picker.pickImage(source: ImageSource.gallery);
      if (image != null) {
        setState(() { 
          _selectedImage = File(image.path); 
          if (_textLayers.isEmpty) {
            _textLayers.add(TextLayer(text: '', position: const Offset(50, 200)));
            _activeTextIndex = 0;
          }
        });
        await _autoSaveDraft();
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('❌ يجب السماح بالوصول للمعرض لاختيار صورة'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _addNewText() {
    setState(() {
      _textLayers.add(TextLayer(text: '', position: const Offset(50, 200)));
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
      if (imageBytes == null) throw Exception("Échec de la capture");
      
      final cloudinary = CloudinaryPublic('smk6o3y2', 'unsigned_preset', cache: false);
      
      final tempDir = Directory.systemTemp;
      final File file = File('${tempDir.path}/post_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(imageBytes);

      final CloudinaryResponse response = await cloudinary.uploadFile(
        CloudinaryFile.fromFile(
          file.path,
          resourceType: CloudinaryResourceType.Image,
          folder: 'posts',
        ),
      );

      await file.delete();

      final String downloadUrl = response.secureUrl;

      String allText = _textLayers.map((t) => t.text).where((t) => t.isNotEmpty).join(' ');

      await FirebaseFirestore.instance.collection('announcements').add({
        'image_url': downloadUrl,
        'content': allText.isEmpty ? 'Nouveau design' : allText,
        'likes': 0,
        'comments': 0,
        'created_at': FieldValue.serverTimestamp(),
        'sender': 'Protection Civile',
      });
      
      await _clearDraft();
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('✅ Publié avec succès!'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Échec de publication: $e'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _showColorPicker({required bool isBackground}) {
    if (_activeTextIndex < 0) return;
    final layer = _textLayers[_activeTextIndex];
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text(isBackground ? 'Couleur de fond' : 'Couleur du texte', style: const TextStyle(color: Colors.white)),
        content: SingleChildScrollView(child: ColorPicker(pickerColor: isBackground ? layer.backgroundColor : layer.color, onColorChanged: (color) => setState(() { if (isBackground) _textLayers[_activeTextIndex].backgroundColor = color; else _textLayers[_activeTextIndex].color = color; }), pickerAreaHeightPercent: 0.7)),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Fermer', style: TextStyle(color: Colors.cyanAccent)))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0E17),
      appBar: AppBar(
        title: const Text('Studio de Publication', style: TextStyle(color: Colors.cyanAccent)),
        backgroundColor: Colors.transparent,
        iconTheme: const IconThemeData(color: Colors.cyanAccent),
        actions: [
          IconButton(icon: const Icon(Icons.save, color: Colors.amberAccent), onPressed: _selectedImage != null ? _saveDraft : null),
          IconButton(icon: _isUploading ? const CircularProgressIndicator(color: Colors.cyanAccent) : const Icon(Icons.send, color: Colors.cyanAccent), onPressed: _isUploading ? null : _publishPost),
        ],
      ),
      body: _selectedImage == null ? _buildImagePickerView() : _buildStudioView(),
    );
  }

  Widget _buildImagePickerView() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.add_photo_alternate, size: 100, color: Colors.cyanAccent),
          const SizedBox(height: 20),
          const Text('Choisissez une image', style: TextStyle(color: Colors.white, fontSize: 18)),
          const SizedBox(height: 20),
          ElevatedButton.icon(style: ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent, padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 15)), onPressed: _pickImage, icon: const Icon(Icons.photo_library, color: Colors.black), label: const Text('Choisir depuis la galerie', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold))),
        ],
      ),
    );
  }

  Widget _buildStudioView() {
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Screenshot(
                  controller: _screenshotController,
                  child: Container(
                    color: Colors.black,
                    child: Stack(
                      children: [
                        if (_selectedImage != null)
                          Positioned.fill(child: Image.file(_selectedImage!, fit: BoxFit.cover)),
                        
                        ..._textLayers.asMap().entries.map((entry) {
                          final index = entry.key;
                          final layer = entry.value;
                          final isActive = index == _activeTextIndex;
                          return Positioned(
                            left: layer.position.dx,
                            top: layer.position.dy,
                            child: GestureDetector(
                              onPanUpdate: (details) {
                                setState(() {
                                  _textLayers[index].position = Offset(_textLayers[index].position.dx + details.delta.dx, _textLayers[index].position.dy + details.delta.dy);
                                });
                                _autoSaveDraft();
                              },
                              onTap: () { 
                                setState(() { 
                                  _activeTextIndex = index; 
                                  _textController.text = layer.text; 
                                  _textFocusNode.requestFocus(); 
                                }); 
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                decoration: BoxDecoration(
                                  color: layer.backgroundColor, 
                                  borderRadius: BorderRadius.circular(4), 
                                  border: isActive ? Border.all(color: Colors.white, width: 1) : null
                                ),
                                child: Text(
                                  layer.text.isEmpty ? 'Écrivez ici...' : layer.text,
                                  textAlign: layer.textAlign,
                                  style: GoogleFonts.getFont(
                                    layer.font, 
                                    color: layer.color, 
                                    fontSize: layer.fontSize, 
                                    fontWeight: layer.isBold ? FontWeight.bold : FontWeight.normal, 
                                    shadows: layer.hasGlow ? [Shadow(color: layer.color, blurRadius: 20)] : (layer.hasShadow ? [const Shadow(color: Colors.black, blurRadius: 10)] : [])
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ],
                    ),
                  ),
                ),
              ),
              
              Positioned(
                right: 10,
                top: 100,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildToolButton(icon: Icons.text_fields, color: Colors.white, onPressed: _addNewText),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.image, color: Colors.white, onPressed: _pickImage),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.color_lens, color: Colors.white, onPressed: () => _showColorPicker(isBackground: false)),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.format_color_fill, color: Colors.white, onPressed: () => _showColorPicker(isBackground: true)),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.add_circle_outline, color: Colors.white, onPressed: () { if (_activeTextIndex >= 0) setState(() => _textLayers[_activeTextIndex].fontSize += 2); }),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.remove_circle_outline, color: Colors.white, onPressed: () { if (_activeTextIndex >= 0) setState(() => _textLayers[_activeTextIndex].fontSize -= 2); }),
                    const SizedBox(height: 10),
                    _buildToolButton(icon: Icons.auto_awesome, color: Colors.white, onPressed: () { if (_activeTextIndex >= 0) setState(() => _textLayers[_activeTextIndex].hasGlow = !_textLayers[_activeTextIndex].hasGlow); }),
                  ],
                ),
              ),
            ],
          ),
        ),

        Container(
          padding: const EdgeInsets.all(8.0),
          color: const Color(0xFF1E1E1E),
          child: TextField(
            controller: _textController,
            focusNode: _textFocusNode,
            style: const TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
            onChanged: (val) => _updateActiveText(),
            decoration: InputDecoration(
              hintText: 'Écrivez votre texte ici...',
              hintStyle: const TextStyle(color: Colors.grey),
              filled: true,
              fillColor: const Color(0xFF0A0E17),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
          ),
        ),
      ],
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
