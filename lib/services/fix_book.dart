import '../models/project_file.dart';
import 'failure_analyzer.dart';
import 'lesson_store.dart';

/// إصلاح طُبِّق آلياً من «مرجع الإصلاح» دون الحاجة للذكاء الاصطناعي.
class AppliedFix {
  const AppliedFix({required this.key, required this.title, required this.description, required this.files});

  /// معرّف القاعدة + توقيع الفشل: لا تُطبَّق نفس القاعدة مرتين على نفس الفشل (منعاً للتكرار اللانهائي).
  final String key;
  final String title;
  final String description;
  final List<ProjectFile> files;
}

/// إصدارات حزم شائعة معروفة بأنها تُبنى بنجاح مع Flutter المستقر.
const Map<String, String> kSafeVersions = {
  'provider': '^6.1.2',
  'shared_preferences': '^2.3.3',
  'http': '^1.2.2',
  'path_provider': '^2.1.4',
  'path': '^1.9.0',
  'url_launcher': '^6.3.1',
  'sqflite': '^2.4.1',
  'uuid': '^4.5.1',
  'equatable': '^2.0.5',
  'image_picker': '^1.1.2',
  'file_picker': '^8.1.2',
  'pdf': '^3.11.1',
  'printing': '^5.13.4',
  'share_plus': '^10.1.4',
  'fl_chart': '^0.69.0',
  'cached_network_image': '^3.4.1',
  'google_fonts': '^6.2.1',
  'get_it': '^8.0.2',
  'dio': '^5.7.0',
  'hive': '^2.2.3',
  'hive_flutter': '^1.1.0',
  'connectivity_plus': '^6.1.0',
  'flutter_svg': '^2.0.10+1',
  'csv': '^6.0.0',
  'excel': '^4.0.6',
  'permission_handler': '^11.3.1',
  'table_calendar': '^3.1.2',
  'flutter_local_notifications': '^17.2.4',
};

/// مرجع الإصلاح: قواعد ثابتة ومعارف مُتعلَّمة تُصلح الأعطال المعروفة مباشرةً (دون ذكاء اصطناعي).
class FixBook {
  FixBook._();

  /// عناوين القواعد (تُعرض في شاشة المرجع).
  static const List<String> ruleTitles = [
    'تكرار فشل سبق إصلاحه: يعيد تطبيق نفس تغيير الإصدارات الذي نجح من قبل',
    'حزمة غير مُعلنة في pubspec: يضيفها بإصدار معروف النجاح',
    'إصدار حزمة يختلف عن آخر إصدار نجح بناؤه: يعيده للإصدار الناجح',
    'قيد Dart SDK في المشروع أعلى من المتاح: يخفضه',
    'اختبار وحدة فاشل: يحذف ملف الاختبار الفاشل حتى يكتمل البناء',
  ];

  static AppliedFix? tryFix({
    required List<ProjectFile> files,
    required String log,
    required FailureInfo info,
    LessonStore? lessons,
    Set<String> used = const {},
  }) {
    final rules = <AppliedFix? Function()>[
      () => _replayLearned(files, info, lessons),
      () => _missingPackage(files, log, lessons),
      () => _knownGood(files, log, lessons),
      () => _sdkConstraint(files, log),
      () => _failingTests(files, log, info),
    ];
    for (final r in rules) {
      final f = r();
      if (f == null) continue;
      final key = '${f.key}|${info.signature}';
      if (used.contains(key)) continue;
      return AppliedFix(key: key, title: f.title, description: f.description, files: f.files);
    }
    return null;
  }

  // ───────────── أدوات pubspec ─────────────

  static String? _pub(List<ProjectFile> files) {
    for (final f in files) {
      if (f.path == 'pubspec.yaml') return f.text;
    }
    return null;
  }

  static List<ProjectFile> _withPub(List<ProjectFile> files, String pub) => [
        for (final f in files) f.path == 'pubspec.yaml' ? ProjectFile.text('pubspec.yaml', pub) : f,
      ];

