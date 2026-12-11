import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RadarGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.15)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    canvas.drawLine(Offset(center.dx, 0), Offset(center.dx, size.height), paint);
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), paint);
    canvas.drawLine(Offset(0, 0), Offset(size.width, size.height), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(0, size.height), paint);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class HelpScreen extends StatelessWidget {
  final VoidCallback? onFinished;

  const HelpScreen({super.key, this.onFinished});

  Future<void> _completeHelp(BuildContext context) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('showInstructions', false);
    } catch (_) {}

    if (onFinished != null) {
      onFinished!();
    } else if (context.mounted) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0E17),
        appBar: AppBar(
          title: const Text(
            'كيف يعمل التطبيق؟',
            style: TextStyle(color: Colors.cyanAccent),
          ),
          backgroundColor: Colors.transparent,
          iconTheme: const IconThemeData(color: Colors.cyanAccent),
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 80),
            const SizedBox(height: 20),
            const Text(
              'مرحباً بك في تطبيق الناصح',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 30),
            _buildHelpItem(
              '1️⃣',
              'تشغيل الأجهزة',
              'تأكد من تشغيل البلوتوث وخدمة الموقع (GPS) في هاتفك.',
            ),
            _buildHelpItem(
              '2️⃣',
              'الرادار',
              'سيقوم التطبيق بالبحث تلقائياً عن المستخدمين الآخرين القريبين منك وعرضهم على الشاشة.',
            ),
            _buildHelpItem(
              '3️⃣',
              'إرسال الاستغاثة',
              'عند وقوع خطر، اضغط على الزر الأحمر "إرسال استغاثة SOS" واكتب رسالتك.',
            ),
            _buildHelpItem(
              '4️⃣',
              'شبكة الطوارئ (Mesh)',
              'حتى لو كنت بعيداً عن الشخص، سيقوم التطبيق بتمرير الرسالة من هاتف إلى هاتف حتى تصل إليه.',
            ),
            _buildHelpItem(
              '5️⃣',
              'بدون إنترنت',
              'التطبيق لا يحتاج إلى شبكة إنترنت أو أبراج اتصال ليعمل إطلاقاً.',
            ),
            const SizedBox(height: 40),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                padding: const EdgeInsets.symmetric(vertical: 15),
              ),
              onPressed: () => _completeHelp(context),
              child: const Text(
                'فهمت، المتابعة',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHelpItem(String number, String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(number, style: const TextStyle(fontSize: 24)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
