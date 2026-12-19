import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import 'project_packager.dart';

/// نتيجة تحليل ملف APK: أفكار التطبيق وبنيته (لا يمكن استرجاع الكود الأصلي من APK مُترجَم).
class ApkReport {
  const ApkReport({
    required this.fileName,
    required this.sizeBytes,
    required this.packageName,
    required this.versionName,
    required this.minSdk,
    required this.targetSdk,
    required this.permissions,
    required this.activities,
    required this.isFlutter,
    required this.ownPackage,
    required this.dartLibraries,
    required this.packages,
    required this.uiStrings,
    required this.assetPaths,
    required this.icon,
    required this.extracted,
    this.embeddedSource,
  });

  /// ZIP كامل لمشروع المصنع مضمَّن داخل الـ APK (لـ APK التي بناها المصنع) — يُرجع المشروع الأصلي كما هو.
  final Uint8List? embeddedSource;

  final String fileName;
  final int sizeBytes;
  final String? packageName;
  final String? versionName;
  final int? minSdk;
  final int? targetSdk;
  final List<String> permissions;
  final List<String> activities;
  final bool isFlutter;

  /// اسم حزمة Dart للتطبيق نفسه (إن عُرف).
  final String? ownPackage;

  /// مسارات ملفات Dart داخل التطبيق (مثل screens/home_screen.dart).
  final List<String> dartLibraries;

  /// الحزم الخارجية المستخدمة (مثل provider, sqflite).
  final List<String> packages;

  /// نصوص واجهة مرصودة (عربية غالباً).
  final List<String> uiStrings;
  final List<String> assetPaths;
  final Uint8List? icon;

  /// أصول مستخرجة (صور/خطوط/بيانات) لوضعها في ZIP.
  final List<ProjectFile> extracted;

  bool get hasArabic => uiStrings.any(_hasArabic);

  static bool _hasArabic(String s) => RegExp(r'[\u0600-\u06FF]').hasMatch(s);

  static const Map<String, String> _permFeatures = {
    'INTERNET': 'يتصل بالإنترنت',
    'CAMERA': 'يستخدم الكاميرا',
    'RECORD_AUDIO': 'يسجّل الصوت',
    'ACCESS_FINE_LOCATION': 'يستخدم الموقع الدقيق',
    'ACCESS_COARSE_LOCATION': 'يستخدم الموقع التقريبي',
    'POST_NOTIFICATIONS': 'يرسل إشعارات',
    'RECEIVE_BOOT_COMPLETED': 'يعمل بعد إعادة التشغيل (تذكيرات)',
    'READ_CONTACTS': 'يقرأ جهات الاتصال',
    'VIBRATE': 'اهتزاز',
    'USE_BIOMETRIC': 'بصمة/قفل بيومتري',
    'READ_EXTERNAL_STORAGE': 'يقرأ ملفات الجهاز',
    'WRITE_EXTERNAL_STORAGE': 'يكتب ملفات على الجهاز',
    'SCHEDULE_EXACT_ALARM': 'منبهات بمواعيد دقيقة',
    'FOREGROUND_SERVICE': 'خدمة تعمل في المقدمة',
  };

  List<String> get featureHints {
    final out = <String>[];
    for (final p in permissions) {
      final short = p.split('.').last;
      final f = _permFeatures[short];
      if (f != null && !out.contains(f)) out.add(f);
    }
    return out;
  }

  /// أسماء الشاشات المُخمَّنة من مسارات ملفات Dart.
  List<String> get screenGuesses {
    final out = <String>[];
    for (final l in dartLibraries) {
      final low = l.toLowerCase();
      if (low.contains('screen') || low.contains('page') || low.contains('view')) {
        final name = l.split('/').last.replaceAll('.dart', '');
        if (!out.contains(name)) out.add(name);
      }
    }
    return out;
  }