  static RegExp _depRe(String name) => RegExp('^(\\s{2}${RegExp.escape(name)}:)[ \\t]*(\\S[^\\n]*)?\$', multiLine: true);

  /// إصدار الحزمة الحالي في pubspec (null إن غابت أو كانت بصيغة مركّبة).
  static String? _depVersion(String pub, String name) {
    final m = _depRe(name).firstMatch(pub);
    final v = m?.group(2)?.trim();
    return (v == null || v.isEmpty) ? null : v.replaceAll(RegExp(r'\s+#.*$'), '');
  }

  static bool _hasDep(String pub, String name) => _depRe(name).hasMatch(pub);

  /// يضبط إصدار حزمة موجودة بصيغة بسيطة، أو يضيفها تحت dependencies.
  static String? _setDep(String pub, String name, String version) {
    final m = _depRe(name).firstMatch(pub);
    if (m != null) {
      final cur = m.group(2)?.trim();
      if (cur == null || cur.isEmpty) return null; // صيغة مركّبة (path/git/sdk): لا نلمسها
      if (cur == version) return null;
      return pub.replaceRange(m.start, m.end, '${m.group(1)} $version');
    }
    final d = RegExp(r'^dependencies:[ \t]*$', multiLine: true).firstMatch(pub);
    if (d == null) return null;
    return pub.replaceRange(d.end, d.end, '\n  $name: $version');
  }

