import 'dart:convert';
import 'dart:typed_data';

import '../core/errors.dart';
import 'http_transport.dart';

/// ينشر نسخة الويب المبنية (ZIP) على Netlify ويرجع رابطاً جاهزاً للفتح.
/// الموقع يُسمّى من اسم المستودع، فتحديثاته اللاحقة تذهب إلى نفس الرابط.
class NetlifyPublisher {
  NetlifyPublisher({required this.token, required this.transport});

  final String token;
  final HttpTransport transport;

  static const _api = 'https://api.netlify.com/api/v1';

  Map<String, String> get _auth => {
        'Authorization': 'Bearer ${token.trim()}',
        'Accept': 'application/json',
      };

  /// اسم موقع صالح (حروف صغيرة وأرقام وشرطات، حتى 63 حرفاً).
  static String siteName(String repoName) {
    var s = repoName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]+'), '-');
    s = s.replaceAll(RegExp(r'-+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    if (s.isEmpty) s = 'app';
    if (s.length > 60) s = s.substring(0, 60).replaceAll(RegExp(r'-+$'), '');
    return s;
  }

  ApiException _error(int code, String body, String what) {
    if (code == 401) {
      return ApiException(
        'مفتاح Netlify غير صحيح أو منتهي. أنشئ مفتاحاً جديداً من User settings ثم Applications ثم Personal access tokens.',
        statusCode: code,
        details: body,
      );
    }
    String msg = '';
    try {
      final j = jsonDecode(body);
      if (j is Map && j['message'] != null) msg = ': ${j['message']}';
    } catch (_) {}
    return ApiException('Netlify رفض $what (HTTP $code)$msg', statusCode: code, details: body);
  }

  /// يرجع معرّف الموقع ورابطه، وينشئ الموقع إن لم يكن موجوداً.
  Future<({String id, String url})> _ensureSite(String name) async {
    final existing = await transport.send(
      'GET',
      Uri.parse('$_api/sites/$name.netlify.app'),
      headers: _auth,
    );
    if (existing.statusCode == 200) {
      final j = jsonDecode(utf8.decode(existing.bodyBytes)) as Map<String, dynamic>;
      return (id: '${j['id']}', url: _siteUrl(j, name));
    }
    if (existing.statusCode == 401) {
      throw _error(401, existing.body, 'التحقق من الحساب');
    }

    var tryName = name;
    for (var i = 0; i < 3; i++) {
      final res = await transport.send(
        'POST',
        Uri.parse('$_api/sites'),
        headers: {..._auth, 'Content-Type': 'application/json'},
        body: jsonEncode({'name': tryName}),
      );
      if (res.statusCode == 200 || res.statusCode == 201) {
        final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        return (id: '${j['id']}', url: _siteUrl(j, tryName));
      }
      if (res.statusCode == 422) {
        // الاسم مأخوذ لدى حساب آخر: أضف لاحقة قصيرة.
        final tail = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
        final base = name.length > 52 ? name.substring(0, 52) : name;
        tryName = '$base-${tail.substring(tail.length - 5)}';
        continue;
      }
      throw _error(res.statusCode, res.body, 'إنشاء الموقع');
    }
    throw const ApiException('تعذر اختيار اسم متاح للموقع على Netlify.');
  }

  static String _siteUrl(Map<String, dynamic> j, String name) {
    final u = '${j['ssl_url'] ?? j['url'] ?? ''}';
    return u.isNotEmpty ? u : 'https://$name.netlify.app';
  }

  /// ينشر ملف ZIP (يحتوي index.html في جذره) ويرجع رابط الموقع.
  Future<String> publish({required String repoName, required Uint8List webZip}) async {
    final site = await _ensureSite(siteName(repoName));
    final res = await transport.send(
      'POST',
      Uri.parse('$_api/sites/${site.id}/deploys'),
      headers: {..._auth, 'Content-Type': 'application/zip'},
      body: webZip,
      timeout: const Duration(minutes: 3),
    );
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw _error(res.statusCode, res.body, 'رفع الموقع');
    }
    return site.url;
  }
}
