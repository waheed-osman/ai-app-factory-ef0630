import 'gradle_wrapper_jar.dart';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../core/errors.dart';
import '../models/build_models.dart';
import '../models/project_file.dart';
import 'github_builder.dart';
import 'stable_debug_key.dart';

/// نوع مشروع مصدره Google AI Studio (أو GitHub).
enum AiStudioKind { android, flutter, web, unknown }

/// نتيجة فحص ZIP مشروع من AI Studio.
class AiStudioProject {
  const AiStudioProject({
    required this.kind,
    required this.name,
    required this.files,
    required this.workflowFile,
    required this.addedWorkflow,
    required this.notes,
    required this.warnings,
    this.applicationId,
  });

  final AiStudioKind kind;
  final String name;
  final List<ProjectFile> files;

  /// اسم ملف الـ workflow (داخل .github/workflows) الذي سيُشغَّل.
  final String workflowFile;

  /// true إن لم يكن للمشروع workflow صالح فأضفنا واحداً جاهزاً.
  final bool addedWorkflow;
  final List<String> notes;
  final List<String> warnings;
  final String? applicationId;

  int get totalBytes => files.fold<int>(0, (s, f) => s + f.size);

  bool get canBuild => kind == AiStudioKind.android || (kind == AiStudioKind.web && workflowFile.isNotEmpty);

  String get kindLabel {
    switch (kind) {
      case AiStudioKind.android:
        return 'تطبيق أندرويد أصلي (Kotlin / Gradle)';
      case AiStudioKind.flutter:
        return 'مشروع Flutter';
      case AiStudioKind.web:
        return 'تطبيق ويب (Node / Vite)';
      case AiStudioKind.unknown:
        return 'نوع غير معروف';
    }
  }
}

/// يقرأ ZIP مشروع من AI Studio ويجهّزه للرفع والبناء على GitHub.
class AiStudioImporter {
  AiStudioImporter._();

  static const int maxTotalBytes = 80 * 1024 * 1024;

  static const Set<String> _excludedDirs = {
    '.git', 'node_modules', 'build', '.gradle', '.idea', '.vscode',
    '__MACOSX', '.dart_tool', '.cxx',
  };

  /// ملفات أسرار لا تُرفع أبداً (يبقى .env.example).
  static bool _isSecret(String name) {
    final n = name.toLowerCase();
    if (n == '.env.example' || n == '.env.sample') return false;
    return n == '.env' || n.startsWith('.env.') || n == 'local.properties' ||
        n.endsWith('.jks') || (n.endsWith('.keystore') && n != 'debug.keystore');
  }

  /// يفحص في خيط منفصل مع مهلة، حتى لا تبقى الشاشة واقفة بلا رسالة إن تعطّل الفحص.
  static Future<AiStudioProject> inspectInBackground(Uint8List bytes) {
    return Isolate.run(() => inspect(bytes)).timeout(
      const Duration(seconds: 120),
      onTimeout: () => throw FactoryException(
        'استغرق فحص الملف أكثر من دقيقتين (حجمه ${(bytes.length / 1048576).toStringAsFixed(1)} ميغابايت) فتوقفت. '
        'جرّب ZIP أصغر (احذف الصور الكبيرة)، أو أخبرني بالتفاصيل.',
      ),
    );
  }

