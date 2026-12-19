import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// حدث مسجَّل لمزوّد (github | gitlab | netlify).
class LedgerEvent {
  LedgerEvent({required this.t, required this.provider, required this.kind, required this.reason, this.minutes = 0});

  final int t;
  final String provider;

  /// ok | build | quota | auth | rate | network | other
  final String kind;
  final String reason;
  final double minutes;

  Map<String, dynamic> toJson() => {'t': t, 'p': provider, 'k': kind, 'r': reason, 'm': minutes};

  static LedgerEvent? fromJson(Object? j) {
    if (j is! Map) return null;
    return LedgerEvent(
      t: (j['t'] as num?)?.toInt() ?? 0,
      provider: '${j['p'] ?? ''}',
      kind: '${j['k'] ?? 'other'}',
      reason: '${j['r'] ?? ''}',
      minutes: (j['m'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// سجل الحصص والأعطال: يعرف المصنع أي مزوّد موقوف ولماذا، وكم دقيقة بناء استُهلكت هذا الشهر.
/// حتى لا يكرر المصنع الاصطدام بحصة منتهية، ويعرف المستخدم السبب بدل التخمين.
class QuotaLedger extends ChangeNotifier {
  QuotaLedger._();

  static final QuotaLedger instance = QuotaLedger._();

  static const String _key = 'quotaLedger.v1';

  /// الحد الشهري المجاني التقريبي لدقائق البناء (للتنبيه فقط).
  static const Map<String, int> monthlyFreeMinutes = {'gitlab': 400, 'github': 2000, 'circleci': 3000, 'codemagic': 500};

  static const Map<String, String> names = {'github': 'GitHub Actions', 'gitlab': 'GitLab CI', 'circleci': 'CircleCI', 'netlify': 'Netlify', 'pc': 'معمل الكمبيوتر', 'codemagic': 'Codemagic'};

  /// مفتاح حساب GitHub في السجل: لكل حساب حصته الخاصة (بصمة قصيرة من التوكن، لا يمكن استرجاع التوكن منها).
  static String githubKey(String token) {
    var h = 5381;
    for (final c in token.trim().codeUnits) {
      h = ((h * 33) ^ c) & 0x7fffffff;
    }
    return 'github:${h.toRadixString(16).padLeft(8, '0').substring(0, 6)}';
  }

  /// اسم عرض لأي مفتاح مزوّد.
  static String nameOf(String id) {
    if (id.startsWith('github:')) return 'GitHub (حساب ${id.substring(7)})';
    return names[id] ?? id;
  }

  final List<LedgerEvent> events = [];
  final Map<String, ({int until, String reason})> _blocks = {};
  bool _loaded = false;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null || raw.isEmpty) {
        _loaded = true;
        return;
      }
      final d = jsonDecode(raw);
      if (d is Map) {
        events.clear();
        for (final e in (d['events'] as List? ?? const [])) {
          final ev = LedgerEvent.fromJson(e);
          if (ev != null) events.add(ev);
        }
        _blocks.clear();
        final b = d['blocks'];
        if (b is Map) {
          for (final e in b.entries) {
            final v = e.value;
            if (v is Map) _blocks['${e.key}'] = (until: (v['u'] as num?)?.toInt() ?? 0, reason: '${v['r'] ?? ''}');
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    if (!_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _key,
        jsonEncode({
          'events': [for (final e in events.take(200)) e.toJson()],
          'blocks': {for (final e in _blocks.entries) e.key: {'u': e.value.until, 'r': e.value.reason}},
        }),
      );
    } catch (_) {}
  }

  // ------------------------------------------------------------ تصنيف

  /// يصنّف نص خطأ: quota (حصة/دفع)، auth (توكن/صلاحية)، rate (حد طلبات)، network، other.
  static String classify(String text) {
    final t = text.toLowerCase();
    if (RegExp(r'spending limit|payments? (have )?failed|job not started|not started|ci_quota|quota|exceeded your|out of (free )?minutes|billing|insufficient|credit|دقائق|الحصة|الدفع|حد الإنفاق').hasMatch(t)) {
      return 'quota';
    }
    if (RegExp(r'user_not_verified|unauthorized|bad credentials|\[401\]|\[403\]|invalid (api )?key|token|صلاحية|غير صالح|توثيق').hasMatch(t)) {
      return 'auth';
    }
    if (RegExp(r'rate limit|\[429\]|too many requests|طلبات كثيرة|حد الطلبات').hasMatch(t)) return 'rate';
    if (RegExp(r'socket|timeout|timed out|network|handshake|connection|انقطع|الشبكة|مهلة|\[5\d\d\]|404|not found').hasMatch(t)) {
      return 'network';
    }
    return 'other';
  }

  static String kindLabel(String k) {
    switch (k) {
      case 'ok':
        return 'نجح';
      case 'build':
        return 'فشل بناء (الكود)';
      case 'quota':
        return 'الحصة المجانية/الدفع';
      case 'auth':
        return 'توكن/صلاحية/توثيق';
      case 'rate':
        return 'حد الطلبات';
      case 'network':
        return 'شبكة/المزوّد لا يفتح';
      default:
        return 'غير مصنّف';
    }
  }

  static DateTime _nextMonthStart() {
    final n = DateTime.now().toUtc();
    return DateTime.utc(n.year, n.month + 1, 1);
  }

  // ------------------------------------------------------------ تسجيل

  /// يسجّل حدثاً، ويوقف المزوّد تلقائياً حسب نوع المشكلة.
  void record(String provider, String kind, String reason, {double minutes = 0}) {
    events.insert(
      0,
      LedgerEvent(t: DateTime.now().millisecondsSinceEpoch, provider: provider, kind: kind, reason: reason, minutes: minutes),
    );
    if (events.length > 200) events.removeRange(200, events.length);
    final now = DateTime.now().millisecondsSinceEpoch;
    switch (kind) {
      case 'quota':
        _blocks[provider] = (until: _nextMonthStart().millisecondsSinceEpoch, reason: reason);
        break;
      case 'auth':
        _blocks[provider] = (until: now + const Duration(hours: 6).inMilliseconds, reason: reason);
        break;
      case 'rate':
        _blocks[provider] = (until: now + const Duration(minutes: 20).inMilliseconds, reason: reason);
        break;
      case 'network':
        _blocks[provider] = (until: now + const Duration(minutes: 10).inMilliseconds, reason: reason);
        break;
      case 'ok':
        _blocks.remove(provider);
        break;
    }
    notifyListeners();
    _save();
  }

  void unblock(String provider) {
    _blocks.remove(provider);
    notifyListeners();
    _save();
  }

  /// سبب إيقاف المزوّد حالياً (null = متاح).
  String? blockedReason(String provider) {
    final b = _blocks[provider];
    if (b == null) return null;
    if (b.until <= DateTime.now().millisecondsSinceEpoch) {
      _blocks.remove(provider);
      return null;
    }
    return b.reason;
  }

  DateTime? blockedUntil(String provider) {
    final b = _blocks[provider];
    if (b == null || b.until <= DateTime.now().millisecondsSinceEpoch) return null;
    return DateTime.fromMillisecondsSinceEpoch(b.until);
  }

  /// دقائق البناء التي استهلكها المصنع على المزوّد هذا الشهر (قياس المصنع نفسه، تقريبي).
  double minutesThisMonth(String provider) {
    final n = DateTime.now().toUtc();
    final start = DateTime.utc(n.year, n.month, 1).millisecondsSinceEpoch;
    var s = 0.0;
    for (final e in events) {
      if (e.provider == provider && e.t >= start) s += e.minutes;
    }
    return s * (_billingFactor[provider] ?? 1.0);
  }

  /// GitLab يحاسب أكثر مما يقيسه المصنع (تقريب لكل مهمة + تجهيز): القياس الفعلي 257 د مقابل 400 د مستهلكة.
  static const Map<String, double> _billingFactor = {'gitlab': 1.6};
}
