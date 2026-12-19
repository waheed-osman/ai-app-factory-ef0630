/// وصفات جاهزة ومجرَّبة لميزات تفشل كثيراً عند توليدها بالذكاء الاصطناعي (رفع صور/ملفات، طباعة PDF، مشاركة).
/// تُحقن في البرومبتات عند ذكر الميزة في الطلب أو وجود حزمتها في pubspec.yaml.
class FeatureRecipe {
  const FeatureRecipe({required this.id, required this.pattern, required this.text});

  final String id;
  final RegExp pattern;
  final String text;
}

class FeatureRecipes {
  FeatureRecipes._();

  static final List<FeatureRecipe> all = [
    FeatureRecipe(
      id: 'pick',
      pattern: RegExp(
        r'image_picker|file_picker|رفع|ارفع|صور[ةه]|الصور|ملف|مرفق|إرفاق|ارفاق|كاميرا|upload|attach|pick(er)?\b|camera|photo|gallery',
        caseSensitive: false,
      ),
      text: '''
RECIPE image/file upload (CI already adds the Android permissions automatically; NEVER edit android/ and NEVER add permission_handler for this):
- pubspec: image_picker: ^1.1.2, file_picker: ^8.1.2 (stay on 8.x; newer majors changed the API), path_provider: ^2.1.4
- Image: final x = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 80); if (x == null) return; final bytes = await x.readAsBytes();
- File: final r = await FilePicker.platform.pickFiles(type: FileType.any, withData: true); final f = r?.files.single; (use f.name and f.bytes, never f.path)
- Always work with bytes (readAsBytes / withData: true), show with Image.memory(bytes), persist as base64 or copy into getApplicationDocumentsDirectory().
- Wrap every picker call in try/catch and handle the user cancelling (null result). Do not import dart:io in code that also targets web; use package:flutter/foundation.dart kIsWeb if needed.
''',
    ),
    FeatureRecipe(
      id: 'print',
      pattern: RegExp(
        r'printing|\bpdf\b|طباع|اطبع|اطبعي|تقرير مطبوع|print',
        caseSensitive: false,
      ),
      text: '''
RECIPE print / PDF (Arabic-safe):
- pubspec: pdf: ^3.11.1, printing: ^5.13.4 (no other pdf/printing packages).
- imports: import 'package:pdf/pdf.dart'; import 'package:pdf/widgets.dart' as pw; import 'package:printing/printing.dart';  — ALWAYS use the pw. prefix for PDF widgets (pw.Text, pw.Table, pw.Column ...) to avoid clashes with Flutter widgets; never put Flutter widgets inside a pw tree.
- Build: final doc = pw.Document(); final font = await PdfGoogleFonts.notoNaskhArabicRegular(); final bold = await PdfGoogleFonts.notoNaskhArabicBold();
  doc.addPage(pw.Page(pageFormat: PdfPageFormat.a4, textDirection: pw.TextDirection.rtl, theme: pw.ThemeData.withFont(base: font, bold: bold), build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [ ... ])));
  For long tables use pw.MultiPage. Then: await Printing.layoutPdf(onLayout: (format) async => doc.save());  or share: await Printing.sharePdf(bytes: await doc.save(), filename: 'report.pdf');
- PdfGoogleFonts downloads the font (needs internet): wrap font loading in try/catch and fall back to pw.Font.helvetica() so printing never crashes.
- Do not use dart:io File for the PDF; keep it as Uint8List bytes.
''',
    ),
    FeatureRecipe(
      id: 'share',
      pattern: RegExp(r'share_plus|مشارك|شارك|share|export|تصدير|صدّر', caseSensitive: false),
      text: '''
RECIPE share / export:
- pubspec: share_plus: ^10.1.4 (v10 API: Share.share(text) and Share.shareXFiles([XFile.fromData(bytes, mimeType: 'application/pdf', name: 'report.pdf')])). Do not mix with the v11 SharePlus.instance API.
- For CSV/text export build the String, encode with utf8.encode (dart:convert) to bytes, and share it as XFile.fromData.
''',
    ),
  ];

  /// الوصفات المناسبة لنص (طلب المستخدم أو pubspec أو سجل الفشل).
  static String forText(String text, {int maxChars = 5000}) {
    if (text.trim().isEmpty) return '';
    final b = StringBuffer();
    for (final r in all) {
      if (!r.pattern.hasMatch(text)) continue;
      if (b.length + r.text.length > maxChars) continue;
      b.writeln(r.text);
    }
    if (b.isEmpty) return '';
    return 'TESTED FEATURE RECIPES (follow them exactly; they are known to build):\n$b';
  }
}
