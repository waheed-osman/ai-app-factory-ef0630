import 'ai_profile.dart';
import 'build_models.dart';

enum LlmProvider { anthropic, gemini, omniroute }

class AppSettings {
  const AppSettings({
    this.provider = LlmProvider.anthropic,
    this.anthropicKey = '',
    this.geminiKey = '',
    this.anthropicModel = 'claude-sonnet-5-5',
    this.geminiModel = 'gemini-flash-lite-latest',
    this.omnirouteUrl = 'https://api.mistral.ai/v1',
    this.omnirouteKey = '',
    this.omnirouteModel = 'mistral-small-latest',
    this.githubToken = '',
    this.githubExtraTokens = '',
    this.gitlabToken = '',
    this.circleToken = '',
    this.pcUrl = '',
    this.pcToken = '',
    this.allowedBuilders = 'pc,codemagic,github,gitlab,circleci',
    this.pcFirst = true,
    this.cmToken = '',
    this.cmAppId = '',
    this.cmRepo = '',
    this.cmFirst = true,
    this.preferGitLab = false,
    this.circleOnly = false,
    this.autoRefreshModels = true,
    this.modelsRefreshedAt = 0,
    this.netlifyToken = '',
    this.privateRepos = true,
    this.autoSaveZip = true,
    this.autoFix = true,
    this.maxFixAttempts = 3,
    this.publishWebToPages = true,
    this.defaultTarget = BuildTarget.both,
    this.backgroundMode = true,
    this.autoRebuildOnEdit = true,
    this.smartRouting = true,
    this.profiles = const [],
  });

  final LlmProvider provider;
  final String anthropicKey;
  final String geminiKey;
  final String anthropicModel;
  final String geminiModel;
  final String omnirouteUrl;
  final String omnirouteKey;
  final String omnirouteModel;
  final String githubToken;

  /// توكنات حسابات GitHub إضافية (سطر لكل توكن) تُستخدم تلقائياً إن فشل الحساب الأول.
  final String githubExtraTokens;

  /// توكن GitLab (صلاحية api) للبناء الاحتياطي عند تعطل GitHub.
  final String gitlabToken;

  /// توكن CircleCI للبناء الاحتياطي الثالث (يبني من مستودع GitHub).
  final String circleToken;

  /// «معمل الكمبيوتر»: عنوان خادم BuildFarm (مثل http://100.x.y.z:8765) ورمز الدخول.
  final String pcUrl;
  final String pcToken;

  /// ابنِ على معمل الكمبيوتر أولاً (ثم يحوّل تلقائياً للمزوّدات السحابية إن لم يتوفر).
  /// مزوّدو البناء المسموحون (معرّفات مفصولة بفواصل): pc, codemagic, github, gitlab, circleci.
  final String allowedBuilders;
  bool builderAllowed(String id) => allowedBuilders.split(',').map((e) => e.trim()).contains(id);
  String get allowedBuildersLabel {
    const n = {'pc': 'الكمبيوتر', 'codemagic': 'Codemagic', 'github': 'GitHub', 'gitlab': 'GitLab', 'circleci': 'CircleCI'};
    final l = allowedBuilders.split(',').map((e) => n[e.trim()]).whereType<String>().toList();
    return l.isEmpty ? 'لا شيء' : l.join(' + ');
  }

  final bool pcFirst;

  /// Codemagic: توكن API ومعرّف التطبيق ومسار مستودع GitLab الثابت المربوط به.
  final String cmToken;
  final String cmAppId;
  final String cmRepo;

  /// ابنِ على Codemagic قبل GitHub/GitLab/CircleCI (بعد معمل الكمبيوتر).
  final bool cmFirst;

  /// ابنِ على GitLab أولاً بدل GitHub.
  final bool preferGitLab;

  /// البناء على CircleCI فقط (تجاوز GitHub Actions وGitLab). GitHub يبقى لاستضافة الكود.
  final bool circleOnly;

  bool get gitlabReady => gitlabToken.trim().isNotEmpty;
  bool get circleReady => circleToken.trim().isNotEmpty;
  /// يلزم توكن GitLab أيضاً لأن الكود يُرفع إلى مستودع GitLab ثم يبنيه Codemagic منه.
  bool get cmReady =>
      cmToken.trim().isNotEmpty && cmAppId.trim().isNotEmpty && cmRepo.trim().isNotEmpty && gitlabReady;

  bool get pcReady => pcUrl.trim().isNotEmpty && pcToken.trim().isNotEmpty;

  /// تحديث أسماء النماذج المتقاعدة تلقائياً (مرة يومياً عند فتح التطبيق).
  final bool autoRefreshModels;

  /// وقت آخر تحديث للنماذج (ms منذ 1970).
  final int modelsRefreshedAt;

  /// مفتاح Netlify (اختياري) لنشر نسخة الويب على رابط جاهز حتى مع المستودعات الخاصة.
  final String netlifyToken;
  final bool privateRepos;

  /// حفظ نسخة ZIP من المصدر تلقائياً في «التنزيلات» قبل بدء البناء.
  final bool autoSaveZip;
  final bool autoFix;
  final int maxFixAttempts;
  final bool publishWebToPages;
  final BuildTarget defaultTarget;
  final bool backgroundMode;

