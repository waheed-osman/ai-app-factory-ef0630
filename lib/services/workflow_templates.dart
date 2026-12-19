import '../models/build_models.dart';

/// قوالب ملفات GitHub Actions.
/// كل منصة لها ملف مستقل ويُشغَّل يدوياً (workflow_dispatch) من التطبيق،
/// حتى لا يتكرر التشغيل عند كل دفع (push).
class WorkflowTemplates {
  WorkflowTemplates._();

  static const String apkPath = '.github/workflows/build_apk.yml';
  static const String webPath = '.github/workflows/build_web.yml';
  static const String aabPath = '.github/workflows/build_aab.yml';
  static const String windowsPath = '.github/workflows/build_windows.yml';

  /// توقيع ثابت لكل التطبيقات المصنَّعة: يجعل أي نسخة جديدة تُثبَّت فوق السابقة (كالتحديث من Google Play).
  static const String autoScriptPath = 'tool/auto_android.py';

  /// إعداد أندرويد تلقائي حسب الحزم الموجودة في pubspec (أذونات، minSdk، desugaring...).
  static const String autoScript = r'''
import os
import re

# Package-aware Android setup (idempotent, never fails the build): permissions, minSdk, desugaring, FragmentActivity.
MANIFEST = "android/app/src/main/AndroidManifest.xml"


def read(path):
    return open(path, encoding="utf-8").read() if os.path.exists(path) else ""


PUB = read("pubspec.yaml")


def has(*names):
    return any(re.search(r"^\s{2}%s\s*:" % re.escape(n), PUB, re.M) for n in names)


PERMS = []
FEATURES = []
QUERIES = []

if has("image_picker", "file_picker", "photo_manager", "wechat_assets_picker", "image_gallery_saver", "gal"):
    PERMS += [
        '<uses-permission android:name="android.permission.READ_MEDIA_IMAGES"/>',
        '<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>',
    ]
if has("file_picker"):
    PERMS += ['<uses-permission android:name="android.permission.READ_MEDIA_VIDEO"/>',
              '<uses-permission android:name="android.permission.READ_MEDIA_AUDIO"/>']
if has("image_picker", "camera", "mobile_scanner", "qr_code_scanner"):
    PERMS += ['<uses-permission android:name="android.permission.CAMERA"/>']
    FEATURES += ['<uses-feature android:name="android.hardware.camera" android:required="false"/>',
                 '<uses-feature android:name="android.hardware.camera.autofocus" android:required="false"/>']
if has("flutter_local_notifications", "awesome_notifications", "firebase_messaging"):
    PERMS += ['<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>',
              '<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>',
              '<uses-permission android:name="android.permission.VIBRATE"/>']
if has("local_auth"):
    PERMS += ['<uses-permission android:name="android.permission.USE_BIOMETRIC"/>']
if has("geolocator", "location"):
    PERMS += ['<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>',
              '<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>']
if has("record", "speech_to_text", "flutter_sound"):
    PERMS += ['<uses-permission android:name="android.permission.RECORD_AUDIO"/>']
if has("connectivity_plus", "internet_connection_checker", "http", "dio"):
    PERMS += ['<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>']
if has("url_launcher", "open_filex", "open_file", "share_plus", "printing"):
    QUERIES += ['<intent><action android:name="android.intent.action.VIEW"/><data android:scheme="https"/></intent>',
                '<intent><action android:name="android.intent.action.VIEW"/><data android:scheme="http"/></intent>',
                '<intent><action android:name="android.intent.action.VIEW"/><data android:scheme="tel"/></intent>',
                '<intent><action android:name="android.intent.action.VIEW"/><data android:scheme="mailto"/></intent>',
                '<intent><action android:name="android.intent.action.SEND"/><data android:mimeType="*/*"/></intent>']


def patch_manifest():
    text = read(MANIFEST)
    if not text:
        return
    add = []
    for tag in PERMS + FEATURES:
        key = re.search(r'android:name="([^"]+)"', tag).group(1)
        if key not in text:
            add.append(tag)
    if add:
        text = re.sub(r"(<manifest[^>]*>)", lambda m: m.group(1) + "".join("\n    " + t for t in add), text, count=1)
    if QUERIES and "<queries>" not in text:
        block = "\n    <queries>\n" + "".join("        " + q + "\n" for q in QUERIES) + "    </queries>"
        text = text.replace("</manifest>", block + "\n</manifest>", 1)
    open(MANIFEST, "w", encoding="utf-8").write(text)
    print("auto_android: manifest +%d tags" % len(add))


def patch_gradle():
    for name in ("android/app/build.gradle.kts", "android/app/build.gradle"):
        g = read(name)
        if not g:
            continue
        kts = name.endswith(".kts")
        changed = False
        m = re.search(r"minSdk(?:Version)?\s*=?\s*(\d+)", g)
        if m and int(m.group(1)) < 23:
            g = g[:m.start(1)] + "23" + g[m.end(1):]
            changed = True
        if "checkReleaseBuilds" not in g and not re.search(r"\blint\s*\{", g):
            lint = ("lint {\n        checkReleaseBuilds = false\n        abortOnError = false\n    }" if kts
                    else "lint {\n        checkReleaseBuilds false\n        abortOnError false\n    }")
            g2 = re.sub(r"(\nandroid\s*\{)", lambda mm: mm.group(1) + "\n    " + lint, g, count=1)
            if g2 != g:
                g = g2
                changed = True
        if has("flutter_local_notifications") and "coreLibraryDesugaring" not in g:
            flag = "isCoreLibraryDesugaringEnabled = true" if kts else "coreLibraryDesugaringEnabled true"
            if re.search(r"compileOptions\s*\{", g):
                g = re.sub(r"(compileOptions\s*\{)", lambda mm: mm.group(1) + "\n        " + flag, g, count=1)
                dep = 'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")' if kts else "coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'"
                g += "\n\ndependencies {\n    " + dep + "\n}\n"
                changed = True
        if changed:
            open(name, "w", encoding="utf-8").write(g)
            print("auto_android: patched", name)
        break


def patch_activity():
    if not has("local_auth"):
        return
    for root, _, files in os.walk("android/app/src/main"):
        for f in files:
            if f == "MainActivity.kt":
                p = os.path.join(root, f)
                t = read(p)
                if "FlutterFragmentActivity" not in t:
                    t = t.replace("io.flutter.embedding.android.FlutterActivity", "io.flutter.embedding.android.FlutterFragmentActivity")
                    t = re.sub(r":\s*FlutterActivity\(\)", ": FlutterFragmentActivity()", t)
                    open(p, "w", encoding="utf-8").write(t)
                    print("auto_android: FragmentActivity", p)


def patch_app_id():
    # Final Play application ID from tool/app_id.txt (optional). The Kotlin/Java namespace is left untouched.
    new = read("tool/app_id.txt").strip()
    if not new:
        return
    if not re.match(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$", new):
        print("auto_android: invalid tool/app_id.txt, ignored")
        return
    for name in ("android/app/build.gradle.kts", "android/app/build.gradle"):
        g = read(name)
        if not g:
            continue
        g2 = re.sub(r'applicationId(\s*=)?\s*"[^"]*"', lambda mm: 'applicationId' + (mm.group(1) or '') + ' "' + new + '"', g, count=1)
        if g2 != g:
            open(name, "w", encoding="utf-8").write(g2)
            print("auto_android: applicationId =", new)
        break


for step in (patch_manifest, patch_gradle, patch_activity, patch_app_id):
    try:
        step()
    except Exception as e:  # never break the build
        print("auto_android: skipped", step.__name__, e)
''';

