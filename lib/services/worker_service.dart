import '../models/ai_profile.dart';
import '../models/project_file.dart';
import 'ai_router.dart';
import 'code_lint.dart';
import 'code_surgeon.dart';
import 'failure_analyzer.dart';
import 'project_inspector.dart';
import 'response_parser.dart';

/// طريقة عمل العامل الذكي مع الجزء الناقص أو المعطوب.
enum WorkerMode { complete, remove, auto }

extension WorkerModeX on WorkerMode {
  String get label {
    switch (this) {
      case WorkerMode.complete:
        return 'إكمال (يكتب الكود الناقص)';
      case WorkerMode.remove:
        return 'حذف الجزء المعطوب';
      case WorkerMode.auto:
        return 'تلقائي (الأنسب لكل حالة)';
    }
  }
}

/// ما يقترحه العامل: ملفات جديدة، ملفات معدّلة، ملفات تُحذف.
class WorkerPlan {
  const WorkerPlan({required this.adds, required this.modifies, required this.deletes, this.notes = const [], this.patched = 0});

  /// ملاحظات: رقع لم تُطبَّق وأسبابها.
  final List<String> notes;

  /// عدد الملفات التي عُدّلت برقع دقيقة (لا بإعادة كتابة كاملة).
  final int patched;

  final List<ProjectFile> adds;
  final List<ProjectFile> modifies;
  final List<String> deletes;

  bool get isEmpty => adds.isEmpty && modifies.isEmpty && deletes.isEmpty;

  int get total => adds.length + modifies.length + deletes.length;
}

class ProjectWorker {
  ProjectWorker._();

  static const List<String> _generatedDirs = ['android/', 'ios/', 'linux/', 'macos/', 'windows/', '.github/'];

  static const String _system = r'''
You are a precise Flutter/Dart "worker" engineer. You receive a project whose static inspection found missing or broken parts.
Fix ONLY those problems with the smallest possible change; never rewrite unrelated code.
OUTPUT FORMAT (strict, parsed by a program):
- To CHANGE an existing file prefer a surgical PATCH (smallest edit). Write a header line exactly like: ### PATCH: relative/path
  then one or more blocks, each exactly:
<<<<<<< FIND
(the current text, copied EXACTLY, 2-6 lines is enough but it must be unique)
=======
(the new text; leave empty to delete that text; to INSERT, repeat the anchor line in both parts and add the new lines)
>>>>>>> REPLACE
- For every NEW file (or when more than half of a file changes) write: ### FILE: relative/path
  followed by ONE fenced code block with the COMPLETE content.
- To DELETE a file write a single line exactly like: ### DELETE: relative/path   (no code block)
- Write nothing else: no explanations, no summaries.
RULES:
- Paths are relative to the project root. Never use absolute paths or "..".
- Never create or edit files under android/, ios/, web/, linux/, macos/, windows/ or .github/.
- Every import must resolve and every symbol you use must be defined. Use current non-deprecated Flutter APIs.
- You cannot create binary files (images, fonts): if an asset is missing, remove its entry from pubspec.yaml instead.
- Return only the files that change.
''';

  static String system() => _system;

  static String _modeText(WorkerMode m) {
    switch (m) {
      case WorkerMode.complete:
        return 'MODE = COMPLETE: for every missing Dart file, WRITE it completely so that every importer compiles '
            '(define the classes, constructors, fields and methods the importers use). '
            'For undeclared packages add them to pubspec.yaml with caret versions you are sure exist.';
      case WorkerMode.remove:
        return 'MODE = REMOVE: do NOT create new Dart files. Edit the importing files to remove the broken imports and every piece of code '
            'that depends on them so the project still compiles; delete files that become orphaned using ### DELETE.';
      case WorkerMode.auto:
        return 'MODE = AUTO: for each problem choose the best action. Write the missing file when its purpose is clear from how it is used; '
            'remove the dependent code when it is optional, unclear or a build_runner-generated file.';
    }
  }

