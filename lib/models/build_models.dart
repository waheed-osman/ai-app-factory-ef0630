/// نوع البناء المطلوب من المستخدم.
enum BuildTarget { apk, web, both, aab, zip, windows }

extension BuildTargetX on BuildTarget {
  String get label {
    switch (this) {
      case BuildTarget.apk:
        return 'APK أندرويد';
      case BuildTarget.web:
        return 'نسخة ويب';
      case BuildTarget.both:
        return 'APK + ويب';
      case BuildTarget.aab:
        return 'Google Play (AAB)';
      case BuildTarget.zip:
        return 'مشروع ZIP فقط (بدون بناء)';
      case BuildTarget.windows:
        return 'ويندوز (برنامج للكمبيوتر)';
    }
  }

  /// لا بناء ولا GitHub: يُجهَّز المشروع ويُصدَّر ZIP لتبنيه أنت على الكمبيوتر.
  bool get isZipOnly => this == BuildTarget.zip;

  bool get hasApk => this == BuildTarget.apk || this == BuildTarget.both;

  bool get hasWeb => this == BuildTarget.web || this == BuildTarget.both;

  bool get hasAab => this == BuildTarget.aab;

  bool get hasWindows => this == BuildTarget.windows;

  List<SingleTarget> get singles => <SingleTarget>[
        if (hasApk) SingleTarget.apk,
        if (hasAab) SingleTarget.aab,
        if (hasWeb) SingleTarget.web,
        if (hasWindows) SingleTarget.windows,
      ];

  static BuildTarget fromName(String? name) {
    for (final t in BuildTarget.values) {
      if (t.name == name) return t;
    }
    return BuildTarget.apk;
  }
}

/// منصة بناء واحدة (لكل منصة ملف workflow و Artifact مستقل).
enum SingleTarget { apk, web, aab, windows }

extension SingleTargetX on SingleTarget {
  String get label => this == SingleTarget.apk
      ? 'APK أندرويد'
      : (this == SingleTarget.aab ? 'Google Play (AAB)' : (this == SingleTarget.windows ? 'نسخة ويندوز' : 'نسخة ويب'));

  String get workflowFile => this == SingleTarget.apk
      ? 'build_apk.yml'
      : (this == SingleTarget.aab ? 'build_aab.yml' : (this == SingleTarget.windows ? 'build_windows.yml' : 'build_web.yml'));

  String get artifactName => this == SingleTarget.apk ? 'apk' : (this == SingleTarget.aab ? 'aab' : (this == SingleTarget.windows ? 'windows' : 'web'));

  /// امتداد ملف الناتج النهائي.
  String get fileExt => this == SingleTarget.aab ? 'aab' : (this == SingleTarget.apk ? 'apk' : 'zip');

  /// هل الهدف حزمة أندرويد (APK أو AAB)؟
  bool get isAndroid => this == SingleTarget.apk || this == SingleTarget.aab;
}

/// حالة البناء كما تُعرض للمستخدم.
enum BuildStatus { pending, queued, inProgress, success, failure, cancelled }

extension BuildStatusX on BuildStatus {
  String get label {
    switch (this) {
      case BuildStatus.pending:
        return 'في الانتظار';
      case BuildStatus.queued:
        return 'في الطابور';
      case BuildStatus.inProgress:
        return 'قيد التنفيذ';
      case BuildStatus.success:
        return 'نجح';
      case BuildStatus.failure:
        return 'فشل';
      case BuildStatus.cancelled:
        return 'أُلغي';
    }
  }

  bool get isFinished =>
      this == BuildStatus.success ||
      this == BuildStatus.failure ||
      this == BuildStatus.cancelled;
}

/// حالة بناء منصة واحدة.
class TargetBuild {
  const TargetBuild({
    required this.target,
    this.status = BuildStatus.pending,
    this.attempt = 1,
    this.runId,
    this.runUrl,
    this.artifactId,
    this.artifactSize,
    this.pagesUrl,
    this.note,
    this.provider = 'github',
  });

  final SingleTarget target;
  final BuildStatus status;
  final int attempt;
  final int? runId;
  final String? runUrl;
  final int? artifactId;
  final int? artifactSize;
  final String? pagesUrl;
  final String? note;

  /// github | gitlab (أين بُني الملف).
  final String provider;

  /// البناء تم خارج GitHub (GitLab أو CircleCI): الـ APK محفوظ محلياً وليس Artifact في GitHub.
  bool get isGitlab => provider == 'gitlab' || provider == 'circleci' || provider == 'pc' || provider == 'codemagic';

  bool get hasArtifact => artifactId != null;

  TargetBuild copyWith({
    BuildStatus? status,
    int? attempt,
    int? runId,
    String? runUrl,
    int? artifactId,
    int? artifactSize,
    String? pagesUrl,
    String? note,
    String? provider,
  }) {
    return TargetBuild(
      target: target,
      status: status ?? this.status,
      attempt: attempt ?? this.attempt,
      runId: runId ?? this.runId,
      runUrl: runUrl ?? this.runUrl,
      artifactId: artifactId ?? this.artifactId,
      artifactSize: artifactSize ?? this.artifactSize,
      pagesUrl: pagesUrl ?? this.pagesUrl,
      note: note ?? this.note,
      provider: provider ?? this.provider,
    );
  }
}

/// مراحل خط الإنتاج.
enum PipelineStage {
  preparing,
  generating,
  validating,
  creatingRepo,
  uploading,
  building,
  fixing,
  done,
  failed,
}

extension PipelineStageX on PipelineStage {
  String get label {
    switch (this) {
      case PipelineStage.preparing:
        return 'تجهيز المشروع';
      case PipelineStage.generating:
        return 'توليد الكود بالذكاء الاصطناعي';
      case PipelineStage.validating:
        return 'فحص المشروع';
      case PipelineStage.creatingRepo:
        return 'إنشاء مستودع GitHub';
      case PipelineStage.uploading:
        return 'رفع الملفات إلى GitHub';
      case PipelineStage.building:
        return 'البناء على GitHub Actions';
      case PipelineStage.fixing:
        return 'الإصلاح الذاتي';
      case PipelineStage.done:
        return 'اكتمل';
      case PipelineStage.failed:
        return 'فشل';
    }
  }
}