  static const String signScriptPath = 'tool/sign_android.py';
  static const String keystorePath = 'tool/factory.keystore';

  static const String signScript = r'''
import os

KS = "tool/factory.keystore"
if not os.path.exists(KS):
    raise SystemExit("no keystore: skipping fixed signing")
KTS = """
android {
    signingConfigs {
        create("factory") {
            storeFile = file("../../tool/factory.keystore")
            storePassword = "factory123"
            keyAlias = "factory"
            keyPassword = "factory123"
        }
    }
    buildTypes {
        getByName("release") {
            signingConfig = signingConfigs.getByName("factory")
        }
    }
}
"""
GROOVY = """
android {
    signingConfigs {
        factory {
            storeFile file("../../tool/factory.keystore")
            storePassword "factory123"
            keyAlias "factory"
            keyPassword "factory123"
        }
    }
    buildTypes {
        release {
            signingConfig signingConfigs.factory
        }
    }
}
"""
for name, block in (("android/app/build.gradle.kts", KTS), ("android/app/build.gradle", GROOVY)):
    if not os.path.exists(name):
        continue
    g = open(name, encoding="utf-8").read()
    if "factory.keystore" not in g:
        open(name, "w", encoding="utf-8").write(g + block)
        print("fixed signing key applied to", name)
    break
''';

