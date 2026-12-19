import 'dart:convert';
import 'dart:math' as math;

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/project_file.dart';
import 'ai_router.dart';

/// «الهوية البصرية» لتطبيق جديد: تُقرَّر قبل كتابة الكود (مثل ملف Theme.kt في تطبيقات AI Studio)
/// ثم يكتب المصنع ملف lib/core/app_theme.dart بنفسه من هذه القيم، فلا يعتمد الشكل على قوة الموديل.
///
/// الموديل يقترح فقط: المزاج + 3 ألوان + نمط الزوايا + فكرة رأس الشاشة. كل شيء آخر
/// (الخلفيات والحدود والتباين) يُحسب هنا، وأي قيمة غير صالحة تُصحَّح أو تُستبدل بلوحة جاهزة.
class DesignBrief {
  const DesignBrief._({
    required this.mood,
    required this.seed,
    required this.secondary,
    required this.tertiary,
    required this.style,
    required this.heroIdea,
    required this.signature,
    required this.appName,
    required this.tabs,
    required this.items,
  });

  /// وصف قصير للمزاج (إنجليزي).
  final String mood;

  /// ألوان بصيغة #RRGGBB بعد التصحيح.
  final String seed;
  final String secondary;
  final String tertiary;

  /// soft | balanced | sharp
  final String style;
  final String heroIdea;
  final String signature;

  /// للمعاينة فقط: اسم التطبيق وأسماء 3 إلى 4 أقسام سفلية وثلاثة عناصر نموذجية (بلغة الفكرة).
  final String appName;
  final List<String> tabs;
  final List<String> items;

  static const String themePath = 'lib/core/app_theme.dart';

  static const String _system = r'''
You are a senior mobile app art director. Given an app idea, decide its visual identity BEFORE any code is written.
Output ONLY one JSON object, no markdown, no explanation, with exactly these keys:
{"mood":"3 to 6 English words describing the feeling, e.g. warm cinematic gold on midnight",
 "seed":"#RRGGBB main brand color that fits the domain (never default purple or default blue)",
 "secondary":"#RRGGBB second color that harmonises with the main one",
 "tertiary":"#RRGGBB small accent color used for badges and highlights",
 "style":"soft or balanced or sharp (corner feel)",
 "heroIdea":"one English sentence: what the home screen header shows and how it looks",
 "signature":"one English sentence: ONE signature visual element repeated through the app that gives it personality",
 "appName":"short app name in the SAME language as the idea",
 "tabs":["3 or 4 short bottom-navigation section names, in the SAME language as the idea"],
 "items":["3 short realistic sample item titles for a list screen, in the SAME language as the idea"]}
Rules: colors must be rich and saturated enough to look intentional, never grey; pick a mood that matches the real-world domain of the idea.''';

  /// يطلب من الموديل الهوية، وعند أي فشل يرجع للوحة جاهزة (لا يوقف التوليد أبداً).
  static Future<DesignBrief> create(AiRouter router, String idea) async {
    try {
      final raw = await router.forRole(AiRole.generate).complete(
            system: _system,
            user: 'App idea:\n${idea.trim()}',
          );
      final b = parse(raw);
      if (b != null) return b;
    } on CancelledException {
      rethrow;
    } catch (_) {}
    return fallback(idea);
  }

  /// يقرأ رد الموديل ويصحّحه. يرجع null إن لم يكن JSON صالحاً.
  static DesignBrief? parse(String raw) {
    final m = RegExp(r'\{[\s\S]*\}').firstMatch(raw);
    if (m == null) return null;
    Map<String, dynamic> j;
    try {
      final d = jsonDecode(m.group(0)!);
      if (d is! Map) return null;
      j = Map<String, dynamic>.from(d);
    } catch (_) {
      return null;
    }
    final seed = _hexOrNull(j['seed']);
    final sec = _hexOrNull(j['secondary']);
    final ter = _hexOrNull(j['tertiary']);
    if (seed == null || sec == null || ter == null) return null;
    return _normalized(
      mood: _clean(j['mood'], 70, 'modern and clean'),
      seed: seed,
      secondary: sec,
      tertiary: ter,
      style: '${j['style']}'.trim().toLowerCase(),
      heroIdea: _clean(j['heroIdea'], 220, 'A gradient header card with a short greeting and key stats.'),
      signature: _clean(j['signature'], 220, 'Colored icon badges inside rounded tinted containers.'),
      appName: _clean(j['appName'], 30, ''),
      tabs: _list(j['tabs'], 4, 18),
      items: _list(j['items'], 3, 30),
    );
  }