  /// نص طلب العامل: المشاكل + الملفات المعنية + قائمة كل المسارات.
  static String userPrompt(
    List<ProjectFile> files,
    List<Finding> findings,
    WorkerMode mode, {
    String extra = '',
    int maxChars = 60000,
  }) {
    final b = StringBuffer();
    b.writeln('PROJECT FILE LIST:');
    for (final f in files.take(250)) {
      b.writeln('- ${f.path}');
    }
    b.writeln();
    b.writeln('PROBLEMS FOUND BY STATIC INSPECTION:');
    for (var i = 0; i < findings.length && i < 60; i++) {
      b.writeln('${i + 1}. [${findings[i].kindLabel}] ${findings[i].message}');
    }
    b.writeln();
    b.writeln(_modeText(mode));
    if (extra.trim().isNotEmpty) {
      b.writeln();
      b.writeln('EXTRA INSTRUCTIONS FROM THE USER:');
      b.writeln(extra.trim());
    }
    b.writeln();
    b.writeln('RELEVANT FILES:');
    final wanted = <String>{'pubspec.yaml', for (final f in findings) f.file};
    var used = b.length;
    for (final f in files) {
      if (!wanted.contains(f.path)) continue;
      final block = '### FILE: ${f.path}\n```\n${f.text}\n```\n';
      if (used + block.length > maxChars) continue;
      b.write(block);
      used += block.length;
    }
    b.writeln();
    b.write('Return only ### PATCH / ### FILE / ### DELETE sections.');
    return b.toString();
  }

  static String? checkOutput(String out) =>
      RegExp(r'###\s*(FILE|DELETE|PATCH):').hasMatch(out) ? null : 'لم يُرجع العامل أي ملفات أو حذف';

  /// يحوّل رد النموذج إلى خطة (إضافة/تعديل/حذف) بعد تصفية المسارات غير الآمنة.
  static WorkerPlan parsePlan(String raw, List<ProjectFile> files) {
    final have = {for (final f in files) f.path: f};
    final sp = CodeSurgeon.split(raw);
    final body = sp.rest;
    final delRe = RegExp(r'^\s*###\s*DELETE:\s*(.+?)\s*$', multiLine: true);
    final deletes = <String>[];
    for (final m in delRe.allMatches(body)) {
      final p = ResponseParser.cleanPath(m.group(1)!);
      if (p == null || !have.containsKey(p)) continue;
      if (p == 'pubspec.yaml' || p == 'lib/main.dart') continue;
      if (_generatedDirs.any(p.startsWith)) continue;
      if (!deletes.contains(p)) deletes.add(p);
    }
    final stripped = body.replaceAll(delRe, '');
    final parsed = RegExp(r'###\s*FILE:').hasMatch(stripped) ? ResponseParser.parse(stripped) : <ProjectFile>[];
    final adds = <ProjectFile>[];
    final modifies = <ProjectFile>[];
    for (final f in parsed) {
      if (_generatedDirs.any(f.path.startsWith) && !have.containsKey(f.path)) continue;
      if (f.path.startsWith('.github/')) continue;
      if (deletes.contains(f.path)) continue;
      (have.containsKey(f.path) ? modifies : adds).add(f);
    }

    // رقع «جراحة الكود»: تعديل مقاطع محددة داخل الملف.
    final notes = <String>[];
    var patchedCount = 0;
    for (final e in sp.patches.entries) {
      final path = ResponseParser.cleanPath(e.key);
      if (path == null || path.startsWith('.github/') || deletes.contains(path)) continue;
      if (_generatedDirs.any(path.startsWith) && !have.containsKey(path)) continue;
      if (e.value.isEmpty) {
        notes.add('$path: رقعة بلا كتل FIND/REPLACE صالحة');
        continue;
      }
      final mi = modifies.indexWhere((f) => f.path == path);
      final ai = adds.indexWhere((f) => f.path == path);
      final base = mi >= 0 ? modifies[mi] : (ai >= 0 ? adds[ai] : have[path]);
      if (base == null) {
        notes.add('$path: رقعة على ملف غير موجود');
        continue;
      }
      final pf = CodeSurgeon.patchFile(base, e.value, notes);
      if (pf == null) continue;
      patchedCount++;
      if (mi >= 0) {
        modifies[mi] = pf;
      } else if (ai >= 0) {
        adds[ai] = pf;
      } else {
        modifies.add(pf);
      }
    }
    return WorkerPlan(adds: adds, modifies: modifies, deletes: deletes, notes: notes, patched: patchedCount);
  }