  static String pathFor(SingleTarget t) =>
      t == SingleTarget.apk ? apkPath : (t == SingleTarget.aab ? aabPath : (t == SingleTarget.windows ? windowsPath : webPath));

  static String forTarget(
    SingleTarget t, {
    required String projectName,
    required String repoName,
    bool strictTests = false,
    bool publishPages = true,
  }) {
    if (t == SingleTarget.aab) return apk(projectName: projectName, strictTests: strictTests, aab: true);
    if (t == SingleTarget.windows) return windows(projectName: projectName);
    return t == SingleTarget.apk
        ? apk(projectName: projectName, strictTests: strictTests)
        : web(
            projectName: projectName,
            repoName: repoName,
            strictTests: strictTests,
            publishPages: publishPages,
          );
  }

  static String apk({required String projectName, bool strictTests = false, bool aab = false}) {
    var t = _apkTemplate
        .replaceAll('__PROJECT_NAME__', projectName)
        .replaceAll(
          '__TEST_CONTINUE__',
          strictTests ? '' : '        continue-on-error: true',
        );
    if (aab) t = _toAab(t);
    return t;
  }

  static String windows({required String projectName}) =>
      _windowsTemplate.replaceAll('__PROJECT_NAME__', projectName);

  static String web({
    required String projectName,
    required String repoName,
    bool strictTests = false,
    bool publishPages = true,
  }) {
    final baseHref = publishPages ? '/$repoName/' : '/';
    final deploy = publishPages ? _pagesDeployStep : '';
    return _webTemplate
        .replaceAll('__PROJECT_NAME__', projectName)
        .replaceAll('__BASE_HREF__', baseHref)
        .replaceAll('__PAGES_STEP__', deploy)
        .replaceAll(
          '__TEST_CONTINUE__',
          strictTests ? '' : '        continue-on-error: true',
        );
  }

  // ---------------------------------------------------------------- GitLab

  static const String gitlabCiPath = '.gitlab-ci.yml';

  /// نفس خطوات بناء GitHub لكن بصيغة GitLab CI (تُشتق منها فلا تختلف النسختان).
  static String gitlabApk({required String projectName, bool strictTests = false, bool aab = false}) {
    final src = apk(projectName: projectName, strictTests: strictTests, aab: aab).split('\n');
    final steps = <String>[];
    var i = 0;
    while (i < src.length) {
      final line = src[i];
      if (!line.startsWith('      - name: ')) {
        i++;
        continue;
      }
      final name = line.substring('      - name: '.length).replaceAll("'", '').trim();
      i++;
      final body = <String>[];
      var isRun = false;
      var multi = false;
      var lenient = false;
      String? single;
      while (i < src.length && !src[i].startsWith('      - name: ')) {
        final l = src[i];
        if (l.startsWith('        run: |')) {
          isRun = true;
          multi = true;
        } else if (l.startsWith('        run: ')) {
          isRun = true;
          single = l.substring('        run: '.length);
        } else if (l.trim() == 'continue-on-error: true') {
          lenient = true;
        } else if (multi && (l.startsWith('          ') || l.trim().isEmpty)) {
          body.add(l.length >= 10 ? l.substring(10) : '');
        } else if (l.startsWith('jobs:') || l.startsWith('  ')) {
          // سطور أخرى (with/uses ...) تُهمل
        }
        i++;
      }
      if (!isRun) continue;
      final cmd = multi ? body.join('\n').trimRight() : (single ?? '');
      // فحص Analyze يوقف البناء مبكراً على GitLab (دقائق محدودة): أخطاء فقط، بلا تحذيرات.
      final tail = (lenient && !multi && !name.startsWith('Analyze')) ? ' || true' : '';
      final block = StringBuffer()
        ..writeln("echo '##### $name'")
        ..write(cmd)
        ..write(tail);
      steps.add(block.toString());
      // بعد إنشاء ملفات أندرويد نخفّف ذاكرة Gradle لتناسب مشغّل GitLab المجاني.
      if (name.startsWith('Generate Android platform files')) {
        steps.add(
            "echo '##### Tune Gradle memory'\nif [ -f android/gradle.properties ]; then sed -i 's/-Xmx[0-9A-Za-z]*/-Xmx3g/; s/-XX:MaxMetaspaceSize=[0-9A-Za-z]*/-XX:MaxMetaspaceSize=1g/' android/gradle.properties; fi");
      }
    }
    final out = StringBuffer()
      ..writeln('# Generated by AI App Factory (GitLab backup builder)')
      ..writeln('stages: [build]')
      ..writeln('build_apk:')
      ..writeln('  stage: build')
      ..writeln('  image: ghcr.io/cirruslabs/flutter:stable')
      ..writeln('  timeout: 50 minutes')
      ..writeln('  variables:')
      ..writeln('    GRADLE_OPTS: "-Dorg.gradle.daemon=false"')
      ..writeln('    GIT_DEPTH: "1"')
      ..writeln('  before_script:')
      ..writeln('    - |')
      ..writeln('      git config --global --add safe.directory "*" || true')
      ..writeln('      command -v python3 >/dev/null 2>&1 || (apt-get update -qq && apt-get install -y -qq python3)')
      ..writeln('  script:');
    for (final st in steps) {
      out.writeln('    - |');
      for (final l in st.split('\n')) {
        out.writeln(l.isEmpty ? '' : '      $l');
      }
    }
    out
      ..writeln('  artifacts:')
      ..writeln('    paths:')
      ..writeln('      - build/app/outputs/flutter-apk/app-release.apk')
      ..writeln('    expire_in: 30 days')
      ..writeln('    when: on_success');
    return out.toString();
  }