  /// لوحات جاهزة مصمَّمة يدوياً (تُختار بثبات من نص الفكرة).
  static const List<List<String>> _palettes = [
    ['calm trust, deep teal and sand', '#0F766E', '#1D4ED8', '#D97706', 'balanced',
      'A teal-to-blue gradient header with a greeting and 3 stat chips.', 'A progress ring beside the key number.'],
    ['energetic and bold, coral and indigo', '#E11D48', '#4F46E5', '#F59E0B', 'soft',
      'A coral gradient header with a big headline number and a small streak chip.', 'Pill-shaped colored tags on every card.'],
    ['luxury cinematic, gold on midnight', '#B7791F', '#0E7490', '#7C3AED', 'sharp',
      'A dark header with a thin gold accent line and a large title.', 'Thin gold borders and small gold icons.'],
    ['fresh nature, emerald and lime', '#059669', '#0D9488', '#CA8A04', 'soft',
      'A green gradient header with a friendly greeting and daily summary chips.', 'Leaf-green tinted circles behind every icon.'],
    ['playful learning, violet and pink', '#7C3AED', '#DB2777', '#0EA5E9', 'soft',
      'A violet-to-pink gradient header with a cheerful message and progress chips.', 'Rounded stickers-style badges with bright tints.'],
    ['professional finance, navy and green', '#1E3A8A', '#047857', '#B45309', 'balanced',
      'A navy gradient header showing the main total and a trend chip.', 'Small trend arrows and green/red amount badges.'],
    ['warm food and home, tomato and olive', '#C2410C', '#4D7C0F', '#A16207', 'soft',
      'A warm gradient header with a welcoming line and quick-action chips.', 'Warm tinted circles behind each icon and rounded photo-like cards.'],
    ['modern tech, electric blue and cyan', '#2563EB', '#0891B2', '#9333EA', 'sharp',
      'A blue-to-cyan gradient header with a compact status summary.', 'Monospace-feeling numbers and crisp thin borders.'],
  ];

  static DesignBrief fallback(String idea) {
    var sum = 0;
    for (final c in idea.codeUnits) {
      sum = (sum + c) % 100003;
    }
    final p = _palettes[sum % _palettes.length];
    return _normalized(
      mood: p[0],
      seed: p[1],
      secondary: p[2],
      tertiary: p[3],
      style: p[4],
      heroIdea: p[5],
      signature: p[6],
      appName: '',
      tabs: const [],
      items: const [],
    );
  }

  static DesignBrief _normalized({
    required String mood,
    required String seed,
    required String secondary,
    required String tertiary,
    required String style,
    required String heroIdea,
    required String signature,
    required String appName,
    required List<String> tabs,
    required List<String> items,
  }) {
    final s = _hsl(seed);
    final seedN = _hex(s[0], math.max(s[1], 0.45), _clamp(s[2], 0.32, 0.50));
    final c2 = _hsl(secondary);
    var h2 = c2[0];
    if (_hueDist(h2, s[0]) < 20) h2 = (h2 + 45) % 360;
    final secN = _hex(h2, math.max(c2[1], 0.35), _clamp(c2[2], 0.35, 0.55));
    final c3 = _hsl(tertiary);
    final terN = _hex(c3[0], math.max(c3[1], 0.35), _clamp(c3[2], 0.40, 0.65));
    const styles = {'soft', 'balanced', 'sharp'};
    return DesignBrief._(
      mood: mood,
      seed: seedN,
      secondary: secN,
      tertiary: terN,
      style: styles.contains(style) ? style : 'balanced',
      heroIdea: heroIdea,
      signature: signature,
      appName: appName.isEmpty ? 'تطبيقي' : appName,
      tabs: tabs.length >= 2 ? tabs : const ['الرئيسية', 'القائمة', 'الإعدادات'],
      items: items.length >= 2 ? items : const ['العنصر الأول', 'العنصر الثاني', 'العنصر الثالث'],
    );
  }

