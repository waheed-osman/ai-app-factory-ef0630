import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/errors.dart';
import 'http_transport.dart';

/// نتيجة بناء على Codemagic.
class CmBuildResult {
  const CmBuildResult({
    required this.success,
    required this.message,
    this.apk,
    this.extraApk,
    this.log = '',
    this.infra = false,
    this.seconds = 0,
    this.buildId,
    this.buildUrl,
  });

  final bool success;
  final String message;
  final Uint8List? apk;

  /// عند بناء AAB: نسخة APK للتجربة على الهاتف (إن وُجدت بين الناتج).
  final Uint8List? extraApk;

  /// سجل الفشل إن أمكن قراءته (قد يكون فارغاً: Codemagic لا يعرض السجل كاملاً عبر الـ API).
  final String log;

  /// المشكلة في الحساب/التوكن/الإعداد (وليست في كود المشروع) فيصلح التحويل لمزوّد آخر.
  final bool infra;
  final int seconds;
  final String? buildId;
  final String? buildUrl;
}

/// يشغّل بناء APK على Codemagic (الكود يُرفع قبلها إلى مستودع GitLab ثابت مربوط بالتطبيق).
/// لا يعالج رفع الكود: ذلك من مسؤولية [GitLabBuilder.pushFiles].
class CodemagicBuilder {
  CodemagicBuilder({
    required String token,
    required String appId,
    this.workflow = 'apk',
    this.branch = 'main',
    HttpTransport? transport,
    this.cancel,
  })  : token = token.trim(),
        appId = appId.trim(),
        _t = transport ?? HttpTransport();

  final String token;
  final String appId;

  /// مفتاح الـ workflow داخل codemagic.yaml.
  final String workflow;
  final String branch;
  final CancelToken? cancel;
  final HttpTransport _t;

  static const String _v3 = 'https://codemagic.io/api/v3';
  static const String _v1 = 'https://api.codemagic.io';

  Map<String, String> get _h => {
        'x-auth-token': token,
        'Content-Type': 'application/json',
        'User-Agent': 'ai-app-factory',
      };

  String _detail(String body) {
    try {
      final d = jsonDecode(body);
      if (d is Map) {
        final det = d['detail'];
        final errs = d['errors'];
        final parts = <String>[];
        if (det is String && det.isNotEmpty) parts.add(det);
        if (errs is List) {
          for (final e in errs) {
            if (e is Map && e['message'] != null) parts.add('${e['message']}');
          }
        }
        if (parts.isNotEmpty) return parts.join(' - ');
        final m = d['message'] ?? d['error'];
        if (m != null) return '$m';
      }
    } catch (_) {}
    return body.length > 200 ? body.substring(0, 200) : body;
  }

