import 'package:ai_app_factory/services/code_lint.dart';
import 'package:ai_app_factory/services/code_surgeon.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_app_factory/models/build_models.dart';
import 'package:ai_app_factory/services/apk_analyzer.dart';
import 'package:ai_app_factory/services/failure_analyzer.dart';
import 'package:ai_app_factory/services/feature_recipes.dart';
import 'package:ai_app_factory/services/fix_book.dart';
import 'package:ai_app_factory/services/safe_skeleton.dart';
import 'package:ai_app_factory/services/workflow_templates.dart';
import 'package:ai_app_factory/services/lesson_store.dart';
import 'package:ai_app_factory/models/project_file.dart';
import 'package:ai_app_factory/services/manager_report.dart';
import 'package:ai_app_factory/services/project_inspector.dart';
import 'package:ai_app_factory/services/worker_service.dart';
import 'package:ai_app_factory/services/prompts.dart';
import 'package:ai_app_factory/services/provider_catalog.dart';
import 'package:ai_app_factory/models/ai_profile.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<int> _le(int v, int n) => [for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xFF];

/// يبني AndroidManifest.xml ثنائياً مبسّطاً (AXML) للاختبار.
Uint8List _axml(List<(String, List<(String, Object)>)> elements) {
  final strings = <String>[];
  int idx(String s) {
    final i = strings.indexOf(s);
    if (i >= 0) return i;
    strings.add(s);
    return strings.length - 1;
  }

  for (final e in elements) {
    idx(e.$1);
    for (final a in e.$2) {
      idx(a.$1);
      if (a.$2 is String) idx(a.$2 as String);
    }
  }
  final data = <int>[];
  final offs = <int>[];
  for (final s in strings) {
    offs.add(data.length);
    data
      ..addAll(_le(s.length, 2))
      ..addAll(s.codeUnits.expand((u) => _le(u, 2)))
      ..addAll([0, 0]);
  }
  while (data.length % 4 != 0) {
    data.add(0);
  }
  final stringsStart = 28 + 4 * strings.length;
  final pool = <int>[
    ..._le(1, 2),
    ..._le(28, 2),
    ..._le(stringsStart + data.length, 4),
    ..._le(strings.length, 4),
    ..._le(0, 4),
    ..._le(0, 4),
    ..._le(stringsStart, 4),
    ..._le(0, 4),
    for (final o in offs) ..._le(o, 4),
    ...data,
  ];
  final body = <int>[...pool];
  for (final e in elements) {
    final at = <int>[];
    for (final a in e.$2) {
      at.addAll(_le(0xFFFFFFFF, 4));
      at.addAll(_le(idx(a.$1), 4));
      if (a.$2 is String) {
        final vi = idx(a.$2 as String);
        at
          ..addAll(_le(vi, 4))
          ..addAll(_le(8, 2))
          ..addAll([0, 3])
          ..addAll(_le(vi, 4));
      } else {
        at
          ..addAll(_le(0xFFFFFFFF, 4))
          ..addAll(_le(8, 2))
          ..addAll([0, 0x10])
          ..addAll(_le(a.$2 as int, 4));
      }
    }
    body
      ..addAll(_le(0x0102, 2))
      ..addAll(_le(16, 2))
      ..addAll(_le(36 + at.length, 4))
      ..addAll(_le(1, 4))
      ..addAll(_le(0xFFFFFFFF, 4))
      ..addAll(_le(0xFFFFFFFF, 4))
      ..addAll(_le(idx(e.$1), 4))
      ..addAll(_le(20, 2))
      ..addAll(_le(20, 2))
      ..addAll(_le(e.$2.length, 2))
      ..addAll(_le(0, 2))
      ..addAll(_le(0, 2))
      ..addAll(_le(0, 2))
      ..addAll(at);
  }
  return Uint8List.fromList([..._le(3, 2), ..._le(8, 2), ..._le(8 + body.length, 4), ...body]);
}

