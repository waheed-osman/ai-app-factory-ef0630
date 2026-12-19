import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../core/errors.dart';
import '../models/app_settings.dart';
import '../models/build_models.dart';
import '../models/project_file.dart';
import '../models/ai_profile.dart';
import 'ai_router.dart';
import 'app_icon_designer.dart';
import 'failure_analyzer.dart';
import 'file_exporter.dart';
import 'fix_book.dart';
import 'feature_recipes.dart';
import 'lesson_store.dart';
import 'github_builder.dart';
import 'http_transport.dart';
import 'netlify_publisher.dart';
import 'project_inspector.dart';
import 'code_lint.dart';
import 'quota_ledger.dart';
import 'circle_builder.dart';
import 'codemagic_builder.dart';
import 'pc_builder.dart';
import 'gitlab_builder.dart';
import 'safe_skeleton.dart';
import 'project_packager.dart';
import 'project_validator.dart';
import 'workflow_templates.dart';
import 'design_brief.dart';
import 'prompts.dart';
import 'response_parser.dart';
import 'worker_service.dart';
import 'compat_gate.dart';

class PipelineRequest {
  PipelineRequest({
    this.idea,
    this.files,
    required this.target,
    required this.autoFix,
    this.existingRepo,
    this.changes,
    this.extraFiles,
    this.designBrief,
  });

  /// هوية بصرية مُعتمدة مسبقاً (من شاشة المعاينة). إن كانت null يقرّر المصنع هوية تلقائياً.
  final DesignBrief? designBrief;

  /// ملفات جاهزة (صور/بيانات) تُضاف للمشروع المولَّد وتُعلَن في pubspec.
  final List<ProjectFile>? extraFiles;

  /// تعديلات/إضافات يطلبها المستخدم على المشروع المرفوع (تُنفَّذ بالذكاء الاصطناعي قبل البناء).
  final String? changes;

  bool get hasChanges => (changes ?? '').trim().isNotEmpty;

  /// مستودع سبق إنشاؤه لهذا المشروع (owner/name) لإعادة استخدامه.
  final String? existingRepo;

  /// وصف التطبيق (يُولَّد بالذكاء الاصطناعي).
  final String? idea;

  /// مشروع جاهز مرفوع (بدلاً من التوليد).
  final List<ProjectFile>? files;

  final BuildTarget target;
  final bool autoFix;

  bool get isUpload => files != null;
}

const String _infraMark = '⛔';

class PipelineListener {
  PipelineListener({
    required this.onStage,
    required this.onLog,
    required this.onBuilds,
    required this.onRepo,
    this.onFiles,
    this.onName,
    this.onLocalArtifact,
  });

  /// ملف ناتج جاهز محلياً (يُنزَّل فوراً عند البناء على GitLab).
  final void Function(int jobId, Uint8List bytes)? onLocalArtifact;

  /// الاسم المعروض للتطبيق واسم الحزمة (لتسمية الملفات)، بعد تصميم الاسم والأيقونة.
  final void Function(String displayName, String packageName)? onName;

  /// يُستدعى كلما توفرت نسخة جديدة من ملفات المشروع (للحفظ المبكر).
  final void Function(List<ProjectFile> files)? onFiles;

  final void Function(PipelineStage stage, String message) onStage;
  final void Function(String line) onLog;
  final void Function(List<TargetBuild> builds) onBuilds;
  final void Function(RepoRef repo) onRepo;
}

class PipelineResult {
  const PipelineResult({
    required this.success,
    required this.files,
    this.repo,
    this.builds = const [],
    this.error,
    this.infra = false,
  });

  /// فشل بسبب الحساب/الصلاحيات/الحدود وليس كود المشروع (يصلح معه تبديل حساب GitHub).
  final bool infra;

  final bool success;
  final List<ProjectFile> files;
  final RepoRef? repo;
  final List<TargetBuild> builds;
  final String? error;
}

/// خط الإنتاج: (توليد | رفع مشروع) → فحص → مستودع → رفع → بناء → إصلاح ذاتي.
class FactoryPipeline {
  FactoryPipeline({
    required this.settings,
    required this.github,
    required this.transport,
    required this.listener,
    required this.cancel,
    this.router,
    this.signingKeystore,
    this.lessons,
    this.gitlab,
    this.circle,
    this.pc,
    this.cm,
    this.githubKey = 'github',
    this.moreGithubAccounts = false,
  });

  /// بنّاء GitLab الاحتياطي (null إن لم يُضبط توكن GitLab).
  final GitLabBuilder? gitlab;
  final CircleBuilder? circle;

  /// معمل الكمبيوتر (خادم BuildFarm على جهاز المستخدم). null إن لم يُضبط.
  final PcBuilder? pc;

  /// بنّاء Codemagic (null إن لم يُضبط). يرفع الكود لمستودع GitLab ثابت ثم يشغّل البناء.
  final CodemagicBuilder? cm;

  /// مفتاح هذا الحساب في سجل المراقب، وهل توجد حسابات GitHub أخرى لتجربتها قبل التحويل لمزوّد آخر.
  final String githubKey;
  final bool moreGithubAccounts;
  bool _ccMode = false;
  bool _pcMode = false;
  bool _pcFailed = false;
  bool _cmMode = false;
  bool _cmFailed = false;
  GitLabProject? _cmProject;
  bool _ccFailed = false;
  GitLabProject? _glProject;
  bool _gitlabMode = false;
  bool _githubFailed = false;
  bool _glFailed = false;

  bool _circleEligible(PipelineRequest req) =>
      circle != null && settings.builderAllowed('circleci') && req.target.singles.length == 1 && req.target.singles.first == SingleTarget.apk;

  bool _pcEligible(PipelineRequest req) =>
      pc != null && settings.builderAllowed('pc') && !_pcFailed && req.target.singles.length == 1 &&
      (req.target.singles.first == SingleTarget.apk || req.target.singles.first == SingleTarget.windows);

  bool _cmEligible(PipelineRequest req) =>
      cm != null && gitlab != null && settings.builderAllowed('codemagic') && !_cmFailed && req.target.singles.length == 1 && req.target.singles.first.isAndroid;

  bool _gitlabEligible(PipelineRequest req) =>
      gitlab != null && settings.builderAllowed('gitlab') && req.target.singles.length == 1 && req.target.singles.first == SingleTarget.apk;

  /// سجل الدروس: يُسجَّل فيه الفشل وما أصلحه ويُحقن في البرومبتات.
  final LessonStore? lessons;

  String get _pitfalls => lessons?.promptBlock() ?? '';

  /// وصف آخر إصلاح طُبّق (ملفات/إصدارات) ليُحفظ كدرس عند نجاح البناء التالي.
  String _lastFixDesc = '';

  /// مفتاح التوقيع الثابت (من أصول التطبيق) ليُضاف إلى كل مشروع يُبنى كـ APK.
  final Uint8List? signingKeystore;

  /// موجّه الذكاء الاصطناعي (تنقل تلقائي بين الأدوات). null إن لم تُضبط أي أداة.
  final AiRouter? router;

  final AppSettings settings;
  final GitHubBuilder github;
  final HttpTransport transport;
  final PipelineListener listener;
  final CancelToken cancel;

  final Map<SingleTarget, TargetBuild> _builds = {};
  BuildTarget _target = BuildTarget.apk;

  void _stage(PipelineStage s, [String? msg]) {
    listener.onStage(s, msg ?? s.label);
    listener.onLog('▶ ${msg ?? s.label}');
  }

  void _emit() => listener.onBuilds(_builds.values.toList());

  void _setBuild(SingleTarget t, TargetBuild Function(TargetBuild b) f) {
    _builds[t] = f(_builds[t] ?? TargetBuild(target: t));
    _emit();
  }

