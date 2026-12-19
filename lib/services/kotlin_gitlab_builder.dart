import 'gradle_wrapper_jar.dart';
import '../core/errors.dart';
import '../models/project_file.dart';
import 'aistudio_import.dart';
import 'gitlab_builder.dart';
import 'stable_debug_key.dart';

/// نتيجة محاولة البناء على GitLab: إمّا نتيجة (نجاح أو خطأ في الكود)، أو سبب تعذّر البناء
/// (حساب/حصة/مشغّل) فيصلح التحويل إلى بنّاء آخر.
class KotlinCloudOutcome {
  const KotlinCloudOutcome.result(this.result) : unavailableReason = null;
  const KotlinCloudOutcome.unavailable(this.unavailableReason) : result = null;

  final AiStudioBuildResult? result;
  final String? unavailableReason;
}

/// يبني مشروع أندرويد Kotlin (من AI Studio) على GitLab CI بدل GitHub.
/// مشروع GitLab الخاص يُسمّى باسم ثابت مشتق من معرّف المشروع، فيُعاد استخدامه في كل بناء.
class KotlinGitLabBuilder {
  KotlinGitLabBuilder(this.gitlab);

  final GitLabBuilder gitlab;

  static String slugFor(String projectId) {
    var s = projectId.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    if (s.length > 40) s = s.substring(0, 40);
    return s.isEmpty ? 'kotlin-app' : 'kt-$s';
  }

  static String ciYaml() => _ci;

  /// هل يبدو الفشل خطأً في كود المشروع (يصلح معه الإصلاح الذاتي)؟ أخطاء البيئة (SDK/ترخيص/شبكة) لا تُعدّ منه.
  static bool looksLikeProjectError(String log) {
    const envMarkers = [
      'Failed to install the following Android SDK packages',
      'licences have not been accepted',
      'licenses have not been accepted',
      'SDK location not found',
      'Could not GET',
      'Could not HEAD',
      'Could not resolve',
      'Read timed out',
      'Connection reset',
      'No space left on device',
      'java.lang.OutOfMemoryError',
      'Daemon will be stopped',
    ];
    for (final m in envMarkers) {
      if (log.contains(m)) return false;
    }
    if (RegExp(r'^e: ', multiLine: true).hasMatch(log)) return true;
    if (RegExp(r'\.java:\d+: error').hasMatch(log)) return true;
    return log.contains('Execution failed for task') || log.contains('FAILURE: Build failed');
  }