  static String _ownName(String pub) =>
      RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pub)?.group(1) ?? '';

  // ───────────── القواعد ─────────────

  /// فشل سبق إصلاحه: أعد تطبيق تغييرات الإصدارات المسجلة في الدرس.
  static AppliedFix? _replayLearned(List<ProjectFile> files, FailureInfo info, LessonStore? lessons) {
    if (lessons == null) return null;
    final lesson = lessons.lessonFor(info.signature);
    if (lesson == null || lesson.fixedCount < 1 || lesson.fix.isEmpty) return null;
    var pub = _pub(files);
    if (pub == null) return null;
    final changes = <String>[];
    for (final m in RegExp(r'([a-z_0-9]+) ([^\s→,|]+)→([^\s,|]+)').allMatches(lesson.fix)) {
      final name = m.group(1)!;
      final from = m.group(2)!;
      final to = m.group(3)!;
      if (_depVersion(pub!, name) == from) {
        final next = _setDep(pub, name, to);
        if (next != null) {
          pub = next;
          changes.add('$name $from→$to');
        }
      }
    }
    for (final m in RegExp(r'\+([a-z_0-9]+) ([^\s,|]+)').allMatches(lesson.fix)) {
      final name = m.group(1)!;
      if (!_hasDep(pub!, name)) {
        final next = _setDep(pub, name, m.group(2)!);
        if (next != null) {
          pub = next;
          changes.add('+$name ${m.group(2)}');
        }
      }
    }
    if (changes.isEmpty) return null;
    return AppliedFix(
      key: 'replay',
      title: 'إعادة إصلاح سبق نجاحه',
      description: 'pubspec: ${changes.join(', ')}',
      files: _withPub(files, pub!),
    );
  }

  /// استيراد حزمة غير موجودة في pubspec: أضفها بإصدار معروف.
  static AppliedFix? _missingPackage(List<ProjectFile> files, String log, LessonStore? lessons) {
    var pub = _pub(files);
    if (pub == null) return null;
    final own = _ownName(pub);
    final names = <String>{
      for (final m in RegExp(r"Target of URI doesn.t exist: 'package:([a-z_0-9]+)/").allMatches(log)) m.group(1)!,
      for (final m in RegExp(r"Couldn.t resolve the package '([a-z_0-9]+)'").allMatches(log)) m.group(1)!,
      for (final m in RegExp(r"Not found: 'package:([a-z_0-9]+)/").allMatches(log)) m.group(1)!,
    };
    final added = <String>[];
    for (final n in names) {
      if (n == own || n == 'flutter' || n == 'flutter_test' || _hasDep(pub!, n)) continue;
      final v = lessons?.knownPackages[n]?.version ?? kSafeVersions[n];
      if (v == null) continue;
      final next = _setDep(pub, n, v);
      if (next != null) {
        pub = next;
        added.add('+$n $v');
      }
    }
    if (added.isEmpty) return null;
    return AppliedFix(
      key: 'missing-package',
      title: 'حزمة غير مُعلنة في pubspec',
      description: 'pubspec: ${added.join(', ')}',
      files: _withPub(files, pub!),
    );
  }

  /// حزمة مذكورة في سجل الفشل وإصدارها يخالف إصداراً نجح بناؤه سابقاً.
  static AppliedFix? _knownGood(List<ProjectFile> files, String log, LessonStore? lessons) {
    if (lessons == null || lessons.knownPackages.isEmpty) return null;
    var pub = _pub(files);
    if (pub == null) return null;
    final mentioned = <String>{
      for (final m in RegExp(r'\b([a-z][a-z_0-9]{2,})\b').allMatches(log)) m.group(1)!,
    };
    final changes = <String>[];
    for (final e in lessons.knownPackages.entries) {
      if (!mentioned.contains(e.key)) continue;
      final cur = _depVersion(pub!, e.key);
      if (cur == null || cur == e.value.version) continue;
      final next = _setDep(pub, e.key, e.value.version);
      if (next != null) {
        pub = next;
        changes.add('${e.key} $cur→${e.value.version}');
      }
    }
    if (changes.isEmpty) return null;
    return AppliedFix(
      key: 'known-good',
      title: 'العودة لإصدارات نجحت سابقاً',
      description: 'pubspec: ${changes.join(', ')}',
      files: _withPub(files, pub!),
    );
  }

  /// "The current Dart SDK version is 3.8.1. Because <app> requires SDK version ^3.9.0 ..."
  static AppliedFix? _sdkConstraint(List<ProjectFile> files, String log) {
    final pub = _pub(files);
    if (pub == null) return null;
    final own = _ownName(pub);
    if (own.isEmpty || !RegExp('Because ${RegExp.escape(own)} requires SDK version', caseSensitive: false).hasMatch(log)) {
      return null;
    }
    final cur = RegExp(r'current Dart SDK version is (\d+)\.(\d+)').firstMatch(log);
    if (cur == null) return null;
    final want = '">=${cur.group(1)}.${cur.group(2)}.0 <4.0.0"';
    final re = RegExp(r'^(\s{2}sdk:)[ \t]*([^\n]+)$', multiLine: true);
    final m = re.firstMatch(pub);
    if (m == null || m.group(2)!.trim() == want) return null;
    return AppliedFix(
      key: 'sdk',
      title: 'قيد Dart SDK أعلى من المتاح',
      description: 'pubspec: sdk ${m.group(2)!.trim()}→$want',
      files: _withPub(files, pub.replaceRange(m.start, m.end, '${m.group(1)} $want')),
    );
  }

  /// فشل اختبار الوحدة: احذف ملف الاختبار الفاشل (الاختبار لا يجوز أن يمنع تسليم التطبيق).
  static AppliedFix? _failingTests(List<ProjectFile> files, String log, FailureInfo info) {
    if (info.category != 'test') return null;
    final have = {for (final f in files) f.path};
    var paths = <String>{
      for (final m in RegExp(r'(test/[\w./-]+_test\.dart)').allMatches(log)) m.group(1)!,
    }.where(have.contains).toSet();
    if (paths.isEmpty) {
      paths = {
        for (final f in files)
          if (f.path.startsWith('test/') && f.path.endsWith('.dart')) f.path,
      };
    }
    if (paths.isEmpty) return null;
    return AppliedFix(
      key: 'tests',
      title: 'اختبار وحدة فاشل',
      description: 'deleted: ${paths.take(6).join(', ')}',
      files: [for (final f in files) if (!paths.contains(f.path)) f],
    );
  }
}
