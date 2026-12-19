import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'failure_analyzer.dart';

/// درس مستفاد من فشل سابق (وما أصلحه إن عُرف).
class Lesson {
  Lesson({
    required this.id,
    required this.signature,
    required this.category,
    required this.cause,
    required this.sample,
    this.fix = '',
    this.count = 1,
    this.fixedCount = 0,
    this.autoCount = 0,
    required this.firstAt,
    required this.lastAt,
  });

  final String id;
  final String signature;
  final String category;

  /// السبب بالعربية.
  final String cause;

  /// سطر الخطأ الأصلي (مثال).
  String sample;

  /// ما أصلح المشكلة آخر مرة (ملفات/إصدارات).
  String fix;
  int count;
  int fixedCount;

  /// كم مرة طُبِّق الإصلاح آلياً من المرجع دون ذكاء اصطناعي.
  int autoCount;
  final int firstAt;
  int lastAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sig': signature,
        'cat': category,
        'cause': cause,
        'sample': sample,
        'fix': fix,
        'count': count,
        'fixed': fixedCount,
        'auto': autoCount,
        'first': firstAt,
        'last': lastAt,
      };

  static Lesson? fromJson(Object? j) {
    if (j is! Map) return null;
    final sig = j['sig'];
    if (sig is! String || sig.isEmpty) return null;
    return Lesson(
      id: '${j['id'] ?? sig.hashCode}',
      signature: sig,
      category: '${j['cat'] ?? 'unknown'}',
      cause: '${j['cause'] ?? ''}',
      sample: '${j['sample'] ?? ''}',
      fix: '${j['fix'] ?? ''}',
      count: (j['count'] as num?)?.toInt() ?? 1,
      fixedCount: (j['fixed'] as num?)?.toInt() ?? 0,
      autoCount: (j['auto'] as num?)?.toInt() ?? 0,
      firstAt: (j['first'] as num?)?.toInt() ?? 0,
      lastAt: (j['last'] as num?)?.toInt() ?? 0,
    );
  }
}

/// إصدار حزمة نجح بناؤه.
class KnownPackage {
  const KnownPackage({required this.version, required this.count, required this.lastAt});

  final String version;
  final int count;
  final int lastAt;
}

/// دروس ثابتة اكتُشفت من تجارب سابقة، تُرسل دائماً للذكاء الاصطناعي.
const List<String> kBuiltinPitfalls = [
  'Never create or edit files under android/, ios/, web/ — CI generates them. For Android Gradle changes edit tool/setup_android.py.',
  'Keep dependencies minimal and pin only caret versions of packages you are sure exist; older plugins can fail with AAR/compileSdk errors.',
  'Never name a test widget_test.dart; every import must resolve; no deprecated APIs (withOpacity, WillPopScope, WidgetState).',
  'flutter_foreground_task 9.x: onDestroy(DateTime timestamp, bool isTimeout) signature; other APIs differ between majors — check the version.',
  'Do not use dart:io or dart:html in code shared with Flutter Web.',
];

/// سجل داخلي للمصنع: يسجّل الأخطاء وما أصلحها ويحقنها في البرومبتات لتفاديها لاحقاً.
class LessonStore extends ChangeNotifier {
  static const _key = 'factoryLessons';
  static const _enabledKey = 'factoryLessonsEnabled';
  static const _knownKey = 'factoryKnownPkgs';
  static const _apkKey = 'factoryApkPkgs';
  static const int maxLessons = 150;

  final List<Lesson> _items = [];

  /// حزمة → إصدار نجح بناؤه فعلاً (من مشاريع بُنيت بنجاح) وعدد مرات النجاح.
  final Map<String, KnownPackage> _known = {};

  /// حزم تستخدمها تطبيقات حقيقية حُلِّلت من ملفات APK (للاسترشاد) وعدد مرات الظهور.
  final Map<String, int> _apkPkgs = {};
  bool _enabled = true;
  bool _loaded = false;
  Future<void> _chain = Future<void>.value();

  List<Lesson> get items => List.unmodifiable(_items);

  Map<String, KnownPackage> get knownPackages => Map.unmodifiable(_known);

  Map<String, int> get apkPackages => Map.unmodifiable(_apkPkgs);

