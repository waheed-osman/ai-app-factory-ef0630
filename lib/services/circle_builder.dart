import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/errors.dart';
import 'github_builder.dart';
import 'http_transport.dart';

class CircleBuildResult {
  const CircleBuildResult({
    required this.success,
    this.jobNumber,
    this.pipelineUrl,
    this.log = '',
    this.infra = false,
    this.message = '',
    this.artifactUrl,
  });

  final bool success;
  final int? jobNumber;
  final String? pipelineUrl;
  final String log;

  /// فشل بسبب الحساب/الحصة/الإعداد وليس بسبب الكود.
  final bool infra;
  final String message;
  final String? artifactUrl;
}

/// بنّاء احتياطي ثالث: يبني APK على CircleCI انطلاقاً من مستودع GitHub الموجود (الاستضافة مجانية حتى لو انتهت دقائق Actions).
class CircleBuilder {
  CircleBuilder({required String token, HttpTransport? transport, CancelToken? cancel})
      : _token = token.trim(),
        _t = transport ?? HttpTransport(),
        _cancel = cancel;

  final String _token;
  final HttpTransport _t;
  final CancelToken? _cancel;

  static const String _api = 'https://circleci.com/api/v2';
  static const String _v1 = 'https://circleci.com/api/v1.1';

  Map<String, String> get _headers => {
        'Circle-Token': _token,
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'User-Agent': 'ai-app-factory',
      };

  Future<void> _wait(Duration d) async {
    var left = d.inMilliseconds;
    while (left > 0) {
      _cancel?.check();
      final step = left > 500 ? 500 : left;
      await Future<void>.delayed(Duration(milliseconds: step));
      left -= step;
    }
    _cancel?.check();
  }

  String _detail(http.Response res) {
    try {
      final d = jsonDecode(utf8.decode(res.bodyBytes));
      if (d is Map && d['message'] != null) return '${d['message']}';
    } catch (_) {}
    return '';
  }

  ApiException _error(http.Response res, String action) {
    final code = res.statusCode;
    final detail = _detail(res);
    final hint = switch (code) {
      401 => 'توكن CircleCI غير صالح',
      403 => 'لا توجد صلاحية على المشروع',
      404 => 'المشروع غير موجود في CircleCI (لم يُربط بعد أو الحساب غير مربوط بـ GitHub)',
      429 => 'طلبات كثيرة',
      _ => 'خطأ من CircleCI',
    };
    return ApiException('$action: $hint [$code]${detail.isEmpty ? '' : ' - $detail'}', statusCode: code, details: detail);
  }

  Future<dynamic> _get(String url, String action) async {
    _cancel?.check();
    final res = await _t.send('GET', Uri.parse(url), headers: _headers);
    if (res.statusCode != 200) throw _error(res, action);
    if (res.bodyBytes.isEmpty) return <String, dynamic>{};
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// فحص التوكن: يرجع اسم المستخدم.
  Future<String> currentUser() async {
    final d = await _get('$_api/me', 'التحقق من توكن CircleCI');
    return d is Map ? '${d['login'] ?? d['name'] ?? ''}' : '';
  }

  /// يربط مستودع GitHub بـ CircleCI (آمن إن كان مربوطاً مسبقاً).
  Future<void> follow(String fullName) async {
    _cancel?.check();
    final res = await _t.send('POST', Uri.parse('$_v1/project/github/$fullName/follow'), headers: _headers, body: '{}');
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw _error(res, 'ربط المستودع بـ CircleCI');
    }
  }

  static const Set<String> _bad = {'failed', 'error', 'canceled', 'unauthorized', 'failing', 'not_run'};