Uint8List _fakeApk() {
  final manifest = _axml([
    ('manifest', [('package', 'com.x.app'), ('versionName', '1.2.3')]),
    ('uses-sdk', [('minSdkVersion', 21)]),
    ('uses-permission', [('name', 'android.permission.INTERNET')]),
    ('uses-permission', [('name', 'android.permission.CAMERA')]),
    ('activity', [('name', 'com.x.app.MainActivity')]),
  ]);
  final text = <int>[
    ...ascii.encode('package:myapp/main.dart'),
    0,
    ...ascii.encode('package:myapp/screens/home_screen.dart'),
    0,
    ...ascii.encode('package:provider/provider.dart'),
    0,
    0,
    0,
    ...'مرحبا بك في التطبيق'.codeUnits.expand((u) => _le(u, 2)),
    0,
    0,
  ];
  final padded = text.length.isOdd ? [...text, 0] : text;
  final archive = Archive()
    ..addFile(ArchiveFile('AndroidManifest.xml', manifest.length, manifest))
    ..addFile(ArchiveFile('lib/arm64-v8a/libflutter.so', 1, [0]))
    ..addFile(ArchiveFile('lib/arm64-v8a/libapp.so', padded.length, padded))
    ..addFile(ArchiveFile('assets/flutter_assets/images/logo.png', 4, [1, 2, 3, 4]));
  final List<int>? raw = ZipEncoder().encode(archive);
  return Uint8List.fromList(raw ?? const <int>[]);
}

