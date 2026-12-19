/// تحليل سجل فشل البناء: سطر الخطأ الأول، تصنيفه، سبب مفهوم بالعربية، ونصيحة، وتوقيع مستقر للتعلّم.
class FailureInfo {
  const FailureInfo({
    required this.category,
    required this.title,
    required this.advice,
    required this.line,
    required this.signature,
    this.infra = false,
  });

  /// dependency | dart | gradle | sdk | test | network | memory | infra | validator | unknown
  final String category;

  /// سبب مختصر مفهوم للمستخدم.
  final String title;

  /// ما ينبغي فعله.
  final String advice;

  /// أول سطر خطأ حقيقي من السجل.
  final String line;

  /// توقيع مُطبَّع يجمع الأخطاء المتشابهة تحت درس واحد.
  final String signature;

  /// سببه الحساب/الحدود وليس كود المشروع.
  final bool infra;
}

class _Rule {
  const _Rule(this.pattern, this.category, this.title, this.advice, {this.infra = false});

  final RegExp pattern;
  final String category;
  final String title;
  final String advice;
  final bool infra;
}

class FailureAnalyzer {
  FailureAnalyzer._();

  static final List<_Rule> _rules = [
    _Rule(
      RegExp(r'⛔|HTTP 40[13]|Bad credentials|Resource not accessible|rate limit|API rate|minutes quota|billing|spending limit|payments have failed|JOB NOT STARTED', caseSensitive: false),
      'infra',
      'مشكلة في حساب GitHub (دقائق Actions منتهية أو صلاحيات أو حدود)',
      'أضف حساب GitHub ثانياً للتبديل التلقائي، أو اجعل المستودع عاماً (مجاني بلا حد دقائق)، أو تحقق من توكن Classic (repo + workflow).',
      infra: true,
    ),
    _Rule(
      RegExp(r'checkReleaseAarMetadata|compileSdk(Version)? .*(required|higher)|requires .*compileSdk', caseSensitive: false),
      'sdk',
      'مكتبة تحتاج compileSdk أحدث',
      'يرفع الـ workflow قيمة compileSdk تلقائياً؛ إن استمر الخطأ يُخفَّض إصدار الحزمة المسببة.',
    ),
    _Rule(
      RegExp(r'version solving failed|depends on .* which doesn.t match|Because .* depends on|requires SDK version|The current Dart SDK version', caseSensitive: false),
      'dependency',
      'تعارض إصدارات الحزم في pubspec.yaml',
      'يُعدَّل إصدار الحزمة أو تُحذف التبعية غير الضرورية، ويُرفع قيد sdk إن لزم.',
    ),
    _Rule(
      RegExp(r"Target of URI doesn.t exist|Couldn.t resolve the package|Not found: 'package|Could not find package", caseSensitive: false),
      'dart',
      'استيراد لملف أو حزمة غير موجودة',
      'يُصحَّح مسار الاستيراد أو تُضاف الحزمة الناقصة إلى pubspec.yaml.',
    ),
    _Rule(
      RegExp(r"Undefined (name|class)|isn.t defined for the (class|type)|The (method|getter|setter) '.*' (isn.t|is not) defined|isn.t a (function|type|class)|Too many positional|Required named parameter|No named parameter", caseSensitive: false),
      'dart',
      'استخدام رمز أو دالة غير معرّفة (خطأ برمجي في Dart)',
      'يُعرَّف الرمز الناقص أو تُصحَّح الواجهة (غالباً API قديم أو اسم خاطئ).',
    ),
    _Rule(
      RegExp(r"A value of type|can.t be assigned|argument type .* can.t be assigned|Unexpected token|The non-nullable|must be initialized", caseSensitive: false),
      'dart',
      'خطأ في الأنواع أو الصياغة في كود Dart',
      'يُصحَّح النوع أو القيمة الفارغة أو الأقواس في الملف المذكور.',
    ),
    _Rule(
      RegExp(r'Some tests failed|Test failed|test/.*\.dart.*(failed|Error)|\[E\]', caseSensitive: false),
      'test',
      'فشل اختبار الوحدة',
      'يُصحَّح الاختبار أو الكود الذي يختبره (لا يُحذف الاختبار).',
    ),
    _Rule(
      RegExp(r'Out of memory|Java heap space|GC overhead|Metaspace', caseSensitive: false),
      'memory',
      'نفاد الذاكرة أثناء البناء',
      'إعادة المحاولة غالباً تنجح، أو يُقلَّل حجم الأصول والتبعيات.',
    ),
    _Rule(
      RegExp(r'Could not resolve|Unable to resolve host|Connection (reset|timed out)|Could not GET|SSL', caseSensitive: false),
      'network',
      'مشكلة شبكة مؤقتة على خادم البناء',
      'جرّب إعادة المحاولة؛ وإن تكرر الفشل فالسبب غالباً مكتبة/إصدار غير متاح في تبعيات Gradle وليس الشبكة.',
    ),
    _Rule(
      RegExp(r'lintVital|LintDriver|LINT_PRINT_STACKTRACE|Lint found fatal|lint analysis', caseSensitive: false),
      'gradle',
      'انهيار فحص Lint أثناء بناء الإصدار (ليس خطأ في كودك)',
      'يُعطَّل فحص Lint للإصدار تلقائياً عبر tool/auto_android.py (checkReleaseBuilds=false).',
    ),
    _Rule(
      RegExp(r'minSdk|desugar|multidex|Manifest merger failed|AndroidManifest|Duplicate class|Execution failed for task|What went wrong|Gradle', caseSensitive: false),
      'gradle',
      'خطأ في إعدادات Gradle/أندرويد',
      'يُعالج عبر tool/setup_android.py (لا تُضاف ملفات android/ يدوياً).',
    ),
  ];