  /// إعادة بناء APK والويب معاً تلقائياً بعد كل تعديل يُحفظ في مشروع بالمكتبة.
  final bool autoRebuildOnEdit;

  /// التنقل التلقائي بين الأدوات المضافة في قائمة «أدوات الذكاء الاصطناعي».
  final bool smartRouting;
  final List<AiProfile> profiles;

  String get llmKey {
    switch (provider) {
      case LlmProvider.anthropic:
        return anthropicKey;
      case LlmProvider.gemini:
        return geminiKey;
      case LlmProvider.omniroute:
        return omnirouteKey;
    }
  }

  String get llmModel {
    switch (provider) {
      case LlmProvider.anthropic:
        return anthropicModel;
      case LlmProvider.gemini:
        return geminiModel;
      case LlmProvider.omniroute:
        return omnirouteModel;
    }
  }

  /// أداة متوافقة مع OpenAI (Mistral افتراضياً): تحتاج رابطاً ونموذجاً ومفتاحاً.
  bool get llmReady => legacyReady || (smartRouting && profiles.any((p) => p.isUsable));

  /// جاهزية المزوّد الأساسي المختار في الإعدادات.
  bool get legacyReady {
    if (provider == LlmProvider.omniroute) {
      return omnirouteUrl.trim().isNotEmpty && omnirouteModel.trim().isNotEmpty;
    }
    return llmKey.trim().isNotEmpty;
  }

  bool get githubReady => githubToken.trim().isNotEmpty;

  /// كل التوكنات بالترتيب: الأساسي أولاً ثم الإضافية، بدون تكرار أو فراغ.
  List<String> get githubTokens {
    final out = <String>[];
    for (final t in [githubToken, ...githubExtraTokens.split(RegExp(r'[\n,;\s]+'))]) {
      final v = t.trim();
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }
    return out;
  }

  bool get netlifyReady => netlifyToken.trim().isNotEmpty;

  AppSettings copyWith({
    LlmProvider? provider,
    String? anthropicKey,
    String? geminiKey,
    String? anthropicModel,
    String? geminiModel,
    String? omnirouteUrl,
    String? omnirouteKey,
    String? omnirouteModel,
    String? githubToken,
    String? githubExtraTokens,
    String? gitlabToken,
    String? circleToken,
    String? pcUrl,
    String? pcToken,
    String? allowedBuilders,
    bool? pcFirst,
    String? cmToken,
    String? cmAppId,
    String? cmRepo,
    bool? cmFirst,
    bool? preferGitLab,
    bool? circleOnly,
    bool? autoRefreshModels,
    int? modelsRefreshedAt,
    String? netlifyToken,
    bool? privateRepos,
    bool? autoSaveZip,
    bool? autoFix,
    int? maxFixAttempts,
    bool? publishWebToPages,
    BuildTarget? defaultTarget,
    bool? backgroundMode,
    bool? autoRebuildOnEdit,
    bool? smartRouting,
    List<AiProfile>? profiles,
  }) {
    return AppSettings(
      provider: provider ?? this.provider,
      anthropicKey: anthropicKey ?? this.anthropicKey,
      geminiKey: geminiKey ?? this.geminiKey,
      anthropicModel: anthropicModel ?? this.anthropicModel,
      geminiModel: geminiModel ?? this.geminiModel,
      omnirouteUrl: omnirouteUrl ?? this.omnirouteUrl,
      omnirouteKey: omnirouteKey ?? this.omnirouteKey,
      omnirouteModel: omnirouteModel ?? this.omnirouteModel,
      githubToken: githubToken ?? this.githubToken,
      githubExtraTokens: githubExtraTokens ?? this.githubExtraTokens,
      gitlabToken: gitlabToken ?? this.gitlabToken,
      circleToken: circleToken ?? this.circleToken,
      pcUrl: pcUrl ?? this.pcUrl,
      pcToken: pcToken ?? this.pcToken,
      allowedBuilders: allowedBuilders ?? this.allowedBuilders,
      pcFirst: pcFirst ?? this.pcFirst,
      cmToken: cmToken ?? this.cmToken,
      cmAppId: cmAppId ?? this.cmAppId,
      cmRepo: cmRepo ?? this.cmRepo,
      cmFirst: cmFirst ?? this.cmFirst,
      preferGitLab: preferGitLab ?? this.preferGitLab,
      circleOnly: circleOnly ?? this.circleOnly,
      autoRefreshModels: autoRefreshModels ?? this.autoRefreshModels,
      modelsRefreshedAt: modelsRefreshedAt ?? this.modelsRefreshedAt,
      netlifyToken: netlifyToken ?? this.netlifyToken,
      privateRepos: privateRepos ?? this.privateRepos,
      autoSaveZip: autoSaveZip ?? this.autoSaveZip,
      autoFix: autoFix ?? this.autoFix,
      maxFixAttempts: maxFixAttempts ?? this.maxFixAttempts,
      publishWebToPages: publishWebToPages ?? this.publishWebToPages,
      defaultTarget: defaultTarget ?? this.defaultTarget,
      backgroundMode: backgroundMode ?? this.backgroundMode,
      autoRebuildOnEdit: autoRebuildOnEdit ?? this.autoRebuildOnEdit,
      smartRouting: smartRouting ?? this.smartRouting,
      profiles: profiles ?? this.profiles,
    );
  }
}
