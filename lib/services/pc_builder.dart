import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/errors.dart';
import 'github_builder.dart';
import 'http_transport.dart';

/// نتيجة بناء على «معمل الكمبيوتر».
class PcBuildResult {
  const PcBuildResult({
    required this.success,
    required this.message,
    this.log = '',
    this.apk,
    this.infra = false,
    this.seconds = 0,
  });

  final bool success;
  final String message;
  final String log;
  final Uint8List? apk;

  /// true: المشكلة في الوصول للكمبيوتر/الرمز (وليست في كود المشروع) فيصلح التحويل لمزوّد آخر.
  final bool infra;
  final int seconds;
}

/// يبني APK على كمبيوتر المستخدم عبر خادم BuildFarm (server.py): رفع ZIP ← متابعة ← تنزيل.
/// يدعم Flutter وأندرويد Kotlin (الخادم يتعرف على النوع من محتوى الـ ZIP).
class PcBuilder {
  /// فشل تحميل (شبكة) لا يدلّ على خطأ في الكود.
  static bool isNetworkFailure(String log) =>
      log.contains('SSLException') ||
      log.contains('bad_record_mac') ||
      log.contains('Could not GET') ||
      log.contains('Could not HEAD') ||
      log.contains('Could not download') ||
      log.contains('Read timed out') ||
      log.contains('Connection reset') ||
      log.contains('UnknownHostException');

  PcBuilder({required String url, required this.token, HttpTransport? transport, this.cancel})
      : base = normalizeUrl(url),
        _t = transport ?? HttpTransport();

  final String base;
  final String token;
  final CancelToken? cancel;
  final HttpTransport _t;

  static String normalizeUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'http://$s';
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Map<String, String> get _h => {'X-Token': token.trim()};

  Uri _u(String path) => Uri.parse('$base$path');

  /// يتحقق من الوصول للخادم وصحة الرمز. يرجع رسالة نجاح أو يرمي [FactoryException].
  Future<String> check() async {
    if (base.isEmpty) throw const FactoryException('أدخل عنوان معمل الكمبيوتر في الإعدادات.');
    final res = await _t.send('GET', _u('/api/ping'), headers: _h, timeout: const Duration(seconds: 10), retries: 0);
    if (res.statusCode != 200) {
      throw ApiException('الخادم رد بخطأ (HTTP ${res.statusCode})', statusCode: res.statusCode);
    }
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    if (j is Map && j['auth'] == true) return 'متصل بمعمل الكمبيوتر ✔';
    throw const ApiException('الخادم يعمل لكن الرمز غير صحيح.', statusCode: 401);
  }

  /// فحص سريع (6 ثوانٍ) لوصول الكمبيوتر قبل رفع ملف كبير. يرجع null إن كان متاحاً، وإلا سبب الفشل بالعربية.
  /// يمنع الانتظار الطويل عندما يكون الهاتف على شبكة لا تصل للكمبيوتر (مثل واي فاي يعزل الأجهزة).
  Future<String?> quickPing() async {
    if (base.isEmpty) return 'عنوان معمل الكمبيوتر غير مكتوب في الإعدادات.';
    try {
      final res = await _t.send('GET', _u('/api/ping'), headers: _h, timeout: const Duration(seconds: 6), retries: 1);
      if (res.statusCode == 401) return 'رمز معمل الكمبيوتر غير صحيح.';
      if (res.statusCode != 200) return 'الخادم رد بخطأ (HTTP ${res.statusCode}).';
      return null;
    } on FactoryException {
      return unreachableHint;
    } catch (_) {
      return unreachableHint;
    }
  }

