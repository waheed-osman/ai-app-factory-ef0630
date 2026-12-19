import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// استثناء عام برسالة مفهومة للمستخدم.
class FactoryException implements Exception {
  const FactoryException(this.message, {this.details});

  final String message;
  final String? details;

  @override
  String toString() => message;
}

/// فشل في الاتصال بالإنترنت أو انتهاء المهلة.
class NetworkException extends FactoryException {
  const NetworkException(super.message, {super.details});
}

/// رد خطأ من واجهة برمجية (GitHub / Claude / Gemini).
class ApiException extends FactoryException {
  const ApiException(super.message, {this.statusCode, super.details});

  final int? statusCode;
}

/// خطأ قادم من GitHub تحديداً (يميّزه عن أخطاء أدوات الذكاء الاصطناعي لتبديل الحساب).
class GitHubApiException extends ApiException {
  const GitHubApiException(super.message, {super.statusCode, super.details});
}

/// ألغى المستخدم العملية.
class CancelledException extends FactoryException {
  const CancelledException() : super('تم إلغاء العملية');
}

/// أداة بسيطة لإلغاء العمليات الطويلة.
class CancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;

  void check() {
    if (_cancelled) throw const CancelledException();
  }
}

/// دفتر أخطاء التطبيق: كل خطأ يظهر للمستخدم يُسجَّل (مع نوعه ووقته) ليُنسخ كله بضغطة بدل لقطات الشاشة.
class ErrorJournal {
  ErrorJournal._();

  static const String _key = 'errorJournal.v1';
  static final List<({int t, String type, String message})> entries = [];
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null) return;
      final d = jsonDecode(raw);
      if (d is List) {
        entries.clear();
        for (final e in d) {
          if (e is Map) {
            entries.add((t: (e['t'] as num?)?.toInt() ?? 0, type: '${e['y'] ?? ''}', message: '${e['m'] ?? ''}'));
          }
        }
        changes.value++;
      }
    } catch (_) {}
  }

  static void add(Object error, String message) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (entries.isNotEmpty && entries.first.message == message && now - entries.first.t < 5000) return;
    entries.insert(0, (t: now, type: error.runtimeType.toString(), message: message));
    if (entries.length > 40) entries.removeRange(40, entries.length);
    changes.value++;
    _save();
  }

  static void clear() {
    entries.clear();
    changes.value++;
    _save();
  }

  static Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode([for (final e in entries) {'t': e.t, 'y': e.type, 'm': e.message}]));
    } catch (_) {}
  }

  /// نص كامل جاهز للنسخ والإرسال.
  static String report() {
    final b = StringBuffer('سجل أخطاء مصنع التطبيقات (${entries.length}):\n');
    for (final e in entries.take(25)) {
      final d = DateTime.fromMillisecondsSinceEpoch(e.t).toLocal().toString().substring(0, 19);
      b.writeln('[$d] (${e.type}) ${e.message}');
    }
    return b.toString();
  }
}

/// تحويل أي استثناء إلى رسالة عربية واضحة.
String friendlyError(Object error) {
  final m = _friendly(error);
  ErrorJournal.add(error, m);
  return m;
}

String _friendly(Object error) {
  if (error is FactoryException) return error.message;
  if (error is TimeoutException) {
    return 'انتهت مهلة الاتصال. تحقق من الإنترنت وحاول مرة أخرى.';
  }
  if (error is SocketException) {
    return 'لا يوجد اتصال بالإنترنت أو تعذر الوصول إلى الخادم.';
  }
  if (error is HandshakeException) {
    return 'تعذر إنشاء اتصال آمن (SSL). تحقق من الشبكة أو التاريخ على الجهاز.';
  }
  if (error is http.ClientException) {
    return 'انقطع الاتصال أثناء الطلب: ${error.message}';
  }
  if (error is FormatException) {
    return 'استجابة غير متوقعة من الخادم: ${error.message}';
  }
  return 'حدث خطأ غير متوقع: $error';
}
