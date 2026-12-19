import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/build_models.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/ai_router.dart';
import '../services/circle_builder.dart';
import '../services/codemagic_builder.dart';
import '../services/code_lint.dart';
import '../services/compat_gate.dart';
import '../services/feature_recipes.dart';
import '../services/github_builder.dart';
import '../services/gitlab_builder.dart';
import '../services/http_transport.dart';
import '../services/pc_builder.dart';
import '../services/project_packager.dart';
import '../services/project_validator.dart';
import '../services/prompts.dart';
import '../services/response_parser.dart';
import '../services/vision_service.dart';
import '../services/workflow_templates.dart';

/// نتيجة بناء على CircleCI.
class EngineerBuildOutcome {
  const EngineerBuildOutcome({
    required this.success,
    required this.message,
    this.log = '',
    this.url,
    this.apk,
    this.fixedFiles,
    this.autoFixed = const [],
    this.preflightOnly = false,
  });

  /// الملفات بعد التصحيح التلقائي قبل البناء (إن حدث).
  final List<ProjectFile>? fixedFiles;
  final List<String> autoFixed;

  /// true: الفحص رفض البناء قبل الرفع (لم يُصرف أي وقت بناء).
  final bool preflightOnly;

  final bool success;
  final String message;
  final String log;
  final String? url;
  final Uint8List? apk;
}

/// الجسر بين «المهندس» وبقية التطبيق: المشاريع، التوليد، الصور، والبناء. يعمل في المصنع والتطبيق المستقل.
class EngineerHost {
  EngineerHost({required this.projects, required this.settings, this.factoryContext, this.factoryBuild});

  /// داخل المصنع: البناء يمرّ عبر خط إنتاج المصنع نفسه (GitLab أولاً + تبويب البناء + الإصلاح الذاتي) بدل مسار منفصل لا يراه المصنع.
  /// null في التطبيق المستقل (يُستخدم المسار القديم: كمبيوتر / Codemagic / GitHub+CircleCI).
  final Future<EngineerBuildOutcome> Function(ProjectMeta meta, List<ProjectFile> files, void Function(String) onStatus, CancelToken? cancel)? factoryBuild;

  /// يرجع نصاً بحالة المصنع الحالية (المرحلة، الخطأ، آخر سطور السجل) ليراه «المهندس». null في التطبيق المستقل.
  final String Function()? factoryContext;

  final ProjectsController projects;
  final SettingsController settings;

  AiRouter? router() => AiRouter.create(settings: settings.settings, transport: HttpTransport(), stats: settings.stats);

  VisionService vision() => VisionService(settings.settings, HttpTransport());

  bool get canBuild {
    final s = settings.settings;
    return factoryBuild != null || s.pcReady || s.cmReady || (s.githubReady && s.circleReady);
  }

  static String _pcStatusLabel(String st) {
    switch (st) {
      case 'queued':
        return 'في الطابور';
      case 'extracting':
        return 'فك الضغط';
      case 'building':
        return 'جاري البناء';
      default:
        return st;
    }
  }

  List<ProjectMeta> get list => projects.items;

  ProjectMeta? find(String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return null;
    for (final m in list) {
      if (m.id == q.trim()) return m;
    }
    for (final m in list) {
      if (m.name.toLowerCase() == s) return m;
    }
    for (final m in list) {
      if (m.name.toLowerCase().contains(s)) return m;
    }
    return null;
  }

  Future<List<ProjectFile>> load(String id) => projects.loadFiles(id);

  Future<ProjectMeta> save(ProjectMeta meta, List<ProjectFile> files) => projects.save(meta, files);

  /// يحفظ مشروعاً جديداً.
  Future<ProjectMeta> create(String name, List<ProjectFile> files, {String source = 'engineer', String? idea}) {
    final now = DateTime.now();
    final meta = ProjectMeta(
      id: now.microsecondsSinceEpoch.toString(),
      name: name,
      createdAt: now,
      updatedAt: now,
      source: source,
      idea: idea,
    );
    return projects.save(meta, files);
  }

  /// فكرة → مشروع كامل (نفس برومبت وقواعد المصنع).
  Future<List<ProjectFile>> generate(String idea, {void Function(String)? onStatus}) async {
    final r = router();
    if (r == null) throw const FactoryException('أضف مفتاح ذكاء اصطناعي من الإعدادات أولاً.');
    onStatus?.call('جاري توليد الكود...');
    final raw = await r.forRole(AiRole.generate, check: QualityChecks.project).complete(
          system: Prompts.system(target: BuildTarget.apk, design: true, lessons: FeatureRecipes.forText(idea)),
          user: Prompts.generate(idea),
        );
    var files = ResponseParser.parse(raw);
    onStatus?.call('فحص ${files.length} ملفاً...');
    var v = ProjectValidator.validate(files);
    if (v.hasFatal) {
      onStatus?.call('إصلاح أخطاء الفحص...');
      final fixed = await r.forRole(AiRole.fix).complete(
            system: Prompts.system(target: BuildTarget.apk),
            user: Prompts.fix(files: files, log: '', issues: v.allErrors),
          );
      files = ProjectPackager.merge(files, ResponseParser.parse(fixed));
      v = ProjectValidator.validate(files);
    }
    files = Modernizer.apply(files).$1; // raw-safe: r'
    return files;
  }

