import '../core/errors.dart';
import '../models/project_file.dart';

/// بيانات النشر لمشروع أندرويد Kotlin: اسم الحزمة ورقم النسخة واسم النسخة واسم التطبيق.
///
/// تُقرأ من `app/build.gradle.kts` (أو `.gradle`) ومن `app/src/main/res/values/strings.xml`،
/// وتُعدَّل بدقة (تغيير القيمة فقط دون لمس بقية الملف). أي نمط غير موجود أو متكرر يرمي خطأً واضحاً
/// بدل أن نخمّن، حتى لا نفسد ملف البناء.
class KotlinReleaseInfo {
  const KotlinReleaseInfo({this.applicationId, this.versionCode, this.versionName, this.appName});

  final String? applicationId;
  final int? versionCode;
  final String? versionName;
  final String? appName;

  static const List<String> gradlePaths = ['app/build.gradle.kts', 'app/build.gradle'];
  static const String stringsPath = 'app/src/main/res/values/strings.xml';

  // السطور المعلَّقة (//) لا تطابق لأن النمط يبدأ من أول السطر بمسافات فقط.
  static final RegExp _idRe = RegExp(r'^([ \t]*applicationId\s*=?\s*)"([^"]*)"', multiLine: true);
  static final RegExp _codeRe = RegExp(r'^([ \t]*versionCode\s*=?\s*)(\d+)', multiLine: true);
  static final RegExp _nameRe = RegExp(r'^([ \t]*versionName\s*=?\s*)"([^"]*)"', multiLine: true);
  static final RegExp _targetRe = RegExp(r'^[ \t]*targetSdk\s*=?\s*(\d+)', multiLine: true);
  static final RegExp _minSdkRe = RegExp(r'^[ \t]*minSdk\s*=?\s*(\d+)', multiLine: true);
  static final RegExp _appRe = RegExp(r'(<string\s+name="app_name"[^>]*>)([^<]*)(</string>)');

  static final RegExp _idFormat = RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$');

  static const Set<String> _javaKeywords = {
    'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch', 'char', 'class', 'const',
    'continue', 'default', 'do', 'double', 'else', 'enum', 'extends', 'final', 'finally', 'float',
    'for', 'goto', 'if', 'implements', 'import', 'instanceof', 'int', 'interface', 'long', 'native',
    'new', 'package', 'private', 'protected', 'public', 'return', 'short', 'static', 'strictfp',
    'super', 'switch', 'synchronized', 'this', 'throw', 'throws', 'transient', 'try', 'void',
    'volatile', 'while', 'true', 'false', 'null',
  };

  static ProjectFile? _find(List<ProjectFile> files, List<String> paths) {
    for (final p in paths) {
      for (final f in files) {
        if (f.path == p) return f;
      }
    }
    return null;
  }

  /// هل المشروع فيه ملف gradle للتطبيق؟
  static bool supported(List<ProjectFile> files) => _find(files, gradlePaths) != null;

  /// يقرأ القيم الحالية (ما لم يُعثر عليه يبقى null).
  static KotlinReleaseInfo read(List<ProjectFile> files) {
    final g = _find(files, gradlePaths);
    String? id;
    int? code;
    String? name;
    if (g != null) {
      final text = g.text;
      id = _idRe.firstMatch(text)?.group(2);
      final c = _codeRe.firstMatch(text)?.group(2);
      code = c == null ? null : int.tryParse(c);
      name = _nameRe.firstMatch(text)?.group(2);
    }
    String? app;
    final s = _find(files, [stringsPath]);
    if (s != null) {
      final raw = _appRe.firstMatch(s.text)?.group(2);
      if (raw != null) app = _xmlUnescape(raw).trim();
    }
    return KotlinReleaseInfo(applicationId: id, versionCode: code, versionName: name, appName: app);
  }

  /// (targetSdk, minSdk) من ملف gradle للتطبيق، وما لم يُعثر عليه null.
  static (int?, int?) readSdk(List<ProjectFile> files) {
    final g = _find(files, gradlePaths);
    if (g == null) return (null, null);
    final t = _targetRe.firstMatch(g.text)?.group(1);
    final m = _minSdkRe.firstMatch(g.text)?.group(1);
    return (t == null ? null : int.tryParse(t), m == null ? null : int.tryParse(m));
  }

  /// يزيد versionCode بواحد ويرجع (الملفات الجديدة، الرقم الجديد). null إن تعذّر (نمط غير معتاد)، فلا يُبنى شيء بالتخمين.
  static (List<ProjectFile>, int)? bumpVersionCode(List<ProjectFile> files) {
    final cur = read(files).versionCode;
    if (cur == null) return null;
    try {
      final next = cur + 1;
      return (apply(files, versionCode: next), next);
    } catch (_) {
      return null;
    }
  }

  /// يرجع رسالة خطأ بالعربي إن كان اسم الحزمة غير صالح، أو null إن كان سليماً.
  static String? validateApplicationId(String v) {
    final t = v.trim();
    if (t.isEmpty) return 'اسم الحزمة فارغ.';
    if (!_idFormat.hasMatch(t)) {
      return 'اسم الحزمة غير صالح. يجب أن يكون من جزأين على الأقل مفصولين بنقطة (مثل com.mycompany.noor)، كل جزء يبدأ بحرف ويحتوي حروفاً إنجليزية وأرقاماً و_ فقط.';
    }
    for (final part in t.split('.')) {
      if (_javaKeywords.contains(part)) {
        return 'الجزء «$part» كلمة محجوزة في Java ولا يصلح في اسم الحزمة.';
      }
    }
    return null;
  }