  Future<CircleBuildResult> buildAndWait(
    String fullName, {
    required void Function(String status, int seconds) onStatus,
    Duration timeout = const Duration(minutes: 50),
  }) async {
    final slug = 'gh/$fullName';
    _cancel?.check();
    final res = await _t.send(
      'POST',
      Uri.parse('$_api/project/$slug/pipeline'),
      headers: _headers,
      body: jsonEncode({'branch': 'main'}),
    );
    if (res.statusCode != 200 && res.statusCode != 201) throw _error(res, 'تشغيل البناء على CircleCI');
    final p = jsonDecode(utf8.decode(res.bodyBytes));
    final pipelineId = p is Map ? '${p['id']}' : '';
    if (pipelineId.isEmpty) {
      return const CircleBuildResult(success: false, infra: true, message: 'CircleCI لم يُرجع رقم التشغيل.');
    }
    final started = DateTime.now();
    // الدفع إلى GitHub يطلق تشغيلاً تلقائياً من CircleCI بجانب التشغيل الذي نطلبه، وقد يُلغى أحدهما أو يتأخر.
    // لذلك نراقب كل التشغيلات الحديثة على الفرع، وأيّها نجح نأخذ منه الـ APK.
    final numbers = <String, int>{pipelineId: (p['number'] as num?)?.toInt() ?? 0};
    final errorsChecked = <String>{};
    var lastStatus = '';
    var loops = 0;
    while (true) {
      await _wait(const Duration(seconds: 10));
      loops++;
      final sec = DateTime.now().difference(started).inSeconds;
      if (sec > timeout.inSeconds) {
        return CircleBuildResult(success: false, infra: true, message: 'تجاوز البناء على CircleCI ${timeout.inMinutes} دقيقة.');
      }
      if (loops % 3 == 1) {
        try {
          final list = await _get('$_api/project/$slug/pipeline?branch=main', 'قائمة التشغيلات');
          final items = (list is Map ? list['items'] : null) as List? ?? const [];
          for (final it in items.whereType<Map>()) {
            final created = DateTime.tryParse('${it['created_at']}');
            if (created != null && created.isAfter(started.subtract(const Duration(minutes: 3)))) {
              numbers['${it['id']}'] = (it['number'] as num?)?.toInt() ?? 0;
            }
          }
        } on FactoryException {
          // قائمة التشغيلات إضافية؛ نكمل بالتشغيل الأصلي.
        }
      }
      var anyActive = false;
      CircleBuildResult? failure;
      String? statusNow;
      for (final e in numbers.entries) {
        final r = await _probe(slug, fullName, e.key, e.value, errorsChecked);
        if (r.result != null && r.result!.success) return r.result!;
        if (r.active) {
          anyActive = true;
          statusNow = r.status;
        } else if (r.result != null) {
          // نفضّل فشلاً حقيقياً على الإلغاء.
          if (failure == null || (failure.message.contains('canceled') && !r.result!.message.contains('canceled'))) failure = r.result;
        }
        statusNow ??= r.status;
      }
      final st = statusNow ?? 'created';
      if (st != lastStatus || loops % 6 == 0) {
        lastStatus = st;
        onStatus(st, sec);
      }
      if (!anyActive && failure != null) return failure;
    }
  }

  /// يفحص تشغيلاً واحداً. active=true يعني ما زال يعمل أو في الانتظار.
  Future<({CircleBuildResult? result, bool active, String status})> _probe(
    String slug,
    String fullName,
    String pipelineId,
    int pipelineNumber,
    Set<String> errorsChecked,
  ) async {
    final pl = await _get('$_api/pipeline/$pipelineId', 'حالة التشغيل');
    if (pl is Map && pl['errors'] is List && (pl['errors'] as List).isNotEmpty && errorsChecked.add(pipelineId)) {
      final errs = (pl['errors'] as List).whereType<Map>().toList();
      final text = errs.map((e) => '${e['type']}: ${e['message']}').join(' | ');
      return (
        // خطأ إعداد في ملف CircleCI يتولّده المصنع، وليس خطأ في كود المشروع: لا يُعالَج بتعديل الكود.
        result: CircleBuildResult(success: false, infra: true, message: 'CircleCI: $text'),
        active: false,
        status: 'errored',
      );
    }
    final wf = await _get('$_api/pipeline/$pipelineId/workflow', 'سير العمل');
    final items = (wf is Map ? wf['items'] : null) as List? ?? const [];
    if (items.isEmpty) return (result: null, active: true, status: 'created');
    final w = items.first as Map;
    final workflowId = '${w['id']}';
    final st = '${w['status']}';
    if (st == 'running' || st == 'created' || st == 'on_hold' || st == 'failing') {
      return (result: null, active: true, status: st);
    }
    final url = 'https://app.circleci.com/pipelines/$slug/$pipelineNumber/workflows/$workflowId';
    final jobs = await _get('$_api/workflow/$workflowId/job', 'مهام البناء');
    final jl = ((jobs is Map ? jobs['items'] : null) as List? ?? const []).whereType<Map>().toList();
    final job = jl.isEmpty ? null : jl.first;
    final number = job == null ? null : (job['job_number'] as num?)?.toInt();
    final jst = job == null ? st : '${job['status']}';
    if (st == 'success' && number != null) {
      final arts = await _get('$_api/project/$slug/$number/artifacts', 'ملفات الناتج');
      final list = ((arts is Map ? arts['items'] : null) as List? ?? const []).whereType<Map>();
      String? apkUrl;
      for (final a in list) {
        if ('${a['path']}'.toLowerCase().endsWith('.apk')) apkUrl = '${a['url']}';
      }
      if (apkUrl == null) {
        return (
          result: CircleBuildResult(success: false, pipelineUrl: url, jobNumber: number, message: 'نجح البناء لكن لا يوجد APK في الناتج.', log: 'No APK artifact produced.'),
          active: false,
          status: st,
        );
      }
      return (
        result: CircleBuildResult(success: true, pipelineUrl: url, jobNumber: number, artifactUrl: apkUrl, message: 'نجح'),
        active: false,
        status: st,
      );
    }
    if (_bad.contains(st) || _bad.contains(jst) || jst == 'infrastructure_fail' || jst == 'timedout' || jst == 'blocked') {
      if (st == 'canceled' || jst == 'canceled') {
        return (
          result: CircleBuildResult(success: false, infra: true, pipelineUrl: url, jobNumber: number, message: 'أُلغي التشغيل على CircleCI (canceled).'),
          active: false,
          status: st,
        );
      }
      if (jst == 'infrastructure_fail' || jst == 'blocked' || jst == 'unauthorized' || st == 'unauthorized' || number == null) {
        return (
          result: CircleBuildResult(
            success: false,
            infra: true,
            pipelineUrl: url,
            jobNumber: number,
            message: 'CircleCI لم يشغّل البناء (الحالة: $jst/$st). غالباً الحصة المجانية أو ربط الحساب.',
          ),
          active: false,
          status: st,
        );
      }
      final log = await _failedLog(fullName, number);
      return (
        result: CircleBuildResult(success: false, pipelineUrl: url, jobNumber: number, message: 'فشل البناء على CircleCI ($jst).', log: log),
        active: false,
        status: st,
      );
    }
    return (
      result: CircleBuildResult(success: false, infra: true, pipelineUrl: url, message: 'حالة غير متوقعة من CircleCI: $st'),
      active: false,
      status: st,
    );
  }