void main() {
  surgeryTests();
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('محلل الأخطاء', () {
    test('تصنيف الأخطاء الشائعة', () {
      expect(
        FailureAnalyzer.analyze("lib/main.dart:12:5: Error: The getter 'foo' isn't defined for the class 'Bar'.").category,
        'dart',
      );
      expect(
        FailureAnalyzer.analyze("Because demo depends on foo ^2.0.0 which doesn't match any versions, version solving failed.").category,
        'dependency',
      );
      expect(FailureAnalyzer.analyze('Execution failed for task :file_picker:checkReleaseAarMetadata').category, 'sdk');
      final infra = FailureAnalyzer.analyze('⛔[APK] HTTP 403 Resource not accessible');
      expect(infra.infra, isTrue);
      expect(FailureAnalyzer.analyze('something odd').category, 'unknown');
    });

    test('التوقيع يتجاهل أسماء الملفات والأرقام وأسماء الرموز', () {
      final a = FailureAnalyzer.analyze("lib/a.dart:12:5: Error: The getter 'foo' isn't defined for the class 'Bar'.");
      final b = FailureAnalyzer.analyze("lib/screens/b.dart:99:1: Error: The getter 'baz' isn't defined for the class 'Qux'.");
      expect(a.signature, b.signature);
    });

    test('أول سطر خطأ بعد What went wrong', () {
      const log = 'Failed step: Build\n* What went wrong:\nExecution failed for task :app:x\n> boom';
      expect(FailureAnalyzer.firstErrorLine(log), contains('Execution failed'));
    });
  });

  group('سجل الدروس', () {
    test('تسجيل وتكرار وإصلاح وحقن في البرومبت', () {
      final store = LessonStore();
      final info = FailureAnalyzer.analyze("lib/a.dart:1:1: Error: The getter 'foo' isn't defined for the class 'Bar'.");
      store.recordFailure(info);
      store.recordFailure(info);
      expect(store.items.length, 1);
      expect(store.items.first.count, 2);
      store.recordFix(info, 'files: lib/a.dart');
      final block = store.promptBlock();
      expect(block, contains('KNOWN PITFALLS'));
      expect(block, contains('worked fix: files: lib/a.dart'));
      expect(block, contains('android/'));
    });

    test('أخطاء الحساب لا تُحقن في البرومبت', () {
      final store = LessonStore();
      store.recordFailure(FailureAnalyzer.analyze('⛔[APK] HTTP 403 Resource not accessible'));
      expect(store.promptBlock(), isNot(contains('HTTP 403')));
    });

    test('الإصدارات المجرَّبة تُحفظ وتُحقن وتُقارن', () {
      const ok = 'name: a\ndependencies:\n  flutter:\n    sdk: flutter\n  provider: ^6.1.5\n  http: ^1.5.0\ndev_dependencies:\n  lints: ^5.0.0\n';
      expect(LessonStore.parseDeps(ok), {'provider': '^6.1.5', 'http': '^1.5.0'});
      final store = LessonStore();
      store.recordSuccess(ok);
      store.recordApkPackages(['sqflite']);
      final plain = store.promptBlock();
      expect(plain, contains('provider ^6.1.5'));
      expect(plain, contains('sqflite'));
      final diff = store.promptBlock(pubspec: 'name: b\ndependencies:\n  provider: ^5.0.0\n');
      expect(diff, contains('pubspec has ^5.0.0, known-good is ^6.1.5'));
    });

    test('Prompts.system يلحق الدروس', () {
      final s = Prompts.system(target: BuildTarget.apk, lessons: 'KNOWN PITFALLS:\n- x');
      expect(s, contains('KNOWN PITFALLS'));
      expect(Prompts.system(target: BuildTarget.apk), isNot(contains('KNOWN PITFALLS')));
    });
  });

  group('تقرير المدير', () {
    test('يستخرج الأسباب والأحداث', () {
      const snap = FactorySnapshot(
        working: false,
        phase: 'failure',
        stageMessage: 'فشل',
        projectName: 'demo',
        targetLabel: 'APK',
        builds: [BuildLine(label: 'APK', status: 'فشل', attempt: 2)],
        error: 'فشل البناء',
        logs: ['▶ البناء', '⚠ سبب الفشل: تعارض إصدارات — x ⟵ y', 'تفاصيل'],
        queue: ['b'],
        history: [HistoryLine(name: 'old', success: true)],
        tools: [ToolLine(name: 'Gemini', model: 'm', enabled: true, ok: 3, fail: 1, avgSeconds: 2, cooldownSeconds: 0)],
        githubAccounts: 2,
        netlify: true,
        projectsCount: 4,
        lessonsCount: 5,
      );
      expect(ManagerReport.causes(snap).single, startsWith('تعارض'));
      final t = ManagerReport.text(snap);
      expect(t, contains('فشل'));
      expect(t, contains('Gemini'));
      expect(t, contains('الطابور (1)'));
      expect(ManagerReport.keyEvents(snap.logs), contains('▶ البناء'));
      expect(ManagerReport.contextForAi(snap, lessons: 'L'), contains('الدروس المسجّلة'));
    });
  });

  group('محلل APK', () {
    test('يقرأ المانيفست وسلاسل libapp', () {
      final r = ApkAnalyzer.analyze(_fakeApk(), fileName: 'x.apk');
      expect(r.packageName, 'com.x.app');
      expect(r.versionName, '1.2.3');
      expect(r.minSdk, 21);
      expect(r.permissions, containsAll(['android.permission.INTERNET', 'android.permission.CAMERA']));
      expect(r.activities, contains('MainActivity'));
      expect(r.isFlutter, isTrue);
      expect(r.ownPackage, 'myapp');
      expect(r.dartLibraries, contains('screens/home_screen.dart'));
      expect(r.packages, contains('provider'));
      expect(r.uiStrings, contains('مرحبا بك في التطبيق'));
      expect(r.hasArabic, isTrue);
      expect(r.featureHints, contains('يستخدم الكاميرا'));
      expect(r.toIdea(note: 'لون أخضر'), contains('لون أخضر'));
      expect(r.buildZip().isNotEmpty, isTrue);
    });

    test('ملف غير APK يعطي خطأ مفهوماً', () {
      expect(() => ApkAnalyzer.analyze(Uint8List.fromList([1, 2, 3])), throwsA(anything));
    });
  });

  group('العمال', () {
    final files = [
      ProjectFile.text('pubspec.yaml', 'name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n  provider: ^6.0.0\nflutter:\n  assets:\n    - assets/logo.png\n'),
      ProjectFile.text('lib/main.dart', "import 'models/task.dart';\nimport 'package:demo/ui/home.dart';\nimport 'package:http/http.dart';\nimport 'package:provider/provider.dart';\nvoid main() {}\n"),
      ProjectFile.text('lib/ui/home.dart', "import '../util.dart';\n"),
    ];

    test('الفاحص يجد الملفات والحزم والأصول الناقصة', () {
      final f = ProjectInspector.inspect(files);
      final targets = f.map((e) => e.target).toSet();
      expect(targets, containsAll(['lib/models/task.dart', 'http', 'assets/logo.png', 'lib/util.dart']));
      expect(targets, isNot(contains('lib/ui/home.dart')));
      expect(targets, isNot(contains('provider')));
    });

    test('خطة العامل: إضافة وتعديل وحذف وتصفية مسارات خطرة', () {
      const raw = """
### FILE: lib/models/task.dart
```dart
class Task {}
```
### FILE: lib/main.dart
```dart
void main() {}
```
### FILE: android/app/build.gradle
```
x
```
### DELETE: lib/ui/home.dart
### DELETE: pubspec.yaml
""";
      final plan = ProjectWorker.parsePlan(raw, files);
      expect(plan.adds.map((e) => e.path), ['lib/models/task.dart']);
      expect(plan.modifies.map((e) => e.path), ['lib/main.dart']);
      expect(plan.deletes, ['lib/ui/home.dart']);
      final applied = ProjectWorker.apply(files, plan);
      expect(applied.any((e) => e.path == 'lib/ui/home.dart'), isFalse);
      expect(applied.any((e) => e.path == 'lib/models/task.dart'), isTrue);
      final partial = ProjectWorker.apply(files, plan, only: {'lib/models/task.dart'});
      expect(partial.any((e) => e.path == 'lib/ui/home.dart'), isTrue);
      expect(ProjectWorker.patchFiles(plan).length, 2);
      final prompt = ProjectWorker.userPrompt(files, ProjectInspector.inspect(files), WorkerMode.complete);
      expect(prompt, contains('MODE = COMPLETE'));
      expect(prompt, contains('lib/main.dart'));
    });
  });

  group('اقتراح الأدوات', () {
    test('الوسوم تغطي كل قالب مقترح ولا قوالب بلا وسوم', () {
      final all = ProviderTags.suggestions();
      expect(all.length, ProviderTags.byPreset.length);
      // Codestral أُزيل من الاقتراحات في 2.19.3 (مفتاحه من صفحة منفصلة).
      expect(all.any((p) => p.name.startsWith('Codestral')), isFalse);
      expect(AiPreset.detectFromKey('hf_abc')?.name, 'Hugging Face');
    });

    test('تحليل قائمة OpenRouter المجانية', () {
      const body = '''{"data":[
        {"id":"a/free-chat:free","name":"Chat","context_length":32000,"pricing":{"prompt":"0","completion":"0"}},
        {"id":"b/qwen-coder:free","name":"Qwen Coder","context_length":8000,"pricing":{"prompt":"0","completion":"0"}},
        {"id":"c/paid","name":"Paid","context_length":100000,"pricing":{"prompt":"0.001","completion":"0.002"}},
        {"id":"d/embed-free:free","name":"Embed","context_length":512,"pricing":{"prompt":"0","completion":"0"}}
      ]}''';
      final list = FreeModelCatalog.parse(body);
      expect(list.map((e) => e.id), ['b/qwen-coder:free', 'a/free-chat:free']);
      expect(list.first.coder, isTrue);
      expect(list.last.contextLabel, 'سياق 32K');
    });
  });

  group('علاج الفشل', () {
    test('الاستراتيجية تشتد عند التكرار والسجل يُختصر ويُذكر الملف المعطوب', () {
      expect(ProjectWorker.strategyText(0, false, const []), contains('PRECISE'));
      expect(ProjectWorker.strategyText(0, true, const ['a']), contains('SIMPLIFY'));
      expect(ProjectWorker.strategyText(2, false, const ['a']), contains('PREVIOUS'));
      final big = List.generate(2000, (i) => 'noise line $i').join('\n');
      expect(ProjectWorker.trimLog('$big\nError: lib/a.dart:3 bad').length < 9000, isTrue);
      final files = [
        ProjectFile.text('pubspec.yaml', 'name: x'),
        ProjectFile.text('lib/main.dart', 'void main(){}'),
        ProjectFile.text('lib/a.dart', 'class A{}'),
      ];
      final info = FailureAnalyzer.analyze('Error: lib/a.dart:3:1 Undefined name');
      final p = ProjectWorker.healPrompt(files, 'Error: lib/a.dart:3:1 Undefined name', info, 'S');
      expect(p, contains('### FILE: lib/a.dart'));
    });
  });

  group('وصفات الميزات', () {
    test('تُختار الوصفة حسب الطلب أو الحزمة', () {
      expect(FeatureRecipes.forText('أضف رفع الصور وطباعة التقرير'), allOf(contains('image_picker'), contains('printing')));
      expect(FeatureRecipes.forText('dependencies: file_picker: ^8.1.2'), contains('file_picker'));
      expect(FeatureRecipes.forText('لوحة إحصائيات فقط'), isEmpty);
    });
    test('سكربت أندرويد التلقائي مضمَّن وآمن', () {
      expect(WorkflowTemplates.autoScript, contains('READ_MEDIA_IMAGES'));
      expect(WorkflowTemplates.autoScript, contains('never break the build'));
    });
  });

  group('مرجع الإصلاح', () {
    final pub = ProjectFile.text('pubspec.yaml',
        'name: demo\nenvironment:\n  sdk: ^3.9.0\ndependencies:\n  flutter:\n    sdk: flutter\n  provider: ^5.0.0\n');
    test('يضيف حزمة ناقصة بإصدار معروف', () {
      final log = "Error: Target of URI doesn't exist: 'package:http/http.dart'.";
      final fix = FixBook.tryFix(files: [pub], log: log, info: FailureAnalyzer.analyze(log));
      expect(fix, isNotNull);
      expect(fix!.files.first.text, contains('http: ^1.2.2'));
    });
    test('يخفض قيد SDK ولا يكرر القاعدة على نفس الفشل', () {
      const log = 'The current Dart SDK version is 3.8.1.\nBecause demo requires SDK version ^3.9.0, version solving failed.';
      final info = FailureAnalyzer.analyze(log);
      final fix = FixBook.tryFix(files: [pub], log: log, info: info);
      expect(fix!.files.first.text, contains('>=3.8.0 <4.0.0'));
      expect(FixBook.tryFix(files: [pub], log: log, info: info, used: {fix.key}), isNull);
    });
    test('يحذف الاختبار الفاشل', () {
      const log = 'test/widget_test.dart: Some tests failed.';
      final files = [pub, ProjectFile.text('test/widget_test.dart', 'void main(){}')];
      final fix = FixBook.tryFix(files: files, log: log, info: FailureAnalyzer.analyze(log));
      expect(fix!.files.any((f) => f.path.startsWith('test/')), isFalse);
    });
  });

  group('الملاذ الأخير', () {
    test('الهيكل المبسّط بلا حزم ويحفظ الكود الفاشل', () {
      final failed = [
        ProjectFile.text('pubspec.yaml', 'name: demo\nenvironment:\n  sdk: ^3.8.0\ndependencies:\n  flutter:\n    sdk: flutter\n  printing: ^5.0.0\n'),
        ProjectFile.text('lib/main.dart', 'void main(){}'),
        ProjectFile.text('test/widget_test.dart', 'void main(){}'),
      ];
      final out = SafeSkeleton.build(failed, description: "وصف 'تطبيق' \$x");
      final pub = out.firstWhere((f) => f.path == 'pubspec.yaml').text;
      expect(pub, isNot(contains('printing')));
      expect(pub, contains('sdk: ^3.8.0'));
      expect(out.any((f) => f.path == 'full_version_failed/lib/main.dart.txt'), isTrue);
      expect(out.any((f) => f.path.startsWith('test/')), isFalse);
    });
  });
}