  String toMarkdown() {
    final b = StringBuffer();
    b.writeln('# تحليل ملف $fileName');
    b.writeln();
    b.writeln('- الحجم: ${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB');
    b.writeln('- اسم الحزمة: ${packageName ?? 'غير معروف'}');
    if (versionName != null) b.writeln('- الإصدار: $versionName');
    if (minSdk != null) b.writeln('- أدنى أندرويد: $minSdk');
    b.writeln('- النوع: ${isFlutter ? 'Flutter' : 'أندرويد أصلي (Java/Kotlin)'}');
    b.writeln();
    b.writeln('> ملاحظة: الـ APK يحوي كوداً مُترجَماً ولا يمكن استرجاع الكود المصدري الأصلي منه. '
        'هذا التقرير يستخرج بنية التطبيق وأفكاره فقط، ومنه يُبنى تطبيق جديد مشابه.');
    b.writeln();
    if (featureHints.isNotEmpty) {
      b.writeln('## الإمكانات المُستنتجة من الأذونات');
      for (final f in featureHints) {
        b.writeln('- $f');
      }
      b.writeln();
    }
    if (permissions.isNotEmpty) {
      b.writeln('## الأذونات');
      for (final p in permissions) {
        b.writeln('- $p');
      }
      b.writeln();
    }
    if (screenGuesses.isNotEmpty) {
      b.writeln('## الشاشات المُخمَّنة');
      for (final s in screenGuesses.take(40)) {
        b.writeln('- $s');
      }
      b.writeln();
    }
    if (packages.isNotEmpty) {
      b.writeln('## الحزم المستخدمة');
      b.writeln(packages.join(', '));
      b.writeln();
    }
    if (dartLibraries.isNotEmpty) {
      b.writeln('## ملفات Dart (هيكل المشروع)');
      for (final l in dartLibraries.take(120)) {
        b.writeln('- $l');
      }
      b.writeln();
    }
    if (uiStrings.isNotEmpty) {
      b.writeln('## نصوص الواجهة المرصودة');
      for (final s in uiStrings.take(150)) {
        b.writeln('- $s');
      }
      b.writeln();
    }
    return b.toString();
  }

  /// أصول حقيقية من التطبيق (صور وبيانات JSON صغيرة) تُضاف لمشروع النسخة تحت assets/clone/.
  List<ProjectFile> cloneAssets({int maxFiles = 40, int maxTotal = 6 * 1024 * 1024, int maxEach = 400 * 1024}) {
    final out = <ProjectFile>[];
    final used = <String>{};
    var total = 0;
    for (final f in extracted) {
      if (out.length >= maxFiles) break;
      final low = f.path.toLowerCase();
      if (!RegExp(r'\.(png|jpe?g|webp|gif|json)$').hasMatch(low)) continue;
      if (f.size > maxEach || total + f.size > maxTotal) continue;
      var rel = f.path.replaceFirst('extracted/assets/', '');
      rel = rel.replaceAll(RegExp(r'[^A-Za-z0-9._/-]'), '_');
      if (rel.isEmpty || rel.contains('..')) continue;
      var path = 'assets/clone/$rel';
      var k = 1;
      while (!used.add(path)) {
        path = 'assets/clone/${k++}_$rel';
      }
      total += f.size;
      out.add(ProjectFile(path, f.bytes));
    }
    return out;
  }

  /// فكرة مفصّلة تُرسل للمصنع ليبني تطبيقاً أصلياً مشابهاً (بهوية جديدة).
  String toIdea({String note = ''}) {
    final b = StringBuffer();
    final lang = hasArabic ? 'العربية (واجهة من اليمين لليسار)' : 'نفس لغة التطبيق الأصلي (الإنجليزية غالباً)';
    b.writeln('ابنِ تطبيق Flutter كاملاً وأصلياً مُستوحى من تطبيق أندرويد قائم، يؤدي نفس الغرض بنفس الأفكار الرئيسية لكن بتنفيذ وتصميم جديدين.');
    b.writeln('لا تنسخ اسم التطبيق الأصلي ولا شعاره ولا نصوصه المحمية؛ اختر اسماً وهوية جديدة.');
    b.writeln();
    b.writeln('معلومات التطبيق الأصلي:');
    if (packageName != null) b.writeln('- معرّف الحزمة: $packageName');
    b.writeln('- لغة الواجهة: $lang');
    if (featureHints.isNotEmpty) b.writeln('- إمكانات مستنتجة: ${featureHints.join('، ')}');
    final shots = screenGuesses.take(25).toList();
    if (shots.isNotEmpty) b.writeln('- أسماء شاشات مُخمَّنة من الكود: ${shots.join('، ')}');
    if (packages.isNotEmpty) b.writeln('- حزم يستخدمها (للاسترشاد فقط): ${packages.take(25).join('، ')}');
    final strings = uiStrings.take(60).toList();
    if (strings.isNotEmpty) {
      b.writeln('- نصوص واجهة ظاهرة فيه (تدل على المحتوى والوظائف):');
      for (final s in strings) {
        b.writeln('  • $s');
      }
    }
    final assets = cloneAssets();
    if (assets.isNotEmpty) {
      b.writeln('- ملفات حقيقية من التطبيق موجودة فعلاً في المشروع ومُصرَّح بها في pubspec (استخدمها بـ Image.asset أو rootBundle حيث تناسب، ولا تخترع غيرها):');
      for (final a in assets.take(40)) {
        b.writeln('  • ${a.path}');
      }
    }
    b.writeln();
    b.writeln('أهم شرط: يجب أن ينجح البناء من أول مرة. ابدأ بتطبيق مستقر وبسيط (من 4 إلى 7 شاشات)، بحزم شائعة قليلة (provider وshared_preferences فقط عند الحاجة)، دون خدمات خارجية أو مفاتيح API، وبيانات محلية.');
    b.writeln('استنتج من هذه المعلومات وظيفة التطبيق وشاشاته، وصمّم شاشات مكتملة وبيانات محلية وحالات فارغة وأخطاء.');
    if (note.trim().isNotEmpty) {
      b.writeln();
      b.writeln('تعديلات/إضافات مطلوبة على النسخة الجديدة:');
      b.writeln(note.trim());
    }
    return b.toString();
  }