  Future<PipelineResult> run(PipelineRequest req) async {
    var files = <ProjectFile>[];
    RepoRef? repo;
    _target = req.target;
    {
      final llm = router;

      // 1) المصدر: توليد أو مشروع مرفوع.
      _stage(PipelineStage.preparing);
      if (req.isUpload) {
        files = List<ProjectFile>.of(req.files!);
        listener.onLog('تم تجهيز ${files.length} ملفاً من المشروع المرفوع.');
        if (req.hasChanges) {
          if (llm == null) {
            throw const FactoryException('لتنفيذ التعديلات المطلوبة أضف أداة ذكاء اصطناعي في الإعدادات، أو امسح خانة التعديلات.');
          }
          _stage(PipelineStage.generating, 'تنفيذ التعديلات المطلوبة بالذكاء الاصطناعي...');
          listener.onLog('التعديلات المطلوبة: ${req.changes!.trim()}');
          files = await _applyEdit(llm, files, req.changes!);
        }
      } else {
        final AiRouter gen = llm ?? (throw const FactoryException('أضف مفتاح الذكاء الاصطناعي في الإعدادات أولاً.'));
        // الهوية البصرية أولاً (ألوان ونمط الزوايا)، ثم الكود يُبنى عليها.
        _stage(PipelineStage.generating, 'تصميم الهوية البصرية...');
        final brief = req.designBrief ?? await DesignBrief.create(gen, req.idea ?? '');
        cancel.check();
        listener.onLog('الهوية البصرية: ${brief.mood} | ${brief.seed} / ${brief.secondary} / ${brief.tertiary} | زوايا ${brief.style}');
        _stage(PipelineStage.generating, 'توليد الكود بالذكاء الاصطناعي...');
        final raw = await gen.forRole(AiRole.generate, check: QualityChecks.project).complete(
          system: Prompts.system(
            target: req.target,
            design: true,
            designBrief: brief.promptBlock(),
            lessons: '$_pitfalls\n${FeatureRecipes.forText(req.idea ?? '')}',
          ),
          user: Prompts.generate(req.idea ?? ''),
        );
        cancel.check();
        files = DesignBrief.applyTo(ResponseParser.parse(raw), brief);
        listener.onLog('تم توليد ${files.length} ملفاً.');
        final extra = req.extraFiles;
        if (extra != null && extra.isNotEmpty) {
          files = _withExtraAssets(files, extra);
          listener.onLog('أُضيف ${extra.length} ملف أصول حقيقي من التطبيق الأصلي إلى المشروع.');
        }
      }

      // 1.5) أيقونة تعبّر عن مضمون التطبيق (للمولَّد، وللمرفوع إن لم تكن له أيقونة).
      files = await _withIcon(llm, files, req);

      // 2) الفحص (والإصلاح المحلي قبل الرفع للمشاريع المولَّدة).
      _stage(PipelineStage.validating);
      var validation = ProjectValidator.validate(files);
      var localFix = 0;
      FailureInfo? pendingLocal;
      while ((!req.isUpload || req.hasChanges) &&
          !validation.ok &&
          llm != null &&
          localFix < 2) {
        localFix++;
        pendingLocal = FailureAnalyzer.analyzeValidation(validation.allErrors);
        lessons?.recordFailure(pendingLocal);
        _stage(PipelineStage.fixing, 'إصلاح أخطاء الفحص (محاولة $localFix)...');
        files = await _applyFix(llm, files, '', validation.allErrors);
        validation = ProjectValidator.validate(files);
      }
      if (pendingLocal != null && validation.ok) lessons?.recordFix(pendingLocal, _lastFixDesc);
      if (validation.hasFatal) {
        throw FactoryException('المشروع غير صالح: ${validation.fatal.join(' | ')}');
      }
      for (final w in validation.issues) {
        listener.onLog('⚠ $w');
      }
      files = await _compatGate(files);
      if (llm != null && req.autoFix) {
        files = await _preflightWorker(llm, files);
        files = await _compatGate(files);
      }
      final projectName = validation.packageName ?? 'app';
      listener.onFiles?.call(List<ProjectFile>.of(files));

      // وضع «ZIP فقط»: بدون GitHub وبدون بناء. نضيف مفتاح التوقيع الثابت وتعليمات البناء على الكمبيوتر.
      if (req.target.isZipOnly) {
        final out = _withSigning(files, BuildTarget.apk).where((f) => f.path != 'BUILD_ON_PC.txt').toList()
          ..add(ProjectFile.text('BUILD_ON_PC.txt', _pcInstructions));
        _stage(PipelineStage.done, 'اكتمل تجهيز المشروع (بدون بناء)');
        listener.onLog('جاهز للتصدير كـ ZIP. لم يُستخدم GitHub في هذا الوضع.');
        return PipelineResult(success: true, files: out);
      }

      // 3) المستودع (GitHub)، وإن تعذّر يُحوَّل البناء تلقائياً إلى GitLab الاحتياطي.
      _stage(PipelineStage.creatingRepo);
      final repoName = _repoName(projectName);
      Future<void> ensureGithub() async {
        if (repo != null) return;
        final owner = await github.currentUser();
        listener.onLog('الحساب: $owner');
        RepoRef? reused;
        if (req.existingRepo != null) {
          reused = await github.getRepo(req.existingRepo!);
          if (reused != null) listener.onLog('إعادة استخدام المستودع ${reused.fullName}');
        }
        final created = reused ??
            await github.createRepo(
              repoName,
              private: settings.privateRepos,
              description: req.isUpload
                  ? 'Uploaded Flutter project built by AI App Factory'
                  : 'Flutter app generated by AI App Factory',
            );
        repo = created;
        listener.onRepo(created);
        listener.onLog('تم إنشاء المستودع ${created.fullName}');
      }

      // المراقب: يختار المزوّد المتاح ويتجنب ما عُرف أنه موقوف (حصة منتهية/توكن/عطل) مع ذكر السبب.
      final led = QuotaLedger.instance;
      final ghBlock = led.blockedReason(githubKey);
      final glBlock = _gitlabEligible(req) ? led.blockedReason('gitlab') : 'غير متاح';
      if (_gitlabEligible(req)) {
        if (ghBlock != null && glBlock == null) {
          _gitlabMode = true;
          final until = led.blockedUntil(githubKey);
          listener.onLog('🛡 المراقب: GitHub موقوف ($ghBlock)${until == null ? '' : ' حتى ${until.toLocal().toString().substring(0, 10)}'}. نبني على GitLab مباشرة.');
        } else if (glBlock != null && glBlock != 'غير متاح' && ghBlock == null) {
          _gitlabMode = false;
          listener.onLog('🛡 المراقب: GitLab موقوف ($glBlock). نبني على GitHub.');
        } else {
          _gitlabMode = settings.preferGitLab && glBlock == null;
          if (_gitlabMode) listener.onLog('الإعداد: البناء على GitLab أولاً.');
        }
        final used = led.minutesThisMonth('gitlab');
        if (used >= 320) {
          listener.onLog('⚠ المراقب: استهلك المصنع ${used.toStringAsFixed(0)} من 400 دقيقة GitLab المجانية هذا الشهر.');
        }
      }
      if (_circleEligible(req) && settings.circleOnly) {
        _ccMode = true;
        _gitlabMode = false;
        listener.onLog('الإعداد: البناء على CircleCI فقط (GitHub لاستضافة الكود فقط، وGitLab متوقف).');
      } else if (_circleEligible(req) && ghBlock != null && glBlock != null && led.blockedReason('circleci') == null) {
        _ccMode = true;
        _gitlabMode = false;
        listener.onLog('🛡 المراقب: GitHub وGitLab غير متاحين ($ghBlock). نبني على CircleCI (المستودع على GitHub).');
      }
      if (_pcEligible(req)) {
        _pcMode = true;
        _ccMode = false;
        _gitlabMode = false;
        listener.onLog('البناء على معمل الكمبيوتر (بدون GitHub). عند تعذّره تتوقف العملية ويظهر السبب.');
      }
      if (!_pcMode && _cmEligible(req)) {
        _cmMode = true;
        _ccMode = false;
        _gitlabMode = false;
        listener.onLog('البناء على Codemagic (بدون GitHub). عند تعذّره تتوقف العملية ويظهر السبب.');
      }
      if (!_gitlabMode && !_pcMode && !_cmMode && !_ccMode && !settings.builderAllowed('github')) {
        final why = <String>[];
        if (!settings.builderAllowed('pc')) {
          why.add('• معمل الكمبيوتر غير مسموح في الإعدادات.');
        } else if (pc == null) {
          why.add('• معمل الكمبيوتر غير مضبوط (العنوان/التوكن).');
        } else if (_pcFailed) {
          why.add('• معمل الكمبيوتر فشل.');
        }
        if (!settings.builderAllowed('codemagic')) {
          why.add('• Codemagic غير مسموح في الإعدادات.');
        } else if (cm == null || gitlab == null) {
          why.add('• Codemagic غير مضبوط (التوكن/App ID/GitLab للمستودع).');
        }
        if (!(req.target.singles.length == 1 && req.target.singles.first.isAndroid)) {
          why.add('• هذا الهدف (ويب أو أكثر من هدف) لا يبنيه إلا GitHub وهو غير مسموح. اختر APK أو AAB، أو اسمح بـ GitHub من الإعدادات.');
        }
        if (req.target.hasAab) why.add('• ملف AAB يبنيه Codemagic أو GitHub فقط (معمل الكمبيوتر يبني APK حالياً).');
        throw FactoryException('لا يوجد مزوّد بناء مسموح ومتاح. المزوّدون المسموحون: ${settings.allowedBuildersLabel}.\n${why.join('\n')}');
      }
      if (!_gitlabMode && !_pcMode && !_cmMode) {
        try {
          await ensureGithub();
        } on CancelledException {
          rethrow;
        } on FactoryException catch (e) {
          led.record(githubKey, QuotaLedger.classify(e.message), e.message);
          final rotate = moreGithubAccounts && e is GitHubApiException && const [401, 403, 429].contains(e.statusCode);
          if (!_gitlabEligible(req) || rotate) rethrow;
          _githubFailed = true;
          _gitlabMode = true;
          _ccMode = false;
          listener.onLog('⚠ GitHub غير متاح الآن (${e.message}). تحويل تلقائي إلى GitLab الاحتياطي...');
        }
      }

      for (final t in req.target.singles) {
        _builds[t] = TargetBuild(target: t);
      }
      _emit();

      // 4) رفع + بناء + إصلاح ذاتي.
      final canFix = req.autoFix && llm != null;
      final maxAttempts = canFix ? (settings.maxFixAttempts < 6 ? 6 : settings.maxFixAttempts) : 0;
      String? lastError;
      String? infraError;
      FailureInfo? pendingBuild;
      for (var attempt = 0; attempt <= maxAttempts; attempt++) {
        cancel.check();
        // بعد أي إصلاح (من العامل أو الذكاء الاصطناعي) نعيد فحص الحزم قبل الرفع حتى لا يدخل تعارض جديد.
        if (attempt > 0) files = await _compatGate(files);
        final bundle = ProjectPackager.withWorkflows(
          _withSigning(_withEmbeddedSource(files, req.target), req.target),
          target: req.target,
          projectName: projectName,
          repoName: repo?.name ?? repoName,
          strictTests: !req.isUpload,
          publishPages: settings.publishWebToPages,
        );
        final usedProvider = _pcMode ? 'pc' : (_cmMode ? 'codemagic' : (_ccMode ? 'circleci' : (_gitlabMode ? 'gitlab' : githubKey)));
        final buildWatch = Stopwatch()..start();
        final List<String?> outcomes;
        if (_pcMode) {
          outcomes = [await _pcAttempt(bundle, projectName, attempt + 1)];
        } else if (_cmMode) {
          outcomes = [
            await _cmAttempt(
              [
                ...bundle,
                ProjectFile.text(
                  WorkflowTemplates.codemagicPath,
                  WorkflowTemplates.codemagicApk(projectName: projectName, strictTests: !req.isUpload, aab: req.target.hasAab),
                ),
              ],
              attempt == 0 ? 'Initial commit by AI App Factory' : 'Auto-fix attempt $attempt',
              attempt + 1,
            ),
          ];
        } else if (_ccMode) {
          outcomes = [
            await _circleAttempt(
              repo!,
              [
                ...bundle,
                ProjectFile.text(
                  WorkflowTemplates.circleCiPath,
                  WorkflowTemplates.circleApk(projectName: projectName, strictTests: !req.isUpload),
                ),
              ],
              attempt == 0 ? 'Initial commit by AI App Factory' : 'Auto-fix attempt $attempt',
              attempt + 1,
            ),
          ];
        } else if (_gitlabMode) {
          outcomes = [
            await _gitlabAttempt(
              [
                ...bundle,
                ProjectFile.text(
                  WorkflowTemplates.gitlabCiPath,
                  WorkflowTemplates.gitlabApk(projectName: projectName, strictTests: !req.isUpload),
                ),
              ],
              attempt == 0 ? 'Initial commit by AI App Factory' : 'Auto-fix attempt $attempt',
              attempt + 1,
              repoName,
            ),
          ];
        } else {
          _stage(
            PipelineStage.uploading,
            'رفع ${bundle.length} ملفاً (المحاولة ${attempt + 1})...',
          );
          final sha = await github.pushFiles(
            repo!,
            bundle,
            attempt == 0 ? 'Initial commit by AI App Factory' : 'Auto-fix attempt $attempt',
          );
          listener.onLog('Commit: ${sha.substring(0, 7)}');

          _stage(PipelineStage.building, 'البناء على GitHub Actions...');
          for (final t in req.target.singles) {
            _setBuild(
              t,
              (b) => TargetBuild(target: t, attempt: attempt + 1, status: BuildStatus.queued),
            );
          }
          outcomes = await Future.wait(
            req.target.singles.map((t) => _buildOne(repo!, t, attempt + 1)),
          );
        }

        // المراقب: نسجّل الدقائق المستهلكة (الفشل بسبب الحساب لا يستهلك شيئاً).
        if (outcomes.every((o) => o == null)) {
          led.record(usedProvider, 'ok', 'بناء ناجح', minutes: buildWatch.elapsed.inSeconds / 60);
        } else if (!outcomes.whereType<String>().any((f) => f.startsWith(_infraMark))) {
          led.record(usedProvider, 'build', 'فشل بناء بسبب الكود', minutes: buildWatch.elapsed.inSeconds / 60);
        }

        if (outcomes.every((o) => o == null)) {
          final ps = files.where((f) => f.path == 'pubspec.yaml');
          if (!_degraded && ps.isNotEmpty) lessons?.recordSuccess(ps.first.text);
          if (!_degraded && pendingBuild != null) {
            lessons?.recordFix(pendingBuild, _lastFixDesc);
            listener.onLog('🧠 تم حفظ الدرس: ${pendingBuild.title}');
          }
          if (repo != null && !_gitlabMode && !_ccMode) await _afterSuccess(repo!, req.target);
          _stage(
            PipelineStage.done,
            _degraded ? 'اكتمل بناء النسخة المبسّطة الآمنة (الميزات الكاملة لم تُبنَ، كودها محفوظ بالمشروع)' : 'اكتمل البناء بنجاح',
          );
          if (_degraded) listener.onLog('⚠ هذا تطبيق مبسّط. ابعث سجل الفشل الأخير لإصلاح النسخة الكاملة.');
          return PipelineResult(
            success: true,
            files: files,
            repo: repo,
            builds: _builds.values.toList(),
          );
        }

        final failures = outcomes.whereType<String>().toList();
        final failLog = failures.join('\n\n');
        final info = FailureAnalyzer.analyze(failLog);
        lessons?.recordFailure(info);
        pendingBuild = info.infra ? null : info;
        listener.onLog(
          '⚠ سبب الفشل: ${info.title}${info.line.isEmpty ? '' : ' — ${info.line}'} ⟵ ${info.advice}',
        );
        lastError = 'فشل البناء';
        final infra = failures.where((f) => f.startsWith(_infraMark)).toList();
        if (infra.isNotEmpty) {
          final why = infra.first.substring(_infraMark.length);
          led.record(usedProvider, QuotaLedger.classify(why), why.split('\n').first);
          if (usedProvider == 'pc' || usedProvider == 'codemagic') {
            final nm = usedProvider == 'pc' ? 'معمل الكمبيوتر' : 'Codemagic';
            infraError = '⛔ توقف البناء على $nm (لم يُحوَّل لأي مزوّد آخر).\nالسبب الحقيقي: $why';
            lastError = infraError;
            listener.onLog('⛔ $nm فشل: ${why.split('\n').first}. أُوقفت العملية دون تحويل.');
            break;
          }
          if (usedProvider == githubKey && moreGithubAccounts) {
            // حساب GitHub آخر متاح: نرجع الفشل للمصنع ليبدّل الحساب قبل اللجوء لمزوّد آخر.
            infraError = why;
            lastError = why;
            break;
          }
          if (usedProvider == 'circleci') {
            _ccFailed = true;
            _ccMode = false;
            if (_gitlabEligible(req) && !_glFailed) {
              _gitlabMode = true;
              listener.onLog('🔁 CircleCI غير متاح ($why). نجرّب GitLab.');
              attempt--;
              continue;
            }
          } else if (_gitlabEligible(req) && !_gitlabMode && !_glFailed) {
            _githubFailed = true;
            _gitlabMode = true;
            listener.onLog('🔁 GitHub غير متاح ($why). المصنع يحوّل البناء إلى GitLab الاحتياطي.');
            attempt--;
            continue;
          }
          if (usedProvider != 'circleci' && _gitlabMode && !_githubFailed) {
            _glFailed = true;
            try {
              await ensureGithub();
              _gitlabMode = false;
              listener.onLog('🔁 GitLab غير متاح ($why). نجرّب GitHub.');
              attempt--;
              continue;
            } on CancelledException {
              rethrow;
            } on FactoryException catch (e) {
              _githubFailed = true;
              listener.onLog('تعذر استخدام GitHub أيضاً: ${e.message}');
            }
          }
          if (_circleEligible(req) && !_ccMode && !_ccFailed) {
            try {
              await ensureGithub();
              _ccMode = true;
              _gitlabMode = false;
              listener.onLog('🔁 ($why). نجرّب CircleCI الاحتياطي الثالث (المستودع على GitHub).');
              attempt--;
              continue;
            } on CancelledException {
              rethrow;
            } on FactoryException catch (e) {
              listener.onLog('تعذر تجهيز مستودع GitHub لـ CircleCI: ${e.message}');
            }
          }
          infraError = '$why\n'
              '${gitlab == null ? 'لتفادي هذا مستقبلاً: أضف توكن GitLab في الإعدادات ليبني المصنع احتياطياً تلقائياً. ' : ''}'
              'الأسباب المحتملة: انتهاء الدقائق المجانية هذا الشهر، حد الإنفاق/فشل الدفع في GitHub، '
              'صلاحيات التوكن، أو توثيق الحساب. الحلول: أضف حساباً ثانياً أو انتظر تجديد الشهر. '
              'لم يُستخدم الذكاء الاصطناعي لأن المشكلة ليست في الكود.';
          lastError = infraError;
          break;
        }
        // مرجع الإصلاح: إصلاحات معروفة تُطبَّق فوراً دون ذكاء اصطناعي.
        if (req.autoFix && attempt < (maxAttempts > 0 ? maxAttempts - 2 : 4)) {
          final known = FixBook.tryFix(files: files, log: failLog, info: info, lessons: lessons, used: _usedAuto);
          if (known != null) {
            _usedAuto.add(known.key);
            files = known.files;
            _lastFixDesc = known.description;
            _healHistory.add('${known.title}: ${known.description}');
            lessons?.recordAutoFix(info);
            _stage(PipelineStage.fixing, 'مرجع الإصلاح: ${known.title}');
            listener.onLog('📘 المرجع طبّق إصلاحاً معروفاً دون ذكاء اصطناعي: ${known.description}');
            listener.onFiles?.call(List<ProjectFile>.of(files));
            continue;
          }
        }
        if (attempt >= maxAttempts || llm == null) break;

        _stage(PipelineStage.fixing, 'الإصلاح الذاتي: تحليل الأخطاء (${attempt + 1}/$maxAttempts)...');
        if (attempt == maxAttempts - 1) {
          // السلّم الأخير: تطبيق مبسّط مضمون البناء (بلا ذكاء اصطناعي) حتى لا يتوقف خط الإنتاج بلا منتج.
          _degraded = true;
          _stage(PipelineStage.fixing, 'الملاذ الأخير: بناء نسخة مبسّطة مضمونة');
          listener.onLog('🛟 تعذّر بناء النسخة الكاملة. يُبنى الآن تطبيق مبسّط مضمون (الكود الكامل محفوظ في full_version_failed/ بالمشروع).');
          final pubText = files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join();
          final desc = RegExp(r'^description:\s*(.+)$', multiLine: true).firstMatch(pubText)?.group(1) ?? '';
          files = SafeSkeleton.build(files, description: (req.idea ?? '').trim().isNotEmpty ? req.idea!.trim() : desc);
          listener.onFiles?.call(List<ProjectFile>.of(files));
        } else {
          files = await _workerFix(llm, files, failLog, info, attempt, coreOnly: attempt == maxAttempts - 2);
        }
      }

      _stage(PipelineStage.failed, lastError ?? 'فشل البناء');
      return PipelineResult(
        success: false,
        files: files,
        repo: repo,
        builds: _builds.values.toList(),
        infra: infraError != null,
        error: infraError ??
            (canFix
            ? 'فشل البناء بعد محاولات إصلاح ذاتي متعددة. راجع السجل في GitHub.'
            : 'فشل البناء. راجع سجل GitHub Actions أو فعّل الإصلاح الذاتي وأضف مفتاح الذكاء الاصطناعي.'),
      );
    }
  }