void surgeryTests() {
  group('CodeSurgeon', () {
    test('replaces exact snippet', () {
      final r = CodeSurgeon.apply('a\nfoo(1)\nb', [const MapEntry('foo(1)', 'foo(2)')]);
      expect(r.content, 'a\nfoo(2)\nb');
      expect(r.applied, 1);
    });
    test('fuzzy match ignores indentation', () {
      final r = CodeSurgeon.apply('  x();\n    y();\n', [const MapEntry('x();\ny();', 'z();')]);
      expect(r.applied, 1);
      expect(r.content.contains('z();'), true);
    });
    test('reports missing snippet', () {
      final r = CodeSurgeon.apply('abc', [const MapEntry('zzz', 'q')]);
      expect(r.applied, 0);
      expect(r.failed.length, 1);
    });
    test('splits PATCH sections', () {
      const raw = '### PATCH: lib/a.dart\n<<<<<<< FIND\nold\n=======\nnew\n>>>>>>> REPLACE\n### DELETE: lib/b.dart\n';
      final sp = CodeSurgeon.split(raw);
      expect(sp.patches['lib/a.dart']!.length, 1);
      expect(sp.rest.contains('DELETE'), true);
    });
  });
  group('CodeLint', () {
    test('balanced code passes', () {
      expect(CodeLint.bracketProblem("void main() { print('a(b'); /* ( */ // [\n}"), null);
    });
    test('detects missing brace', () {
      expect(CodeLint.bracketProblem('void main() {\n print(1);\n'), isNotNull);
    });
    test('interpolation with nested quotes', () {
      expect(CodeLint.bracketProblem(r"var s = 'x ${m['k']} y';"), null);
    });
  });
}