  static const String circleCiPath = '.circleci/config.yml';

  /// خطوات GitLab نفسها بصيغة CircleCI (مشتقة منها فلا تختلف النسخ).
  static String circleApk({required String projectName, bool strictTests = false}) {
    final lines = gitlabApk(projectName: projectName, strictTests: strictTests).split('\n');
    final cmd = StringBuffer();
    var inScript = false;
    for (final l in lines) {
      if (l == '  script:') {
        inScript = true;
        continue;
      }
      if (!inScript) continue;
      if (l.startsWith('  artifacts:')) break;
      if (l == '    - |') continue;
      if (l.startsWith('      ')) {
        cmd.writeln(l.substring(6));
      } else if (l.trim().isEmpty) {
        cmd.writeln();
      }
    }
    final out = StringBuffer()
      ..writeln('# Generated by AI App Factory (CircleCI backup builder)')
      ..writeln('version: 2.1')
      ..writeln('jobs:')
      ..writeln('  build_apk:')
      ..writeln('    docker:')
      ..writeln('      - image: ghcr.io/cirruslabs/flutter:stable')
      ..writeln('    environment:')
      ..writeln('      GRADLE_OPTS: "-Dorg.gradle.daemon=false"')
      ..writeln('    steps:')
      ..writeln('      - checkout')
      ..writeln('      - run:')
      ..writeln('          name: Prepare')
      ..writeln('          command: |')
      ..writeln('            git config --global --add safe.directory "*" || true')
      ..writeln('            command -v python3 >/dev/null 2>&1 || (apt-get update -qq && apt-get install -y -qq python3)')
      ..writeln('      - run:')
      ..writeln('          name: Build APK')
      ..writeln('          no_output_timeout: 40m')
      ..writeln('          command: |');
    for (final raw in cmd.toString().split('\n')) {
      // في CircleCI 2.1 الرمز << يُعدّ معاملاً ويجب تهريبه (heredoc مثل <<'PY').
      final l = raw.replaceAll('<<', r'\<<');
      out.writeln(l.isEmpty ? '' : '            $l');
    }
    out
      ..writeln('      - store_artifacts:')
      ..writeln('          path: build/app/outputs/flutter-apk/app-release.apk')
      ..writeln('          destination: app-release.apk')
      ..writeln('workflows:')
      ..writeln('  build:')
      ..writeln('    jobs:')
      ..writeln('      - build_apk');
    return out.toString();
  }