  static AiStudioProject inspect(Uint8List bytes) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FactoryException('الملف ليس ZIP صالحاً.');
    }
    final raw = <String, List<int>>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final p = f.name.replaceAll('\\', '/');
      if (p.startsWith('/') || p.split('/').contains('..')) continue;
      final c = f.content;
      if (c is List<int>) raw[p] = c;
    }
    if (raw.isEmpty) throw const FactoryException('الملف المضغوط فارغ.');

    // جذر المشروع: أقرب ملف مميّز للجذر.
    const markers = ['settings.gradle.kts', 'settings.gradle', 'pubspec.yaml', 'package.json'];
    String? root;
    var best = 1 << 30;
    for (final p in raw.keys) {
      final name = p.split('/').last;
      if (!markers.contains(name)) continue;
      final depth = p.split('/').length;
      if (depth < best) {
        best = depth;
        root = p.contains('/') ? p.substring(0, p.lastIndexOf('/') + 1) : '';
      }
    }
    root ??= '';

    final notes = <String>[];
    final warnings = <String>[];
    final files = <ProjectFile>[];
    var total = 0;
    var secrets = 0;
    for (final e in raw.entries) {
      if (!e.key.startsWith(root)) continue;
      final rel = e.key.substring(root.length);
      if (rel.isEmpty) continue;
      final parts = rel.split('/');
      if (parts.take(parts.length - 1).any(_excludedDirs.contains)) continue;
      final name = parts.last;
      if (name == '.DS_Store' || name == 'Thumbs.db') continue;
      if (_isSecret(name)) {
        secrets++;
        continue;
      }
      total += e.value.length;
      final v = e.value;
      files.add(ProjectFile(rel, v is Uint8List ? v : Uint8List.fromList(v)));
    }
    if (total > maxTotalBytes) {
      throw const FactoryException('المشروع أكبر من 80 ميغابايت.');
    }
    if (secrets > 0) {
      notes.add('استُبعد $secrets ملف أسرار (مثل .env) ولم يُرفع.');
    }

    final paths = files.map((f) => f.path).toSet();
    AiStudioKind kind;
    if (paths.contains('pubspec.yaml')) {
      kind = AiStudioKind.flutter;
    } else if ((paths.contains('settings.gradle.kts') || paths.contains('settings.gradle')) &&
        (paths.contains('app/build.gradle.kts') || paths.contains('app/build.gradle'))) {
      kind = AiStudioKind.android;
    } else if (paths.contains('package.json')) {
      kind = AiStudioKind.web;
    } else {
      kind = AiStudioKind.unknown;
    }

    String name = 'aistudio-app';
    final meta = files.where((f) => f.path == 'metadata.json').toList();
    if (meta.isNotEmpty) {
      try {
        final j = jsonDecode(meta.first.text);
        if (j is Map && j['name'] is String && (j['name'] as String).trim().isNotEmpty) {
          name = (j['name'] as String).trim();
        }
      } catch (_) {}
    } else if (root.isNotEmpty) {
      name = root.substring(0, root.length - 1).split('/').last;
    }

    String? appId;
    for (final f in files) {
      if (f.path == 'app/build.gradle.kts' || f.path == 'app/build.gradle') {
        final m = RegExp(r'applicationId\s*=?\s*"([^"]+)"').firstMatch(f.text);
        if (m != null) appId = m.group(1);
      }
    }

    // الـ workflow: نستخدم ملف المشروع إن كان يقبل التشغيل اليدوي، وإلا نضيف ملفاً جاهزاً.
    var workflowFile = '';
    for (final f in files) {
      if (f.path.startsWith('.github/workflows/') &&
          (f.path.endsWith('.yml') || f.path.endsWith('.yaml')) &&
          f.text.contains('workflow_dispatch')) {
        workflowFile = f.path.split('/').last;
        break;
      }
    }
    var added = false;
    if (kind == AiStudioKind.web) {
      // الويب يُلفّ بغلاف أندرويد (Capacitor) على GitHub؛ نستخدم ملفنا دائماً لأنه معروف النتيجة.
      workflowFile = 'factory-web-apk.yml';
      files.removeWhere((f) => f.path == '.github/workflows/$workflowFile');
      files.add(ProjectFile.text('.github/workflows/$workflowFile', _webApkWorkflow(name)));
      added = true;
      notes.add('هذا تطبيق ويب، فأضفت workflow يلفّه بغلاف أندرويد (Capacitor) ويبني APK على GitHub.');
    }
    if (kind == AiStudioKind.android && workflowFile.isEmpty) {
      workflowFile = 'factory-android.yml';
      files.add(ProjectFile.text('.github/workflows/$workflowFile', _androidWorkflow));
      added = true;
      notes.add('لم أجد workflow صالحاً في المشروع، فأضفت واحداً جاهزاً لبناء APK.');
    }

    if (paths.contains('.env.example')) {
      warnings.add('المشروع فيه .env.example: إن احتاج التطبيق مفتاح Gemini أو غيره فسيعمل بالقيم الفارغة حتى تضيف مفاتيحك.');
    }
    if (kind == AiStudioKind.android && !paths.contains('gradlew') &&
        !files.any((f) => f.path.startsWith('.github/workflows/') && f.text.contains('setup-gradle'))) {
      warnings.add('لا يوجد gradlew ولا إعداد Gradle في الـ workflow؛ قد يفشل البناء.');
    }
    switch (kind) {
      case AiStudioKind.web:
        warnings.add('تطبيق ويب: يُبنى كـ APK بغلاف WebView على GitHub فقط (ليس على معمل الكمبيوتر). قد لا يقبله متجر Google Play إن كان مجرد موقع بلا ميزات.');
        break;
      case AiStudioKind.flutter:
        warnings.add('هذا مشروع Flutter: استخدم تبويب «رفع مشروع» في الرئيسية.');
        break;
      case AiStudioKind.unknown:
        warnings.add('لم أتعرف على نوع المشروع (لا Gradle ولا pubspec ولا package.json).');
        break;
      case AiStudioKind.android:
        break;
    }

    return AiStudioProject(
      kind: kind,
      name: name,
      files: files,
      workflowFile: workflowFile,
      addedWorkflow: added,
      notes: notes,
      warnings: warnings,
      applicationId: appId,
    );
  }

  static String repoSlug(String name) {
    var s = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    s = s.replaceAll(RegExp(r'^-+|-+$'), '');
    if (s.isEmpty) s = 'app';
    if (s.length > 30) s = s.substring(0, 30);
    final t = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    return 'aistudio-$s-$t';
  }

  /// يستخرج ملفات APK/AAB من ZIP الـ Artifact.
  static List<ProjectFile> extractBinaries(Uint8List artifactZip) {
    final out = <ProjectFile>[];
    final a = ZipDecoder().decodeBytes(artifactZip);
    for (final f in a.files) {
      if (!f.isFile) continue;
      final n = f.name.toLowerCase();
      if (n.endsWith('.apk') || n.endsWith('.aab')) {
        final c = f.content;
        if (c is List<int>) {
          out.add(ProjectFile(f.name.split('/').last, Uint8List.fromList(c)));
        }
      }
    }
    return out;
  }

  /// يضيف retention-days: 1 لخطوات upload-artifact في workflows المشروع، فلا يبقى الـ APK على GitHub
  /// ويستهلك حصة التخزين. لا يغيّر شيئاً إن كانت القيمة موجودة أو كان شكل الخطوة غير مفهوم.
  static List<ProjectFile> limitArtifactRetention(List<ProjectFile> files) {
    final out = <ProjectFile>[];
    for (final f in files) {
      final isWorkflow = f.path.startsWith('.github/workflows/') &&
          (f.path.endsWith('.yml') || f.path.endsWith('.yaml'));
      if (isWorkflow && f.text.contains('upload-artifact')) {
        final fixed = addRetentionDays(f.text);
        out.add(fixed == f.text ? f : ProjectFile.text(f.path, fixed));
      } else {
        out.add(f);
      }
    }
    return out;
  }

  static String addRetentionDays(String src) {
    final lines = src.split('\n');
    final usesRe = RegExp(r'^(\s*)(-\s+)?uses:\s*actions/upload-artifact@\S+\s*(#.*)?$');
    final withRe = RegExp(r'^(\s*)(-\s+)?with:(.*)$');
    int indentOf(String l) => l.length - l.trimLeft().length;
    final after = <int, List<String>>{};
    for (var i = 0; i < lines.length; i++) {
      final m = usesRe.firstMatch(lines[i]);
      if (m == null) continue;
      final dash = m.group(2);
      final keyIndent = m.group(1)!.length + (dash == null ? 0 : dash.length);
      // حدود الخطوة: إن لم تبدأ بـ «- uses» نرجع لسطر الشرطة السابق.
      var start = i;
      if (dash == null) {
        var j = i - 1;
        while (j >= 0 && (lines[j].trim().isEmpty || indentOf(lines[j]) >= keyIndent)) {
          j--;
        }
        start = j < 0 ? 0 : j;
      }
      var end = i + 1;
      while (end < lines.length && (lines[end].trim().isEmpty || indentOf(lines[end]) >= keyIndent)) {
        end++;
      }
      var hasRetention = false;
      var withLine = -1;
      var withInline = false;
      for (var k = start; k < end; k++) {
        if (RegExp(r'^\s*(-\s+)?retention-days:').hasMatch(lines[k])) hasRetention = true;
        final w = withRe.firstMatch(lines[k]);
        if (w != null) {
          final eff = w.group(1)!.length + (w.group(2)?.length ?? 0);
          if (eff == keyIndent) {
            withLine = k;
            if (w.group(3)!.trim().isNotEmpty && !w.group(3)!.trim().startsWith('#')) withInline = true;
          }
        }
      }
      if (hasRetention || withInline) continue;
      if (withLine >= 0) {
        var child = keyIndent + 2;
        for (var k = withLine + 1; k < end; k++) {
          if (lines[k].trim().isEmpty) continue;
          if (indentOf(lines[k]) > keyIndent) child = indentOf(lines[k]);
          break;
        }
        after[withLine] = [' ' * child + 'retention-days: 1'];
      } else {
        after[i] = [' ' * keyIndent + 'with:', ' ' * (keyIndent + 2) + 'retention-days: 1'];
      }
    }
    if (after.isEmpty) return src;
    final out = <String>[];
    for (var i = 0; i < lines.length; i++) {
      out.add(lines[i]);
      final extra = after[i];
      if (extra != null) out.addAll(extra);
    }
    return out.join('\n');
  }

  /// workflow يبني تطبيق ويب (Vite / React ...) ثم يلفّه بغلاف أندرويد عبر Capacitor.
  static String _webApkWorkflow(String projectName) {
    var appName = projectName.replaceAll(RegExp(r'[^\w\u0600-\u06FF .-]'), '').trim();
    if (appName.isEmpty) appName = 'Web App';
    if (appName.length > 30) appName = appName.substring(0, 30);
    var slug = projectName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (slug.isEmpty) slug = 'app';
    if (RegExp(r'^[0-9]').hasMatch(slug)) slug = 'a$slug';
    if (slug.length > 20) slug = slug.substring(0, 20);
    return _webApkTemplate.replaceAll('__APP_NAME__', appName).replaceAll('__APP_ID__', 'com.factory.$slug');
  }

  static const String _webApkTemplate = r'''
name: Build Web App APK (factory)

on:
  workflow_dispatch:

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '20'
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '17'
      - name: Build web app
        run: |
          if [ -f package-lock.json ]; then npm ci --legacy-peer-deps || npm install --legacy-peer-deps; else npm install --legacy-peer-deps; fi
          npm run build
      - name: Wrap with Capacitor (Android)
        run: |
          WEB=dist
          [ -d "$WEB" ] || WEB=build
          [ -d "$WEB" ] || WEB=out
          echo "web dir: $WEB"
          rm -f capacitor.config.ts capacitor.config.js capacitor.config.json
          cat > capacitor.config.json <<EOF
          {"appId":"__APP_ID__","appName":"__APP_NAME__","webDir":"$WEB"}
          EOF
          npm install --no-save @capacitor/core@6 @capacitor/cli@6 @capacitor/android@6 --legacy-peer-deps
          npx cap add android
          npx cap sync android
      - name: Build debug APK
        run: |
          cd android
          chmod +x gradlew
          ./gradlew assembleDebug --no-daemon
      - uses: actions/upload-artifact@v4
        with:
          name: web-app-apk
          path: android/app/build/outputs/apk/debug/*.apk
          retention-days: 1
''';

  static const String _androidWorkflow = '''
name: Build Android APK (factory)

on:
  workflow_dispatch:

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: gradle/actions/setup-gradle@v4
      - name: Build debug APK
        run: |
          if [ -f ./gradlew ]; then chmod +x ./gradlew && ./gradlew :app:assembleDebug --no-daemon; else gradle :app:assembleDebug --no-daemon; fi
      - uses: actions/upload-artifact@v4
        with:
          name: app-debug-apk
          path: app/build/outputs/apk/debug/*.apk
          retention-days: 1
''';
}

