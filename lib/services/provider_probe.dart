import 'dart:convert';

import '../core/errors.dart';
import 'http_transport.dart';
import 'quota_ledger.dart';

class ProbeLine {
  const ProbeLine(this.title, this.ok, this.detail, {this.advice = ''});

  final String title;
  final bool ok;
  final String detail;
  final String advice;
}

/// فحص حي لحالة GitHub وGitLab: التوكن، حد الطلبات، الحصة المتاحة، وسبب أي مشكلة.
class ProviderProbe {
  ProviderProbe(this._t);

  final HttpTransport _t;

  Future<(int, dynamic)> _get(String url, Map<String, String> headers) async {
    final res = await _t.send('GET', Uri.parse(url), headers: headers, timeout: const Duration(seconds: 20), retries: 1);
    dynamic body;
    try {
      body = res.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {}
    return (res.statusCode, body);
  }

  String _msg(dynamic body) {
    if (body is Map) {
      final m = body['message'] ?? body['error'];
      if (m != null) return '$m';
    }
    return '';
  }

  Future<List<ProbeLine>> github(String token) async {
    final out = <ProbeLine>[];
    if (token.trim().isEmpty) {
      return const [ProbeLine('GitHub', false, 'لا يوجد توكن.', advice: 'أضف توكن GitHub في الإعدادات، أو اعتمد على GitLab.')];
    }
    final h = {
      'Authorization': 'Bearer ${token.trim()}',
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'ai-app-factory',
    };
    String? login;
    try {
      final (code, body) = await _get('https://api.github.com/user', h);
      if (code == 200 && body is Map) {
        login = '${body['login']}';
        out.add(ProbeLine('GitHub: التوكن', true, 'سليم (الحساب $login).'));
      } else if (code == 401) {
        out.add(const ProbeLine('GitHub: التوكن', false, 'التوكن غير صالح أو منتهي [401].',
            advice: 'أنشئ توكن Classic جديداً بصلاحيتي repo وworkflow وحدّثه في الإعدادات.'));
        return out;
      } else {
        out.add(ProbeLine('GitHub: التوكن', false, 'رد غير متوقع [$code] ${_msg(body)}',
            advice: 'قد يكون GitHub نفسه لا يفتح الآن؛ جرّب لاحقاً أو استخدم GitLab.'));
      }
    } on FactoryException catch (e) {
      out.add(ProbeLine('GitHub: الوصول', false, e.message, advice: 'GitHub لا يفتح من شبكتك الآن. المصنع سيحوّل إلى GitLab تلقائياً.'));
      return out;
    }
    try {
      final (code, body) = await _get('https://api.github.com/rate_limit', h);
      if (code == 200 && body is Map && body['resources'] is Map) {
        final core = (body['resources'] as Map)['core'];
        if (core is Map) {
          final rem = core['remaining'];
          final lim = core['limit'];
          out.add(ProbeLine('GitHub: حد الطلبات', (rem is num ? rem : 1) > 20, 'المتبقي $rem من $lim في الساعة.'));
        }
      }
    } on FactoryException catch (_) {}
    if (login != null) {
      try {
        final (code, body) = await _get('https://api.github.com/users/$login/settings/billing/usage', h);
        if (code == 200 && body is Map && body['usageItems'] is List) {
          var minutes = 0.0;
          var net = 0.0;
          var gross = 0.0;
          for (final i in body['usageItems'] as List) {
            if (i is Map && '${i['product']}'.toLowerCase() == 'actions') {
              minutes += (i['quantity'] as num?)?.toDouble() ?? 0;
              net += (i['netAmount'] as num?)?.toDouble() ?? 0;
              gross += (i['grossAmount'] as num?)?.toDouble() ?? 0;
            }
          }
          final blocked = net > 0.5;
          out.add(ProbeLine(
            'GitHub Actions: الاستهلاك هذا الشهر',
            !blocked,
            '${minutes.toStringAsFixed(0)} دقيقة، التكلفة الإجمالية \$${gross.toStringAsFixed(2)}، المطلوب دفعه \$${net.toStringAsFixed(2)}.',
            advice: blocked ? 'تجاوزت الحصة المجانية. ابنِ على GitLab أو انتظر أول الشهر.' : '',
          ));
        } else {
          out.add(const ProbeLine('GitHub Actions: الاستهلاك', true, 'غير متاح بهذا التوكن عبر API (طبيعي). راجع github.com/settings/billing.'));
        }
      } on FactoryException catch (_) {}
    }
    final blocked = QuotaLedger.instance.blockedReason(QuotaLedger.githubKey(token));
    if (blocked != null) {
      out.add(ProbeLine('GitHub: آخر عطل سجّله المصنع', false, blocked, advice: 'المصنع يتجنب GitHub حالياً ويبني على GitLab.'));
    }
    return out;
  }

  Future<List<ProbeLine>> circle(String token) async {
    if (token.trim().isEmpty) {
      return const [ProbeLine('CircleCI', false, 'لا يوجد توكن.', advice: 'اختياري: أضف توكن CircleCI ليكون بديلاً ثالثاً.')];
    }
    final out = <ProbeLine>[];
    try {
      final (code, body) = await _get('https://circleci.com/api/v2/me', {'Circle-Token': token.trim(), 'User-Agent': 'ai-app-factory'});
      if (code == 200 && body is Map) {
        out.add(ProbeLine('CircleCI: التوكن', true, 'سليم (الحساب ${body['login'] ?? body['name'] ?? ''}).'));
      } else if (code == 401) {
        out.add(const ProbeLine('CircleCI: التوكن', false, 'التوكن غير صالح [401].', advice: 'أنشئ Personal API Token جديداً وحدّثه في الإعدادات.'));
        return out;
      } else {
        out.add(ProbeLine('CircleCI: التوكن', false, 'رد غير متوقع [$code] ${_msg(body)}'));
      }
    } on FactoryException catch (e) {
      out.add(ProbeLine('CircleCI: الوصول', false, e.message));
      return out;
    }
    final used = QuotaLedger.instance.minutesThisMonth('circleci');
    out.add(ProbeLine('CircleCI: استهلاك المصنع هذا الشهر', true, '${used.toStringAsFixed(0)} دقيقة (الحد المجاني التقريبي 3000 بحاسوب متوسط؛ تأكد من app.circleci.com).'));
    final blocked = QuotaLedger.instance.blockedReason('circleci');
    if (blocked != null) out.add(ProbeLine('CircleCI: آخر عطل سجّله المصنع', false, blocked));
    return out;
  }

  Future<List<ProbeLine>> gitlab(String token) async {
    final out = <ProbeLine>[];
    if (token.trim().isEmpty) {
      return const [ProbeLine('GitLab', false, 'لا يوجد توكن.', advice: 'أضف توكن GitLab (صلاحية api) في الإعدادات ليكون بديلاً احتياطياً.')];
    }
    final h = {'PRIVATE-TOKEN': token.trim(), 'User-Agent': 'ai-app-factory'};
    String? user;
    try {
      final (code, body) = await _get('https://gitlab.com/api/v4/user', h);
      if (code == 200 && body is Map) {
        user = '${body['username']}';
        out.add(ProbeLine('GitLab: التوكن', true, 'سليم (الحساب $user).'));
        final confirmed = body['confirmed_at'];
        if (confirmed == null) {
          out.add(const ProbeLine('GitLab: البريد', false, 'البريد غير مؤكد.', advice: 'أكّد بريدك من رسالة GitLab.'));
        }
      } else if (code == 401) {
        out.add(const ProbeLine('GitLab: التوكن', false, 'التوكن غير صالح أو منتهي [401].',
            advice: 'أنشئ توكناً جديداً (صلاحية api) وحدّثه في الإعدادات.'));
        return out;
      } else {
        out.add(ProbeLine('GitLab: التوكن', false, 'رد غير متوقع [$code] ${_msg(body)}'));
      }
    } on FactoryException catch (e) {
      out.add(ProbeLine('GitLab: الوصول', false, e.message, advice: 'GitLab لا يفتح من شبكتك الآن.'));
      return out;
    }
    if (user != null) {
      try {
        final (code, body) = await _get('https://gitlab.com/api/v4/namespaces?search=$user', h);
        if (code == 200 && body is List && body.isNotEmpty && body.first is Map) {
          final ns = body.first as Map;
          final limit = ns['shared_runners_minutes_limit'];
          final extra = ns['extra_shared_runners_minutes_limit'];
          if (limit != null) {
            out.add(ProbeLine('GitLab CI: الحصة الشهرية', true, 'الحد $limit دقيقة${extra != null ? ' + إضافي $extra' : ''}.'));
          }
        }
      } on FactoryException catch (_) {}
    }
    final used = QuotaLedger.instance.minutesThisMonth('gitlab');
    final left = (QuotaLedger.monthlyFreeMinutes['gitlab']! - used).clamp(0, 9999).toStringAsFixed(0);
    out.add(ProbeLine('GitLab CI: استهلاك المصنع هذا الشهر', used < 320, '${used.toStringAsFixed(0)} دقيقة بنى بها المصنع، المتبقي تقريباً $left من 400.',
        advice: used >= 320 ? 'اقتربت من الحد الشهري. وفّر الدقائق ببناء مشاريع أقل أو انتظر التجديد.' : ''));
    final blocked = QuotaLedger.instance.blockedReason('gitlab');
    if (blocked != null) {
      out.add(ProbeLine('GitLab: آخر عطل سجّله المصنع', false, blocked));
    }
    return out;
  }
}