  /// هل خادم المعمل يدعم مشاريع Kotlin (نسخة server.py الجديدة)؟ يرجع null إن كان يدعمها، وإلا السبب بالعربية.
  Future<String?> kotlinSupportProblem() async {
    final down = await quickPing();
    if (down != null) return down;
    try {
      final res = await _t.send('GET', _u('/api/ping'), headers: _h, timeout: const Duration(seconds: 6), retries: 0);
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is Map && j['kotlin'] == true) return null;
    } catch (_) {}
    return 'خادم المعمل على الكمبيوتر قديم ولا يبني مشاريع Kotlin. حدّث ملفات المعمل (BuildFarm_kit_v2)، ثم شغّل 4_add_kotlin.bat ثم 3_server.bat.';
  }

  /// هل خادم المعمل يدعم بناء AAB للنشر (server.py نسخة 3)؟ يرجع null إن كان يدعمه، وإلا السبب بالعربية.
  Future<String?> aabSupportProblem() async {
    final down = await quickPing();
    if (down != null) return down;
    // الفحص قد يفشل مؤقتاً (بطء الشبكة أو انشغال الخادم)، فنعيده 3 مرات قبل الحكم.
    var reached = false;
    for (var i = 0; i < 3; i++) {
      try {
        final res = await _t.send('GET', _u('/api/ping'), headers: _h, timeout: const Duration(seconds: 10), retries: 0);
        final j = jsonDecode(utf8.decode(res.bodyBytes));
        reached = true;
        if (j is Map && j['aab'] == true) return null;
        break;
      } catch (_) {
        await Future.delayed(const Duration(seconds: 2));
      }
    }
    if (!reached) {
      return 'تعذر الاتصال بخادم المعمل الآن (لم يرد على الفحص). تأكد أن الكمبيوتر شغّال وأن 3_server.bat مفتوح وTailscale متصل، ثم أعد المحاولة.';
    }
    return 'خادم المعمل على الكمبيوتر لا يبني ملف AAB للنشر. استبدل ملف server.py في مجلد BuildFarm بالنسخة الجديدة، ثم أعد تشغيل 3_server.bat.';
  }

  /// هل خادم المعمل يدعم بناء نسخة ويندوز (server.py نسخة 4)؟ null إن كان يدعمها، وإلا السبب بالعربية.
  Future<String?> windowsSupportProblem() async {
    final down = await quickPing();
    if (down != null) return down;
    try {
      final res = await _t.send('GET', _u('/api/ping'), headers: _h, timeout: const Duration(seconds: 10), retries: 1);
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is Map && j['windows'] == true) return null;
    } catch (_) {}
    return 'خادم المعمل على الكمبيوتر قديم ولا يبني نسخة ويندوز. استبدل ملف server.py في مجلد BuildFarm بالنسخة 4، ثم أعد تشغيل 3_server.bat.';
  }

  static const String unreachableHint =
      'تعذر الوصول للكمبيوتر. تأكد أن 3_server.bat شغّال وأن الكمبيوتر غير نائم، وأن الهاتف على نفس الشبكة. '
      'إن كان الراوتر يمنع الأجهزة من رؤية بعضها فاستخدم Tailscale على الجهازين واكتب عنوان الكمبيوتر الذي يبدأ بـ 100.';

  /// ارفع [zip] وابنِ. [onStatus] يُستدعى بالحالة والثواني وآخر سطور السجل.
  Future<PcBuildResult> build(
    Uint8List zip,
    String name, {
    void Function(String status, int seconds, String logTail)? onStatus,
    Duration timeout = const Duration(minutes: 50),
    bool aab = false,
    bool windows = false,
  }) async {
    final sw = Stopwatch()..start();
    String? id;
    final down = windows ? await windowsSupportProblem() : await quickPing();
    if (down != null) {
      return PcBuildResult(success: false, infra: true, message: down, seconds: sw.elapsed.inSeconds);
    }
    try {
      final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_');
      final up = await _t.send(
        'POST',
        _u('/api/build'),
        headers: {
          ..._h,
          'X-Name': safe.isEmpty ? 'app' : safe,
          'Content-Type': 'application/zip',
          if (aab) 'X-Mode': 'aab',
          if (windows) 'X-Mode': 'windows',
        },
        body: zip,
        timeout: const Duration(minutes: 3),
        retries: 1,
      );
      if (up.statusCode == 401) {
        return const PcBuildResult(success: false, infra: true, message: 'رمز معمل الكمبيوتر غير صحيح.');
      }
      if (up.statusCode != 200) {
        return PcBuildResult(success: false, infra: true, message: 'رفض الخادم الملف (HTTP ${up.statusCode}).');
      }
      id = (jsonDecode(utf8.decode(up.bodyBytes)) as Map)['id'] as String;
      onStatus?.call('queued', 0, '');

      var misses = 0;
      while (true) {
        if (cancel?.isCancelled ?? false) {
          await _cancelJob(id);
          throw const CancelledException();
        }
        if (sw.elapsed > timeout) {
          await _cancelJob(id);
          return PcBuildResult(success: false, infra: true, message: 'انتهت مهلة البناء على الكمبيوتر.', seconds: sw.elapsed.inSeconds);
        }
        await Future<void>.delayed(const Duration(seconds: 4));
        Map<dynamic, dynamic> j = const {};
        try {
          final r = await _t.send('GET', _u('/api/jobs/$id'), headers: _h, timeout: const Duration(seconds: 20), retries: 0);
          if (r.statusCode != 200) throw ApiException('HTTP ${r.statusCode}', statusCode: r.statusCode);
          j = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
          misses = 0;
        } on CancelledException {
          rethrow;
        } on FactoryException {
          // انقطاع مؤقت (واي فاي/نفق): نصبر قليلاً قبل الحكم بالفشل.
          if (++misses >= 15) {
            return PcBuildResult(success: false, infra: true, message: 'انقطع الاتصال بالكمبيوتر أثناء البناء.', seconds: sw.elapsed.inSeconds);
          }
          continue;
        }
        final st = '${j['status']}';
        final log = '${j['log'] ?? ''}';
        onStatus?.call(st, sw.elapsed.inSeconds, log.length > 400 ? log.substring(log.length - 400) : log);
        if (st == 'success') {
          final kindWord = windows ? 'ZIP ويندوز' : (aab ? 'AAB' : 'APK');
          final apkRes = await _t.send('GET', _u('/api/jobs/$id/${windows ? 'zip' : (aab ? 'aab' : 'apk')}'), headers: _h, timeout: const Duration(minutes: 5), retries: 2);
          if (apkRes.statusCode != 200 || apkRes.bodyBytes.length < (aab ? 20 : 100) * 1024) {
            return PcBuildResult(success: false, infra: true, message: 'تعذر تنزيل ملف $kindWord من الكمبيوتر (HTTP ${apkRes.statusCode}).', seconds: sw.elapsed.inSeconds);
          }
          // الحقل apk يحمل بايتات الملف الناتج (APK أو AAB حسب الوضع).
          return PcBuildResult(success: true, message: 'نجح البناء على الكمبيوتر', apk: apkRes.bodyBytes, seconds: sw.elapsed.inSeconds);
        }
        if (st == 'failed' || st == 'canceled') {
          var full = log;
          try {
            final lr = await _t.send('GET', _u('/api/jobs/$id/log'), headers: _h, timeout: const Duration(seconds: 30), retries: 1);
            if (lr.statusCode == 200) full = utf8.decode(lr.bodyBytes, allowMalformed: true);
          } catch (_) {}
          if (full.length > 60000) full = full.substring(full.length - 60000);
          return PcBuildResult(
            success: false,
            // «failed» بلا APK = خطأ في الكود (أو في الخادم نفسه إن كتب SERVER ERROR).
            infra: st == 'canceled' || full.contains('SERVER ERROR'),
            message: '${j['message'] ?? 'فشل البناء'}',
            // نفس تلخيص GitHub/GitLab: السبب الجذري ثم أسطر الخطأ ثم آخر السجل.
            log: GitHubBuilder.condenseLog(full),
            seconds: sw.elapsed.inSeconds,
          );
        }
      }
    } on CancelledException {
      rethrow;
    } on NetworkException catch (e) {
      return PcBuildResult(success: false, infra: true, message: '${PcBuilder.unreachableHint}\n(${e.message.split('\n').first})', seconds: sw.elapsed.inSeconds);
    } on FactoryException catch (e) {
      return PcBuildResult(success: false, infra: true, message: e.message, seconds: sw.elapsed.inSeconds);
    } catch (e) {
      return PcBuildResult(success: false, infra: true, message: 'خطأ غير متوقع في معمل الكمبيوتر: $e', seconds: sw.elapsed.inSeconds);
    }
  }

  Future<void> _cancelJob(String id) async {
    try {
      await _t.send('DELETE', _u('/api/jobs/$id'), headers: _h, timeout: const Duration(seconds: 10), retries: 0);
    } catch (_) {}
  }
}