/// نتيجة بناء مشروع AI Studio.
class AiStudioBuildResult {
  const AiStudioBuildResult({
    required this.success,
    required this.repo,
    this.runUrl,
    this.binaries = const [],
    this.error,
    this.codeError = false,
    this.builtOn,
  });

  final bool success;
  final RepoRef? repo;

  /// أين بُني: 'pc' أو 'gitlab' أو 'github' (null = غير محدد).
  final String? builtOn;
  final String? runUrl;
  final List<ProjectFile> binaries;
  final String? error;

  /// true إن فشل البناء نفسه (خطأ في الكود/Gradle) لا خطوة التنزيل؛ يصلح للإصلاح الذاتي.
  final bool codeError;
}

/// يجلب ملفات APK من آخر بناء ناجح في مستودع (بدون أي بناء جديد ولا استهلاك دقائق).
Future<AiStudioBuildResult> fetchLatestBinaries(
  GitHubBuilder github,
  String fullName, {
  required void Function(String message) onStatus,
}) async {
  onStatus('البحث عن آخر بناء ناجح…');
  final run = await github.latestSuccessRun(fullName);
  final repo = await github.getRepo(fullName);
  if (run == null) {
    return AiStudioBuildResult(
      success: false,
      repo: repo,
      error: 'لا يوجد بناء ناجح في هذا المستودع بعد. افتح تبويب Actions للمستودع أو استخدم زر البناء.',
    );
  }
  onStatus('تنزيل الناتج…');
  final arts = await github.listArtifacts(
    repo ?? RepoRef(owner: fullName.split('/').first, name: fullName.split('/').last, branch: 'main', htmlUrl: ''),
    run.id,
  );
  final bins = <ProjectFile>[];
  for (final a in arts) {
    if (a.expired) continue;
    final zip = await github.downloadArtifact(
      repo ?? RepoRef(owner: fullName.split('/').first, name: fullName.split('/').last, branch: 'main', htmlUrl: ''),
      a.id,
    );
    bins.addAll(AiStudioImporter.extractBinaries(zip));
  }
  if (bins.isEmpty) {
    return AiStudioBuildResult(
      success: false,
      repo: repo,
      runUrl: run.htmlUrl,
      error: 'آخر بناء ناجح ما فيهوش ملف APK (أو انتهت صلاحية الملفات). استخدم زر البناء.',
    );
  }
  return AiStudioBuildResult(success: true, repo: repo, runUrl: run.htmlUrl, binaries: bins);
}