  /// ZIP يحوي التقرير والبرومبت والأصول المستخرجة.
  Uint8List buildZip({String note = ''}) {
    final files = <ProjectFile>[
      ProjectFile.text('README_ANALYSIS.md', toMarkdown()),
      ProjectFile.text('IDEA_PROMPT.txt', toIdea(note: note)),
      ProjectFile.text('permissions.txt', permissions.join('\n')),
      ProjectFile.text('dart_libraries.txt', dartLibraries.join('\n')),
      ProjectFile.text('ui_strings.txt', uiStrings.join('\n')),
      ProjectFile.text('asset_paths.txt', assetPaths.join('\n')),
      ...extracted,
    ];
    if (icon != null) files.add(ProjectFile('icon_original.png', icon!));
    return ProjectPackager.zip(files);
  }
}

class _Manifest {
  String? package;
  String? versionName;
  int? minSdk;
  int? targetSdk;
  final List<String> permissions = [];
  final List<String> activities = [];
}

/// يحلّل ملف APK (ZIP + AndroidManifest ثنائي + سلاسل libapp.so) دون أي أدوات خارجية.
class ApkAnalyzer {
  ApkAnalyzer._();

  static const int maxApkBytes = 200 * 1024 * 1024;
  static const int maxExtractTotal = 20 * 1024 * 1024;
  static const int maxExtractEach = 2 * 1024 * 1024;

  static Future<ApkReport> analyzeInBackground(Uint8List bytes, String fileName) {
    return Isolate.run(() => analyze(bytes, fileName: fileName));
  }

  static ApkReport analyze(Uint8List bytes, {String fileName = 'app.apk'}) {
    if (bytes.length > maxApkBytes) {
      throw const FactoryException('حجم الـ APK أكبر من 200MB.');
    }
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FactoryException('الملف ليس APK صالحاً (لم يُفتح كمجلد مضغوط).');
    }

    ArchiveFile? find(bool Function(String name) test) {
      for (final f in archive.files) {
        if (f.isFile && test(f.name)) return f;
      }
      return null;
    }

    Uint8List? read(ArchiveFile? f) {
      if (f == null) return null;
      final c = f.content;
      return c is List<int> ? Uint8List.fromList(c) : null;
    }

    final manifestFile = find((n) => n == 'AndroidManifest.xml');
    if (manifestFile == null) {
      throw const FactoryException('لا يوجد AndroidManifest.xml داخل الملف؛ ليس APK لتطبيق.');
    }
    var manifest = _Manifest();
    try {
      final raw = read(manifestFile);
      if (raw != null) manifest = _parseManifest(raw);
    } catch (_) {
      // نكمل بدون بيانات الـ manifest.
    }

    final isFlutter = archive.files.any(
      (f) => f.isFile && (f.name.endsWith('libflutter.so') || f.name.startsWith('assets/flutter_assets/')),
    );

