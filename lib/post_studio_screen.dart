import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:screenshot/screenshot.dart';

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
    this.color = Colors.black,
    this.backgroundColor = Colors.white,
    this.fontSize = 22.0,
    this.font = 'Cairo',
    this.isBold = true,
    required this.position,
    this.textAlign = TextAlign.center,
    this.hasShadow = false,
    this.hasGlow = false,
  });

  TextLayer copyWith({
    String? text,
    Color? color,
    Color? backgroundColor,
    double? fontSize,
    String? font,
    bool? isBold,
    Offset? position,
    TextAlign? textAlign,
    bool? hasShadow,
    bool? hasGlow,
  }) {
    return TextLayer(
      text: text ?? this.text,
      color: color ?? this.color,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      fontSize: fontSize ?? this.fontSize,
      font: font ?? this.font,
      isBold: isBold ?? this.isBold,
      position: position ?? this.position,
      textAlign: textAlign ?? this.textAlign,
      hasShadow: hasShadow ?? this.hasShadow,
      hasGlow: hasGlow ?? this.hasGlow,
    );
  }
}

class _PostStudioScreenState extends State<PostStudioScreen> {
  File? _selectedImage;
  final ScreenshotController _screenshotController = ScreenshotController();
  final List<TextLayer> _textLayers = [];
  int _activeTextIndex = -1;
  final TextEditingController _textController = TextEditingController();
  final FocusNode _textFocusNode = FocusNode();

  bool _isUploading = false;
  bool _isEditingText = false;
  bool _isCapturing = false;

  final List<String> _availableFonts = const [
    'Cairo',
    'Tajawal',
    'Amiri',
    'Changa',
  ];

  final List<Color> _quickBgColors = const [
    Colors.white,
    Color(0xFFD87A2B),
    Color(0xE6000000),
    Colors.transparent,
  ];