  /// نسخة معدّلة (من شاشة المعاينة): الألوان تمر بنفس التصحيح، فلا تصل قيمة تفسد القراءة.
  DesignBrief copyWith({String? seed, String? secondary, String? tertiary, String? style}) => _normalized(
        mood: mood,
        seed: seed ?? this.seed,
        secondary: secondary ?? this.secondary,
        tertiary: tertiary ?? this.tertiary,
        style: style ?? this.style,
        heroIdea: heroIdea,
        signature: signature,
        appName: appName,
        tabs: tabs,
        items: items,
      );

  /// نصف قطر الكروت والحقول والأزرار (للمعاينة).
  double get cardRadius => _cardRadius;
  double get fieldRadius => _fieldRadius;
  double get buttonRadius => _buttonRadius;

  /// [الخلفية، الكرت، الحد] بصيغة #RRGGBB للوضع الفاتح أو الغامق (نفس ما يكتبه themeDart).
  List<String> surfaces(bool dark) {
    final h = _hsl(seed)[0];
    return dark
        ? [_hex(h, 0.38, 0.07), _hex(h, 0.32, 0.115), _hex(h, 0.28, 0.19)]
        : [_hex(h, 0.30, 0.97), _hex(h, 0.25, 0.995), _hex(h, 0.22, 0.88)];
  }

  /// يحوّل #RRGGBB إلى قيمة Color (للمعاينة).
  static int argb(String hex) => 0xFF000000 | int.parse(hex.substring(1), radix: 16);

  double get _cardRadius => style == 'soft' ? 24 : (style == 'sharp' ? 10 : 18);
  double get _fieldRadius => style == 'sharp' ? 10 : 14;
  double get _buttonRadius => style == 'sharp' ? 10 : 16;

  /// نص يُلحق بتعليمات التوليد: الهوية ثابتة، وملف الثيم موجود مسبقاً.
  String promptBlock() => '''

FIXED DESIGN IDENTITY (decided before coding; follow it exactly, do not invent another palette):
- Mood: $mood. Corner style: $style. Colors: main $seed, secondary $secondary, accent $tertiary.
- The file lib/core/app_theme.dart ALREADY EXISTS (written by the factory). Do NOT output it and do NOT change colors. It provides exactly: class AppTheme with
  static ThemeData light, static ThemeData dark, static const LinearGradient heroGradient, static const Color onHero (white text color for use on heroGradient),
  static const double cardRadius, static const double pagePadding.
- In lib/main.dart add: import 'core/app_theme.dart'; and use theme: AppTheme.light, darkTheme: AppTheme.dark, themeMode: ThemeMode.system.
- Every hero header uses decoration gradient: AppTheme.heroGradient with text/icons in AppTheme.onHero. Cards use the theme (no hard-coded colors); use Theme.of(context).colorScheme.primary / secondary / tertiary for accents and tinted badges.
- Home screen hero idea: $heroIdea
- Bottom navigation sections (shown to the user in the approved preview; keep them, in this order): ${tabs.join(' | ')}
- Signature element (must appear on the home screen and repeat on other screens): $signature
''';