    // سلاسل libapp.so (Flutter): مسارات Dart + نصوص عربية.
    var dartLibs = <String>[];
    var packages = <String>[];
    var own = '';
    var uiStrings = <String>[];
    if (isFlutter) {
      ArchiveFile? so = find((n) => n == 'lib/arm64-v8a/libapp.so');
      so ??= find((n) => RegExp(r'^lib/[^/]+/libapp\.so$').hasMatch(n));
      final soBytes = read(so);
      if (soBytes != null) {
        final r = _scanLibApp(soBytes);
        dartLibs = r.libs;
        packages = r.packages;
        own = r.own;
        uiStrings = r.strings;
      }
    }

    // نصوص الموارد (تفيد خاصةً في التطبيقات غير Flutter).
    if (uiStrings.length < 15) {
      try {
        final arsc = read(find((n) => n == 'resources.arsc'));
        if (arsc != null) {
          final pool = _stringPool(arsc, 12);
          for (final s in pool) {
            if (_looksLikeUiText(s) && !uiStrings.contains(s)) uiStrings.add(s);
            if (uiStrings.length >= 150) break;
          }
        }
      } catch (_) {}
    }

    final assetPaths = <String>[];
    final extracted = <ProjectFile>[];
    var total = 0;
    Uint8List? icon;
    var iconSize = 0;
    var nativeImgs = 0;
    Uint8List? embedded;
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final n = f.name;
      if (embedded == null && n.endsWith('flutter_assets/assets/factory/source.zip')) embedded = read(f);
      final isAsset = n.startsWith('assets/flutter_assets/') || (n.startsWith('assets/') && !isFlutter);
      if (isAsset) {
        assetPaths.add(n);
        final low = n.toLowerCase();
        final skip = low.contains('assetmanifest') ||
            low.contains('fontmanifest') ||
            low.contains('notices') ||
            low.endsWith('.bin') ||
            low.endsWith('.frag') ||
            low.contains('snapshot');
        final okExt = RegExp(r'\.(png|jpe?g|webp|gif|svg|ttf|otf|json|txt|csv)$').hasMatch(low);
        if (!skip && okExt && f.size <= maxExtractEach && total + f.size <= maxExtractTotal) {
          final data = read(f);
          if (data != null) {
            total += data.length;
            extracted.add(ProjectFile('extracted/${n.replaceFirst('assets/flutter_assets/', 'assets/')}', data));
          }
        }
      }
      if (!isFlutter &&
          nativeImgs < 40 &&
          RegExp(r'^res/(drawable|mipmap)[^/]*/[^/]+\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(n) &&
          !RegExp(r'launcher|abc_|notification|ic_stat|btn_|\.9\.', caseSensitive: false).hasMatch(n) &&
          f.size >= 2048 &&
          f.size <= 400 * 1024 &&
          total + f.size <= maxExtractTotal) {
        final data = read(f);
        if (data != null) {
          total += data.length;
          nativeImgs++;
          extracted.add(ProjectFile('extracted/assets/${n.split('/').last}', data));
        }
      }
      if (RegExp(r'^res/.*(ic_launcher|app_icon|icon).*\.png$', caseSensitive: false).hasMatch(n) && f.size > iconSize) {
        final data = read(f);
        if (data != null) {
          icon = data;
          iconSize = data.length;
        }
      }
    }

    String shortAct(String a) {
      final p = manifest.package;
      if (p != null && a.startsWith(p)) return a.substring(p.length).replaceFirst('.', '');
      return a;
    }

