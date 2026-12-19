import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:uuid/uuid.dart';

import '../core/errors.dart';
import '../services/quota_ledger.dart';
import '../models/build_models.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../services/build_vault.dart';
import '../services/factory_pipeline.dart';
import '../services/app_icon_designer.dart';
import '../services/background_service.dart';
import '../services/feature_recipes.dart';
import '../services/file_exporter.dart';
import '../services/github_builder.dart';
import '../services/circle_builder.dart';
import '../services/pc_builder.dart';
import '../services/codemagic_builder.dart';
import '../services/gitlab_builder.dart';
import '../services/http_transport.dart';
import '../services/lesson_store.dart';
import '../models/ai_profile.dart';
import '../services/ai_router.dart';
import '../services/design_brief.dart';
import '../services/prompts.dart';
import '../services/project_packager.dart';
import '../services/code_lint.dart';
import '../services/project_validator.dart';
import '../services/vision_service.dart';
import '../services/project_importer.dart';
import '../services/response_parser.dart';
import 'projects_controller.dart';
import 'settings_controller.dart';

enum FactoryPhase { idle, working, success, failure }

/// مهمة تنتظر دورها في الطابور (تُنفَّذ واحدة بعد الأخرى).
class QueuedJob {
  QueuedJob({required this.title, required this.target, required this.start});

  final String title;
  final BuildTarget target;
  final Future<void> Function() start;
}

/// لقطة من نتيجة مشروع انتهى، تبقى متاحة (تنزيل/رابط) بعد بدء المشروع التالي.
class JobResult {
  JobResult({
    required this.name,
    required this.success,
    required this.error,
    required this.repo,
    required this.builds,
    required this.files,
    required this.fileBase,
    this.token,
  });

  /// توكن الحساب الذي بُني عليه (لتنزيل الناتج من مستودعه).
  final String? token;

  final String name;
  final bool success;
  final String? error;
  final RepoRef? repo;
  final List<TargetBuild> builds;
  final List<ProjectFile> files;
  final String fileBase;
}

class FactoryController extends ChangeNotifier {
  FactoryController(this._settings, this._projects, [this.lessons, this.vault]) {
    _target = _settings.settings.defaultTarget;
  }

  final BuildVault? vault;
  final SettingsController _settings;
  final ProjectsController _projects;

  /// سجل الدروس (اختياري) للتعلم من الأخطاء السابقة.
  final LessonStore? lessons;

  FactoryPhase phase = FactoryPhase.idle;
  PipelineStage stage = PipelineStage.preparing;
  String stageMessage = '';
  String? error;
  RepoRef? repo;
  List<TargetBuild> builds = const [];
  List<ProjectFile> files = const [];
  String projectName = 'app';

  /// آخر مسار حُفظت فيه نسخة ZIP تلقائياً (للعرض).
  String? lastZipPath;

  /// اسم آمن للملفات (اسم الحزمة) عند التصدير والمشاركة.
  String fileBase = 'app';
  bool busy = false;

  /// المشروع المحفوظ المرتبط بالتشغيل الحالي.
  String? projectId;
  String _source = 'idea';
  String? _idea;
  Future<void> _saveChain = Future<void>.value();

  final List<String> logs = [];

  /// الطابور: مشاريع تنتظر انتهاء الجاري، ونتائج المشاريع المنتهية.
  final List<QueuedJob> queue = [];
  final List<JobResult> history = [];
  bool _advancing = false;
  String? _activeToken;

  /// ملفات APK التي بُنيت على GitLab (تُنزَّل فور النجاح) مفتاحها رقم المهمة.
  final Map<int, Uint8List> _glApks = {};

  BuildTarget _target = BuildTarget.apk;
  CancelToken? _cancel;
  HttpTransport? _transport;

  BuildTarget get target => _target;

  bool get working => phase == FactoryPhase.working;

  void setTarget(BuildTarget t) {
    _target = t;
    notifyListeners();
  }