  /// محتوى lib/core/app_theme.dart الثابت المبني من القيم المصحَّحة.
  String themeDart() {
    final h = _hsl(seed)[0];
    final lightBg = _hex(h, 0.30, 0.97);
    final lightCard = _hex(h, 0.25, 0.995);
    final lightBorder = _hex(h, 0.22, 0.88);
    final darkBg = _hex(h, 0.38, 0.07);
    final darkCard = _hex(h, 0.32, 0.115);
    final darkBorder = _hex(h, 0.28, 0.19);
    String c(String hex) => 'Color(0xFF${hex.substring(1)})';
    final lines = <String>[
      "import 'package:flutter/material.dart';",
      '',
      '/// الهوية البصرية لهذا التطبيق (مولَّدة من مصنع التطبيقات). الألوان تُقرأ من الثيم فقط.',
      '/// Mood: $mood',
      'class AppTheme {',
      '  AppTheme._();',
      '',
      '  static const double cardRadius = ${_cardRadius.toStringAsFixed(0)};',
      '  static const double pagePadding = 18;',
      '  static const Color onHero = Colors.white;',
      '',
      '  static const Color _seed = ${c(seed)};',
      '  static const Color _secondary = ${c(secondary)};',
      '  static const Color _tertiary = ${c(tertiary)};',
      '  static const Color _lightBg = ${c(lightBg)};',
      '  static const Color _lightCard = ${c(lightCard)};',
      '  static const Color _lightBorder = ${c(lightBorder)};',
      '  static const Color _darkBg = ${c(darkBg)};',
      '  static const Color _darkCard = ${c(darkCard)};',
      '  static const Color _darkBorder = ${c(darkBorder)};',
      '',
      '  static const LinearGradient heroGradient = LinearGradient(',
      '    begin: Alignment.topRight,',
      '    end: Alignment.bottomLeft,',
      '    colors: [_seed, _secondary],',
      '  );',
      '',
      '  static ThemeData get light => _build(Brightness.light);',
      '  static ThemeData get dark => _build(Brightness.dark);',
      '',
      '  static ThemeData _build(Brightness brightness) {',
      '    final isDark = brightness == Brightness.dark;',
      '    final bg = isDark ? _darkBg : _lightBg;',
      '    final card = isDark ? _darkCard : _lightCard;',
      '    final border = isDark ? _darkBorder : _lightBorder;',
      '    final scheme = ColorScheme.fromSeed(seedColor: _seed, brightness: brightness).copyWith(',
      '      secondary: _secondary,',
      '      tertiary: _tertiary,',
      '      surface: bg,',
      '      outlineVariant: border,',
      '    );',
      '    final baseText = ThemeData(brightness: brightness, useMaterial3: true)',
      '        .textTheme',
      '        .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);',
      '    final text = baseText.copyWith(',
      '      titleLarge: baseText.titleLarge?.copyWith(fontWeight: FontWeight.w800, height: 1.4),',
      '      titleMedium: baseText.titleMedium?.copyWith(fontWeight: FontWeight.w700, height: 1.4),',
      '      bodyLarge: baseText.bodyLarge?.copyWith(height: 1.6),',
      '      bodyMedium: baseText.bodyMedium?.copyWith(height: 1.6),',
      '      labelMedium: baseText.labelMedium?.copyWith(fontWeight: FontWeight.w600),',
      '    );',
      '    final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(${_buttonRadius.toStringAsFixed(0)}));',
      '    final fieldBorder = OutlineInputBorder(',
      '      borderRadius: BorderRadius.circular(${_fieldRadius.toStringAsFixed(0)}),',
      '      borderSide: BorderSide(color: border),',
      '    );',
      '    return ThemeData(',
      '      useMaterial3: true,',
      '      colorScheme: scheme,',
      '      scaffoldBackgroundColor: bg,',
      '      textTheme: text,',
      '      appBarTheme: AppBarTheme(',
      '        centerTitle: true,',
      '        elevation: 0,',
      '        scrolledUnderElevation: 0,',
      '        backgroundColor: bg,',
      '        foregroundColor: scheme.onSurface,',
      '        surfaceTintColor: Colors.transparent,',
      '        titleTextStyle: text.titleLarge,',
      '      ),',
      '      cardTheme: CardThemeData(',
      '        color: card,',
      '        elevation: 0,',
      '        surfaceTintColor: Colors.transparent,',
      '        margin: const EdgeInsets.symmetric(vertical: 6),',
      '        shape: RoundedRectangleBorder(',
      '          borderRadius: BorderRadius.circular(cardRadius),',
      '          side: BorderSide(color: border),',
      '        ),',
      '      ),',
      '      inputDecorationTheme: InputDecorationTheme(',
      '        filled: true,',
      '        fillColor: card,',
      '        border: fieldBorder,',
      '        enabledBorder: fieldBorder,',
      '        focusedBorder: fieldBorder.copyWith(borderSide: BorderSide(color: scheme.primary, width: 1.6)),',
      '      ),',
      '      filledButtonTheme: FilledButtonThemeData(',
      '        style: FilledButton.styleFrom(',
      '          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),',
      '          shape: buttonShape,',
      '          textStyle: const TextStyle(fontWeight: FontWeight.w700),',
      '        ),',
      '      ),',
      '      elevatedButtonTheme: ElevatedButtonThemeData(',
      '        style: ElevatedButton.styleFrom(',
      '          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),',
      '          shape: buttonShape,',
      '          textStyle: const TextStyle(fontWeight: FontWeight.w700),',
      '        ),',
      '      ),',
      '      outlinedButtonTheme: OutlinedButtonThemeData(',
      '        style: OutlinedButton.styleFrom(',
      '          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),',
      '          shape: buttonShape,',
      '          side: BorderSide(color: border),',
      '        ),',
      '      ),',
      '      navigationBarTheme: NavigationBarThemeData(',
      '        backgroundColor: card,',
      '        surfaceTintColor: Colors.transparent,',
      '        indicatorColor: scheme.primary.withValues(alpha: 0.18),',
      '        labelTextStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),',
      '      ),',
      '      chipTheme: ChipThemeData(',
      '        backgroundColor: card,',
      '        side: BorderSide(color: border),',
      '        shape: const StadiumBorder(),',
      '      ),',
      '      dividerTheme: DividerThemeData(color: border, space: 1),',
      '      floatingActionButtonTheme: FloatingActionButtonThemeData(',
      '        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),',
      '      ),',
      '      snackBarTheme: SnackBarThemeData(',
      '        behavior: SnackBarBehavior.floating,',
      '        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),',
      '      ),',
      '    );',
      '  }',
      '}',
      '',
    ];
    return lines.join('\n');
  }

