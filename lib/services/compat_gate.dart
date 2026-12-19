import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:yaml/yaml.dart';

import '../models/project_file.dart';
import 'http_transport.dart';

/// بوابة التوافق قبل أي بناء: تصحح تلقائياً واجهات Flutter القديمة، وتتحقق من كل حزمة على pub.dev
/// (موجودة؟ إصدار متوافق مع Dart الحالي؟) فلا يكتشف المصنع المشكلة بعد فشل بناء كامل.
class Modernizer {
  Modernizer._();

  static final List<(RegExp, String)> _rules = [
    (RegExp(r'\.withOpacity\('), '.withValues(alpha: '),
    (RegExp(r'\bMaterialState'), 'WidgetState'),
    (RegExp(r'textTheme\.headline1\b'), 'textTheme.displayLarge'),
    (RegExp(r'textTheme\.headline2\b'), 'textTheme.displayMedium'),
    (RegExp(r'textTheme\.headline3\b'), 'textTheme.displaySmall'),
    (RegExp(r'textTheme\.headline4\b'), 'textTheme.headlineMedium'),
    (RegExp(r'textTheme\.headline5\b'), 'textTheme.headlineSmall'),
    (RegExp(r'textTheme\.headline6\b'), 'textTheme.titleLarge'),
    (RegExp(r'textTheme\.subtitle1\b'), 'textTheme.titleMedium'),
    (RegExp(r'textTheme\.subtitle2\b'), 'textTheme.titleSmall'),
    (RegExp(r'textTheme\.bodyText1\b'), 'textTheme.bodyLarge'),
    (RegExp(r'textTheme\.bodyText2\b'), 'textTheme.bodyMedium'),
    (RegExp(r'textTheme\.caption\b'), 'textTheme.bodySmall'),
    (RegExp(r'textTheme\.button\b'), 'textTheme.labelLarge'),
    (RegExp(r'textTheme\.overline\b'), 'textTheme.labelSmall'),
    (RegExp(r'\.onBackground\b'), '.onSurface'),
    (RegExp(r'colorScheme\.background\b'), 'colorScheme.surface'),
    // أسماء يخترعها النموذج وغير موجودة في Flutter
    (RegExp(r'MainAxisAlignment\.between\b'), 'MainAxisAlignment.spaceBetween'),
    (RegExp(r'MainAxisAlignment\.around\b'), 'MainAxisAlignment.spaceAround'),
    (RegExp(r'MainAxisAlignment\.evenly\b'), 'MainAxisAlignment.spaceEvenly'),
    (RegExp(r'FontWeight\.(?:semiBold|semibold|semi_bold)\b'), 'FontWeight.w600'),
    (RegExp(r'FontWeight\.medium\b'), 'FontWeight.w500'),
    (RegExp(r'FontWeight\.regular\b'), 'FontWeight.normal'),
    (RegExp(r'FontWeight\.extraBold\b'), 'FontWeight.w800'),
    (RegExp(r'FontWeight\.light\b'), 'FontWeight.w300'),
    (RegExp(r'const ErrorWidget\('), 'const Text('),
    // أسماء ثيمات تغيّرت في Flutter الحديث
    (RegExp(r'\bcardTheme:\s*(?:const\s+)?CardTheme\('), 'cardTheme: CardThemeData('),
    (RegExp(r'\bdialogTheme:\s*(?:const\s+)?DialogTheme\('), 'dialogTheme: DialogThemeData('),
    (RegExp(r'\btabBarTheme:\s*(?:const\s+)?TabBarTheme\('), 'tabBarTheme: TabBarThemeData('),
  ];

  static final RegExp _rawString = RegExp('\\br[\'"]');
  static final RegExp _backslashBeforeInterp = RegExp(r'''(?<=['"\s/+\-(:])\\\\(?=\$[A-Za-z_{])'''); // raw-safe: r'
  static final RegExp _looseDollar = RegExp(r'(?<![\w.\\])\$(?=[' "'" r'"\s\d])');

