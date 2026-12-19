import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/errors.dart';
import 'http_transport.dart';

/// ينشر صفحة ثابتة (مثل سياسة الخصوصية) على GitHub Pages داخل مستودع عام واحد مخصص للصفحات فقط،
/// لكل تطبيق مجلد خاص به: https://USER.github.io/REPO/<slug>/
/// المستودع لا يحوي كوداً ولا مفاتيح، فقط صفحات HTML عامة بطبيعتها.
class PagesPublisher {
  PagesPublisher({required String token, HttpTransport? transport})
      : _token = token.trim(),
        _t = transport ?? HttpTransport();

  static const String repoName = 'app-policies';

  final String _token;
  final HttpTransport _t;

  Map<String, String> get _h => {
        'Authorization': 'Bearer $_token',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'ai-app-factory',
        'Content-Type': 'application/json; charset=utf-8',
      };

  Uri _u(String path) => Uri.parse('https://api.github.com$path');

  Map<String, dynamic> _json(http.Response r) {
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      return d is Map<String, dynamic> ? d : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  FactoryException _err(http.Response r, String action) {
    final msg = _json(r)['message'];
    final hint = switch (r.statusCode) {
      401 => 'التوكن غير صالح أو منتهي',
      403 => 'التوكن بلا صلاحية كافية (يلزم صلاحية repo)',
      404 => 'غير موجود أو بلا صلاحية',
      422 => 'طلب مرفوض من GitHub',
      _ => 'خطأ من GitHub',
    };
    return FactoryException('$action: $hint [${r.statusCode}]${msg is String ? ' - $msg' : ''}');
  }

  static String slugOf(String name) {
    final s = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return s.isEmpty ? 'app' : s;
  }

  /// يرجع الرابط العام النهائي. [slug] اسم مجلد التطبيق (حروف إنجليزية).
  Future<String> publish({required String slug, required String html}) async {
    final me = await _t.send('GET', _u('/user'), headers: _h);
    if (me.statusCode != 200) throw _err(me, 'قراءة حساب GitHub');
    final owner = _json(me)['login'] as String?;
    if (owner == null) throw const FactoryException('تعذّر معرفة اسم حساب GitHub.');

    // 1) المستودع (عام). موجود؟
    final repo = await _t.send('GET', _u('/repos/$owner/$repoName'), headers: _h);
    if (repo.statusCode == 404) {
      final c = await _t.send('POST', _u('/user/repos'),
          headers: _h,
          body: jsonEncode({
            'name': repoName,
            'description': 'Public privacy-policy pages for my apps (no code, no secrets).',
            'private': false,
            'auto_init': true,
          }));
      if (c.statusCode != 201) throw _err(c, 'إنشاء مستودع الصفحات');
    } else if (repo.statusCode != 200) {
      throw _err(repo, 'قراءة مستودع الصفحات');
    } else if (_json(repo)['private'] == true) {
      throw const FactoryException('مستودع app-policies موجود لكنه خاص. GitHub Pages المجانية تحتاج مستودعاً عاماً.');
    }
    final branch = (repo.statusCode == 200 ? _json(repo)['default_branch'] : null) as String? ?? 'main';

    // 2) الملف (ننتظر ثوانٍ لو المستودع جديد). sha لو موجود لتحديثه.
    final path = '$slug/index.html';
    String? sha;
    for (var i = 0; i < 4; i++) {
      final ex = await _t.send('GET', _u('/repos/$owner/$repoName/contents/$path?ref=$branch'), headers: _h);
      if (ex.statusCode == 200) {
        sha = _json(ex)['sha'] as String?;
        break;
      }
      if (ex.statusCode == 404) break;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    http.Response? put;
    for (var i = 0; i < 3; i++) {
      put = await _t.send('PUT', _u('/repos/$owner/$repoName/contents/$path'),
          headers: _h,
          body: jsonEncode({
            'message': 'Update privacy policy: $slug',
            'content': base64Encode(utf8.encode(html)),
            'branch': branch,
            if (sha != null) 'sha': sha,
          }));
      if (put.statusCode == 200 || put.statusCode == 201) break;
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    if (put == null || (put.statusCode != 200 && put.statusCode != 201)) throw _err(put!, 'رفع الصفحة');

    // 3) تفعيل Pages (409 = مفعّلة من قبل).
    final pg = await _t.send('POST', _u('/repos/$owner/$repoName/pages'),
        headers: _h, body: jsonEncode({'source': {'branch': branch, 'path': '/'}}));
    if (pg.statusCode != 201 && pg.statusCode != 409 && pg.statusCode != 200) {
      throw _err(pg, 'تفعيل GitHub Pages');
    }
    return 'https://${owner.toLowerCase()}.github.io/$repoName/$slug/';
  }
}