  /// حارس الجودة: يرفض أي ملف Dart كسر توازن الأقواس بعد تعديل العامل ويعيده كما كان.
  static List<ProjectFile> guard(List<ProjectFile> before, List<ProjectFile> after, void Function(String) log) {
    final old = {for (final f in before) f.path: f};
    final out = <ProjectFile>[];
    for (final f in after) {
      final o = old[f.path];
      final changed = o == null || o.text != f.text;
      if (changed && f.path.endsWith('.dart')) {
        final bad = CodeLint.bracketProblem(f.text);
        final wasBad = o != null && CodeLint.bracketProblem(o.text) != null;
        if (bad != null && !wasBad) {
          log('🚫 حارس الجودة رفض تعديل ${f.path} (سطر ${bad.$1}: ${bad.$2}) وأعاد الملف كما كان.'); // raw-safe: r'
          if (o != null) out.add(o);
          continue;
        }
      }
      out.add(f);
    }
    return out;
  }

  /// يطبّق الخطة (أو الجزء المحدد منها بالمسارات [only]) على الملفات.
  static List<ProjectFile> apply(List<ProjectFile> files, WorkerPlan plan, {Set<String>? only}) {
    bool take(String p) => only == null || only.contains(p);
    final map = <String, ProjectFile>{for (final f in files) f.path: f};
    for (final f in [...plan.adds, ...plan.modifies]) {
      if (take(f.path)) map[f.path] = f;
    }
    for (final d in plan.deletes) {
      if (take(d)) map.remove(d);
    }
    return map.values.toList();
  }

  /// الملفات التي يتغير محتواها فقط (إضافة + تعديل) من المحدد، لتنزيلها كحزمة إضافات.
  static List<ProjectFile> patchFiles(WorkerPlan plan, {Set<String>? only}) => [
        for (final f in [...plan.adds, ...plan.modifies])
          if (only == null || only.contains(f.path)) f,
      ];

  /// يشغّل العامل: يرسل الطلب عبر الموجّه (تنقل تلقائي بين الأدوات) ويرجع الخطة.
  static Future<WorkerPlan> run({
    required AiRouter router,
    required List<ProjectFile> files,
    required List<Finding> findings,
    required WorkerMode mode,
    String extra = '',
  }) async {
    final raw = await router.forRole(AiRole.fix, check: checkOutput).complete(
          system: _system,
          user: userPrompt(files, findings, mode, extra: extra),
        );
    return parsePlan(raw, files);
  }

  // ───────────── مراجعة عميقة بالذكاء الاصطناعي ─────────────

  static const String _reviewSystem = r"""
You are a meticulous Flutter/Dart compiler-in-your-head. You receive a whole project that has NOT been built yet.
Find every error that would make `flutter analyze` or `flutter build apk --release` FAIL: syntax errors, unbalanced brackets, missing imports,
undefined classes/methods/fields, wrong constructor arguments, missing required parameters, wrong types, non-null violations, missing `await`/`async`,
duplicate definitions, use of removed APIs, pubspec problems (missing packages, bad indentation, missing asset files).
Ignore style, lints and info-level warnings. If you are not sure it is an error, leave it alone.
OUTPUT FORMAT (strict, parsed by a program):
- Fix with surgical edits. Header line exactly: ### PATCH: relative/path
  then blocks, each exactly:
<<<<<<< FIND
(current text copied EXACTLY, unique in the file)
=======
(corrected text; empty = delete that text)
>>>>>>> REPLACE
- For a missing file that other files import, write: ### FILE: relative/path   then ONE fenced code block with the complete file.
- To delete an orphan file: ### DELETE: relative/path
- If you find nothing wrong write exactly: ### OK
- No explanations. Never touch android/, ios/, web/, linux/, macos/, windows/ or .github/.
""";