  /// يتحقق من التوكن ومعرّف التطبيق. يرجع رسالة نجاح أو يرمي [FactoryException].
  Future<String> check() async {
    if (token.isEmpty) throw const FactoryException('أدخل توكن Codemagic في الإعدادات.');
    if (appId.isEmpty) throw const FactoryException('أدخل معرّف تطبيق Codemagic (App ID).');
    final res = await _t.send('GET', Uri.parse('$_v1/apps/$appId'), headers: _h, timeout: const Duration(seconds: 20), retries: 1);
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw ApiException('توكن Codemagic غير صحيح [${res.statusCode}]', statusCode: res.statusCode);
    }
    if (res.statusCode == 404) {
      throw const ApiException('معرّف التطبيق غير موجود في حسابك على Codemagic [404]', statusCode: 404);
    }
    if (res.statusCode != 200) {
      throw ApiException('Codemagic رد بخطأ [${res.statusCode}] ${_detail(utf8.decode(res.bodyBytes, allowMalformed: true))}', statusCode: res.statusCode);
    }
    var name = '';
    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is Map) {
        final a = j['application'];
        if (a is Map && a['appName'] != null) name = ' (${a['appName']})';
      }
    } catch (_) {}
    return 'متصل بـ Codemagic ✔$name';
  }

  String _urlFor(String id) => 'https://codemagic.io/app/$appId/build/$id';

  Future<void> _sleep(Duration d) async {
    var left = d.inMilliseconds;
    while (left > 0) {
      cancel?.check();
      final step = left > 500 ? 500 : left;
      await Future<void>.delayed(Duration(milliseconds: step));
      left -= step;
    }
    cancel?.check();
  }

  /// يبدأ البناء ويتابعه حتى ينتهي، ثم يُنزّل الـ APK عند النجاح.
  Future<CmBuildResult> buildAndWait({
    String ext = 'apk',
    void Function(String status, int seconds)? onStatus,
    Duration timeout = const Duration(minutes: 70),
  }) async {
    final sw = Stopwatch()..start();
    String? id;
    try {
      cancel?.check();
      final start = await _t.send(
        'POST',
        Uri.parse('$_v3/apps/$appId/builds'),
        headers: _h,
        body: jsonEncode({'workflow_id': workflow, 'branch': branch}),
        timeout: const Duration(seconds: 30),
        retries: 1,
      );
      final startBody = utf8.decode(start.bodyBytes, allowMalformed: true);
      if (!const {200, 201, 202}.contains(start.statusCode)) {
        final d = _detail(startBody);
        final code = start.statusCode;
        String why;
        if (code == 401 || code == 403) {
          why = 'توكن Codemagic غير صحيح أو بلا صلاحية';
        } else if (code == 402) {
          why = 'انتهت الدقائق المجانية على Codemagic (أو الحساب يحتاج تفعيل الدفع)';
        } else if (code == 404) {
          why = 'معرّف تطبيق Codemagic غير صحيح';
        } else if (code == 429) {
          why = 'طلبات كثيرة على Codemagic، جرّب بعد قليل';
        } else {
          why = 'رفض Codemagic تشغيل البناء';
        }
        return CmBuildResult(success: false, infra: true, message: '$why [$code]${d.isEmpty ? '' : ' - $d'}', seconds: sw.elapsed.inSeconds);
      }
      try {
        final j = jsonDecode(startBody);
        if (j is Map) {
          final data = j['data'];
          if (data is Map && data['id'] != null) {
            id = '${data['id']}';
          } else if (j['id'] != null) {
            id = '${j['id']}';
          } else if (j['buildId'] != null) {
            id = '${j['buildId']}';
          }
        }
      } catch (_) {}
      if (id == null || id.isEmpty) {
        return CmBuildResult(success: false, infra: true, message: 'لم يرجع Codemagic رقم البناء: $startBody', seconds: sw.elapsed.inSeconds);
      }
      onStatus?.call('queued', 0);

      var misses = 0;
      var last = '';
      while (true) {
        if (cancel?.isCancelled ?? false) {
          await _cancelBuild(id);
          throw const CancelledException();
        }
        if (sw.elapsed > timeout) {
          await _cancelBuild(id);
          return CmBuildResult(success: false, infra: true, message: 'انتهت مهلة البناء على Codemagic.', buildId: id, buildUrl: _urlFor(id), seconds: sw.elapsed.inSeconds);
        }
        await _sleep(const Duration(seconds: 8));
        Map<dynamic, dynamic> b = const {};
        try {
          final r = await _t.send('GET', Uri.parse('$_v3/builds/$id'), headers: _h, timeout: const Duration(seconds: 20), retries: 0);
          if (r.statusCode != 200) throw ApiException('HTTP ${r.statusCode}', statusCode: r.statusCode);
          final j = jsonDecode(utf8.decode(r.bodyBytes));
          final data = j is Map ? (j['data'] ?? j) : const {};
          b = data is Map ? data : const {};
          misses = 0;
        } on CancelledException {
          rethrow;
        } on FactoryException {
          if (++misses >= 12) {
            return CmBuildResult(success: false, infra: true, message: 'انقطع الاتصال بـ Codemagic أثناء البناء.', buildId: id, buildUrl: _urlFor(id), seconds: sw.elapsed.inSeconds);
          }
          continue;
        }
        final st = '${b['status']}';
        if (st != last) {
          last = st;
          onStatus?.call(st, sw.elapsed.inSeconds);
        }
        if (st == 'finished') {
          final apk = await _fetchApk(b, ext);
          if (apk == null) {
            final blog = await _fetchBuildLog(b);
            if (blog.isNotEmpty) {
              return CmBuildResult(
                success: false,
                message: 'فشل البناء على Codemagic. السجل: ${_urlFor(id)}',
                log: blog,
                buildId: id,
                buildUrl: _urlFor(id),
                seconds: sw.elapsed.inSeconds,
              );
            }
            return CmBuildResult(
              success: false,
              infra: true,
              message: 'انتهى بناء Codemagic لكن لم أجد ملف ${ext.toUpperCase()} بين الناتج. الملفات الموجودة: ${_artifactNames(b)}. افتح رابط البناء: ${_urlFor(id)}',
              buildId: id,
              buildUrl: _urlFor(id),
              seconds: sw.elapsed.inSeconds,
            );
          }
          final extra = ext == 'aab' ? await _fetchApk(b, 'apk') : null;
          return CmBuildResult(success: true, message: 'نجح البناء على Codemagic', apk: apk, extraApk: extra, buildId: id, buildUrl: _urlFor(id), seconds: sw.elapsed.inSeconds);
        }
        if (st == 'failed' || st == 'timeout') {
          final log = await _failureLog(id);
          return CmBuildResult(
            success: false,
            message: st == 'timeout' ? 'استغرق البناء وقتاً أطول من المسموح على Codemagic.' : 'فشل البناء على Codemagic. السجل: ${_urlFor(id)}',
            log: log,
            infra: st == 'timeout',
            buildId: id,
            buildUrl: _urlFor(id),
            seconds: sw.elapsed.inSeconds,
          );
        }
        if (st == 'canceled' || st == 'skipped') {
          return CmBuildResult(success: false, infra: true, message: 'أُلغي البناء على Codemagic ($st).', buildId: id, buildUrl: _urlFor(id), seconds: sw.elapsed.inSeconds);
        }
      }
    } on CancelledException {
      rethrow;
    } on NetworkException catch (e) {
      return CmBuildResult(success: false, infra: true, message: 'تعذر الوصول إلى Codemagic: ${e.message}', buildId: id, seconds: sw.elapsed.inSeconds);
    } on FactoryException catch (e) {
      return CmBuildResult(success: false, infra: true, message: e.message, buildId: id, seconds: sw.elapsed.inSeconds);
    }
  }

  String _artifactNames(Map build) {
    final l = build['artifacts'];
    if (l is! List || l.isEmpty) return 'لا شيء';
    return l.whereType<Map>().map((a) => '${a['name']}').join('، ');
  }

  Future<Uint8List?> _fetchApk(Map build, [String ext = 'apk']) async {
    final list = build['artifacts'];
    if (list is! List) return null;
    String? url;
    for (final a in list) {
      if (a is! Map) continue;
      final name = '${a['name']}'.toLowerCase();
      if (!name.endsWith('.$ext')) continue;
      final u = a['short_lived_download_url'] ?? a['url'];
      if (u is String && u.isNotEmpty) {
        url = u;
        if (name.contains('release')) break;
      }
    }
    if (url == null) return null;
    final uri = Uri.parse(url);
    try {
      // الرابط قصير العمر غالباً لا يحتاج توثيقاً؛ نجرّب بدونه أولاً ثم بالتوكن.
      return await _t.download(uri);
    } on FactoryException {
      return await _t.download(uri, headers: {'x-auth-token': token});
    }
  }

  /// ينزّل build_log.txt (يكتبه سكريبت البناء) من نواتج البناء.
  Future<String> _fetchBuildLog(Map build) async {
    try {
      final list = build['artifacts'];
      if (list is! List) return '';
      for (final a in list) {
        if (a is! Map) continue;
        if ('${a['name']}'.toLowerCase() != 'build_log.txt') continue;
        final u = a['short_lived_download_url'] ?? a['url'];
        if (u is! String || u.isEmpty) continue;
        final uri = Uri.parse(u);
        List<int> bytes;
        try {
          bytes = await _t.download(uri);
        } on FactoryException {
          bytes = await _t.download(uri, headers: {'x-auth-token': token});
        }
        final s = utf8.decode(bytes, allowMalformed: true);
        return s.length > 12000 ? s.substring(s.length - 12000) : s;
      }
    } on CancelledException {
      rethrow;
    } catch (_) {}
    return '';
  }

  /// محاولة قراءة سبب الفشل من خطوات البناء (تنسيق غير موثّق بالكامل؛ نجمع النصوص ذات الصلة فقط).
  Future<String> _failureLog(String id) async {
    try {
      final r = await _t.send('GET', Uri.parse('$_v3/builds/$id/actions'), headers: _h, timeout: const Duration(seconds: 20), retries: 0);
      if (r.statusCode != 200) return '';
      final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
      final out = <String>[];
      void walk(Object? n) {
        if (n is Map) {
          n.forEach((k, v) {
            final key = '$k'.toLowerCase();
            if (v is String && v.trim().isNotEmpty && (key.contains('log') || key.contains('error') || key.contains('message') || key == 'output')) {
              out.add(v);
            } else {
              walk(v);
            }
          });
        } else if (n is List) {
          for (final e in n) {
            walk(e);
          }
        }
      }

      walk(j);
      final s = out.join('\n');
      return s.length > 12000 ? s.substring(s.length - 12000) : s;
    } catch (_) {
      return '';
    }
  }

  Future<void> _cancelBuild(String id) async {
    try {
      await _t.send('POST', Uri.parse('$_v3/builds/$id/cancel'), headers: _h, timeout: const Duration(seconds: 10), retries: 0);
    } catch (_) {}
  }
}