  bool get enabled => _enabled;

  bool get loaded => _loaded;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _enabled = p.getBool(_enabledKey) ?? true;
      final k = p.getString(_knownKey);
      if (k != null && k.isNotEmpty) {
        final d = jsonDecode(k);
        if (d is Map) {
          for (final e in d.entries) {
            final v = e.value;
            if (v is Map && v['v'] is String) {
              _known['${e.key}'] = KnownPackage(
                version: v['v'] as String,
                count: (v['c'] as num?)?.toInt() ?? 1,
                lastAt: (v['t'] as num?)?.toInt() ?? 0,
              );
            }
          }
        }
      }
      final a = p.getString(_apkKey);
      if (a != null && a.isNotEmpty) {
        final d = jsonDecode(a);
        if (d is Map) {
          for (final e in d.entries) {
            _apkPkgs['${e.key}'] = (e.value as num?)?.toInt() ?? 1;
          }
        }
      }
      final raw = p.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is List) {
          for (final e in d) {
            final l = Lesson.fromJson(e);
            if (l != null) _items.add(l);
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  void _save() {
    _chain = _chain.then((_) async {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setBool(_enabledKey, _enabled);
        await p.setString(_key, jsonEncode(_items.map((e) => e.toJson()).toList()));
        await p.setString(
          _knownKey,
          jsonEncode({for (final e in _known.entries) e.key: {'v': e.value.version, 'c': e.value.count, 't': e.value.lastAt}}),
        );
        await p.setString(_apkKey, jsonEncode(_apkPkgs));
      } catch (_) {}
    });
  }

  Future<void> setEnabled(bool v) async {
    _enabled = v;
    notifyListeners();
    _save();
  }

  Lesson? _find(String sig) {
    for (final l in _items) {
      if (l.signature == sig) return l;
    }
    return null;
  }

  /// يسجّل فشلاً (يزيد العداد إن كان معروفاً).
  void recordFailure(FailureInfo info) {
    if (!_enabled) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final ex = _find(info.signature);
    if (ex != null) {
      ex.count++;
      ex.lastAt = now;
      if (info.line.isNotEmpty) ex.sample = info.line;
    } else {
      _items.insert(
        0,
        Lesson(
          id: '$now-${_items.length}',
          signature: info.signature,
          category: info.category,
          cause: info.title,
          sample: info.line,
          firstAt: now,
          lastAt: now,
        ),
      );
      if (_items.length > maxLessons) {
        _items.sort((a, b) => b.lastAt.compareTo(a.lastAt));
        _items.removeRange(maxLessons, _items.length);
      }
    }
    notifyListeners();
    _save();
  }

  /// يسجّل أن الإصلاح التالي نجح، وما الذي تغيّر.
  /// الدرس المسجَّل لتوقيع فشل (إن وُجد) — يستعمله مرجع الإصلاح لإعادة تطبيق ما نجح.
  Lesson? lessonFor(String signature) => _enabled ? _find(signature) : null;

  /// سُجّل أن المرجع طبّق إصلاحاً آلياً لهذا الفشل.
  void recordAutoFix(FailureInfo info) {
    final ex = _find(info.signature);
    if (ex == null) return;
    ex.autoCount++;
    notifyListeners();
    _save();
  }

  void recordFix(FailureInfo info, String fix) {
    if (!_enabled) return;
    final ex = _find(info.signature);
    if (ex == null) return;
    ex.fixedCount++;
    if (fix.trim().isNotEmpty) ex.fix = fix.trim();
    ex.lastAt = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _save();
  }

  static const Set<String> _skipDeps = {'flutter', 'flutter_localizations', 'flutter_web_plugins', 'flutter_test'};

  static final RegExp _depRe = RegExp(r'^\s{2}([a-z_0-9]+):\s*([\^~<>=\d][^\s#]*)\s*$');

  /// يقرأ الحزم وإصداراتها البسيطة (مثل ^1.2.3) من قسم dependencies فقط.
  static Map<String, String> parseDeps(String pubspec) {
    final out = <String, String>{};
    var inDeps = false;
    for (final line in pubspec.split('\n')) {
      if (RegExp(r'^[A-Za-z_]').hasMatch(line)) {
        inDeps = line.trimRight() == 'dependencies:';
        continue;
      }
      if (!inDeps) continue;
      final m = _depRe.firstMatch(line);
      if (m != null && !_skipDeps.contains(m.group(1))) out[m.group(1)!] = m.group(2)!;
    }
    return out;
  }

  /// بعد نجاح بناء مشروع: نحفظ إصدارات حزمه كإصدارات «مجرَّبة».
  void recordSuccess(String pubspec) {
    if (!_enabled) return;
    final deps = parseDeps(pubspec);
    if (deps.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    deps.forEach((name, ver) {
      final ex = _known[name];
      _known[name] = KnownPackage(version: ver, count: (ex?.count ?? 0) + 1, lastAt: now);
    });
    notifyListeners();
    _save();
  }

  /// حزم تطبيق حقيقي حُلِّل من APK (للاسترشاد فقط).
  void recordApkPackages(List<String> names) {
    if (!_enabled || names.isEmpty) return;
    for (final n in names) {
      _apkPkgs[n] = (_apkPkgs[n] ?? 0) + 1;
    }
    notifyListeners();
    _save();
  }

  Future<void> clearKnown() async {
    _known.clear();
    _apkPkgs.clear();
    notifyListeners();
    _save();
  }

  Future<void> remove(String id) async {
    _items.removeWhere((e) => e.id == id);
    notifyListeners();
    _save();
  }

  Future<void> clear() async {
    _items.clear();
    notifyListeners();
    _save();
  }

  /// كتلة تُلحق ببرومبت النظام: الدروس الثابتة + أهم الدروس المتعلَّمة (التي لها إصلاح أولاً).
  String promptBlock({int limit = 8, int maxChars = 2200, String pubspec = ''}) {
    final b = StringBuffer('KNOWN PITFALLS (learned from earlier builds — avoid repeating them):\n');
    for (final s in kBuiltinPitfalls) {
      b.writeln('- $s');
    }
    if (_enabled) {
      final ranked = _items.where((l) => l.category != 'infra' && l.category != 'network' && l.category != 'memory').toList()
        ..sort((a, c) {
          final sa = a.fixedCount * 3 + a.count;
          final sc = c.fixedCount * 3 + c.count;
          if (sa != sc) return sc.compareTo(sa);
          return c.lastAt.compareTo(a.lastAt);
        });
      var n = 0;
      for (final l in ranked) {
        if (n >= limit || b.length > maxChars) break;
        final fix = l.fix.isEmpty ? '' : ' | worked fix: ${_cut(l.fix, 180)}';
        b.writeln('- [${l.category}] seen ${l.count}x: ${_cut(l.sample, 160)}$fix');
        n++;
      }
    }
    if (_enabled && _known.isNotEmpty) {
      final mine = pubspec.isEmpty ? <String, String>{} : parseDeps(pubspec);
      final diffs = <String>[];
      for (final e in mine.entries) {
        final k = _known[e.key];
        if (k != null && k.version != e.value) diffs.add('${e.key}: pubspec has ${e.value}, known-good is ${k.version}');
      }
      if (diffs.isNotEmpty) {
        b.writeln('PACKAGE VERSIONS THAT DIFFER FROM KNOWN-GOOD (built successfully before — prefer the known-good one):');
        for (final d in diffs.take(12)) {
          b.writeln('- $d');
        }
      }
      final top = _known.entries.toList()..sort((a, c) => c.value.count.compareTo(a.value.count));
      b.writeln(
        'KNOWN-GOOD PACKAGE VERSIONS (compiled successfully in earlier builds; prefer these): '
        '${top.take(30).map((e) => '${e.key} ${e.value.version}').join(', ')}',
      );
    }
    if (_enabled && _apkPkgs.isNotEmpty) {
      final top = _apkPkgs.entries.toList()..sort((a, c) => c.value.compareTo(a.value));
      b.writeln('PACKAGES USED BY REAL PUBLISHED APPS (for inspiration, versions unknown): ${top.take(15).map((e) => e.key).join(', ')}');
    }
    return b.toString().trimRight();
  }

  static String _cut(String s, int n) => s.length > n ? '${s.substring(0, n)}…' : s;
}