  static String reviewPrompt(List<ProjectFile> files, List<Finding> known, {int maxChars = 70000}) {
    final b = StringBuffer();
    b.writeln('PROJECT FILE LIST:');
    for (final f in files.take(250)) {
      b.writeln('- ${f.path}');
    }
    if (known.isNotEmpty) {
      b.writeln();
      b.writeln('ALREADY FOUND BY STATIC INSPECTION (fix these too):');
      for (final f in known.take(40)) {
        b.writeln('- [${f.kindLabel}] ${f.message}');
      }
    }
    b.writeln();
    b.writeln('PROJECT SOURCE:');
    var used = b.length;
    final order = files.where((f) => f.path == 'pubspec.yaml' || (f.path.startsWith('lib/') && f.path.endsWith('.dart'))).toList()
      ..sort((a, c) => a.path == 'pubspec.yaml'
          ? -1
          : c.path == 'pubspec.yaml'
              ? 1
              : a.path == 'lib/main.dart'
                  ? -1
                  : c.path == 'lib/main.dart'
                      ? 1
                      : a.size.compareTo(c.size));
    var skipped = 0;
    for (final f in order) {
      final block = '### FILE: ${f.path}\n```\n${f.text}\n```\n';
      if (used + block.length > maxChars) {
        skipped++;
        continue;
      }
      b.write(block);
      used += block.length;
    }
    if (skipped > 0) b.writeln('(NOTE: $skipped large files were omitted for size; review only what is shown.)');
    return b.toString();
  }

  /// مراجعة المشروع كله قبل البناء. يرجع خطة (قد تكون فارغة إن كان المشروع سليماً).
  static Future<WorkerPlan> review({required AiRouter router, required List<ProjectFile> files}) async {
    final known = CodeLint.deep(files);
    final raw = await router.forRole(AiRole.fix, check: (o) => (o.contains('### OK') || checkOutput(o) == null) ? null : 'رد غير صالح').complete(
          system: _reviewSystem,
          user: reviewPrompt(files, known),
        );
    return parsePlan(raw, files);
  }

  // ───────────── العلاج التلقائي من سجل فشل حقيقي ─────────────

  static const String _healSystem = r"""
You are an autonomous Flutter/Dart build-repair engineer. A CI build FAILED. Your goal: make the NEXT build pass.
OUTPUT FORMAT (strict, parsed by a program):
- To CHANGE an existing file prefer a surgical PATCH (smallest edit). Write a header line exactly like: ### PATCH: relative/path
  then one or more blocks, each exactly:
<<<<<<< FIND
(the current text, copied EXACTLY from the file shown below; it must be unique in the file)
=======
(the new text; leave empty to delete that text; to INSERT, repeat the anchor line in both parts and add the new lines)
>>>>>>> REPLACE
- For every NEW file (or when most of a file must change, or for CORE-ONLY rewrites) write: ### FILE: relative/path
  followed by ONE fenced code block with the COMPLETE content.
- To DELETE a file write a single line exactly like: ### DELETE: relative/path   (no code block)
- Write nothing else: no explanations.
RULES:
- Read the BUILD LOG: find the FIRST real error and its root cause; fix that, plus any other error visible in the log.
- Paths are relative to the project root. Never touch android/, ios/, web/, linux/, macos/, windows/ or .github/.
- For Android/Gradle problems edit tool/setup_android.py (it runs after flutter create) instead.
- If pubspec.yaml dependency versions conflict, use older or known-good versions, or remove the dependency and the code using it.
- Every import must resolve; every symbol used must exist. Use current non-deprecated Flutter APIs.
- You cannot create binary files: if an asset is missing remove its entry from pubspec.yaml.
- Return only the files that change.
""";

  /// نص يفسّر للعامل أسلوب هذه المحاولة: دقيق أولاً، ثم تبسيط جذري إن تكرر الفشل.
  static String strategyText(int attempt, bool repeated, List<String> previous, {bool coreOnly = false}) {
    final b = StringBuffer();
    if (previous.isNotEmpty) {
      b.writeln('PREVIOUS REPAIR ATTEMPTS THAT DID NOT FIX THE BUILD (do something DIFFERENT):');
      for (var i = 0; i < previous.length; i++) {
        b.writeln('${i + 1}. ${previous[i]}');
      }
      b.writeln();
    }
    if (coreOnly) {
      b.writeln('STRATEGY = CORE-ONLY (last chance before a minimal fallback): the app keeps failing to build. '
          'Rewrite pubspec.yaml so dependencies contain ONLY flutter (no third-party packages at all, dev dependencies only flutter_test). '
          'Rewrite EVERY lib/ file that imports anything other than dart: or package:flutter/ so it works with the Flutter SDK alone: '
          'keep the screens, navigation and main flows, but replace pickers, PDF/printing, charts, databases, notifications, network and '
          'storage packages with simple in-memory or placeholder implementations. Delete files you cannot keep and every import to them. '
          'Return COMPLETE files. The result must compile with zero third-party packages.');
    } else if (repeated || attempt >= 2) {
      b.writeln('STRATEGY = SIMPLIFY (drastic): the same kind of error keeps coming back. Stop patching around it. '
          'DELETE or stub out the feature, screen, file or package that causes the error, remove its imports and every usage, '
          'and drop the dependency from pubspec.yaml. A smaller app that builds is better than a full app that does not. '
          'Keep main.dart, the home screen and the core flow working.');
    } else {
      b.writeln('STRATEGY = PRECISE: make the smallest change that fixes the root cause.');
    }
    return b.toString();
  }