  /// تحذيرات لا تمنع الحفظ (لكن مهمة قبل النشر).
  static List<String> warningsFor(String applicationId) {
    final t = applicationId.trim();
    final out = <String>[];
    if (t == 'com.example' || t.startsWith('com.example.')) {
      out.add('Google Play ترفض أسماء الحزم التي تبدأ بـ com.example.');
    }
    if (t.contains('.aistudio.')) {
      out.add('الاسم الحالي مولَّد تلقائياً من AI Studio. اختر اسماً نهائياً قبل أول رفع، فهو لا يتغيّر بعد النشر.');
    }
    return out;
  }

  static String? validateVersionCode(String v) {
    final n = int.tryParse(v.trim());
    if (n == null) return 'رقم النسخة (versionCode) يجب أن يكون رقماً صحيحاً.';
    if (n < 1 || n > 2100000000) return 'رقم النسخة يجب أن يكون بين 1 و 2100000000.';
    return null;
  }

  static String? validateVersionName(String v) {
    final t = v.trim();
    if (t.isEmpty) return 'اسم النسخة (versionName) فارغ.';
    if (t.length > 50) return 'اسم النسخة طويل (الحد 50 حرفاً).';
    if (RegExp(r'["\\$\n\r]').hasMatch(t)) {
      return 'اسم النسخة لا يقبل علامة " أو \\ أو \$ أو سطراً جديداً.';
    }
    return null;
  }

  static String? validateAppName(String v) {
    final t = v.trim();
    if (t.isEmpty) return 'اسم التطبيق فارغ.';
    if (t.length > 30) return 'اسم التطبيق طويل (الحد 30 حرفاً في Google Play).';
    if (RegExp(r'[\n\r]').hasMatch(t)) return 'اسم التطبيق لا يقبل سطراً جديداً.';
    return null;
  }

  static String _xmlEscape(String v) {
    return v
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '\\"')
        .replaceAll("'", "\\'");
  }

  static String _xmlUnescape(String v) {
    return v
        .replaceAll("\\'", "'")
        .replaceAll('\\"', '"')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }

  /// يطبّق القيم الجديدة (ما كان null لا يُلمس) ويرجع قائمة ملفات جديدة. يرمي [FactoryException] عند أي مشكلة.
  static List<ProjectFile> apply(
    List<ProjectFile> files, {
    String? applicationId,
    int? versionCode,
    String? versionName,
    String? appName,
  }) {
    var out = List<ProjectFile>.of(files);

    if (applicationId != null || versionCode != null || versionName != null) {
      final g = _find(out, gradlePaths);
      if (g == null) {
        throw const FactoryException('لم أجد ملف app/build.gradle.kts في المشروع.');
      }
      var text = g.text;
      if (applicationId != null) {
        final bad = validateApplicationId(applicationId);
        if (bad != null) throw FactoryException(bad);
        text = _replaceOne(text, _idRe, '"${applicationId.trim()}"', 'applicationId');
      }
      if (versionCode != null) {
        final bad = validateVersionCode('$versionCode');
        if (bad != null) throw FactoryException(bad);
        text = _replaceOne(text, _codeRe, '$versionCode', 'versionCode');
      }
      if (versionName != null) {
        final bad = validateVersionName(versionName);
        if (bad != null) throw FactoryException(bad);
        text = _replaceOne(text, _nameRe, '"${versionName.trim()}"', 'versionName');
      }
      out = _swap(out, g.path, text);
    }

    if (appName != null) {
      final bad = validateAppName(appName);
      if (bad != null) throw FactoryException(bad);
      final s = _find(out, [stringsPath]);
      if (s == null) {
        throw const FactoryException('لم أجد ملف app/src/main/res/values/strings.xml، فلا أستطيع تغيير اسم التطبيق.');
      }
      final text = s.text;
      final matches = _appRe.allMatches(text).toList();
      if (matches.isEmpty) {
        throw const FactoryException('لم أجد app_name في strings.xml.');
      }
      if (matches.length > 1) {
        throw const FactoryException('app_name مكرر في strings.xml، لن أخمّن أيهما أغيّر.');
      }
      final m = matches.first;
      final next = text.replaceRange(m.start, m.end, '${m.group(1)}${_xmlEscape(appName.trim())}${m.group(3)}');
      out = _swap(out, s.path, next);
    }
    return out;
  }

  /// يستبدل تطابقاً واحداً فقط (الجزء الأول من النمط يبقى كما هو والقيمة تتغيّر).
  static String _replaceOne(String text, RegExp re, String newValue, String label) {
    final matches = re.allMatches(text).toList();
    if (matches.isEmpty) {
      throw FactoryException('لم أجد $label في ملف gradle (ربما مكتوب بصيغة غير معتادة). عدّله يدوياً من قائمة الملفات.');
    }
    if (matches.length > 1) {
      throw FactoryException('$label مكرر في ملف gradle، لن أخمّن أيهما أغيّر. عدّله يدوياً من قائمة الملفات.');
    }
    final m = matches.first;
    return text.replaceRange(m.start, m.end, '${m.group(1)}$newValue');
  }

  static List<ProjectFile> _swap(List<ProjectFile> files, String path, String text) {
    return [
      for (final f in files)
        if (f.path == path) ProjectFile.text(path, text) else f,
    ];
  }
}