  /// علامة الدولار المفردة داخل نص Dart (كأن تكون وحدها بين علامتي اقتباس) تسبب خطأ «Expected an identifier»؛
  /// نهرّبها بشرطة مائلة، ونتجاهل الوصول إلى حقول السجلات (نقطة قبل الدولار) والأسطر التي فيها نص خام.
  static String _escapeLooseDollars(String text) {
    if (!text.contains(r'$')) return text;
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      if (!l.contains(r'$') || _rawString.hasMatch(l)) continue;
      lines[i] = l.replaceAllMapped(_looseDollar, (m) => r'\$');
      // نص يبدأ بشرطتين مائلتين ثم متغيّر (مثل عملة) يطبع الشرطة بدل الدولار؛ نحوله إلى دولار مهرَّب.
      lines[i] = lines[i].replaceAllMapped(_backslashBeforeInterp, (m) => r'\$'); // raw-safe: r'
    }
    return lines.join('\n');
  }

  /// يرجع الملفات بعد التحديث وقائمة بما غُيّر.
  static (List<ProjectFile>, List<String>) apply(List<ProjectFile> files) {
    final changes = <String>[];
    final out = <ProjectFile>[];
    for (final f in files) {
      if (!f.path.startsWith('lib/') || !f.path.endsWith('.dart')) {
        out.add(f);
        continue;
      }
      var t = f.text;
      final before = t;
      for (final r in _rules) {
        t = t.replaceAll(r.$1, r.$2); // raw-safe: r'
      }
      t = _escapeLooseDollars(t);
      if (t != before) {
        changes.add(f.path);
        out.add(ProjectFile.text(f.path, t));
      } else {
        out.add(f);
      }
    }
    final fixed = _mockPluginsInTests(out, changes);
    return (fixed, changes);
  }

  static final RegExp _mainDecl = RegExp(r'^void main\(\)\s*(?:async\s*)?\{', multiLine: true);

  /// اختبارات تلمس مزوّداً أو خدمة تستخدم shared_preferences تفشل بـ MissingPluginException؛
  /// نضيف تهيئة الاختبار وقيماً وهمية في بداية main() تلقائياً.
  static List<ProjectFile> _mockPluginsInTests(List<ProjectFile> files, List<String> changes) {
    final pubspec = files.where((f) => f.path == 'pubspec.yaml');
    if (pubspec.isEmpty || !pubspec.first.text.contains('shared_preferences')) return files;
    final out = <ProjectFile>[];
    for (final f in files) {
      if (!f.path.startsWith('test/') || !f.path.endsWith('.dart')) {
        out.add(f);
        continue;
      }
      final t = f.text;
      final touchesApp = RegExp(r'''import\s+['"]package:[^'"]+/(?:providers|services|repositories|controllers)/''').hasMatch(t) ||
          t.contains('pumpWidget(');
      if (!touchesApp || !t.contains('flutter_test') || t.contains('setMockInitialValues') || !_mainDecl.hasMatch(t)) {
        out.add(f);
        continue;
      }
      var nt = t.replaceFirstMapped(
        _mainDecl,
        (m) => '${m.group(0)}\n  TestWidgetsFlutterBinding.ensureInitialized();\n  SharedPreferences.setMockInitialValues(<String, Object>{});',
      );
      if (!nt.contains("package:shared_preferences/shared_preferences.dart")) {
        nt = "import 'package:shared_preferences/shared_preferences.dart';\n$nt";
      }
      changes.add(f.path);
      out.add(ProjectFile.text(f.path, nt));
    }
    return out;
  }
}

class DepReport {
  const DepReport({required this.files, this.changes = const [], this.unknown = const [], this.checked = 0});

  final List<ProjectFile> files;

  /// تعديلات الإصدارات (مثل: provider ^5.0.0 ← ^6.1.5).
  final List<String> changes;

  /// حزم غير موجودة على pub.dev (أسماء مخترعة).
  final List<String> unknown;
  final int checked;
}

class _Ver implements Comparable<_Ver> {
  _Ver(this.a, this.b, this.c);

  final int a, b, c;

  static _Ver? parse(String s) {
    final m = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(s);
    if (m == null) return null;
    return _Ver(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  }

  @override
  int compareTo(_Ver o) => a != o.a ? a.compareTo(o.a) : (b != o.b ? b.compareTo(o.b) : c.compareTo(o.c));

  bool operator <(_Ver o) => compareTo(o) < 0;
  bool operator >=(_Ver o) => compareTo(o) >= 0;

  @override
  String toString() => '$a.$b.$c';
}

class _Range {
  _Range(this.lo, this.hi);