  Future<KotlinCloudOutcome> build(
    List<ProjectFile> files, {
    required String projectId,
    required void Function(String message) onStatus,
  }) async {
    try {
      onStatus('التحقق من حساب GitLab…');
      final user = await gitlab.currentUser();
      final slug = slugFor(projectId);
      GitLabProject project;
      try {
        project = await gitlab.projectByPath('$user/$slug');
      } on ApiException catch (e) {
        if (e.statusCode != 404) rethrow;
        onStatus('إنشاء مشروع GitLab خاص…');
        project = await gitlab.createProject(slug);
      }

      final all = <ProjectFile>[
        for (final f in GradleWrapperJar.inject(StableDebugKey.inject(files)))
          if (f.path != '.gitlab-ci.yml') f,
        ProjectFile.text('.gitlab-ci.yml', _ci),
      ];
      onStatus('رفع ${all.length} ملف إلى GitLab…');
      await gitlab.pushFiles(
        project,
        all,
        'Kotlin build',
        onProgress: (d, t) => onStatus('رفع الملفات إلى GitLab $d / $t'),
      );

      final res = await gitlab.buildAndWait(
        project,
        onStatus: (st, sec) => onStatus(
          st == 'running' ? 'البناء على GitLab ($sec ثانية)…' : 'في انتظار GitLab ($st، $sec ثانية)…',
        ),
      );
      if (!res.success) {
        if (res.infra) return KotlinCloudOutcome.unavailable(res.message);
        final log = res.log;
        final shortLog = log.length > 6000 ? log.substring(log.length - 6000) : log;
        if (!looksLikeProjectError(log)) {
          // الفشل من تجهيز البيئة (أدوات/SDK/شبكة) وليس من كود المشروع: لا نُشغّل الإصلاح الذاتي، ونحوّل لبنّاء آخر.
          return KotlinCloudOutcome.unavailable('فشل تجهيز بيئة البناء على GitLab (وليس خطأً في كود مشروعك):\n$shortLog');
        }
        return KotlinCloudOutcome.result(
          AiStudioBuildResult(
            success: false,
            repo: null,
            runUrl: res.pipelineUrl,
            error: 'فشل البناء على GitLab:\n$shortLog',
            codeError: true,
            builtOn: 'gitlab',
          ),
        );
      }
      final jobId = res.jobId;
      if (jobId == null) {
        return const KotlinCloudOutcome.unavailable('نجح البناء على GitLab لكن تعذر تحديد المهمة لتنزيل الـ APK.');
      }
      onStatus('تنزيل الـ APK من GitLab…');
      final zip = await gitlab.downloadArtifactZip(project, jobId);
      final bins = AiStudioImporter.extractBinaries(zip);
      if (bins.isEmpty) {
        return KotlinCloudOutcome.result(
          AiStudioBuildResult(
            success: false,
            repo: null,
            runUrl: res.pipelineUrl,
            error: 'نجح البناء على GitLab لكن لم أجد ملف APK بين المخرجات.',
            builtOn: 'gitlab',
          ),
        );
      }
      return KotlinCloudOutcome.result(
        AiStudioBuildResult(success: true, repo: null, runUrl: res.pipelineUrl, binaries: bins, builtOn: 'gitlab'),
      );
    } on CancelledException {
      rethrow;
    } on FactoryException catch (e) {
      return KotlinCloudOutcome.unavailable(e.message);
    }
  }

  static const String _ci = r'''
# Generated by AI App Factory (GitLab Kotlin builder)
stages: [build]
build_apk:
  stage: build
  image: eclipse-temurin:21-jdk
  timeout: 50 minutes
  variables:
    GIT_DEPTH: "1"
    GRADLE_USER_HOME: "$CI_PROJECT_DIR/.gradle-home"
    GRADLE_OPTS: "-Dorg.gradle.daemon=false -Dorg.gradle.jvmargs=-Xmx3g"
    ANDROID_HOME: "$CI_PROJECT_DIR/.android-sdk"
    ANDROID_SDK_ROOT: "$CI_PROJECT_DIR/.android-sdk"
  cache:
    key: "gradle-$CI_PROJECT_ID"
    paths:
      - .gradle-home/caches
      - .gradle-home/wrapper
  script:
    - |
      set -e
      echo '##### Install tools'
      apt-get update -qq
      apt-get install -y -qq unzip curl >/dev/null
      java -version
      echo '##### Android SDK'
      mkdir -p "$ANDROID_HOME/cmdline-tools"
      curl -fsSL -o /tmp/cmdline-tools.zip https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
      unzip -q /tmp/cmdline-tools.zip -d "$ANDROID_HOME/cmdline-tools"
      mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
      yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses >/dev/null || true
      echo "sdk.dir=$ANDROID_HOME" > local.properties
      echo '##### Debug keystore'
      if [ -f debug.keystore.base64 ]; then
        base64 -d debug.keystore.base64 > debug.keystore
      elif [ ! -f debug.keystore ]; then
        keytool -genkeypair -v -keystore debug.keystore -storepass android -alias androiddebugkey -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug,O=Android,C=US"
      fi
      echo '##### Build debug APK'
      if [ -f gradlew ]; then
        chmod +x gradlew
        ./gradlew :app:assembleDebug --no-daemon --stacktrace
      else
        java -cp gradle/wrapper/gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain :app:assembleDebug --no-daemon --stacktrace
      fi
  artifacts:
    paths:
      - app/build/outputs/apk/debug/*.apk
    expire_in: 1 day
    when: on_success
''';
}
