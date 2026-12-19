import 'dart:convert';
import 'dart:typed_data';

import '../models/project_file.dart';

/// مفتاح توقيع debug ثابت لمشاريع أندرويد Kotlin التي يبنيها المصنع.
///
/// بدونه يولّد الـ workflow مفتاحاً عشوائياً جديداً في كل بناء، فيرفض أندرويد تثبيت النسخة الجديدة فوق القديمة
/// («تتعارض مع حزمة حالية»). الـ workflow القادم من AI Studio يفك الملف `debug.keystore.base64` إن وُجد.
/// (alias: androiddebugkey، كلمة المرور: android). للتجربة والتثبيت فقط، وليس لنشر Google Play.
class StableDebugKey {
  StableDebugKey._();

  static const String path = 'debug.keystore.base64';

  static const String _b64 =
      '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';

  /// يضيف الملف إلى ملفات المشروع المرفوعة. الـ workflow يفكه بـ `base64 -d` فيجب أن يكون **نص base64** لا بايتات خام
  /// (كان الخطأ في 2.24.1: رفعناه بايتات خام فيفشل الفك ويُولَّد مفتاح عشوائي). لا يلمس نسخة المشروع المحفوظة في المصنع.
  static List<ProjectFile> inject(List<ProjectFile> files) {
    if (files.any((f) => f.path == 'debug.keystore')) return files;
    final mine = files.where((f) => f.path == path).toList();
    if (mine.isNotEmpty) {
      // مفتاح المستخدم الخاص بصيغة base64 نصية صحيحة يبقى كما هو؛ أما النسخة الخام التالفة (من 2.24.1) فتُستبدل.
      final t = utf8.decode(mine.first.bytes, allowMalformed: true).trim();
      if (t.isNotEmpty && RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(t)) return files;
    }
    return [
      for (final f in files)
        if (f.path != path) f,
      ProjectFile.text(path, '$_b64\n'),
    ];
  }

  static List<int> _decode() {
    return base64Decode(_b64);
  }
}