  final _Ver? lo;
  final _Ver? hi; // حصري

  bool contains(_Ver v) => (lo == null || v >= lo!) && (hi == null || v < hi!);

  /// هل يوجد إصدار واحد على الأقل يحقق القيدين معاً؟
  bool intersects(_Range o) {
    final l = lo == null ? o.lo : (o.lo == null ? lo : (lo!.compareTo(o.lo!) >= 0 ? lo : o.lo));
    final h = hi == null ? o.hi : (o.hi == null ? hi : (hi!.compareTo(o.hi!) <= 0 ? hi : o.hi));
    return l == null || h == null || l < h;
  }

  static _Range? parse(String raw) {
    final s = raw.trim().replaceAll('"', '').replaceAll("'", '');
    if (s.isEmpty || s == 'any') return _Range(null, null);
    if (s.startsWith('^')) {
      final v = _Ver.parse(s);
      if (v == null) return null;
      final hi = v.a > 0 ? _Ver(v.a + 1, 0, 0) : (v.b > 0 ? _Ver(0, v.b + 1, 0) : _Ver(0, 0, v.c + 1));
      return _Range(v, hi);
    }
    _Ver? lo;
    _Ver? hi;
    for (final m in RegExp(r'(>=|>|<=|<)\s*(\d+\.\d+\.\d+)').allMatches(s)) {
      final v = _Ver.parse(m.group(2)!);
      if (v == null) return null;
      final op = m.group(1)!;
      if (op.startsWith('>')) {
        lo = v;
      } else {
        hi = op == '<=' ? _Ver(v.a, v.b, v.c + 1) : v;
      }
    }
    if (lo != null || hi != null) return _Range(lo, hi);
    final exact = _Ver.parse(s);
    if (exact != null && RegExp(r'^\d').hasMatch(s)) return _Range(exact, _Ver(exact.a, exact.b, exact.c + 1));
    return null;
  }
}

/// يتحقق من حزم pubspec على pub.dev ويصحّح الإصدارات غير المتوافقة مع Dart الحالي.
class DependencyResolver {
  DependencyResolver(this._t);

  final HttpTransport _t;

  static const String _dartKey = 'compat.dart';
  static const String _dartTsKey = 'compat.dart.ts';
  static String? _dartMemo;
  static final Map<String, Map<String, dynamic>?> _pkgMemo = {};

  /// إصدار Dart في أحدث Flutter مستقر (يطابق ما يستخدمه البناء). مخزَّن 3 أيام.
  Future<String> dartVersion() async {
    if (_dartMemo != null) return _dartMemo!;
    String? cached;
    var fresh = false;
    try {
      final p = await SharedPreferences.getInstance();
      cached = p.getString(_dartKey);
      final ts = p.getInt(_dartTsKey) ?? 0;
      fresh = cached != null && DateTime.now().millisecondsSinceEpoch - ts < const Duration(days: 3).inMilliseconds;
    } catch (_) {}
    if (fresh) return _dartMemo = cached!;
    try {
      final res = await _t.send(
        'GET',
        Uri.parse('https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json'),
        timeout: const Duration(seconds: 25),
        retries: 1,
      );
      if (res.statusCode == 200) {
        final d = jsonDecode(utf8.decode(res.bodyBytes));
        final hash = (d['current_release'] as Map?)?['stable'];
        for (final r in (d['releases'] as List)) {
          if (r is Map && r['hash'] == hash && r['channel'] == 'stable') {
            final v = _Ver.parse('${r['dart_sdk_version']}');
            if (v != null) {
              try {
                final p = await SharedPreferences.getInstance();
                await p.setString(_dartKey, v.toString());
                await p.setInt(_dartTsKey, DateTime.now().millisecondsSinceEpoch);
              } catch (_) {}
              return _dartMemo = v.toString();
            }
          }
        }
      }
    } catch (_) {}
    return _dartMemo = cached ?? '3.8.0';
  }