  static const String codemagicPath = 'codemagic.yaml';

  /// يحوّل قالب بناء APK إلى قالب AAB (حزمة Google Play).
  static String _toAab(String t) => t
      .replaceAll('flutter build apk --release', 'flutter build appbundle --release')
      .replaceAll('name: Build Flutter APK', 'name: Build Flutter AAB')
      .replaceAll('Build release APK', 'Build release AAB')
      .replaceAll('Upload APK', 'Upload AAB')
      .replaceAll('          name: apk\n', '          name: aab\n')
      .replaceAll('build/app/outputs/flutter-apk/app-release.apk', 'build/app/outputs/bundle/release/app-release.aab')
      .replaceAll('destination: app-release.apk', 'destination: app-release.aab');

  /// خطوات GitLab نفسها بصيغة Codemagic (ماك M2 المجاني؛ يلزم GNU sed لأن sed على ماك مختلف).
  static String codemagicApk({required String projectName, bool strictTests = false, bool aab = false}) {
    final lines = gitlabApk(projectName: projectName, strictTests: strictTests, aab: aab).split('\n');
    final cmd = StringBuffer();
    var inScript = false;
    for (final l in lines) {
      if (l == '  script:') {
        inScript = true;
        continue;
      }
      if (!inScript) continue;
      if (l.startsWith('  artifacts:')) break;
      if (l == '    - |') continue;
      if (l.startsWith('      ')) {
        cmd.writeln(l.substring(6));
      } else if (l.trim().isEmpty) {
        cmd.writeln();
      }
    }
    var cmdText = cmd.toString();
    if (aab) {
      // نبني APK للتجربة على الهاتف ثم AAB للنشر في نفس التشغيل.
      cmdText = cmdText.replaceAllMapped(
        RegExp(r'flutter build appbundle --release([^\n]*)'),
        (m) => 'flutter build apk --release${m[1]} && flutter build appbundle --release${m[1]}',
      );
    }
    final out = StringBuffer()
      ..writeln('# Generated by AI App Factory (Codemagic builder)')
      ..writeln('workflows:')
      ..writeln('  apk:')
      ..writeln('    name: Build APK')
      ..writeln('    instance_type: mac_mini_m2')
      ..writeln('    max_build_duration: 60')
      ..writeln('    environment:')
      ..writeln('      flutter: stable')
      ..writeln('      java: 17')
      ..writeln('    scripts:')
      ..writeln('      - name: GNU sed')
      ..writeln('        script: |')
      ..writeln('          brew install gnu-sed')
      ..writeln(r'          echo "PATH=$(brew --prefix gnu-sed)/libexec/gnubin:$PATH" >> $CM_ENV')
      ..writeln('      - name: Build APK')
      ..writeln('        script: |')
      ..writeln(r'          cd "$CM_BUILD_DIR"')
      ..writeln('          git config --global --add safe.directory "*" || true')
      ..writeln("          cat > cm_inner.sh <<'CM_EOF_'");
    for (final l in cmdText.split('\n')) {
      out.writeln(l.isEmpty ? '' : '          $l');
    }
    // نحفظ سجل البناء في ملف ونُنهي الخطوة بنجاح دائماً: الـ API لا يعطي نص السجل،
    // فيُرفع build_log.txt كناتج ويقرؤه المصنع عند الفشل (لا يوجد APK = فشل).
    out
      ..writeln('          CM_EOF_')
      ..writeln('          bash cm_inner.sh > cm_build.log 2>&1')
      ..writeln(r'          RC=$?')
      ..writeln('          tail -n 60 cm_build.log || true')
      ..writeln('          tail -c 100000 cm_build.log > build_log.txt || true')
      ..writeln(r'          echo "exit=$RC" >> build_log.txt')
      ..writeln('          exit 0')
      ..writeln('    artifacts:')
      ..writeln('      - build/app/outputs/flutter-apk/*.apk')
      ..writeln(aab ? '      - build/app/outputs/bundle/release/*.aab' : '      - build/app/outputs/**/*.apk')
      ..writeln('      - build_log.txt');
    return out.toString();
  }