  /// رفع + بناء APK على GitLab CI. يرجع null عند النجاح، أو نص الفشل (مسبوقاً بعلامة البنية التحتية).
  Future<String?> _gitlabAttempt(
    List<ProjectFile> bundle,
    String message,
    int attempt,
    String repoName,
  ) async {
    const t = SingleTarget.apk;
    final gl = gitlab!;
    try {
      _stage(PipelineStage.uploading, 'رفع ${bundle.length} ملفاً إلى GitLab (المحاولة $attempt)...');
      _glProject ??= await gl.createProject(repoName);
      final gp = _glProject!;
      listener.onLog('مشروع GitLab: ${gp.fullPath}');
      await gl.pushFiles(gp, bundle, message);

      _stage(PipelineStage.building, 'البناء على GitLab CI (احتياطي)...');
      _setBuild(t, (b) => TargetBuild(target: t, attempt: attempt, status: BuildStatus.queued, provider: 'gitlab'));
      var last = '';
      final res = await gl.buildAndWait(
        gp,
        onStatus: (st, sec) {
          if (st == last) return;
          last = st;
          listener.onLog('[GitLab] الحالة: $st');
          final bs = st == 'running' ? BuildStatus.inProgress : BuildStatus.queued;
          _setBuild(t, (b) => b.copyWith(status: bs));
        },
      );
      _setBuild(t, (b) => b.copyWith(runUrl: res.pipelineUrl, runId: res.pipelineId));
      if (res.success && res.jobId != null) {
        listener.onLog('[GitLab] نجح البناء، جارٍ تنزيل الـ APK...');
        final zip = await gl.downloadArtifactZip(gp, res.jobId!);
        final apk = FileExporter.extractApk(zip);
        listener.onLocalArtifact?.call(res.jobId!, apk);
        _setBuild(
          t,
          (b) => b.copyWith(
            status: BuildStatus.success,
            artifactId: res.jobId,
            artifactSize: apk.length,
            provider: 'gitlab',
          ),
        );
        return null;
      }
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: res.message));
      listener.onLog('[GitLab] ${res.message}');
      if (res.infra) return '$_infraMark[${t.label}] ${res.message}';
      return '[${t.label}]\n${res.log.isEmpty ? res.message : res.log}';
    } on CancelledException {
      rethrow;
    } on FactoryException catch (e) {
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: e.message));
      listener.onLog('[GitLab] خطأ: ${e.message}');
      final code = e is ApiException ? e.statusCode : null;
      // شبكة/صلاحيات/حساب: ليست خطأ كود.
      if (e is NetworkException || code == 401 || code == 403 || code == 404 || code == 429 || (code ?? 0) >= 500) {
        return '$_infraMark[${t.label}] ${e.message}';
      }
      // أخطاء رفع/استضافة GitLab ليست خطأ في الكود: لا نعدّل الملفات بسببها.
      if (e.message.contains('رفع الملفات') || e.message.contains('إنشاء مشروع')) {
        return '$_infraMark[${t.label}] ${e.message}';
      }
      return '[${t.label}] ${e.message}';
    }
  }

  /// البناء على معمل الكمبيوتر: يرفع ZIP المشروع كاملاً ويتابع ويُنزّل الـ APK. يرجع null عند النجاح.
  /// أخطاء بيئة ويندوز على الكمبيوتر (ليست من كود المشروع) فلا يصلحها الذكاء الاصطناعي.
  static String? _windowsEnvProblem(String log) {
    if (RegExp(r'symlink|Developer Mode', caseSensitive: false).hasMatch(log)) {
      return 'ويندوز يطلب تفعيل «وضع المطور» (Developer Mode) على الكمبيوتر: الإعدادات ← الخصوصية والأمان ← للمطورين ← Developer Mode ثم أعد البناء. لا علاقة للكود بالمشكلة.';
    }
    if (RegExp(r'Unable to find suitable Visual Studio|vswhere|MSB8020|MSB8036|Visual Studio.*(not|required)|cl\.exe', caseSensitive: false).hasMatch(log)) {
      return 'أدوات Visual Studio (C++ Desktop) غير مكتملة على الكمبيوتر. شغّل Visual Studio Installer واختر Modify ثم Desktop development with C++. لا علاقة للكود بالمشكلة.';
    }
    return null;
  }

  Future<String?> _pcAttempt(List<ProjectFile> bundle, String name, int attempt) async {
    final t = _target.singles.isNotEmpty && _target.singles.first == SingleTarget.windows ? SingleTarget.windows : SingleTarget.apk;
    final machine = pc!;
    try {
      _stage(PipelineStage.building, 'البناء على معمل الكمبيوتر (المحاولة $attempt)...');
      _setBuild(t, (b) => TargetBuild(target: t, attempt: attempt, status: BuildStatus.queued, provider: 'pc'));
      var last = '';
      final res = await machine.build(
        ProjectPackager.zip(bundle),
        name,
        windows: t == SingleTarget.windows,
        onStatus: (st, sec, tail) {
          if (st == last) return;
          last = st;
          listener.onLog('[الكمبيوتر] الحالة: $st');
          final bs = st == 'queued' ? BuildStatus.queued : BuildStatus.inProgress;
          _setBuild(t, (b) => b.copyWith(status: bs));
        },
      );
      final apk = res.apk;
      if (res.success && apk != null) {
        final id = DateTime.now().millisecondsSinceEpoch;
        listener.onLocalArtifact?.call(id, apk);
        _setBuild(
          t,
          (b) => b.copyWith(status: BuildStatus.success, artifactId: id, artifactSize: apk.length, provider: 'pc'),
        );
        listener.onLog('[الكمبيوتر] نجح البناء خلال ${res.seconds} ثانية.');
        return null;
      }
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: res.message));
      listener.onLog('[الكمبيوتر] ${res.message}');
      if (!res.infra && res.log.isNotEmpty) {
        final ls = res.log.split('\n').where((l) => l.trim().isNotEmpty).toList();
        final tailLines = ls.length > 25 ? ls.sublist(ls.length - 25) : ls;
        listener.onLog('--- آخر سطور سجل المعمل ---\n${tailLines.join('\n')}');
      }
      if (!res.infra && t == SingleTarget.windows) {
        final env = _windowsEnvProblem(res.log);
        if (env != null) return '$_infraMark[${t.label}] $env';
      }
      if (res.infra) return '$_infraMark[${t.label}] ${res.message}';
      return '[${t.label}]\n${res.log.isEmpty ? res.message : res.log}';
    } on CancelledException {
      rethrow;
    }
  }

  /// البناء على Codemagic: يرفع الكود إلى مستودع GitLab الثابت (يستبدل محتواه) ثم يشغّل البناء وينزّل الـ APK.
  Future<String?> _cmAttempt(List<ProjectFile> bundle, String message, int attempt) async {
    final t = _target.singles.isEmpty ? SingleTarget.apk : _target.singles.first;
    final gl = gitlab!;
    final machine = cm!;
    try {
      _stage(PipelineStage.uploading, 'رفع ${bundle.length} ملفاً إلى مستودع Codemagic (المحاولة $attempt)...');
      _cmProject ??= await gl.projectByPath(settings.cmRepo);
      await gl.pushFiles(_cmProject!, bundle, message);

      _stage(PipelineStage.building, 'البناء على Codemagic (المحاولة $attempt)...');
      _setBuild(t, (b) => TargetBuild(target: t, attempt: attempt, status: BuildStatus.queued, provider: 'codemagic'));
      var last = '';
      final res = await machine.buildAndWait(
        ext: t.fileExt,
        onStatus: (st, sec) {
          if (st == last) return;
          last = st;
          listener.onLog('[Codemagic] الحالة: $st');
          final bs = (st == 'queued' || st == 'initializing' || st == 'waiting') ? BuildStatus.queued : BuildStatus.inProgress;
          _setBuild(t, (b) => b.copyWith(status: bs));
        },
      );
      _setBuild(t, (b) => b.copyWith(runUrl: res.buildUrl));
      final apk = res.apk;
      if (res.success && apk != null) {
        final id = DateTime.now().millisecondsSinceEpoch;
        listener.onLocalArtifact?.call(id, apk);
        _setBuild(
          t,
          (b) => b.copyWith(status: BuildStatus.success, artifactId: id, artifactSize: apk.length, provider: 'codemagic'),
        );
        listener.onLog('[Codemagic] نجح البناء خلال ${res.seconds} ثانية.');
        final extra = res.extraApk;
        if (extra != null && t == SingleTarget.aab) {
          // نسخة APK للتجربة على الهاتف (AAB لا يُثبَّت مباشرة).
          final xid = id + 1;
          listener.onLocalArtifact?.call(xid, extra);
          _setBuild(
            SingleTarget.apk,
            (b) => TargetBuild(target: SingleTarget.apk, attempt: attempt, status: BuildStatus.success, artifactId: xid, artifactSize: extra.length, provider: 'codemagic', runUrl: res.buildUrl),
          );
          listener.onLog('[Codemagic] وُجدت نسخة APK للتجربة بجانب AAB.');
        }
        return null;
      }
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: res.message));
      listener.onLog('[Codemagic] ${res.message}');
      if (res.infra) return '$_infraMark[${t.label}] ${res.message}';
      return '[${t.label}]\n${res.log.isEmpty ? res.message : res.log}';
    } on CancelledException {
      rethrow;
    } on FactoryException catch (e) {
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: e.message));
      listener.onLog('[Codemagic] خطأ: ${e.message}');
      // أي خطأ في الرفع أو الشبكة أو الصلاحيات ليس خطأ في الكود.
      return '$_infraMark[${t.label}] ${e.message}';
    }
  }

  bool _ccFollowed = false;

  /// رفع الكود إلى GitHub (استضافة فقط) وبناء APK على CircleCI. يرجع null عند النجاح.
  Future<String?> _circleAttempt(RepoRef gh, List<ProjectFile> bundle, String message, int attempt) async {
    const t = SingleTarget.apk;
    final cc = circle!;
    try {
      _stage(PipelineStage.uploading, 'رفع ${bundle.length} ملفاً (للبناء على CircleCI، المحاولة $attempt)...');
      final sha = await github.pushFiles(gh, bundle, message);
      listener.onLog('Commit: ${sha.substring(0, 7)}');
      if (!_ccFollowed) {
        await cc.follow(gh.fullName);
        _ccFollowed = true;
      }
      _stage(PipelineStage.building, 'البناء على CircleCI (احتياطي)...');
      _setBuild(t, (b) => TargetBuild(target: t, attempt: attempt, status: BuildStatus.queued, provider: 'circleci'));
      var last = '';
      final res = await cc.buildAndWait(
        gh.fullName,
        onStatus: (st, sec) {
          if (st == last) return;
          last = st;
          listener.onLog('[CircleCI] الحالة: $st');
          final bs = st == 'running' ? BuildStatus.inProgress : BuildStatus.queued;
          _setBuild(t, (b) => b.copyWith(status: bs));
        },
      );
      _setBuild(t, (b) => b.copyWith(runUrl: res.pipelineUrl));
      if (res.success && res.artifactUrl != null) {
        listener.onLog('[CircleCI] نجح البناء، جارٍ تنزيل الـ APK...');
        final apk = await cc.downloadApk(res.artifactUrl!);
        final id = res.jobNumber ?? DateTime.now().millisecondsSinceEpoch;
        listener.onLocalArtifact?.call(id, apk);
        _setBuild(
          t,
          (b) => b.copyWith(status: BuildStatus.success, artifactId: id, artifactSize: apk.length, provider: 'circleci'),
        );
        return null;
      }
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: res.message));
      listener.onLog('[CircleCI] ${res.message}');
      if (res.infra) return '$_infraMark[${t.label}] ${res.message}';
      return '[${t.label}]\n${res.log.isEmpty ? res.message : res.log}';
    } on CancelledException {
      rethrow;
    } on FactoryException catch (e) {
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: e.message));
      listener.onLog('[CircleCI] خطأ: ${e.message}');
      final code = e is ApiException ? e.statusCode : null;
      if (e is NetworkException || code == 401 || code == 403 || code == 404 || code == 429 || (code ?? 0) >= 500) {
        return '$_infraMark[${t.label}] ${e.message}';
      }
      return '[${t.label}] ${e.message}';
    }
  }

  /// يبني منصة واحدة. يرجع null عند النجاح، أو نص سجل الفشل.
  Future<String?> _buildOne(RepoRef repo, SingleTarget t, int attempt) async {
    try {
      final run = await github.startWorkflow(repo, t.workflowFile);
      _setBuild(t, (b) => b.copyWith(runId: run.id, runUrl: run.htmlUrl, status: run.buildStatus));
      listener.onLog('[${t.label}] بدأ التشغيل #${run.id}');

      final done = await github.waitForRun(
        repo,
        run.id,
        onUpdate: (info) {
          final current = _builds[t];
          if (current != null && current.status != info.buildStatus) {
            _setBuild(t, (b) => b.copyWith(status: info.buildStatus));
          }
        },
      );
      _setBuild(t, (b) => b.copyWith(status: done.buildStatus, runUrl: done.htmlUrl));

      if (done.buildStatus == BuildStatus.success) {
        listener.onLog('[${t.label}] نجح البناء');
        try {
          final artifacts = await github.listArtifacts(repo, run.id);
          for (final a in artifacts) {
            if (a.name == t.artifactName && !a.expired) {
              _setBuild(t, (b) => b.copyWith(artifactId: a.id, artifactSize: a.sizeInBytes));
              break;
            }
          }
        } on FactoryException catch (e) {
          listener.onLog('[${t.label}] تعذر قراءة الملف الناتج: ${e.message}');
        }
        return null;
      }

      listener.onLog('[${t.label}] فشل البناء (${done.conclusion})');
      final summary = await github.failureSummary(repo, run.id);
      final notStarted = RegExp(r'JOB NOT STARTED: (.+)').firstMatch(summary)?.group(1);
      if (notStarted != null) {
        // GitHub لم يشغّل المهمة أصلاً (دقائق Actions المجانية للمستودعات الخاصة انتهت، أو حد الإنفاق/فشل الدفع): ليس خطأ كود.
        return '$_infraMark[${t.label}] لم يبدأ GitHub تشغيل البناء: $notStarted';
      }
      if (!summary.contains('Failed step:') && summary.contains('(تعذر')) {
        // لا خطوات فاشلة ولا سجل: التشغيل سقط قبل أن يبدأ (غالباً حد دقائق Actions أو حساب موقوف).
        return '$_infraMark[${t.label}] فشل التشغيل قبل بدء الخطوات (غالباً انتهت دقائق GitHub Actions المجانية أو الحساب موقوف).';
      }
      return '[${t.label}]\n$summary';
    } on CancelledException {
      rethrow;
    } on FactoryException catch (e) {
      _setBuild(t, (b) => b.copyWith(status: BuildStatus.failure, note: e.message));
      listener.onLog('[${t.label}] خطأ: ${e.message}');
      if (e is ApiException && (e.statusCode == 401 || e.statusCode == 403 || e.statusCode == 404)) {
        // مشكلة صلاحيات/وصول وليست خطأ كود: لا يفيد إصلاحها بالذكاء الاصطناعي.
        return '$_infraMark[${t.label}] ${e.message}';
      }
      return '[${t.label}] ${e.message}';
    }
  }

  static const String _pcInstructions = '''
بناء هذا المشروع على الكمبيوتر
==============================
1) فك الضغط ثم افتح الطرفية داخل المجلد.
2) flutter create . --platforms=android,web --org com.example
3) أضف الصلاحية في android/app/src/main/AndroidManifest.xml (داخل وسم manifest):
   <uses-permission android:name="android.permission.INTERNET"/>
4) إن وُجد tool/app_label.txt فغيّر android:label في نفس الملف إلى محتواه (اسم التطبيق).
5) إن وُجد tool/setup_android.py شغّله: python3 tool/setup_android.py
6) python3 tool/sign_android.py      (يربط التوقيع الثابت tool/factory.keystore)
7) flutter pub get
8) flutter build apk --release       (أو: flutter build web --release)
الناتج: build/app/outputs/flutter-apk/app-release.apk
المفتاح الثابت يجعل التحديث يُثبَّت فوق النسخة القديمة من نفس المصنع.
لا ترفع هذا المجلد في مستودع عام لأنه يحتوي مفتاح التوقيع.
''';


  /// ينشر نسخة الويب على Netlify إن وُجد مفتاحه، وإلا على GitHub Pages إن فُعّل.
  Future<void> _afterSuccess(RepoRef repo, BuildTarget target) async {
    if (!target.hasWeb) return;
    final b = _builds[SingleTarget.web];
    if (b == null || b.status != BuildStatus.success) return;

    if (settings.netlifyReady) {
      final id = b.artifactId;
      if (id == null) {
        listener.onLog('تعذر نشر Netlify: لا يوجد ملف ناتج للويب.');
      } else {
        try {
          listener.onLog('نشر نسخة الويب على Netlify...');
          final zip = await github.downloadArtifact(repo, id);
          final url = await NetlifyPublisher(token: settings.netlifyToken, transport: transport)
              .publish(repoName: repo.name, webZip: zip);
          _setBuild(
            SingleTarget.web,
            (x) => x.copyWith(pagesUrl: url, note: 'رابط الموقع على Netlify (يعمل مع المستودع الخاص).'),
          );
          listener.onLog('رابط الموقع: $url');
          return;
        } on CancelledException {
          rethrow;
        } on FactoryException catch (e) {
          listener.onLog('تعذر النشر على Netlify: ${e.message}');
          _setBuild(SingleTarget.web, (x) => x.copyWith(note: 'تعذر النشر على Netlify: ${e.message}'));
        } catch (e) {
          listener.onLog('تعذر النشر على Netlify: ${friendlyError(e)}');
        }
      }
    }

    if (!settings.publishWebToPages) return;
    try {
      final url = await github.enablePages(repo);
      if (url != null) {
        _setBuild(
          SingleTarget.web,
          (x) => x.copyWith(
            pagesUrl: url,
            note: 'قد يستغرق ظهور الموقع دقيقة أو دقيقتين بعد التفعيل.',
          ),
        );
        listener.onLog('رابط الموقع: $url');
      } else {
        _setBuild(
          SingleTarget.web,
          (x) => x.copyWith(
            note: 'تعذر تفعيل GitHub Pages تلقائياً (قد يتطلب مستودعاً عاماً). حمّل ملف الويب من الأسفل.',
          ),
        );
        listener.onLog('تعذر تفعيل GitHub Pages تلقائياً.');
      }
    } on FactoryException catch (e) {
      listener.onLog('تعذر تفعيل Pages: ${e.message}');
    }
  }

  /// يضمّن نسخة كاملة من المشروع داخل الـ APK (assets/factory/source.zip) لتُسترجع لاحقاً من «من APK».
  List<ProjectFile> _withEmbeddedSource(List<ProjectFile> files, BuildTarget target) {
    if (!target.singles.any((x) => x.isAndroid)) return files;
    const skip = {'tool/factory.keystore', 'tool/sign_android.py', 'tool/auto_android.py'};
    final src = files
        .where((f) => !f.path.startsWith('.github/') && !f.path.startsWith('assets/factory/') && !skip.contains(f.path))
        .toList();
    final zip = ProjectPackager.zip(src);
    if (zip.isEmpty || zip.length > 8 * 1024 * 1024) return files;
    return _withExtraAssets(files, [ProjectFile('assets/factory/source.zip', zip)]);
  }

  /// يضيف مفتاح التوقيع الثابت وسكربت تطبيقه عند بناء APK.
  List<ProjectFile> _withSigning(List<ProjectFile> files, BuildTarget target) {
    final ks = signingKeystore;
    if (!target.singles.any((x) => x.isAndroid)) return files;
    final withAuto = [
      ...files.where((f) => f.path != WorkflowTemplates.autoScriptPath),
      ProjectFile.text(WorkflowTemplates.autoScriptPath, WorkflowTemplates.autoScript),
    ];
    if (ks == null) return withAuto;
    files = withAuto;
    return [
      ...files.where(
        (f) => f.path != WorkflowTemplates.keystorePath && f.path != WorkflowTemplates.signScriptPath,
      ),
      ProjectFile(WorkflowTemplates.keystorePath, ks),
      ProjectFile.text(WorkflowTemplates.signScriptPath, WorkflowTemplates.signScript),
    ];
  }

  static String name0(String pubspec) =>
      RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? 'app';

  /// يضيف أيقونة مناسبة لمضمون التطبيق. أي فشل هنا لا يوقف التصنيع.
  Future<List<ProjectFile>> _withIcon(
    AiRouter? llm,
    List<ProjectFile> files,
    PipelineRequest req,
  ) async {
    try {
      final i = files.indexWhere((f) => f.path == 'pubspec.yaml');
      if (i < 0) return files;
      final pubspec = files[i].text;
      final hasIcon = pubspec.contains('flutter_launcher_icons'); // للمشروع أيقونته الخاصة.
      final hasLabel = files.any((f) => f.path == AppIconDesigner.labelPath);
      if (hasIcon && hasLabel) {
        final lbl = AppIconDesigner.cleanLabel(files.firstWhere((f) => f.path == AppIconDesigner.labelPath).text);
        listener.onName?.call(lbl.isNotEmpty ? lbl : AppIconDesigner.humanize(name0(pubspec)), name0(pubspec));
        return files;
      }
      final name = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? 'app';
      final desc = RegExp(r'^description:\s*(.+)$', multiLine: true).firstMatch(pubspec)?.group(1) ?? '';
      final idea = (req.idea ?? '').trim().isNotEmpty ? req.idea! : desc;
      listener.onLog('تصميم أيقونة واسم يناسبان مضمون التطبيق...');
      final spec = await AppIconDesigner.design(llm, name, idea);
      final out = await AppIconDesigner.applyTo(files, spec, icon: !hasIcon, label: !hasLabel);
      listener.onLog(
        'الأيقونة: ${spec.icon} — الاسم: ${spec.label} '
        '(${spec.fromAi ? 'اختيار الذكاء الاصطناعي' : 'تخمين من الفكرة لأن الذكاء الاصطناعي لم يرد'})',
      );
      final existing = hasLabel
          ? AppIconDesigner.cleanLabel(files.firstWhere((f) => f.path == AppIconDesigner.labelPath).text)
          : '';
      listener.onName?.call(existing.isNotEmpty ? existing : spec.label, name);
      return out;
    } catch (e) {
      listener.onLog('تعذر تصميم الأيقونة (يُكمل التصنيع بالأيقونة الافتراضية).');
      return files;
    }
  }

  Future<List<ProjectFile>> _applyEdit(
    AiRouter llm,
    List<ProjectFile> files,
    String instruction,
  ) async {
    cancel.check();
    final raw = await llm.forRole(AiRole.edit, check: QualityChecks.files).complete(
      system: Prompts.system(target: _target, lessons: '$_pitfalls\n${FeatureRecipes.forText(instruction)}'),
      user: Prompts.edit(files: files, instruction: instruction),
    );
    cancel.check();
    final changes = _dropGenerated(ResponseParser.parse(raw), files);
    listener.onLog('تم تعديل/إضافة ${changes.length} ملفاً: ${changes.map((e) => e.path).join(', ')}');
    final merged = ProjectPackager.merge(files, changes);
    listener.onFiles?.call(List<ProjectFile>.of(merged));
    return merged;
  }

  /// يضيف الملفات الجاهزة ويعلن مجلداتها في pubspec.yaml (مجلد لكل مستوى، فـ Flutter لا يدخل المجلدات الفرعية).
  static List<ProjectFile> _withExtraAssets(List<ProjectFile> files, List<ProjectFile> extra) {
    final merged = ProjectPackager.merge(files, extra);
    final dirs = <String>{
      for (final f in extra)
        if (f.path.contains('/')) '${f.path.substring(0, f.path.lastIndexOf('/'))}/',
    }.toList()
      ..sort();
    final i = merged.indexWhere((f) => f.path == 'pubspec.yaml');
    if (i < 0 || dirs.isEmpty) return merged;
    final lines = merged[i].text.split('\n');
    final declared = lines.map((l) => l.trim()).toSet();
    final missing = [for (final d in dirs) if (!declared.contains('- $d')) d];
    if (missing.isEmpty) return merged;
    final add = [for (final d in missing) '    - $d'];
    final ai = lines.indexWhere((l) => RegExp(r'^\s{2}assets:\s*$').hasMatch(l));
    if (ai >= 0) {
      lines.insertAll(ai + 1, add);
    } else {
      final fi = lines.indexWhere((l) => RegExp(r'^flutter:\s*$').hasMatch(l));
      if (fi >= 0) {
        lines.insertAll(fi + 1, ['  assets:', ...add]);
      } else {
        lines.addAll(['', 'flutter:', '  uses-material-design: true', '  assets:', ...add]);
      }
    }
    final out = List<ProjectFile>.of(merged);
    out[i] = ProjectFile.text('pubspec.yaml', lines.join('\n'));
    return out;
  }

  /// أسماء الحزم المذكورة في السجل (package:xxx) فقط، حتى لا تُفعَّل الوصفات بكلمات عشوائية.
  static String _pkgMentions(String log) =>
      RegExp(r'package:([a-z_0-9]+)').allMatches(log).map((m) => m.group(1)!).toSet().join(' ');

  final Set<String> _usedAuto = {};
  bool _degraded = false;
  String _lastSignature = '';
  final List<String> _healHistory = [];

  /// بوابة التوافق: تحديث واجهات قديمة + التحقق من الحزم على pub.dev قبل أي رفع أو بناء.
  Future<List<ProjectFile>> _compatGate(List<ProjectFile> input) async {
    var files = input;
    try {
      final (modern, changed) = Modernizer.apply(files);
      if (changed.isNotEmpty) {
        files = modern;
        listener.onLog('🔄 حدّثت واجهات Flutter القديمة تلقائياً في ${changed.length} ملف قبل البناء.');
      }
      final rep = await DependencyResolver(transport).resolve(files);
      files = rep.files;
      if (rep.checked > 0) listener.onLog('📦 تحققت من ${rep.checked} حزمة على pub.dev قبل البناء.');
      for (final c in rep.changes) {
        listener.onLog('  ↻ صحّحت إصدار حزمة: $c');
      }
      for (final u in rep.unknown) {
        listener.onLog('  ⚠ الحزمة «$u» غير موجودة على pub.dev (اسم غير صحيح)؛ سيعالجها العامل أو الإصلاح.');
      }
    } catch (e) {
      listener.onLog('تعذّر فحص التوافق المسبق (يتابع البناء): $e');
    }
    return files;
  }

  /// قبل الرفع: العامل يفحص المشروع ويصلح الملفات/الحزم الناقصة تلقائياً دون انتظار فشل البناء.
  Future<List<ProjectFile>> _preflightWorker(AiRouter llm, List<ProjectFile> files) async {
    final findings = CodeLint.deep(files);
    if (findings.isEmpty) return files;
    _stage(PipelineStage.fixing, 'العامل الذكي: وجد ${findings.length} جزءاً ناقصاً قبل البناء، يعالجه...');
    for (final f in findings.take(8)) {
      listener.onLog('  • ${f.kindLabel}: ${f.message}');
    }
    try {
      cancel.check();
      final plan = await ProjectWorker.run(
        router: llm,
        files: files,
        findings: findings,
        mode: WorkerMode.auto,
      );
      cancel.check();
      if (plan.isEmpty) {
        listener.onLog('العامل لم يقترح تغييراً قبل البناء.');
        return files;
      }
      final out = ProjectWorker.guard(files, ProjectWorker.apply(files, plan), listener.onLog);
      listener.onLog(
        '🛠 العامل: أضاف ${plan.adds.length} وعدّل ${plan.modifies.length} (منها ${plan.patched} برقع دقيقة) وحذف ${plan.deletes.length} ملفاً قبل البناء.',
      );
      for (final n in plan.notes.take(5)) {
        listener.onLog('  ⚠ $n');
      }
      final left = CodeLint.deep(out);
      if (left.isNotEmpty) listener.onLog('بقي ${left.length} ملاحظة بعد عمل العامل؛ ستُعالج في حلقة الإصلاح إن فشل البناء.');
      listener.onFiles?.call(List<ProjectFile>.of(out));
      return out;
    } on CancelledException {
      rethrow;
    } catch (e) {
      listener.onLog('تعذر تشغيل العامل قبل البناء (${friendlyError(e)}). سيستمر البناء.');
      return files;
    }
  }

  /// بعد فشل البناء: العامل يقرأ السجل ويعالج (تعديل/إضافة/حذف)، ويشتد التبسيط إن تكرر نفس الخطأ.
  Future<List<ProjectFile>> _workerFix(
    AiRouter llm,
    List<ProjectFile> files,
    String log,
    FailureInfo info,
    int attempt, {
    bool coreOnly = false,
  }) async {
    cancel.check();
    final repeated = info.signature == _lastSignature;
    _lastSignature = info.signature;
    listener.onLog('🛠 العامل يعالج الفشل (${coreOnly ? 'إعادة بناء بالنواة فقط' : (repeated || attempt >= 2 ? 'تبسيط جذري' : 'إصلاح دقيق')})...');
    try {
      final plan = await ProjectWorker.heal(
        router: llm,
        files: files,
        log: log,
        info: info,
        attempt: attempt,
        repeated: repeated,
        coreOnly: coreOnly,
        previous: List<String>.of(_healHistory),
        lessons: FeatureRecipes.forText('${files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join()}\n${_pkgMentions(log)}') +
            (lessons?.promptBlock(
              pubspec: files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join('\n'),
            ) ??
            ''),
      );
      cancel.check();
      if (!plan.isEmpty) {
        final out = ProjectWorker.guard(files, ProjectWorker.apply(files, plan), listener.onLog);
        final changed = [...plan.adds, ...plan.modifies];
        final desc = '${_describeFix(files, changed)}${plan.deletes.isEmpty ? '' : ' | deleted: ${plan.deletes.take(6).join(', ')}'}';
        _lastFixDesc = desc;
        _healHistory.add('${info.title}: $desc');
        listener.onLog(
          '🛠 العامل: عدّل ${plan.modifies.length} (منها ${plan.patched} برقع دقيقة) وأضاف ${plan.adds.length} وحذف ${plan.deletes.length} ملفاً.',
        );
        for (final n in plan.notes.take(5)) {
          listener.onLog('  ⚠ $n');
        }
        listener.onFiles?.call(List<ProjectFile>.of(out));
        return out;
      }
      listener.onLog('العامل لم يقترح تغييراً، أجرّب مسار الإصلاح العادي.');
    } on CancelledException {
      rethrow;
    } catch (e) {
      listener.onLog('تعذر عمل العامل (${friendlyError(e)}). أجرّب مسار الإصلاح العادي.');
    }
    return _applyFix(llm, files, log, [...ProjectValidator.validate(files).allErrors]);
  }

  Future<List<ProjectFile>> _applyFix(
    AiRouter llm,
    List<ProjectFile> files,
    String log,
    List<String> issues,
  ) async {
    cancel.check();
    final raw = await llm.forRole(AiRole.fix, check: QualityChecks.files).complete(
      system: Prompts.system(
        target: _target,
        lessons: FeatureRecipes.forText('${files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join()}\n${_pkgMentions(log)}') +
            (lessons?.promptBlock(
              pubspec: files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join('\n'),
            ) ??
            ''),
      ),
      user: Prompts.fix(files: files, log: log, issues: issues),
    );
    cancel.check();
    final changes = _dropGenerated(ResponseParser.parse(raw), files);
    listener.onLog('الإصلاح الذاتي عدّل ${changes.length} ملفاً: ${changes.map((e) => e.path).join(', ')}');
    _lastFixDesc = _describeFix(files, changes);
    final merged = ProjectPackager.merge(files, changes);
    listener.onFiles?.call(List<ProjectFile>.of(merged));
    return merged;
  }

  static final RegExp _depLine = RegExp(r'^\s{2}([a-z_0-9]+):\s*([^\s#]+)\s*$', multiLine: true);

  static Map<String, String> _deps(String pubspec) => {
        for (final m in _depLine.allMatches(pubspec)) m.group(1)!: m.group(2)!,
      };

  /// وصف مختصر لما غيّره الإصلاح: أسماء الملفات + فروق إصدارات الحزم.
  static String _describeFix(List<ProjectFile> before, List<ProjectFile> changes) {
    final parts = <String>['files: ${changes.map((e) => e.path).take(6).join(', ')}'];
    final oldP = before.where((f) => f.path == 'pubspec.yaml');
    final newP = changes.where((f) => f.path == 'pubspec.yaml');
    if (oldP.isNotEmpty && newP.isNotEmpty) {
      final a = _deps(oldP.first.text);
      final b = _deps(newP.first.text);
      final d = <String>[];
      for (final e in b.entries) {
        if (!a.containsKey(e.key)) {
          d.add('+${e.key} ${e.value}');
        } else if (a[e.key] != e.value) {
          d.add('${e.key} ${a[e.key]}→${e.value}');
        }
      }
      for (final k in a.keys) {
        if (!b.containsKey(k)) d.add('-$k');
      }
      if (d.isNotEmpty) parts.add('pubspec: ${d.take(6).join(', ')}');
    }
    return parts.join(' | ');
  }

  static const _generatedDirs = ['android/', 'ios/', 'linux/', 'macos/', 'windows/'];

  /// مجلدات المنصات تُولَّد أثناء البناء بـ flutter create؛ أي ملف جديد فيها يسبب تعارضاً
  /// (مثل وجود build.gradle و build.gradle.kts معاً). نتجاهلها إلا إن كانت موجودة أصلاً في المشروع.
  List<ProjectFile> _dropGenerated(List<ProjectFile> changes, List<ProjectFile> existing) {
    final have = existing.map((f) => f.path).toSet();
    final oldLen = {for (final f in existing) f.path: f.bytes.length};
    final kept = <ProjectFile>[];
    final dropped = <String>[];
    for (final c in changes) {
      if (c.path.startsWith('.github/')) continue;
      // حماية: لا نقبل استبدال ملف موجود بمحتوى فارغ أو مبتور (يتلف المشروع).
      final old = oldLen[c.path];
      if (old != null && old > 400 && c.bytes.length < old * 0.3) {
        dropped.add('${c.path} (محتوى مبتور)');
        continue;
      }
      if (old != null && old > 0 && c.bytes.isEmpty) {
        dropped.add('${c.path} (فارغ)');
        continue;
      }
      final gen = _generatedDirs.any(c.path.startsWith) && !have.contains(c.path);
      if (gen) {
        dropped.add(c.path);
      } else {
        kept.add(c);
      }
    }
    if (dropped.isNotEmpty) {
      listener.onLog('تم تجاهل ملفات منصة تُولَّد تلقائياً أثناء البناء: ${dropped.join(', ')}');
    }
    return kept;
  }

  String _repoName(String projectName) {
    final suffix = const Uuid().v4().substring(0, 6);
    final base = projectName.replaceAll('_', '-');
    return '$base-$suffix';
  }
}