    return ApkReport(
      fileName: fileName,
      sizeBytes: bytes.length,
      packageName: manifest.package,
      versionName: manifest.versionName,
      minSdk: manifest.minSdk,
      targetSdk: manifest.targetSdk,
      permissions: manifest.permissions.toSet().toList(),
      activities: manifest.activities.map(shortAct).toSet().toList(),
      isFlutter: isFlutter,
      ownPackage: own.isEmpty ? null : own,
      dartLibraries: dartLibs,
      packages: packages,
      uiStrings: uiStrings,
      assetPaths: assetPaths.take(300).toList(),
      icon: icon,
      extracted: extracted,
      embeddedSource: embedded,
    );
  }

  // ---------------------------------------------------------------- libapp.so

  static const Set<String> _noisePackages = {
    'flutter', 'collection', 'async', 'characters', 'meta', 'vector_math', 'material_color_utilities',
    'typed_data', 'path', 'sky_engine', 'stack_trace', 'stream_channel', 'term_glyph', 'test_api', 'web',
    'fake_async', 'clock', 'leak_tracker', 'matcher', 'plugin_platform_interface', 'flutter_web_plugins',
    'ffi', 'crypto', 'convert', 'http_parser', 'source_span', 'string_scanner', 'boolean_selector',
  };

  static ({List<String> libs, List<String> packages, String own, List<String> strings}) _scanLibApp(Uint8List b) {
    final libs = <String>{};
    final byPkg = <String, int>{};
    final ascii = _asciiRuns(b);
    final re = RegExp(r'package:([a-z0-9_]+)/([A-Za-z0-9_/.\-]+\.dart)');
    var mainPkg = '';
    for (final run in ascii) {
      if (!run.contains('package:')) continue;
      for (final m in re.allMatches(run)) {
        final pkg = m.group(1)!;
        final path = m.group(2)!;
        byPkg[pkg] = (byPkg[pkg] ?? 0) + 1;
        if (path == 'main.dart' && !_noisePackages.contains(pkg)) mainPkg = pkg;
        libs.add('$pkg|$path');
      }
    }
    if (mainPkg.isEmpty && byPkg.isNotEmpty) {
      final cands = byPkg.entries.where((e) => !_noisePackages.contains(e.key)).toList()..sort((a, c) => c.value.compareTo(a.value));
      if (cands.isNotEmpty) mainPkg = cands.first.key;
    }
    final own = <String>[];
    for (final e in libs) {
      final i = e.indexOf('|');
      if (e.substring(0, i) == mainPkg) own.add(e.substring(i + 1));
    }
    own.sort();
    final pkgs = byPkg.keys.where((p) => p != mainPkg && !_noisePackages.contains(p)).toList()..sort();
    final strings = <String>[];
    final seen = <String>{};
    for (final s in _utf16Runs(b)) {
      final arabic = RegExp(r'[\u0600-\u06FF]').allMatches(s).length;
      if (arabic < 2) continue;
      final t = s.trim();
      final letters = t.replaceAll(' ', '').length;
      if (letters == 0 || arabic / letters < 0.4) continue;
      if (t.length < 3 || t.length > 90 || seen.contains(t)) continue;
      seen.add(t);
      strings.add(t);
      if (strings.length >= 200) break;
    }
    return (libs: own, packages: pkgs, own: mainPkg, strings: strings);
  }

  static List<String> _asciiRuns(Uint8List b, {int minLen = 8, int maxRuns = 60000}) {
    final out = <String>[];
    var start = -1;
    for (var i = 0; i <= b.length; i++) {
      final printable = i < b.length && b[i] >= 0x20 && b[i] <= 0x7E;
      if (printable) {
        if (start < 0) start = i;
      } else if (start >= 0) {
        if (i - start >= minLen) {
          out.add(String.fromCharCodes(b, start, i));
          if (out.length >= maxRuns) break;
        }
        start = -1;
      }
    }
    return out;
  }

  static bool _textUnit(int u) =>
      (u >= 0x20 && u <= 0x7E) ||
      (u >= 0x0600 && u <= 0x06FF) ||
      (u >= 0x00A0 && u <= 0x00FF) ||
      (u >= 0x2010 && u <= 0x2027) ||
      (u >= 0xFB50 && u <= 0xFEFF) ||
      u == 0x0640;

  /// سلاسل UTF-16LE (نصوص Dart غير اللاتينية مثل العربية تُخزَّن هكذا).
  static List<String> _utf16Runs(Uint8List b, {int minLen = 3, int maxRuns = 30000}) {
    final out = <String>[];
    final n = b.length - 1;
    var i = 0;
    while (i < n) {
      final u = b[i] | (b[i + 1] << 8);
      if (_textUnit(u) && u > 0x20) {
        var j = i;
        final units = <int>[];
        while (j < n) {
          final v = b[j] | (b[j + 1] << 8);
          if (!_textUnit(v)) break;
          units.add(v);
          j += 2;
        }
        if (units.length >= minLen) {
          out.add(String.fromCharCodes(units));
          if (out.length >= maxRuns) break;
        }
        i = j + 2;
      } else {
        i += 2;
      }
    }
    return out;
  }

  static bool _looksLikeUiText(String s) {
    final t = s.trim();
    if (t.length < 3 || t.length > 90) return false;
    if (t.contains('/') || t.contains('\\') || t.startsWith('res') || t.contains('.xml') || t.contains('.png')) return false;
    if (RegExp(r'^[\w.]+$').hasMatch(t) && !RegExp(r'[\u0600-\u06FF]').hasMatch(t)) return false;
    return t.contains(' ') || RegExp(r'[\u0600-\u06FF]').hasMatch(t);
  }

  // ---------------------------------------------------------- AXML (manifest)

  static _Manifest _parseManifest(Uint8List b) {
    final bd = ByteData.view(b.buffer, b.offsetInBytes, b.length);
    final m = _Manifest();
    var pool = <String>[];
    var o = 8;
    while (o + 8 <= b.length) {
      final type = bd.getUint16(o, Endian.little);
      final size = bd.getUint32(o + 4, Endian.little);
      if (size < 8) break;
      if (type == 0x0001) {
        pool = _stringPool(b, o);
      } else if (type == 0x0102 && o + 36 <= b.length) {
        final nameIdx = bd.getUint32(o + 20, Endian.little);
        final attrStart = bd.getUint16(o + 24, Endian.little);
        final attrCount = bd.getUint16(o + 28, Endian.little);
        final elem = nameIdx < pool.length ? pool[nameIdx] : '';
        final attrs = <String, String>{};
        for (var i = 0; i < attrCount; i++) {
          final a = o + 16 + attrStart + i * 20;
          if (a + 20 > b.length) break;
          final aName = bd.getUint32(a + 4, Endian.little);
          final raw = bd.getUint32(a + 8, Endian.little);
          final dataType = bd.getUint8(a + 15);
          final data = bd.getUint32(a + 16, Endian.little);
          final key = aName < pool.length ? pool[aName] : '';
          String? val;
          if (raw != 0xFFFFFFFF && raw < pool.length) {
            val = pool[raw];
          } else if (dataType == 0x03 && data < pool.length) {
            val = pool[data];
          } else if (dataType == 0x10) {
            val = '$data';
          }
          if (key.isNotEmpty && val != null) attrs[key] = val;
        }
        switch (elem) {
          case 'manifest':
            m.package = attrs['package'];
            m.versionName = attrs['versionName'];
          case 'uses-sdk':
            m.minSdk = int.tryParse(attrs['minSdkVersion'] ?? '');
            m.targetSdk = int.tryParse(attrs['targetSdkVersion'] ?? '');
          case 'uses-permission':
            final n = attrs['name'];
            if (n != null) m.permissions.add(n);
          case 'activity':
            final n = attrs['name'];
            if (n != null) m.activities.add(n);
        }
      }
      o += size;
    }
    return m;
  }

  /// يقرأ مجمّع السلاسل (String Pool) الذي يبدأ عند [o].
  static List<String> _stringPool(Uint8List b, int o) {
    final bd = ByteData.view(b.buffer, b.offsetInBytes, b.length);
    if (o + 28 > b.length || bd.getUint16(o, Endian.little) != 0x0001) return const [];
    final headerSize = bd.getUint16(o + 2, Endian.little);
    final count = bd.getUint32(o + 8, Endian.little);
    final flags = bd.getUint32(o + 16, Endian.little);
    final stringsStart = bd.getUint32(o + 20, Endian.little);
    final utf8Mode = (flags & 0x100) != 0;
    if (count > 400000) return const [];
    final out = <String>[];
    for (var i = 0; i < count; i++) {
      final offPos = o + headerSize + i * 4;
      if (offPos + 4 > b.length) break;
      var p = o + stringsStart + bd.getUint32(offPos, Endian.little);
      if (p >= b.length) {
        out.add('');
        continue;
      }
      try {
        if (utf8Mode) {
          p += (b[p] & 0x80) != 0 ? 2 : 1;
          var len = b[p];
          if ((len & 0x80) != 0) {
            len = ((len & 0x7F) << 8) | b[p + 1];
            p += 2;
          } else {
            p += 1;
          }
          final end = (p + len) > b.length ? b.length : p + len;
          out.add(utf8.decode(b.sublist(p, end), allowMalformed: true));
        } else {
          var len = bd.getUint16(p, Endian.little);
          p += 2;
          if ((len & 0x8000) != 0) {
            len = ((len & 0x7FFF) << 16) | bd.getUint16(p, Endian.little);
            p += 2;
          }
          final units = <int>[];
          for (var k = 0; k < len && p + 2 <= b.length; k++, p += 2) {
            units.add(bd.getUint16(p, Endian.little));
          }
          out.add(String.fromCharCodes(units));
        }
      } catch (_) {
        out.add('');
      }
    }
    return out;
  }
}