/// يرفع المشروع إلى مستودع خاص على GitHub ويشغّل الـ workflow ويجلب الـ APK.
class AiStudioBuilder {
  AiStudioBuilder({required this.github});

  final GitHubBuilder github;

  Future<AiStudioBuildResult> build(
    AiStudioProject project, {
    required void Function(String message) onStatus,
    String? existingRepo,
    void Function(RepoRef repo)? onRepo,
    bool privateRepo = true,
  }) async {
    if (!project.canBuild) {
      throw const FactoryException('هذا النوع من المشاريع غير مدعوم للبناء هنا.');
    }
    onStatus('التحقق من حساب GitHub…');
    await github.currentUser();

    RepoRef? reused;
    if (existingRepo != null && existingRepo.isNotEmpty) {
      onStatus('استخدام المستودع الحالي…');
      reused = await github.getRepo(existingRepo);
    }
    if (reused == null) onStatus(privateRepo ? 'إنشاء مستودع خاص…' : 'إنشاء مستودع عام…');
    final repo = reused ??
        await github.createRepo(
          AiStudioImporter.repoSlug(project.name),
          private: privateRepo,
          description: 'Imported from Google AI Studio via AI App Factory',
        );

    onRepo?.call(repo);
    onStatus('رفع ${project.files.length} ملف…');
    await github.pushFiles(
      repo,
      AiStudioImporter.limitArtifactRetention(GradleWrapperJar.inject(StableDebugKey.inject(project.files))),
      'Import from Google AI Studio [skip ci]',
      onProgress: (d, t) => onStatus('رفع الملفات $d / $t'),
    );

    onStatus('تشغيل البناء…');
    final run = await github.startWorkflow(repo, project.workflowFile);

    onStatus('البناء جارٍ (قد يستغرق 5 إلى 15 دقيقة)…');
    final done = await github.waitForRun(
      repo,
      run.id,
      onUpdate: (r) => onStatus(r.status == 'in_progress' ? 'البناء جارٍ…' : 'في الانتظار…'),
    );

    if (done.buildStatus != BuildStatus.success) {
      String why = '';
      try {
        why = await github.failureSummary(repo, run.id);
      } catch (_) {}
      // امتلاء حصة تخزين GitHub: الكود سليم والبناء نجح، وفشل الرفع فقط، فلا معنى للإصلاح الذاتي.
      final quota = why.contains('storage quota') || why.contains('Artifact storage');
      return AiStudioBuildResult(
        success: false,
        repo: repo,
        runUrl: done.htmlUrl,
        error: quota
            ? 'البناء نجح لكن GitHub رفض حفظ الـ APK لأن مساحة التخزين (500 ميجا) ممتلئة. الكود سليم. شغّل الكمبيوتر أو GitLab، أو اجعل المستودع Public.\n\n$why'
            : (why.isEmpty ? 'فشل البناء. افتح رابط التشغيل لقراءة السجل.' : why),
        codeError: !quota,
      );
    }

    onStatus('تنزيل الناتج…');
    final bins = <ProjectFile>[];
    final downloaded = <ArtifactInfo>[];
    try {
      final arts = await github.listArtifacts(repo, run.id);
      for (final a in arts) {
        if (a.expired) continue;
        final zip = await github.downloadArtifact(repo, a.id);
        bins.addAll(AiStudioImporter.extractBinaries(zip));
        downloaded.add(a);
      }
    } on CancelledException {
      rethrow;
    } catch (e) {
      final why = e is FactoryException ? e.message : '$e';
      return AiStudioBuildResult(
        success: false,
        repo: repo,
        runUrl: done.htmlUrl,
        error: 'نجح البناء لكن تعذر تنزيل الـ APK تلقائياً ($why). افتح رابط التشغيل ونزّل الملف من قسم Artifacts في أسفل الصفحة، '
            'وتأكد أن توكن GitHub فيه صلاحية Actions (قراءة).',
      );
    }
    if (bins.isEmpty) {
      // بعض الـ workflows (مثل workflow AI Studio) تنشر الـ APK في Releases وليس Artifacts.
      try {
        onStatus('لا توجد Artifacts، أبحث في Releases…');
        for (final a in await github.releaseBinaryAssets(repo)) {
          final data = await github.downloadReleaseAsset(repo, a.id);
          bins.add(ProjectFile(a.name, data));
        }
      } on CancelledException {
        rethrow;
      } catch (_) {}
    }
    if (bins.isEmpty) {
      return AiStudioBuildResult(
        success: false,
        repo: repo,
        runUrl: done.htmlUrl,
        error: 'نجح البناء لكن لم أجد ملف APK لا في Artifacts ولا في Releases. غالباً الـ workflow لا يرفع الناتج؛ افتح رابط التشغيل وراجع خطوات build.',
      );
    }
    // نحذف الـ Artifacts من GitHub بعد تنزيلها لنوفّر حصة التخزين (أي فشل هنا غير مهم).
    for (final a in downloaded) {
      try {
        await github.deleteArtifact(repo, a.id);
      } on CancelledException {
        rethrow;
      } catch (_) {}
    }
    return AiStudioBuildResult(success: true, repo: repo, runUrl: done.htmlUrl, binaries: bins, builtOn: 'github');
  }
}