  /// أول سطر خطأ ذي معنى من سجل البناء (يفضّل الخطأ الحقيقي على عنوان «Failed step»).
  static String firstErrorLine(String log) {
    final lines = log.split('\n').map((l) => l.trim()).toList();
    final real = [
      RegExp(r'Error:'),
      RegExp(r'error •'),
      RegExp(r'FAILURE:'),
      RegExp(r'Because '),
      RegExp(r'version solving failed', caseSensitive: false),
      RegExp(r'Could not '),
      RegExp(r'Execution failed'),
      RegExp(r'Exception'),
    ];
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      if (l.isEmpty) continue;
      if (RegExp(r'What went wrong', caseSensitive: false).hasMatch(l)) {
        for (var j = i + 1; j < lines.length && j <= i + 3; j++) {
          if (lines[j].isNotEmpty) return _clip(lines[j]);
        }
      }
      if (l.startsWith('FAILURE:')) {
        // عنوان Gradle العام لا يفيد؛ نبحث عن السبب الفعلي بعد «What went wrong».
        for (var j = i + 1; j < lines.length && j <= i + 8; j++) {
          if (RegExp(r'What went wrong', caseSensitive: false).hasMatch(lines[j])) {
            for (var k = j + 1; k < lines.length && k <= j + 4; k++) {
              if (lines[k].isNotEmpty) return _clip(lines[k]);
            }
          }
        }
      }
      if (real.any((m) => m.hasMatch(l))) return _clip(l);
    }
    for (final l in lines) {
      if (l.startsWith('Failed step')) return _clip(l);
    }
    for (final l in lines) {
      if (l.isNotEmpty) return _clip(l);
    }
    return '';
  }

  static String _clip(String s) => s.length > 220 ? '${s.substring(0, 220)}…' : s;

  /// توقيع مُطبَّع: يُهمل أسماء الملفات والأرقام والنصوص بين علامات الاقتباس.
  static String normalize(String line) {
    var s = line;
    // علامة الاقتباس داخل الكلمة (مثل isn't) ليست بداية نص مقتبس، فنشترط ألا تلاصق حرفاً قبل الفتح أو بعد الإغلاق.
    s = s.replaceAll(RegExp(r"(?<![A-Za-z0-9])'[^']*'(?![A-Za-z0-9])"), "'_'");
    s = s.replaceAll(RegExp(r'"[^"]*"'), '"_"');
    s = s.replaceAll(RegExp(r'[\w./\\-]+\.dart(:\d+(:\d+)?)?'), '<file>');
    s = s.replaceAll(RegExp(r'\d+'), '#');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length > 140 ? s.substring(0, 140) : s;
  }

  static FailureInfo analyze(String log) {
    final line = firstErrorLine(log);
    final hay = '$line\n$log';
    for (final r in _rules) {
      if (r.pattern.hasMatch(hay)) {
        return FailureInfo(
          category: r.category,
          title: r.title,
          advice: r.advice,
          line: line,
          signature: '${r.category}|${normalize(line)}',
          infra: r.infra,
        );
      }
    }
    return FailureInfo(
      category: 'unknown',
      title: 'سبب غير مصنَّف',
      advice: 'افتح سجل GitHub Actions لقراءة أول سطر Error.',
      line: line,
      signature: 'unknown|${normalize(line)}',
    );
  }

  /// تحليل أخطاء الفحص المحلي (قبل الرفع).
  static FailureInfo analyzeValidation(List<String> errors) {
    final line = errors.isEmpty ? '' : _clip(errors.first);
    return FailureInfo(
      category: 'validator',
      title: 'أخطاء في فحص المشروع قبل الرفع',
      advice: 'يصلحها الذكاء الاصطناعي تلقائياً قبل الرفع.',
      line: line,
      signature: 'validator|${normalize(line)}',
    );
  }
}