  static const String _apkTemplate = r'''
name: Build Flutter APK
on:
  workflow_dispatch:
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 40
    steps:
      - name: Checkout
        uses: actions/checkout@v4
      - name: Setup Java
        uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: "17"
      - name: Setup Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Generate Android platform files
        run: |
          HAD_WIDGET_TEST=0
          if [ -f test/widget_test.dart ]; then HAD_WIDGET_TEST=1; fi
          flutter create . --platforms=android --project-name __PROJECT_NAME__ --org com.example
          if [ "$HAD_WIDGET_TEST" = "0" ]; then rm -f test/widget_test.dart; fi
      - name: Allow internet access in release builds
        run: |
          python3 - <<'PY'
          import re
          path = "android/app/src/main/AndroidManifest.xml"
          text = open(path, encoding="utf-8").read()
          if "android.permission.INTERNET" not in text:
              tag = '<uses-permission android:name="android.permission.INTERNET"/>'
              text = re.sub(r"(<manifest[^>]*>)", lambda m: m.group(1) + "\n    " + tag, text, count=1)
          open(path, "w", encoding="utf-8").write(text)
          PY
      - name: App display name (from tool/app_label.txt if present)
        run: |
          if [ -f tool/app_label.txt ]; then
            LABEL=$(cat tool/app_label.txt | tr -d '\r\n')
            sed -i "s|android:label=\"[^\"]*\"|android:label=\"$LABEL\"|" android/app/src/main/AndroidManifest.xml
          fi
      - name: Project Android setup (only if the project provides it)
        run: if [ -f tool/setup_android.py ]; then python3 tool/setup_android.py; else echo "none"; fi
      - name: Auto Android setup by packages (permissions, minSdk, desugaring)
        run: if [ -f tool/auto_android.py ]; then python3 tool/auto_android.py || true; else echo "none"; fi
      - name: Raise compileSdk of older plugins (fixes AAR metadata errors)
        run: |
          python3 - <<'PY'
          import os, re
          GROOVY = """
          subprojects {
              afterEvaluate { p ->
                  try {
                      if (p.hasProperty('android') && p.android.hasProperty('compileSdk')) {
                          def cur = p.android.compileSdk
                          if (cur != null && cur < 36) { p.android.compileSdk = 36 }
                      }
                  } catch (Throwable t) { }
              }
          }
          """
          KTS = """
          subprojects {
              afterEvaluate {
                  try {
                      val ext = extensions.findByName("android")
                      if (ext != null) {
                          val get = ext.javaClass.methods.firstOrNull { it.name == "getCompileSdk" && it.parameterCount == 0 }
                          val set = ext.javaClass.methods.firstOrNull { it.name == "setCompileSdk" && it.parameterCount == 1 }
                          val cur = get?.invoke(ext) as? Int
                          if (cur != null && cur < 36 && set != null) set.invoke(ext, 36)
                      }
                  } catch (t: Throwable) { }
              }
          }
          """
          for path, block in (("android/build.gradle.kts", KTS), ("android/build.gradle", GROOVY)):
              if not os.path.exists(path):
                  continue
              text = open(path, encoding="utf-8").read()
              if "getCompileSdk" in text or "cur < 36" in text:
                  continue
              m = re.search(r"^(subprojects\s*\{|rootProject\.|val newBuildDir|buildDir)", text, re.M)
              text = text[:m.start()] + block.lstrip("\n") + "\n" + text[m.start():] if m else text + "\n" + block
              open(path, "w", encoding="utf-8").write(text)
              print("patched", path)
          PY
      - name: Install dependencies
        run: flutter pub get
      - name: Fix old plugins that lack an Android namespace (AGP 8 error)
        run: |
          python3 - <<'PY' || true
          import glob, os, re
          root = os.path.expanduser(os.environ.get("PUB_CACHE", "~/.pub-cache"))
          fixed = 0
          for gradle in glob.glob(root + "/hosted/*/*/android/build.gradle*"):
              try:
                  g = open(gradle, encoding="utf-8").read()
                  if re.search(r"^\s*namespace\b", g, re.M):
                      continue
                  man = os.path.join(os.path.dirname(gradle), "src/main/AndroidManifest.xml")
                  m = re.search(r'package="([^"]+)"', open(man, encoding="utf-8").read()) if os.path.exists(man) else None
                  if not m:
                      continue
                  kts = gradle.endswith(".kts")
                  line = ('namespace = "%s"' if kts else 'namespace "%s"') % m.group(1)
                  g2 = re.sub(r"(android\s*\{)", lambda x: x.group(1) + "\n    " + line, g, count=1)
                  if g2 != g:
                      open(gradle, "w", encoding="utf-8").write(g2)
                      fixed += 1
              except Exception as e:
                  print("skip", gradle, e)
          print("namespace fixed:", fixed)
          PY
      - name: Launcher icons (only if configured)
        run: if grep -q "flutter_launcher_icons" pubspec.yaml; then dart run flutter_launcher_icons || true; else echo "none"; fi
      - name: Analyze
        run: flutter analyze --no-fatal-infos --no-fatal-warnings
        continue-on-error: true
      - name: Test
        run: if [ -d test ]; then flutter test; else echo "No tests found"; fi
__TEST_CONTINUE__
      - name: Fixed signing key (so new builds install over old ones)
        run: if [ -f tool/sign_android.py ]; then python3 tool/sign_android.py; else echo "none"; fi
      - name: Build release APK
        run: flutter build apk --release --build-number=$(( $(date +%s) / 60 ))
      - name: Upload APK
        uses: actions/upload-artifact@v4
        with:
          name: apk
          path: build/app/outputs/flutter-apk/app-release.apk
''';