  /// يضع ملف الثيم الثابت مكان أي ملف بنفس المسار كتبه الموديل.
  static List<ProjectFile> applyTo(List<ProjectFile> files, DesignBrief b) {
    return [
      ...files.where((f) => f.path != themePath),
      ProjectFile.text(themePath, b.themeDart()),
    ];
  }

  // ---------- أدوات الألوان ----------

  static String? _hexOrNull(Object? v) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch('$v'.trim());
    return m == null ? null : '#${m.group(1)!.toUpperCase()}';
  }

  static String _clean(Object? v, int max, String fallback) {
    var t = '$v'.replaceAll(RegExp(r'[\r\n`$\\]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty || t == 'null') return fallback;
    if (t.length > max) t = t.substring(0, max).trim();
    return t;
  }

  static List<String> _list(Object? v, int maxItems, int maxLen) {
    if (v is! List) return const [];
    final out = <String>[];
    for (final e in v) {
      final t = _clean(e, maxLen, '');
      if (t.isNotEmpty) out.add(t);
      if (out.length >= maxItems) break;
    }
    return out;
  }

  static double _clamp(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

  static double _hueDist(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }

  /// [h 0..360, s 0..1, l 0..1]
  static List<double> _hsl(String hex) {
    final n = int.parse(hex.substring(1), radix: 16);
    final r = ((n >> 16) & 255) / 255;
    final g = ((n >> 8) & 255) / 255;
    final bl = (n & 255) / 255;
    final mx = math.max(r, math.max(g, bl));
    final mn = math.min(r, math.min(g, bl));
    final l = (mx + mn) / 2;
    final d = mx - mn;
    var h = 0.0;
    var s = 0.0;
    if (d > 0) {
      s = d / (1 - (2 * l - 1).abs());
      if (mx == r) {
        h = ((g - bl) / d) % 6;
      } else if (mx == g) {
        h = (bl - r) / d + 2;
      } else {
        h = (r - g) / d + 4;
      }
      h *= 60;
      if (h < 0) h += 360;
    }
    return [h, s, l];
  }

  static String _hex(double h, double s, double l) {
    final c = (1 - (2 * l - 1).abs()) * s;
    final hp = (h % 360) / 60;
    final x = c * (1 - ((hp % 2) - 1).abs());
    var r = 0.0;
    var g = 0.0;
    var b = 0.0;
    if (hp < 1) {
      r = c;
      g = x;
    } else if (hp < 2) {
      r = x;
      g = c;
    } else if (hp < 3) {
      g = c;
      b = x;
    } else if (hp < 4) {
      g = x;
      b = c;
    } else if (hp < 5) {
      r = x;
      b = c;
    } else {
      r = c;
      b = x;
    }
    final m = l - c / 2;
    String two(double v) => ((v + m) * 255).round().clamp(0, 255).toInt().toRadixString(16).padLeft(2, '0').toUpperCase();
    return '#${two(r)}${two(g)}${two(b)}';
  }
}