  /// فحص قبل البناء: يصلح الأسماء المخترعة تلقائياً ثم يرفض البناء إن بقيت أخطاء قاطعة (بدل إهدار 10 دقائق).
  /// يرجع (الملفات بعد التصحيح، قائمة ما غُيّر، قائمة الأخطاء المانعة).
  (List<ProjectFile>, List<String>, List<String>) preflight(List<ProjectFile> files) {
    final (fixed, changed) = Modernizer.apply(files);
    final v = ProjectValidator.validate(fixed);
    final problems = <String>[
      ...v.fatal,
      for (final f in CodeLint.deep(fixed)) '${f.file}: ${f.message}',
    ];
    return (fixed, changed, problems);
  }

  static String slug(String s) {
    final t = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return t.isEmpty ? 'app' : t;
  }

  static String _pubName(List<ProjectFile> files) =>
      RegExp(r'^name:\s*(\S+)', multiLine: true)
          .firstMatch(files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join())
          ?.group(1) ??
      'app';

  /// ملفات المشروع + سكربتات البناء + مفتاح التوقيع الثابت (لتثبيت النسخة فوق القديمة بلا تعارض توقيع).
  Future<List<ProjectFile>> _signedBase(List<ProjectFile> files, String repoName) async {
    Uint8List? ks;
    try {
      ks = (await rootBundle.load(WorkflowTemplates.keystorePath)).buffer.asUint8List();
    } catch (_) {}
    return ProjectPackager.withWorkflows(
      [
        ...files.where((f) => f.path != WorkflowTemplates.autoScriptPath),
        ProjectFile.text(WorkflowTemplates.autoScriptPath, WorkflowTemplates.autoScript),
        if (ks != null) ...[
          ProjectFile(WorkflowTemplates.keystorePath, ks),
          ProjectFile.text(WorkflowTemplates.signScriptPath, WorkflowTemplates.signScript),
        ],
      ],
      target: BuildTarget.apk,
      projectName: _pubName(files),
      repoName: repoName,
      strictTests: false,
    );
  }