  /// يتحقق من اكتمال الإعدادات قبل البدء. يرجع رسالة خطأ أو null.
  String? preflight({required bool needsLlm}) {
    final s = _settings.settings;
    if (!_target.isZipOnly) {
      final pcOk = s.pcReady && s.builderAllowed('pc');
      final cmOk = s.cmReady && s.gitlabReady && s.builderAllowed('codemagic');
      final ghOk = s.githubReady && s.builderAllowed('github');
      final glOk = s.gitlabReady && s.builderAllowed('gitlab');
      final ccOk = s.githubReady && s.circleReady && s.builderAllowed('circleci');
      if (!pcOk && !cmOk && !ghOk && !glOk && !ccOk) {
        return 'لا يوجد مزوّد بناء مسموح ومضبوط. المسموح الآن: ${s.allowedBuildersLabel}. اربط معمل الكمبيوتر أو Codemagic، أو غيّر «مزوّدو البناء المسموحون» من الإعدادات (أو اختر «مشروع ZIP فقط»).';
      }
    }
    if (needsLlm && !s.llmReady) {
      return 'أضف مفتاح الذكاء الاصطناعي في الإعدادات أولاً.';
    }
    return null;
  }

  /// يحوّل فكرة مختصرة إلى برومبت احترافي مفصّل (أو يعدّل مسودة سابقة).
  Future<String> enhancePrompt(
    String rough, {
    String? previous,
    String? instruction,
  }) async {
    final s = _settings.settings;
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: s, transport: transport, stats: _settings.stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات أولاً.');
      }
      final out = await router.forRole(AiRole.enhance, check: QualityChecks.prompt).complete(
            system: Prompts.enhanceSystem(target: _target),
            user: Prompts.enhance(rough, previous: previous, instruction: instruction),
          );
      return _cleanPrompt(out);
    } finally {
      transport.close();
    }
  }

  /// هل توجد أداة تقرأ الصور (Gemini أو Claude أو نموذج رؤية)؟
  bool get visionReady => VisionService(_settings.settings, HttpTransport()).available;

  /// يحوّل صوراً (لقطات شاشة/كاميرا) إلى وصف مكتوب يُضاف للفكرة أو للتعديل المطلوب.
  Future<String> describeImages(List<PickedImage> images, {String? hint}) async {
    final transport = HttpTransport();
    try {
      return await VisionService(_settings.settings, transport).describe(images, hint: hint);
    } finally {
      transport.close();
    }
  }

  static const String _reviewSystem = r'''
You are a strict build-readiness reviewer for an AI app factory that generates Flutter apps (Android APK / Web) and builds them on free CI minutes (GitHub Actions, GitLab, CircleCI). A failed build wastes limited free minutes, so find problems BEFORE building.
Review the request (an app idea and/or requested changes, optionally with automatic findings from static checks) and answer in ARABIC, plain text, no markdown headings, exactly in this format:
الحكم: <جاهز | جاهز بتحفظات | يحتاج تبسيط>
المخاطر:
- <خطر محدد> ← <الحل المقترح>
(at most 6 lines; only real risks such as: too many features for one pass, packages needing native setup/keys/paid services, platform-incompatible packages (dart:io on web), huge scope, contradictory requirements, missing data/permissions, features impossible offline)
نسخة مبسطة مقترحة: <one short paragraph rewriting the idea so it builds safely in one pass, keeping the user's core intent; omit this line if the verdict is جاهز>
Never write code. Be concise and honest; do not praise.
''';

  /// «العامل الشخصي»: يفحص الفكرة أو المشروع وقابليته للبناء قبل إصدار أمر التنفيذ.
  Future<String> reviewBeforeBuild({
    String idea = '',
    String changes = '',
    List<ProjectFile>? files,
  }) async {
    final b = StringBuffer();
    final local = <String>[];
    if (files != null && files.isNotEmpty) {
      final v = ProjectValidator.validate(files);
      for (final f in v.fatal) {
        local.add('خطأ مانع: $f');
      }
      for (final w in v.warnings.take(10)) {
        local.add('تنبيه: $w');
      }
      for (final f in CodeLint.deep(files).take(15)) {
        local.add('${f.kindLabel}: ${f.message}');
      }
    }
    if (idea.trim().isNotEmpty) b.writeln('APP IDEA:\n${idea.trim()}\n');
    if (changes.trim().isNotEmpty) b.writeln('REQUESTED CHANGES:\n${changes.trim()}\n');
    if (files != null) b.writeln('PROJECT: ${files.length} files. pubspec:\n${_pubspecOf(files)}\n');
    if (local.isNotEmpty) b.writeln('STATIC FINDINGS:\n${local.map((e) => '- $e').join('\n')}\n');
    b.writeln('TARGET: ${_target.name}');

    final transport = HttpTransport();
    var verdict = '';
    try {
      final router = AiRouter.create(settings: _settings.settings, transport: transport, stats: _settings.stats);
      if (router != null && b.length > 40) {
        verdict = await router.forRole(AiRole.enhance).complete(system: _reviewSystem, user: b.toString());
      }
    } catch (e) {
      verdict = 'تعذر تشغيل المراجعة الذكية (${friendlyError(e)}).';
    } finally {
      transport.close();
    }
    final out = StringBuffer();
    if (verdict.trim().isNotEmpty) out.writeln(verdict.trim());
    if (local.isNotEmpty) {
      out.writeln('\nنتائج الفحص الآلي للملفات (${local.length}):');
      for (final l in local) {
        out.writeln('• $l');
      }
      out.writeln('(العامل الذكي يعالج ما أمكن تلقائياً قبل البناء.)');
    } else if (files != null) {
      out.writeln('\nالفحص الآلي للملفات: لا مشاكل ظاهرة.');
    }
    if (out.isEmpty) out.write('أضف أداة ذكاء اصطناعي في الإعدادات لتفعيل المراجعة.');
    return out.toString().trim();
  }

  static String _pubspecOf(List<ProjectFile> files) {
    for (final f in files) {
      if (f.path == 'pubspec.yaml') {
        final t = f.text;
        return t.length > 3000 ? t.substring(0, 3000) : t;
      }
    }
    return '(no pubspec)';
  }

  static String _cleanPrompt(String raw) {
    var t = raw.trim();
    final fence = RegExp(r'^```[a-zA-Z]*\n([\s\S]*?)\n```$');
    final m = fence.firstMatch(t);
    if (m != null) t = m.group(1)!.trim();
    if (t.length > 1 && t.startsWith('"') && t.endsWith('"')) {
      t = t.substring(1, t.length - 1).trim();
    }
    return t;
  }

  /// ينفّذ المهمة فوراً، أو يضعها في الطابور إن كان هناك مشروع جارٍ.
  Future<void> _submit(String title, BuildTarget t, Future<void> Function() job) {
    if (working || _advancing) {
      queue.add(QueuedJob(title: title, target: t, start: job));
      notifyListeners();
      return Future<void>.value();
    }
    return job();
  }

  static String _short(String s) {
    final t = s.trim().replaceAll(RegExp(r'\s+'), ' ');
    return t.length > 40 ? '${t.substring(0, 40)}…' : t;
  }

  PipelineRequest? _lastReq;
  String _lastName = 'app';
  String _lastSource = 'idea';
  String? _lastIdea;
  String? _lastExistingId;

  /// هل يمكن إعادة محاولة آخر عملية فاشلة بنفس الطلب (دون إعادة كتابة الفكرة أو رفع الملفات)؟
  bool get canRetry => phase == FactoryPhase.failure && _lastReq != null && !working && !_advancing;

  /// يعيد المحاولة: إن كانت الملفات قد وُلّدت يكمل منها (دون إعادة التوليد)، وإلا يعيد الطلب الأصلي كما هو.
  Future<void> retry() {
    final r = _lastReq;
    if (r == null || !canRetry) return Future<void>.value();
    var next = r;
    if (files.isNotEmpty) {
      next = PipelineRequest(
        files: List<ProjectFile>.of(files),
        target: r.target,
        autoFix: r.autoFix,
        existingRepo: repo?.fullName ?? r.existingRepo,
      );
    }
    final id = projectId ?? _lastExistingId;
    return _submit(projectName, next.target, () => _run(next, _lastName, source: _lastSource, idea: _lastIdea, existingId: id));
  }

  /// يقترح هوية بصرية (ألوان ونمط وأقسام) لعرضها في شاشة المعاينة قبل البناء.
  Future<DesignBrief> proposeDesign(String idea) async {
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: _settings.settings, transport: transport, stats: _settings.stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات أولاً.');
      }
      return await DesignBrief.create(router, idea);
    } finally {
      transport.close();
    }
  }

  Future<void> startFromIdea(String idea, {List<ProjectFile>? extraFiles, DesignBrief? design}) {
    final t = _target;
    final auto = _settings.settings.autoFix;
    final text = idea.trim();
    return _submit(
      _short(text),
      t,
      () => _run(
        PipelineRequest(idea: text, target: t, autoFix: auto, extraFiles: extraFiles, designBrief: design),
        'app',
        source: 'idea',
        idea: text,
      ),
    );
  }

  Future<void> startFromProject(ImportedProject project, {String changes = ''}) {
    final t = _target;
    final auto = _settings.settings.autoFix && _settings.settings.llmReady;
    final ch = changes.trim();
    return _submit(
      project.name,
      t,
      () => _run(
        PipelineRequest(
          files: project.files,
          target: t,
          autoFix: auto,
          changes: ch.isEmpty ? null : ch,
        ),
        project.name,
        source: 'upload',
      ),
    );
  }

  /// بناء مشروع من المكتبة (على نفس المستودع إن وُجد).
  Future<void> startFromLibrary(
    ProjectMeta meta,
    List<ProjectFile> files,
    BuildTarget target,
  ) {
    final auto = _settings.settings.autoFix && _settings.settings.llmReady;
    return _submit(
      meta.name,
      target,
      () => _run(
        PipelineRequest(
          files: files,
          target: target,
          autoFix: auto,
          existingRepo: meta.repoFullName,
        ),
        meta.name,
        source: meta.source,
        idea: meta.idea,
        existingId: meta.id,
      ),
    );
  }

  void removeQueued(int index) {
    if (index < 0 || index >= queue.length) return;
    queue.removeAt(index);
    notifyListeners();
  }

  void clearQueue() {
    if (queue.isEmpty) return;
    queue.clear();
    notifyListeners();
  }

  /// يلغي الجاري ويمسح الطابور.
  void cancelAll() {
    queue.clear();
    _cancel?.cancel();
    notifyListeners();
  }

  void clearHistory() {
    history.clear();
    notifyListeners();
  }

  void _archiveCurrent() {
    final finished = phase == FactoryPhase.success || phase == FactoryPhase.failure;
    if (!finished || (files.isEmpty && repo == null && builds.isEmpty)) return;
    history.insert(
      0,
      JobResult(
        name: projectName,
        success: phase == FactoryPhase.success,
        error: error,
        repo: repo,
        builds: List<TargetBuild>.of(builds),
        files: List<ProjectFile>.of(files),
        fileBase: fileBase,
        token: _activeToken,
      ),
    );
    if (history.length > 15) history.removeRange(15, history.length);
  }

  /// يضع أولاً التوكن الذي يملك المستودع الموجود (owner/name) إن وُجد.
  Future<List<String>> _orderTokens(
    List<String> tokens,
    String? existingRepo,
    HttpTransport transport,
    CancelToken cancel,
  ) async {
    if (existingRepo == null || tokens.length < 2) return tokens;
    final owner = existingRepo.split('/').first.toLowerCase();
    for (final t in tokens) {
      try {
        final login = await GitHubBuilder(token: t, transport: transport, cancel: cancel).currentUser();
        if (login.toLowerCase() == owner) {
          return [t, ...tokens.where((x) => x != t)];
        }
      } catch (_) {}
    }
    return tokens;
  }

  void _startNext() {
    if (queue.isEmpty) return;
    final next = queue.removeAt(0);
    _advancing = true;
    notifyListeners();
    Future<void>(() => next.start());
  }

  /// تعديل مشروع بالذكاء الاصطناعي. يرجع الملفات المعدّلة/المضافة فقط.
  Future<List<ProjectFile>> aiEdit(List<ProjectFile> files, String instruction, BuildTarget target) async {
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: _settings.settings, transport: transport, stats: _settings.stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات أولاً.');
      }
      final raw = await router.forRole(AiRole.edit, check: QualityChecks.files).complete(
            system: Prompts.system(target: target, lessons: '${lessons?.promptBlock() ?? ''}\n${FeatureRecipes.forText(instruction)}'),
            user: Prompts.edit(files: files, instruction: instruction),
          );
      return ResponseParser.parse(raw).where((f) => !f.path.startsWith('.github/')).toList();
    } finally {
      transport.close();
    }
  }

  /// حفظ مسلسل (لا يتداخل) لنسخة المشروع الحالية في المكتبة.
  void _queuePersist() {
    _saveChain = _saveChain.then((_) => _persistNow()).catchError((Object _) {});
  }

  Future<void> _persistNow() async {
    if (files.isEmpty) return;
    final now = DateTime.now();
    final existing = projectId == null ? null : _projects.byId(projectId!);
    final base = existing ??
        ProjectMeta(
          id: const Uuid().v4(),
          name: projectName,
          createdAt: now,
          updatedAt: now,
          source: _source,
          idea: _idea,
        );
    String? pages;
    for (final b in builds) {
      if (b.pagesUrl != null) pages = b.pagesUrl;
    }
    final status = phase == FactoryPhase.success
        ? 'success'
        : (phase == FactoryPhase.failure ? 'failure' : 'building');
    final meta = base.copyWith(
      repoFullName: repo?.fullName,
      repoUrl: repo?.htmlUrl,
      pagesUrl: pages,
      lastTarget: _target.name,
      lastStatus: status,
    );
    projectId = meta.id;
    await _projects.save(meta, files);
  }

  Uint8List? _keystore;

  Future<Uint8List?> _loadKeystore() async {
    if (_keystore != null) return _keystore;
    try {
      final data = await rootBundle.load('tool/factory.keystore');
      _keystore = data.buffer.asUint8List();
    } catch (_) {
      _keystore = null; // بدون مفتاح ثابت يعمل التصنيع بتوقيع عشوائي.
    }
    return _keystore;
  }

  Future<void> _run(
    PipelineRequest req,
    String name, {
    String source = 'idea',
    String? idea,
    String? existingId,
  }) async {
    _archiveCurrent();
    _advancing = false;
    _lastReq = req;
    _lastName = name;
    _lastSource = source;
    _lastIdea = idea;
    _lastExistingId = existingId;
    _target = req.target;
    projectId = existingId;
    _source = source;
    _idea = idea;
    final s = _settings.settings;
    projectName = name;
    fileBase = AppIconDesigner.humanize(name).isEmpty ? 'app' : name;
    phase = FactoryPhase.working;
    error = null;
    repo = null;
    builds = const [];
    files = const [];
    lastZipPath = null;
    logs.clear();
    stage = PipelineStage.preparing;
    stageMessage = PipelineStage.preparing.label;
    notifyListeners();

    final background = s.backgroundMode && BackgroundService.supported;
    _background = background;
    _stopTimer?.cancel();
    if (background) {
      await BackgroundService.requestPermissions();
      await BackgroundService.start(PipelineStage.preparing.label);
    }

    final cancel = CancelToken();
    final transport = HttpTransport();
    _cancel = cancel;
    _transport = transport;

    final router = AiRouter.create(
      settings: s,
      transport: transport,
      stats: _settings.stats,
      onLog: _log,
    );
    final keystore = await _loadKeystore();
    final listener = PipelineListener(
      onStage: (st, msg) {
        stage = st;
        stageMessage = msg;
        _syncNotification();
        notifyListeners();
      },
      onLog: _log,
      onBuilds: (b) {
        builds = b;
        _syncNotification();
        notifyListeners();
      },
      onRepo: (r) {
        repo = r;
        notifyListeners();
      },
      onLocalArtifact: (jobId, bytes) {
        _glApks[jobId] = bytes;
      },
      onFiles: (f) {
        files = f;
        _queuePersist();
      },
      onName: (display, pkg) {
        if (pkg.trim().isNotEmpty) fileBase = pkg.trim();
        // اسم المشروع المحفوظ يبقى كما هو عند إعادة بناء مشروع موجود في المكتبة.
        if (existingId == null && display.trim().isNotEmpty) projectName = display.trim();
        notifyListeners();
      },
    );

    FactoryPipeline makePipeline(String token, bool more) {
      _activeToken = token;
      return FactoryPipeline(
        router: router,
        signingKeystore: keystore,
        lessons: lessons,
        settings: s,
        github: GitHubBuilder(token: token, transport: transport, cancel: cancel),
        gitlab: s.gitlabReady ? GitLabBuilder(token: s.gitlabToken, transport: transport, cancel: cancel) : null,
        circle: s.circleReady ? CircleBuilder(token: s.circleToken, transport: transport, cancel: cancel) : null,
        pc: s.pcReady ? PcBuilder(url: s.pcUrl, token: s.pcToken, transport: transport, cancel: cancel) : null,
        cm: s.cmReady ? CodemagicBuilder(token: s.cmToken, appId: s.cmAppId, transport: transport, cancel: cancel) : null,
        transport: transport,
        cancel: cancel,
        listener: listener,
        githubKey: QuotaLedger.githubKey(token),
        moreGithubAccounts: more,
      );
    }

    try {
      var tokens = s.githubTokens;
      if (tokens.isEmpty) tokens = const [''];
      tokens = await _orderTokens(tokens, req.existingRepo, transport, cancel);
      // الحسابات الموقوفة (حصة منتهية...) تُؤجَّل لآخر القائمة بدل أن نبدأ بها.
      if (tokens.length > 1) {
        final ok = [for (final t in tokens) if (QuotaLedger.instance.blockedReason(QuotaLedger.githubKey(t)) == null) t];
        final bad = [for (final t in tokens) if (QuotaLedger.instance.blockedReason(QuotaLedger.githubKey(t)) != null) t];
        if (ok.isNotEmpty && bad.isNotEmpty) {
          _log('🛡 المراقب: أُجّل ${bad.length} حساب GitHub موقوف إلى آخر الترتيب.');
          tokens = [...ok, ...bad];
        }
      }

      if (!s.builderAllowed('github') && tokens.length > 1) tokens = [tokens.first];
      var idx = 0;
      var current = req;
      PipelineResult result;
      while (true) {
        final pipeline = makePipeline(tokens[idx], idx + 1 < tokens.length);
        PipelineResult? r;
        GitHubApiException? caught;
        String? reason;
        try {
          r = await pipeline.run(current);
          if (!r.success && r.infra) reason = r.error ?? 'خطأ في حساب GitHub';
        } on GitHubApiException catch (e) {
          caught = e;
          final code = e.statusCode;
          if (code == 401 || code == 403 || code == 429) reason = e.message;
        }
        if (r != null && r.files.isNotEmpty) files = r.files;

        // تبديل الحساب: نكمل بنفس الملفات (دون إعادة التوليد) على الحساب التالي.
        if (reason != null && idx + 1 < tokens.length && files.isNotEmpty) {
          idx++;
          final first = reason.split('\n').first;
          _log('🔁 تبديل إلى حساب GitHub التالي (${idx + 1}/${tokens.length}) بسبب: $first');
          repo = null;
          builds = const [];
          current = PipelineRequest(
            files: List<ProjectFile>.of(files),
            target: current.target,
            autoFix: current.autoFix,
          );
          notifyListeners();
          continue;
        }
        if (caught != null) throw caught;
        result = r!;
        break;
      }

      files = result.files;
      repo = result.repo ?? repo;
      builds = result.builds;
      error = result.error;
      phase = result.success ? FactoryPhase.success : FactoryPhase.failure;
      stage = result.success ? PipelineStage.done : PipelineStage.failed;
      if (result.success) await _saveToVault(transport);
      // نسخة ZIP من المصدر تُحفظ فقط بعد بناء ناجح (توفيراً للمساحة).
      if (result.success && s.autoSaveZip && files.isNotEmpty) await _autoSaveZip(files);
    } on CancelledException {
      phase = FactoryPhase.failure;
      stage = PipelineStage.failed;
      error = 'تم إلغاء العملية.';
      logs.add('■ تم الإلغاء');
    } catch (e) {
      phase = FactoryPhase.failure;
      stage = PipelineStage.failed;
      error = friendlyError(e);
      logs.add('✖ ${friendlyError(e)}');
    } finally {
      // نغلق اتصال هذه العملية بالذات (وليس اتصال عملية أحدث بدأت أثناء الانتهاء) — وإلا فشلت الأدوات كلها بـ «Client is already closed».
      transport.close();
      if (identical(_transport, transport)) _transport = null;
      if (identical(_cancel, cancel)) _cancel = null;
      _queuePersist();
      await _saveChain;
      await _finishBackground();
      notifyListeners();
      _startNext();
    }
  }

  /// يحفظ كل ناتج ناجح في خزنة التطبيقات (نسخة على الجهاز + بيانات إعادة التنزيل من GitHub).
  Future<void> _saveToVault(HttpTransport transport) async {
    final v = vault;
    final r = repo;
    if (v == null) return;
    for (final b in builds) {
      if (b.status != BuildStatus.success || b.artifactId == null) continue;
      if (!b.isGitlab && r == null) continue;
      final id = '${DateTime.now().microsecondsSinceEpoch}_${b.target.name}';
      await v.add(VaultEntry(
        id: id,
        name: projectName,
        fileBase: fileBase,
        target: b.target.name,
        createdAt: DateTime.now(),
        repoFullName: b.isGitlab ? null : r?.fullName,
        runId: b.runId,
        artifactId: b.artifactId,
        sizeBytes: b.artifactSize ?? 0,
        webUrl: b.pagesUrl,
      ));
      try {
        if (b.isGitlab) {
          final apk = _glApks[b.artifactId!];
          if (apk == null) throw const FactoryException('ملف GitLab غير متاح محلياً.');
          await v.attachFile(id, apk);
          _log('💾 حُفظ ${b.target.label} في «خزنة التطبيقات» على جهازك.');
          continue;
        }
        final github = GitHubBuilder(token: _activeToken ?? _settings.settings.githubToken, transport: transport);
        final zip = await github.downloadArtifact(r!, b.artifactId!);
        await v.attachFile(id, b.target.isAndroid ? FileExporter.extractFile(zip, b.target.fileExt) : zip);
        _log('💾 حُفظ ${b.target.label} في «خزنة التطبيقات» على جهازك.');
      } catch (e) {
        _log('تعذر حفظ نسخة محلية الآن (${friendlyError(e)}). الملف مسجّل في «خزنة التطبيقات» وتقدر تنزّله لاحقاً.');
      }
    }
  }

  bool _background = false;
  Timer? _stopTimer;

  /// نص الإشعار الدائم: المرحلة + حالة كل منصة.
  void _syncNotification() {
    if (!_background) return;
    final parts = <String>[stageMessage];
    for (final b in builds) {
      parts.add('${b.target.label}: ${b.status.label}');
    }
    BackgroundService.update(parts.join(' • '));
  }

  /// يعرض النتيجة في الإشعار ثم يوقف الخدمة بعد دقيقتين.
  Future<void> _finishBackground() async {
    if (!_background) return;
    final text = phase == FactoryPhase.success
        ? (_target.isZipOnly ? 'المشروع جاهز ✔ افتح التطبيق لتصدير ZIP' : 'اكتمل البناء بنجاح ✔ افتح التطبيق للتنزيل')
        : 'انتهت العملية: ${error ?? 'فشل'}';
    final failed = phase != FactoryPhase.success;
    final cancelledByUser = failed && error == 'تم إلغاء العملية.';
    if (failed && !cancelledByUser) {
      // خطأ لم يُصلَح ذاتياً: تنبيه فوري بصوت واهتزاز، ويبقى الإشعار ظاهراً 15 دقيقة.
      await BackgroundService.alert('⛔ المصنع توقّف ويحتاج تدخّلك', '$projectName: ${error ?? 'فشل'}'.replaceAll('\n', ' '));
    } else if (phase == FactoryPhase.success) {
      await BackgroundService.alert('✅ اكتمل البناء', '$projectName: $text'.replaceAll('\n', ' '));
    } else {
      await BackgroundService.update(text);
    }
    _stopTimer?.cancel();
    _stopTimer = Timer(Duration(minutes: failed && !cancelledByUser ? 15 : 2), () {
      BackgroundService.stop();
    });
  }

  void _log(String line) {
    logs.add(line);
    if (logs.length > 400) logs.removeRange(0, logs.length - 400);
    notifyListeners();
  }

  void cancel() {
    _cancel?.cancel();
  }

  void reset() {
    if (working) return;
    _stopTimer?.cancel();
    BackgroundService.stop();
    phase = FactoryPhase.idle;
    error = null;
    repo = null;
    builds = const [];
    files = const [];
    logs.clear();
    notifyListeners();
  }

  // ------------------------------------------------------------ مخرجات

  /// يحمّل الـ Artifact ويشاركه (APK مستخرج، أو ZIP للويب). يرجع خطأ أو null.
  Future<String?> shareBuild(TargetBuild b, {JobResult? from}) async {
    final r = from?.repo ?? repo;
    final base = from?.fileBase ?? fileBase;
    final id = b.artifactId;
    if (b.isGitlab) {
      final apk = id == null ? null : _glApks[id];
      if (apk == null) return 'ملف GitLab لم يعد في الذاكرة. افتحه من «خزنة التطبيقات».';
      try {
        await FileExporter.shareFile('$base.${b.target.fileExt}', apk);
        return null;
      } catch (e) {
        return friendlyError(e);
      }
    }
    if (r == null || id == null) return 'لا يوجد ملف ناتج لهذه المنصة.';
    if (busy) return null;
    busy = true;
    notifyListeners();
    final transport = HttpTransport();
    try {
      final github = GitHubBuilder(
        token: from?.token ?? _activeToken ?? _settings.settings.githubToken,
        transport: transport,
      );
      final zip = await github.downloadArtifact(r, id);
      if (b.target.isAndroid) {
        final apk = FileExporter.extractFile(zip, b.target.fileExt);
        await FileExporter.shareFile('$base.${b.target.fileExt}', apk);
      } else {
        await FileExporter.shareFile('$base-${b.target == SingleTarget.windows ? 'windows' : 'web'}.zip', zip);
      }
      return null;
    } catch (e) {
      return friendlyError(e);
    } finally {
      transport.close();
      busy = false;
      notifyListeners();
    }
  }

  /// حفظ نسخة ZIP من المصدر في التنزيلات قبل البناء (لا يوقف العمل إن فشل).
  Future<void> _autoSaveZip(List<ProjectFile> f) async {
    try {
      final stamp = DateTime.now().toString().substring(0, 16).replaceAll(RegExp(r'[: ]'), '-');
      final base = fileBase.replaceAll(RegExp(r'[\\/:*?"<>| ]'), '_');
      final path = await FileExporter.saveToDownloads('${base}_$stamp.zip', ProjectPackager.zip(f));
      if (path == null) {
        _log('⚠ تعذر حفظ نسخة ZIP تلقائياً. استخدم زر «احفظ نسخة ZIP» أثناء البناء.');
      } else {
        lastZipPath = path;
        _log('💾 حُفظت نسخة ZIP من المصدر: $path');
        notifyListeners();
      }
    } catch (e) {
      _log('⚠ تعذر حفظ نسخة ZIP تلقائياً: ${friendlyError(e)}');
    }
  }

  Future<String?> exportProject({JobResult? from}) async {
    final fs = from?.files ?? files;
    if (fs.isEmpty) return 'لا توجد ملفات لتصديرها.';
    try {
      await FileExporter.shareProjectZip(fs, from?.fileBase ?? fileBase);
      return null;
    } catch (e) {
      return friendlyError(e);
    }
  }

  Future<String?> openUrl(String url) async {
    try {
      await FileExporter.openUrl(url);
      return null;
    } catch (e) {
      return friendlyError(e);
    }
  }

  Future<String?> shareLink(String url, String title) async {
    try {
      await FileExporter.shareText(url, subject: title);
      return null;
    } catch (e) {
      return friendlyError(e);
    }
  }

  @override
  void dispose() {
    _stopTimer?.cancel();
    _cancel?.cancel();
    _transport?.close();
    super.dispose();
  }
}