  Future<Map<String, dynamic>?> _pkg(String name) async {
    if (_pkgMemo.containsKey(name)) return _pkgMemo[name];
    try {
      final res = await _t.send(
        'GET',
        Uri.parse('https://pub.dev/api/packages/$name'),
        headers: const {'Accept': 'application/vnd.pub.v2+json'},
        timeout: const Duration(seconds: 20),
        retries: 1,
      );
      if (res.statusCode == 404) return _pkgMemo[name] = null;
      if (res.statusCode == 200) {
        final d = jsonDecode(utf8.decode(res.bodyBytes));
        if (d is Map<String, dynamic>) return _pkgMemo[name] = d;
      }
    } catch (_) {}
    // فشل الشبكة: لا نخزّن (نجرب لاحقاً) ونرجع «غير معروف» دون اتهام الحزمة.
    return <String, dynamic>{'_offline': true};
  }

  static bool _sdkOk(Object? env, _Ver dart) {
    final sdk = env is Map ? env['sdk'] : null;
    if (sdk is! String) return true;
    final r = _Range.parse(sdk);
    return r == null || r.contains(dart);
  }

  /// يفحص الحزم ويصحح pubspec.yaml. لا يغيّر شيئاً إن تعذر الوصول لـ pub.dev.
  Future<DepReport> resolve(List<ProjectFile> files) async {
    final idx = files.indexWhere((f) => f.path == 'pubspec.yaml');
    if (idx < 0) return DepReport(files: files);
    var text = files[idx].text;
    final deps = <String, String>{};
    try {
      final doc = loadYaml(text);
      if (doc is YamlMap) {
        for (final sec in const ['dependencies', 'dev_dependencies']) {
          final m = doc[sec];
          if (m is YamlMap) {
            for (final e in m.entries) {
              if (e.value is String && '${e.key}' != 'flutter') deps['${e.key}'] = e.value as String;
            }
          }
        }
      }
    } catch (_) {
      return DepReport(files: files);
    }
    if (deps.isEmpty) return DepReport(files: files);

    final dart = _Ver.parse(await dartVersion()) ?? _Ver(3, 8, 0);
    final names = deps.keys.take(40).toList();
    final data = await Future.wait(names.map(_pkg));
    final changes = <String>[];
    final unknown = <String>[];
    final want = Map<String, String>.of(deps);
    var checked = 0;
    for (var i = 0; i < names.length; i++) {
      final name = names[i];
      final d = data[i];
      if (d == null) {
        unknown.add(name);
        continue;
      }
      if (d['_offline'] == true) continue;
      checked++;
      final cur = deps[name]!;
      final range = _Range.parse(cur);
      if (range == null) continue;
      final cands = <_Ver>[];
      for (final v in (d['versions'] as List? ?? const [])) {
        if (v is! Map || v['retracted'] == true) continue;
        final ver = '${v['version']}';
        if (ver.contains('-')) continue;
        final pv = _Ver.parse(ver);
        if (pv == null) continue;
        final env = (v['pubspec'] as Map?)?['environment'];
        if (_sdkOk(env, dart)) cands.add(pv);
      }
      if (cands.isEmpty) continue;
      if (cands.any(range.contains)) continue;
      cands.sort();
      final best = cands.last;
      final re = RegExp('^(\\s{2}${RegExp.escape(name)}:)[ \\t]*(\\S[^\\n]*)?\$', multiLine: true);
      final m = re.firstMatch(text);
      if (m == null) continue;
      text = text.replaceRange(m.start, m.end, '${m.group(1)} ^$best');
      want[name] = '^$best';
      changes.add('$name: $cur ← ^$best');
    }

    // excel يلزمه archive 3، وimage بعد 4.3.0 يلزمه archive 4: نثبّت image على 4.3.0 فلا يحدث تعارض متكرر.
    if (RegExp(r'^\s{2}excel:', multiLine: true).hasMatch(text)) {
      final mi = RegExp(r'^(\s{2}image:)[ \t]*(\^?4\.\d+[^\n]*)$', multiLine: true).firstMatch(text);
      if (mi != null && (mi.group(2) ?? '').trim() != '4.3.0') {
        text = text.replaceRange(mi.start, mi.end, '${mi.group(1)} 4.3.0');
        want['image'] = '4.3.0';
        changes.add('image: ${mi.group(2)?.trim()} ← 4.3.0 (متوافق مع archive 3 الذي يتطلبه excel)');
      }
    }
    // تعارض بين حزمتين مُعلنتين (مثل: flutter_local_notifications 17 تحتاج timezone ^0.9 بينما المشروع يطلب ^0.11).
    for (var round = 0; round < 3; round++) {
      var changed = false;
      for (var i = 0; i < names.length; i++) {
        final a = names[i];
        final da = data[i];
        if (da == null || da['_offline'] == true) continue;
        final ra = _Range.parse(want[a]!);
        if (ra == null) continue;
        Map? va;
        _Ver? bestA;
        for (final v in (da['versions'] as List? ?? const [])) {
          if (v is! Map || v['retracted'] == true) continue;
          final ver = '${v['version']}';
          if (ver.contains('-')) continue;
          final pv = _Ver.parse(ver);
          if (pv == null || !ra.contains(pv)) continue;
          if (!_sdkOk((v['pubspec'] as Map?)?['environment'], dart)) continue;
          if (bestA == null || pv >= bestA) {
            bestA = pv;
            va = v;
          }
        }
        final reqs = (va?['pubspec'] as Map?)?['dependencies'];
        if (reqs is! Map) continue;
        for (var j = 0; j < names.length; j++) {
          final b = names[j];
          if (b == a) continue;
          final c = reqs[b];
          final db = data[j];
          if (c is! String || db == null || db['_offline'] == true) continue;
          final cr = _Range.parse(c);
          final rb = _Range.parse(want[b]!);
          if (cr == null || rb == null || cr.intersects(rb)) continue;
          _Ver? pick;
          for (final v in (db['versions'] as List? ?? const [])) {
            if (v is! Map || v['retracted'] == true) continue;
            final ver = '${v['version']}';
            if (ver.contains('-')) continue;
            final pv = _Ver.parse(ver);
            if (pv == null || !cr.contains(pv)) continue;
            if (!_sdkOk((v['pubspec'] as Map?)?['environment'], dart)) continue;
            if (pick == null || pv >= pick) pick = pv;
          }
          if (pick == null) continue;
          final re = RegExp('^(\\s{2}${RegExp.escape(b)}:)[ \\t]*(\\S[^\\n]*)?\$', multiLine: true);
          final m = re.firstMatch(text);
          if (m == null) continue;
          text = text.replaceRange(m.start, m.end, '${m.group(1)} ^$pick');
          changes.add('تعارض: $b ${want[b]} ← ^$pick (تطلبه $a)');
          want[b] = '^$pick';
          changed = true;
        }
      }
      if (!changed) break;
    }
    // flutter_localizations يثبّت إصدار intl: أي قيد آخر يسبب تعارضاً.
    if (RegExp(r'^\s{2}flutter_localizations:', multiLine: true).hasMatch(text)) {
      final m = RegExp(r'^(\s{2}intl:)[ \t]*(\S[^\n]*)?$', multiLine: true).firstMatch(text);
      if (m != null && (m.group(2) ?? '').trim() != 'any') {
        text = text.replaceRange(m.start, m.end, '${m.group(1)} any');
        changes.add('intl: ${m.group(2)?.trim()} ← any (يثبّته flutter_localizations)');
      }
    }
    // excel (وغيره) يثبّت archive 3 بإجبار؛ image 4.4+ يحتاج archive 4 فيفشل البناء (InputMemoryStream not found).
    final ov = text.indexOf('dependency_overrides:');
    if (ov >= 0) {
      final tail = text.substring(ov);
      final m = RegExp(r'^(  archive:\s*\^?3[^\n]*)$', multiLine: true).firstMatch(tail);
      if (m != null && !RegExp(r'^  image:', multiLine: true).hasMatch(tail)) {
        text = text.substring(0, ov) + tail.replaceRange(m.end, m.end, '\n  image: 4.3.0');
        changes.add('image: ثُبّت على 4.3.0 (متوافق مع archive 3 المُجبَر)');
      }
    }
    if (changes.isEmpty) return DepReport(files: files, unknown: unknown, checked: checked);
    final out = [...files];
    out[idx] = ProjectFile.text('pubspec.yaml', text);
    return DepReport(files: out, changes: changes, unknown: unknown, checked: checked);
  }
}