  /// يرفع المشروع إلى GitHub (خاص) ويبنيه على CircleCI، ويرجع النتيجة مع سجل الفشل.
  Future<EngineerBuildOutcome> build(
    ProjectMeta meta,
    List<ProjectFile> inFiles, {
    required void Function(String) onStatus,
    CancelToken? cancel,
  }) async {
    final s = settings.settings;
    final viaFactory = factoryBuild;
    if (viaFactory != null) {
      onStatus('فحص ما قبل البناء...');
      final (pf, pfChanged, pfProblems) = preflight(inFiles);
      if (pfProblems.isNotEmpty) {
        return EngineerBuildOutcome(
          success: false,
          preflightOnly: true,
          fixedFiles: pf,
          autoFixed: pfChanged,
          message: 'الفحص المحلي رفض البناء (${pfProblems.length} مشكلة) قبل الرفع.',
          log: pfProblems.take(25).join('\n'),
        );
      }
      final saved = await projects.save(meta, pf);
      final out = await viaFactory(saved, pf, onStatus, cancel);
      return EngineerBuildOutcome(
        success: out.success,
        message: out.message,
        log: out.log,
        url: out.url,
        apk: out.apk,
        fixedFiles: pf,
        autoFixed: pfChanged,
      );
    }
    final cloudReady = s.githubReady && s.circleReady && s.builderAllowed('github') && s.builderAllowed('circleci');
    final cmUse = s.cmReady && s.builderAllowed('codemagic');
    final pcUse = s.pcReady && s.builderAllowed('pc');
    if (!pcUse && !cmUse && !cloudReady) {
      throw FactoryException('لا يوجد مزوّد بناء مسموح ومضبوط. المسموح الآن: ${s.allowedBuildersLabel}. اربط الكمبيوتر أو Codemagic، أو غيّر «مزوّدو البناء المسموحون» من الإعدادات.');
    }
    onStatus('فحص ما قبل البناء...');
    final (files, autoFixed, problems) = preflight(inFiles);
    if (problems.isNotEmpty) {
      return EngineerBuildOutcome(
        success: false,
        preflightOnly: true,
        fixedFiles: files,
        autoFixed: autoFixed,
        message: 'الفحص المحلي رفض البناء (${problems.length} مشكلة) قبل الرفع.',
        log: problems.take(25).join('\n'),
      );
    }
    if (pcUse) {
      onStatus('البناء على معمل الكمبيوتر...');
      final pc = PcBuilder(url: s.pcUrl, token: s.pcToken, cancel: cancel);
      final res = await pc.build(
        ProjectPackager.zip(files),
        meta.name,
        onStatus: (st, sec, tail) =>
            onStatus('الكمبيوتر: ${_pcStatusLabel(st)} (${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')})'),
      );
      if (res.success && res.apk != null) {
        return EngineerBuildOutcome(success: true, message: res.message, apk: res.apk, fixedFiles: files, autoFixed: autoFixed);
      }
      return EngineerBuildOutcome(
        success: false,
        message: res.message,
        log: res.log,
        fixedFiles: files,
        autoFixed: autoFixed,
      );
    }
    if (cmUse) {
      onStatus('رفع الكود إلى مستودع Codemagic...');
      EngineerBuildOutcome? failed;
      try {
        final gl = GitLabBuilder(token: s.gitlabToken, cancel: cancel);
        final proj = await gl.projectByPath(s.cmRepo);
        final base = await _signedBase(files, slug(meta.name));
        final bundle = [
          ...base.where((f) => f.path != WorkflowTemplates.codemagicPath),
          ProjectFile.text(WorkflowTemplates.codemagicPath, WorkflowTemplates.codemagicApk(projectName: _pubName(files))),
        ];
        await gl.pushFiles(proj, bundle, 'Engineer build');
        final cmb = CodemagicBuilder(token: s.cmToken, appId: s.cmAppId, cancel: cancel);
        final res = await cmb.buildAndWait(
          onStatus: (st, sec) => onStatus('Codemagic: $st (${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')})'),
        );
        if (res.success && res.apk != null) {
          return EngineerBuildOutcome(success: true, message: res.message, url: res.buildUrl, apk: res.apk, fixedFiles: files, autoFixed: autoFixed);
        }
        failed = EngineerBuildOutcome(
          success: false,
          message: res.message,
          log: res.log,
          url: res.buildUrl,
          fixedFiles: files,
          autoFixed: autoFixed,
        );
        return failed;
      } on CancelledException {
        rethrow;
      } on FactoryException catch (e) {
        failed = EngineerBuildOutcome(success: false, message: 'تعذر البناء على Codemagic: ${e.message}', fixedFiles: files, autoFixed: autoFixed);
        return failed;
      }
    }
    final gh = GitHubBuilder(token: s.githubToken, cancel: cancel);
    final cc = CircleBuilder(token: s.circleToken, cancel: cancel);
    onStatus('التحقق من حساب GitHub...');
    final user = await gh.currentUser();
    var full = meta.repoFullName;
    RepoRef? repo = full == null ? null : await gh.getRepo(full);
    if (repo == null) {
      final name = '${slug(meta.name)}-${DateTime.now().millisecondsSinceEpoch % 100000}';
      onStatus('إنشاء مستودع خاص...');
      repo = await gh.createRepo(name, private: true, description: meta.name);
      full = repo.fullName;
    }
    ProjectMeta m = meta.copyWith(repoFullName: repo.fullName, repoUrl: repo.htmlUrl);
    m = await projects.save(m, files);

    final pubName = _pubName(files);
    final base = await _signedBase(files, repo.name);
    final bundle = [
      ...base.where((f) => f.path != WorkflowTemplates.circleCiPath),
      ProjectFile.text(WorkflowTemplates.circleCiPath, WorkflowTemplates.circleApk(projectName: pubName)),
    ];
    onStatus('رفع ${bundle.length} ملفاً إلى $user/${repo.name}...');
    await gh.pushFiles(repo, bundle, 'Engineer build');
    onStatus('ربط المستودع بـ CircleCI...');
    await cc.follow(repo.fullName);
    var last = '';
    final res = await cc.buildAndWait(repo.fullName, onStatus: (st, sec) {
      last = st;
      onStatus('CircleCI: $last (${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')})');
    });
    if (res.success && res.artifactUrl != null) {
      onStatus('تنزيل الـ APK...');
      final apk = await cc.downloadApk(res.artifactUrl!);
      return EngineerBuildOutcome(success: true, message: 'نجح البناء', url: res.pipelineUrl, apk: apk, fixedFiles: files, autoFixed: autoFixed);
    }
    return EngineerBuildOutcome(
      success: false,
      message: res.message,
      log: res.log,
      url: res.pipelineUrl,
      fixedFiles: files,
      autoFixed: autoFixed,
    );
  }
}