  static final RegExp _logPath = RegExp(r'((?:lib|test|tool)/[\w./-]+\.(?:dart|py)|pubspec\.yaml)');

  /// آخر جزء مفيد من السجل (الأخطاء أهم من الضجيج) بحد أقصى [maxChars].
  static String trimLog(String log, {int maxChars = 7000}) {
    final t = log.trim();
    if (t.length <= maxChars) return t;
    final lines = t.split('\n');
    final keep = <String>[];
    final re = RegExp(r'error|Error|Because|FAILURE|Could not|Exception|What went wrong|version solving|lib/|pubspec', caseSensitive: false);
    for (final l in lines) {
      if (re.hasMatch(l)) keep.add(l.trim());
    }
    var out = keep.join('\n');
    if (out.length > maxChars) out = out.substring(0, maxChars);
    if (out.length < maxChars ~/ 2) {
      out = '$out\n--- end of log ---\n${t.substring(t.length - (maxChars - out.length))}';
    }
    return out;
  }

  static String healPrompt(
    List<ProjectFile> files,
    String log,
    FailureInfo info,
    String strategy, {
    int maxChars = 50000,
  }) {
    final b = StringBuffer();
    b.writeln('FAILURE SUMMARY: [${info.category}] ${info.title}');
    if (info.line.isNotEmpty) b.writeln('FIRST ERROR LINE: ${info.line}');
    b.writeln();
    b.writeln('BUILD LOG (trimmed):');
    b.writeln(trimLog(log));
    b.writeln();
    final findings = CodeLint.deep(files);
    if (findings.isNotEmpty) {
      b.writeln('STATIC INSPECTION ALSO FOUND:');
      for (var i = 0; i < findings.length && i < 30; i++) {
        b.writeln('- [${findings[i].kindLabel}] ${findings[i].message}');
      }
      b.writeln();
    }
    b.writeln(strategy);
    b.writeln('PROJECT FILE LIST:');
    for (final f in files.take(250)) {
      b.writeln('- ${f.path}');
    }
    b.writeln();
    final wanted = <String>{'pubspec.yaml', 'lib/main.dart', 'tool/setup_android.py'};
    for (final m in _logPath.allMatches(log)) {
      wanted.add(m.group(1)!);
    }
    for (final f in findings) {
      wanted.add(f.file);
    }
    b.writeln('RELEVANT FILES:');
    var used = b.length;
    final order = files.toList()
      ..sort((a, c) => (wanted.contains(a.path) ? 0 : 1).compareTo(wanted.contains(c.path) ? 0 : 1));
    for (final f in order) {
      if (!wanted.contains(f.path)) continue;
      final block = '### FILE: ${f.path}\n```\n${f.text}\n```\n';
      if (used + block.length > maxChars) continue;
      b.write(block);
      used += block.length;
    }
    b.writeln();
    b.write('Return only ### PATCH / ### FILE / ### DELETE sections.');
    return b.toString();
  }

  /// يعالج فشل بناء حقيقي: يقرأ السجل ويرجع خطة (تعديل/إضافة/حذف).
  static Future<WorkerPlan> heal({
    required AiRouter router,
    required List<ProjectFile> files,
    required String log,
    required FailureInfo info,
    required int attempt,
    required bool repeated,
    bool coreOnly = false,
    List<String> previous = const [],
    String lessons = '',
  }) async {
    final user = '${lessons.isEmpty ? '' : '$lessons\n\n'}${healPrompt(files, log, info, strategyText(attempt, repeated, previous, coreOnly: coreOnly))}';
    final raw = await router.forRole(AiRole.fix, check: checkOutput).complete(system: _healSystem, user: user);
    return parsePlan(raw, files);
  }
}