  /// سجل الخطوات الفاشلة (API القديم هو الوحيد الذي يعطي روابط السجل).
  Future<String> _failedLog(String fullName, int number) async {
    try {
      final d = await _get('$_v1/project/github/$fullName/$number', 'سجل البناء');
      final steps = (d is Map ? d['steps'] : null) as List? ?? const [];
      final buf = StringBuffer();
      for (final s in steps.whereType<Map>()) {
        for (final a in (s['actions'] as List? ?? const []).whereType<Map>()) {
          if ('${a['status']}' != 'failed' && a['failed'] != true) continue;
          final out = a['output_url'];
          if (out is String && out.isNotEmpty) {
            final res = await _t.send('GET', Uri.parse(out));
            if (res.statusCode == 200) {
              final j = jsonDecode(utf8.decode(res.bodyBytes));
              if (j is List) {
                for (final m in j.whereType<Map>()) {
                  buf.writeln('${m['message'] ?? ''}');
                }
              }
            }
          }
        }
      }
      final raw = buf.toString();
      return raw.isEmpty ? 'تعذّر جلب سجل CircleCI.' : GitHubBuilder.condenseLog(raw);
    } on FactoryException catch (e) {
      return 'تعذّر جلب سجل CircleCI: ${e.message}';
    } catch (e) {
      return 'تعذّر جلب سجل CircleCI: $e';
    }
  }

  /// تنزيل الـ APK مع استئناف وإعادة محاولة (رابط CircleCI يتحوّل إلى S3 وقد ينقطع الاتصال أثناء التنزيل).
  Future<Uint8List> downloadApk(String url) async {
    Object? last;
    for (var round = 0; round < 3; round++) {
      _cancel?.check();
      try {
        final bytes = await _t.download(Uri.parse(url), headers: {'Circle-Token': _token});
        if (bytes.length > 100000) return bytes;
        last = const FactoryException('الملف المنزَّل أصغر من أن يكون APK.');
      } on CancelledException {
        rethrow;
      } on ApiException catch (e) {
        if (e.statusCode == 401 || e.statusCode == 403 || e.statusCode == 404) rethrow;
        last = e;
      } on FactoryException catch (e) {
        last = e;
      }
      await _wait(Duration(seconds: 5 * (round + 1)));
    }
    if (last is FactoryException) throw last;
    throw NetworkException('تعذر تنزيل الـ APK من CircleCI: $last');
  }
}