  @override
  void initState() {
    super.initState();
    _textFocusNode.addListener(() {
      if (mounted) {
        setState(() {
          _isEditingText = _textFocusNode.hasFocus;
          if (_isEditingText) {
            _ensureActiveLayerVisibleAboveEditor();
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _textFocusNode.dispose();
    super.dispose();
  }

  void _ensureActiveLayerVisibleAboveEditor() {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    final double screenHeight = MediaQuery.of(context).size.height;
    final double safeMaxTop = (screenHeight * 0.42).clamp(130.0, 320.0);
    if (_textLayers[_activeTextIndex].position.dy > safeMaxTop) {
      _textLayers[_activeTextIndex].position = Offset(
        _textLayers[_activeTextIndex].position.dx,
        safeMaxTop,
      );
    }
  }

  Future<void> _pickImage() async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1080,
      imageQuality: 85,
    );
    if (image != null) {
      setState(() {
        _selectedImage = File(image.path);
        if (_textLayers.isEmpty) {
          _addNewText(requestFocus: true);
        }
      });
    }
  }

  void _addNewText({bool requestFocus = true}) {
    setState(() {
      final int idx = _textLayers.length;
      final double topPos = (95.0 + (idx * 75.0)).clamp(70.0, 310.0);
      _textLayers.add(
        TextLayer(
          text: '',
          color: Colors.black,
          backgroundColor: Colors.white,
          fontSize: 22.0,
          position: Offset(24, topPos),
        ),
      );
      _activeTextIndex = _textLayers.length - 1;
      _textController.text = '';
      if (requestFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _textFocusNode.requestFocus();
        });
      }
    });
  }

  void _selectLayerByIndex(int index) {
    if (index < 0 || index >= _textLayers.length) return;
    setState(() {
      _activeTextIndex = index;
      _textController.text = _textLayers[index].text;
      _textController.selection = TextSelection.collapsed(
        offset: _textController.text.length,
      );
      _ensureActiveLayerVisibleAboveEditor();
    });
    _textFocusNode.requestFocus();
  }

  void _duplicateActiveText() {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    final current = _textLayers[_activeTextIndex];
    setState(() {
      final double nextTop = (current.position.dy + 65.0).clamp(70.0, 320.0);
      final double nextLeft = (current.position.dx + 10.0).clamp(16.0, 110.0);
      _textLayers.add(current.copyWith(position: Offset(nextLeft, nextTop)));
      _activeTextIndex = _textLayers.length - 1;
      _textController.text = _textLayers[_activeTextIndex].text;
    });
  }

  void _deleteActiveText() {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    setState(() {
      _textLayers.removeAt(_activeTextIndex);
      if (_textLayers.isEmpty) {
        _activeTextIndex = -1;
        _textController.clear();
        _textFocusNode.unfocus();
      } else {
        _activeTextIndex = _textLayers.length - 1;
        _textController.text = _textLayers[_activeTextIndex].text;
      }
    });
  }

  void _cycleFont() {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    final currentFont = _textLayers[_activeTextIndex].font;
    final nextIndex =
        (_availableFonts.indexOf(currentFont) + 1) % _availableFonts.length;
    setState(() {
      _textLayers[_activeTextIndex].font = _availableFonts[nextIndex];
    });
  }

  void _cycleQuickBackground() {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    final layer = _textLayers[_activeTextIndex];
    final int currentIdx = _quickBgColors.indexWhere(
      (c) => c.toARGB32() == layer.backgroundColor.toARGB32(),
    );
    final int nextIdx = (currentIdx + 1) % _quickBgColors.length;
    final Color nextBg = _quickBgColors[nextIdx];

    setState(() {
      layer.backgroundColor = nextBg;
      if (nextBg == Colors.white) {
        layer.color = Colors.black;
        layer.hasShadow = false;
      } else {
        layer.color = Colors.white;
        layer.hasShadow = true;
      }
    });
  }

  void _handleTextChanged(String val) {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;

    if (val.contains('\n')) {
      final int newlineIndex = val.indexOf('\n');
      final String beforeEnter = val.substring(0, newlineIndex).trimRight();
      final String afterEnter = val.substring(newlineIndex + 1).trimLeft();

      final TextLayer currentLayer = _textLayers[_activeTextIndex];

      setState(() {
        currentLayer.text = beforeEnter;

        final double newTop =
            (currentLayer.position.dy + currentLayer.fontSize + 24.0)
                .clamp(70.0, 320.0);

        final TextLayer nextLayer = currentLayer.copyWith(
          text: afterEnter,
          position: Offset(currentLayer.position.dx, newTop),
        );

        _textLayers.insert(_activeTextIndex + 1, nextLayer);
        _activeTextIndex = _activeTextIndex + 1;
        _textController.text = afterEnter;
        _textController.selection = TextSelection.collapsed(
          offset: afterEnter.length,
        );
      });
      return;
    }

    setState(() => _textLayers[_activeTextIndex].text = val);
  }

  Future<void> _publishPost() async {
    if (_selectedImage == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _activeTextIndex = -1;
      _isCapturing = true;
      _isUploading = true;
    });

    await Future.delayed(const Duration(milliseconds: 300));

    try {
      final Uint8List? imageBytes = await _screenshotController.capture(
        pixelRatio: 0.85,
      );
      if (imageBytes == null) throw Exception("فشل التقاط الصورة");

      final String base64Image = base64Encode(imageBytes);
      if (base64Image.length > 900000) {
        throw Exception("حجم التصميم كبير جدًا للنشر المباشر");
      }

      final String allText = _textLayers
          .map((t) => t.text.trim())
          .where((t) => t.isNotEmpty)
          .join(' • ');

      await FirebaseFirestore.instance.collection('announcements').add({
        'image': base64Image,
        'content': allText.isEmpty ? 'تصميم جديد' : allText,
        'likes': 0,
        'comments': 0,
        'created_at': FieldValue.serverTimestamp(),
      });

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ تم النشر بنجاح!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('فشل النشر: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isCapturing = false;
          _isUploading = false;
        });
      }
    }
  }

  void _showColorPicker({required bool isBackground}) {
    if (_activeTextIndex < 0 || _activeTextIndex >= _textLayers.length) return;
    final layer = _textLayers[_activeTextIndex];
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text(
          isBackground ? 'لون خلفية النص' : 'لون خط النص',
          style: const TextStyle(color: Colors.white),
        ),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: isBackground ? layer.backgroundColor : layer.color,
            onColorChanged: (color) => setState(() {
              if (isBackground) {
                _textLayers[_activeTextIndex].backgroundColor = color;
              } else {
                _textLayers[_activeTextIndex].color = color;
              }
            }),
            pickerAreaHeightPercent: 0.7,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text(
              'تم',
              style: TextStyle(color: Colors.cyanAccent),
            ),
          ),
        ],
      ),
    );
  }

  TextStyle _buildLayerStyle(TextLayer layer) {
    final FontWeight weight = layer.isBold ? FontWeight.w800 : FontWeight.normal;
    final List<Shadow> shadows = layer.hasShadow
        ? [
            const Shadow(color: Colors.black, blurRadius: 8),
            const Shadow(color: Colors.black, blurRadius: 3),
          ]
        : [];
    try {
      return GoogleFonts.getFont(
        layer.font,
        color: layer.color,
        fontSize: layer.fontSize,
        fontWeight: weight,
        shadows: shadows,
      );
    } catch (_) {
      return TextStyle(
        color: layer.color,
        fontSize: layer.fontSize,
        fontWeight: weight,
        shadows: shadows,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool hasActiveLayer =
        _activeTextIndex >= 0 && _activeTextIndex < _textLayers.length;
    final String activeFontName =
        hasActiveLayer ? _textLayers[_activeTextIndex].font : 'Cairo';

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        backgroundColor: const Color(0xFF0A0E17),
        appBar: AppBar(
          title: const Text(
            'استوديو النشر',
            style: TextStyle(
              color: Colors.cyanAccent,
              fontWeight: FontWeight.bold,
            ),
          ),
          backgroundColor: Colors.transparent,
          iconTheme: const IconThemeData(color: Colors.cyanAccent),
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: _isUploading
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        color: Colors.cyanAccent,
                        strokeWidth: 2.5,
                      ),
                    )
                  : ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _selectedImage == null
                            ? Colors.grey.shade800
                            : Colors.cyanAccent,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                      onPressed: _selectedImage == null ? null : _publishPost,
                      icon: const Icon(Icons.send, size: 18),
                      label: const Text(
                        'نشر',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
            ),
          ],
        ),
        body: _selectedImage == null
            ? _buildImagePickerView()
            : _buildStudioView(hasActiveLayer, activeFontName),
      ),
    );
  }

  Widget _buildImagePickerView() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.add_photo_alternate,
            size: 100,
            color: Colors.cyanAccent,
          ),
          const SizedBox(height: 20),
          const Text(
            'اختر صورة لبدء التصميم',
            style: TextStyle(color: Colors.white, fontSize: 18),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyanAccent,
              padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 15),
            ),
            onPressed: _pickImage,
            icon: const Icon(Icons.photo_library, color: Colors.black),
            label: const Text(
              'اختيار من المعرض',
              style: TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStudioView(bool hasActiveLayer, String activeFontName) {
    final Size screenSize = MediaQuery.of(context).size;
    final double maxLayerWidth = (screenSize.width - 96).clamp(150.0, 320.0);
    final double maxLeft = (screenSize.width - 140).clamp(80.0, 250.0);
    final double maxTop = (screenSize.height - 235).clamp(160.0, 500.0);

    return Stack(
      children: [
        Positioned.fill(
          child: Screenshot(
            controller: _screenshotController,
            child: Container(
              color: Colors.black,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Image.file(
                      _selectedImage!,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                  ..._textLayers.asMap().entries.map((entry) {
                    final index = entry.key;
                    final layer = entry.value;
                    final isActive = index == _activeTextIndex && !_isCapturing;

                    final double safeLeft =
                        layer.position.dx.clamp(12.0, maxLeft);
                    final double safeTop =
                        layer.position.dy.clamp(68.0, maxTop);

                    return Positioned(
                      left: safeLeft,
                      top: safeTop,
                      child: GestureDetector(
                        onPanUpdate: (details) {
                          setState(() {
                            final double nextX =
                                (_textLayers[index].position.dx +
                                        details.delta.dx)
                                    .clamp(12.0, maxLeft);
                            final double nextY =
                                (_textLayers[index].position.dy +
                                        details.delta.dy)
                                    .clamp(68.0, maxTop);
                            _textLayers[index].position = Offset(nextX, nextY);
                          });
                        },
                        onTap: () => _selectLayerByIndex(index),
                        child: Container(
                          constraints: BoxConstraints(maxWidth: maxLayerWidth),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: layer.backgroundColor,
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: layer.backgroundColor != Colors.transparent
                                ? const [
                                    BoxShadow(
                                      color: Colors.black26,
                                      blurRadius: 4,
                                      offset: Offset(0, 2),
                                    ),
                                  ]
                                : null,
                            border: isActive
                                ? Border.all(color: Colors.cyanAccent, width: 2)
                                : null,
                          ),
                          child: Text(
                            layer.text.isEmpty && isActive
                                ? 'اكتب نصًا هنا...'
                                : layer.text,
                            textAlign: layer.textAlign,
                            style: _buildLayerStyle(layer).copyWith(
                              color: layer.text.isEmpty && isActive
                                  ? Colors.black54
                                  : layer.color,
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

        if (!_isCapturing)
          Positioned(
            top: 8,
            right: 10,
            left: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white12),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildTopChip(
                      icon: Icons.add_box_outlined,
                      label: 'نص جديد',
                      onPressed: () => _addNewText(requestFocus: true),
                    ),
                    _buildTopChip(
                      icon: Icons.copy,
                      label: 'تكرار',
                      onPressed: hasActiveLayer ? _duplicateActiveText : null,
                    ),
                    _buildTopChip(
                      icon: Icons.format_color_fill,
                      label: 'خلفية سريعة',
                      onPressed: hasActiveLayer ? _cycleQuickBackground : null,
                    ),
                    _buildTopChip(
                      icon: Icons.font_download,
                      label: activeFontName,
                      onPressed: hasActiveLayer ? _cycleFont : null,
                    ),
                    _buildTopChip(
                      icon: Icons.image,
                      label: 'تغيير الصورة',
                      onPressed: _pickImage,
                    ),
                    ...List.generate(_textLayers.length, (i) {
                      final bool selected = i == _activeTextIndex;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onTap: () => _selectLayerByIndex(i),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? Colors.cyanAccent
                                  : Colors.white12,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              'نص ${i + 1}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: selected ? Colors.black : Colors.white,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ),
          ),

        if (!_isCapturing)
          Positioned(
            right: 10,
            top: 72,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildVerticalTool(
                    icon: Icons.palette,
                    label: 'لون الخلفية',
                    onPressed: hasActiveLayer
                        ? () => _showColorPicker(isBackground: true)
                        : null,
                  ),
                  _buildVerticalTool(
                    icon: Icons.color_lens,
                    label: 'لون النص',
                    onPressed: hasActiveLayer
                        ? () => _showColorPicker(isBackground: false)
                        : null,
                  ),
                  _buildVerticalTool(
                    icon: Icons.add,
                    label: 'تكبير',
                    onPressed: hasActiveLayer
                        ? () => setState(
                            () => _textLayers[_activeTextIndex].fontSize += 2,
                          )
                        : null,
                  ),
                  _buildVerticalTool(
                    icon: Icons.remove,
                    label: 'تصغير',
                    onPressed: hasActiveLayer
                        ? () => setState(() {
                            if (_textLayers[_activeTextIndex].fontSize > 14) {
                              _textLayers[_activeTextIndex].fontSize -= 2;
                            }
                          })
                        : null,
                  ),
                  if (hasActiveLayer)
                    _buildVerticalTool(
                      icon: Icons.delete_outline,
                      label: 'حذف',
                      iconColor: Colors.redAccent,
                      onPressed: _deleteActiveText,
                    ),
                ],
              ),
            ),
          ),

        if (_isEditingText && hasActiveLayer && !_isCapturing)
          Positioned(
            bottom: 12,
            left: 12,
            right: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.cyanAccent.withValues(alpha: 0.7),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      focusNode: _textFocusNode,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white),
                      maxLines: 2,
                      textInputAction: TextInputAction.newline,
                      textAlign: TextAlign.right,
                      onChanged: _handleTextChanged,
                      decoration: const InputDecoration(
                        hintText: 'اكتب النص هنا... (Enter لنص جديد)',
                        hintStyle: TextStyle(color: Colors.grey),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إضافة نص جديد',
                    icon: const Icon(Icons.add_circle, color: Colors.cyanAccent),
                    onPressed: () => _addNewText(requestFocus: true),
                  ),
                  IconButton(
                    tooltip: 'إغلاق لوحة الكتابة',
                    icon: const Icon(Icons.check_circle, color: Colors.greenAccent),
                    onPressed: () {
                      _textFocusNode.unfocus();
                      setState(() => _isEditingText = false);
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTopChip({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final bool enabled = onPressed != null;
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.white10,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: enabled ? Colors.cyanAccent : Colors.white30,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: enabled ? Colors.white : Colors.white30,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVerticalTool({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    Color iconColor = Colors.white,
  }) {
    final bool enabled = onPressed != null;
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 20,
              color: enabled ? iconColor : Colors.white30,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9,
                color: enabled ? Colors.white : Colors.white30,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