  static const String _windowsTemplate = r'''
name: Build Windows
on:
  workflow_dispatch:
jobs:
  build:
    runs-on: windows-latest
    timeout-minutes: 40
    env:
      CL: /D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS
    steps:
      - name: Checkout
        uses: actions/checkout@v4
      - name: Setup Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Generate Windows platform files
        shell: bash
        run: |
          HAD_WIDGET_TEST=0
          if [ -f test/widget_test.dart ]; then HAD_WIDGET_TEST=1; fi
          flutter create . --platforms=windows --project-name __PROJECT_NAME__ --org com.example
          if [ "$HAD_WIDGET_TEST" = "0" ]; then rm -f test/widget_test.dart; fi
      - name: Install dependencies
        run: flutter pub get
      - name: Build Windows release
        run: flutter build windows --release
      - name: Zip the app
        shell: pwsh
        run: Compress-Archive -Path build/windows/x64/runner/Release/* -DestinationPath app_windows.zip
      - name: Upload Windows build
        uses: actions/upload-artifact@v4
        with:
          name: windows
          path: app_windows.zip
          retention-days: 7
''';

  static const String _pagesDeployStep = r'''
      - name: Deploy to GitHub Pages branch
        uses: peaceiris/actions-gh-pages@v4
        continue-on-error: true
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          publish_dir: ./build/web
          publish_branch: gh-pages
''';

  static const String _webTemplate = r'''
name: Build Flutter Web
on:
  workflow_dispatch:
permissions:
  contents: write
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 40
    steps:
      - name: Checkout
        uses: actions/checkout@v4
      - name: Setup Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Generate Web platform files
        run: |
          HAD_WIDGET_TEST=0
          if [ -f test/widget_test.dart ]; then HAD_WIDGET_TEST=1; fi
          flutter create . --platforms=web --project-name __PROJECT_NAME__ --org com.example
          if [ "$HAD_WIDGET_TEST" = "0" ]; then rm -f test/widget_test.dart; fi
      - name: App display name (from tool/app_label.txt if present)
        run: |
          if [ -f tool/app_label.txt ]; then
            LABEL=$(cat tool/app_label.txt | tr -d '\r\n')
            sed -i "s|<title>[^<]*</title>|<title>$LABEL</title>|" web/index.html
            sed -i "s|\"name\": \"[^\"]*\"|\"name\": \"$LABEL\"|; s|\"short_name\": \"[^\"]*\"|\"short_name\": \"$LABEL\"|" web/manifest.json
          fi
      - name: Install dependencies
        run: flutter pub get
      - name: Analyze
        run: flutter analyze --no-fatal-infos --no-fatal-warnings
        continue-on-error: true
      - name: Test
        run: if [ -d test ]; then flutter test; else echo "No tests found"; fi
__TEST_CONTINUE__
      - name: Build release Web
        run: flutter build web --release --base-href "__BASE_HREF__"
      - name: Upload Web build
        uses: actions/upload-artifact@v4
        with:
          name: web
          path: build/web
__PAGES_STEP__''';
}
