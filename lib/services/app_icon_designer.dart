import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/ai_profile.dart';
import '../models/project_file.dart';
import 'ai_router.dart';

/// وصف أيقونة تطبيق: رمز معبّر + لونا خلفية متدرجة.
class IconSpec {
  const IconSpec({
    required this.icon,
    required this.bg1,
    required this.bg2,
    this.label = '',
    this.fromAi = false,
  });

  final String icon;
  final Color bg1;
  final Color bg2;

  /// الاسم الذي يظهر تحت أيقونة التطبيق في الهاتف.
  final String label;

  /// هل اختارها الذكاء الاصطناعي (وإلا فهي تخمين من كلمات الفكرة).
  final bool fromAi;
}

/// يصمّم أيقونة لتطبيق مولَّد بحيث تعبّر عن مضمونه.
/// الذكاء الاصطناعي يختار الرمز والألوان، ثم تُرسم الصور محلياً (بدون خدمة صور خارجية).
class AppIconDesigner {
  AppIconDesigner._();

  static const String fullPath = 'assets/icon/app_icon.png';
  static const String foregroundPath = 'assets/icon/app_icon_fg.png';
  static const String labelPath = 'tool/app_label.txt';

  /// ينظّف الاسم ليصلح داخل ملفات XML/HTML وأوامر sed.
  static String cleanLabel(String raw) {
    var t = raw.replaceAll(RegExp(r'[\r\n\t]+'), ' ').replaceAll(RegExp(r'["\x27<>&|\\/#$`;{}]'), '');
    t = t.trim().replaceAll(RegExp(r' +'), ' ');
    if (t.length > 24) t = t.substring(0, 24).trim();
    return t;
  }

  /// اسم افتراضي من اسم الحزمة (quran_companion → Quran Companion).
  static String humanize(String pkg) {
    final words = pkg.split(RegExp(r'[_\-\s]+')).where((w) => w.isNotEmpty);
    return cleanLabel(words.map((w) => '${w[0].toUpperCase()}${w.substring(1)}').join(' '));
  }

  /// الرموز المتاحة للاختيار (ثابتة حتى يحتفظ Flutter بخطها عند البناء).
  static const Map<String, IconData> glyphs = {
    'shopping_cart': Icons.shopping_cart,
    'restaurant': Icons.restaurant,
    'fitness_center': Icons.fitness_center,
    'school': Icons.school,
    'menu_book': Icons.menu_book,
    'book': Icons.book,
    'article': Icons.article,
    'account_balance_wallet': Icons.account_balance_wallet,
    'savings': Icons.savings,
    'music_note': Icons.music_note,
    'headphones': Icons.headphones,
    'videocam': Icons.videocam,
    'photo_camera': Icons.photo_camera,
    'map': Icons.map,
    'flight': Icons.flight,
    'directions_car': Icons.directions_car,
    'local_shipping': Icons.local_shipping,
    'home': Icons.home,
    'favorite': Icons.favorite,
    'medical_services': Icons.medical_services,
    'local_hospital': Icons.local_hospital,
    'pets': Icons.pets,
    'chat': Icons.chat,
    'mail': Icons.mail,
    'calendar_today': Icons.calendar_today,
    'event': Icons.event,
    'check_circle': Icons.check_circle,
    'timer': Icons.timer,
    'alarm': Icons.alarm,
    'note': Icons.note,
    'edit': Icons.edit,
    'cloud': Icons.cloud,
    'wb_sunny': Icons.wb_sunny,
    'nightlight_round': Icons.nightlight_round,
    'sports_soccer': Icons.sports_soccer,
    'sports_esports': Icons.sports_esports,
    'emoji_events': Icons.emoji_events,
    'directions_run': Icons.directions_run,
    'translate': Icons.translate,
    'language': Icons.language,
    'public': Icons.public,
    'calculate': Icons.calculate,
    'trending_up': Icons.trending_up,
    'bar_chart': Icons.bar_chart,
    'work': Icons.work,
    'store': Icons.store,
    'local_cafe': Icons.local_cafe,
    'local_pizza': Icons.local_pizza,
    'spa': Icons.spa,
    'group': Icons.group,
    'people': Icons.people,
    'child_care': Icons.child_care,
    'build': Icons.build,
    'code': Icons.code,
    'lock': Icons.lock,
    'security': Icons.security,
    'qr_code': Icons.qr_code,
    'wifi': Icons.wifi,
    'bolt': Icons.bolt,
    'eco': Icons.eco,
    'park': Icons.park,
    'water_drop': Icons.water_drop,
    'beach_access': Icons.beach_access,
    'hotel': Icons.hotel,
    'brush': Icons.brush,
    'palette': Icons.palette,
    'mic': Icons.mic,
    'lightbulb': Icons.lightbulb,
    'rocket_launch': Icons.rocket_launch,
    'auto_awesome': Icons.auto_awesome,
    'quiz': Icons.quiz,
    'psychology': Icons.psychology,
    'gavel': Icons.gavel,
    'star': Icons.star,
    'settings': Icons.settings,
    'apps': Icons.apps,
  };

  /// أزواج ألوان جاهزة جميلة ومتباينة مع الأبيض.
  static const List<List<int>> _palettes = [
    [0xFF303F9F, 0xFF7C4DFF],
    [0xFF00796B, 0xFF26A69A],
    [0xFFD84315, 0xFFFF8A65],
    [0xFF1565C0, 0xFF42A5F5],
    [0xFF6A1B9A, 0xFFAB47BC],
    [0xFF2E7D32, 0xFF66BB6A],
    [0xFFAD1457, 0xFFEC407A],
    [0xFF37474F, 0xFF78909C],
    [0xFFEF6C00, 0xFFFFB74D],
    [0xFF283593, 0xFF29B6F6],
  ];

  /// (كلمات مفتاحية، رمز) للتخمين بدون ذكاء اصطناعي.
  static const List<(List<String>, String)> _keywords = [
    (['قرآن', 'quran', 'مصحف', 'كتاب', 'book', 'قراءة', 'read'], 'menu_book'),
    (['صلاة', 'اذكار', 'أذكار', 'ذكر', 'prayer', 'دعاء', 'islam', 'إسلام'], 'nightlight_round'),
    (['مهام', 'task', 'todo', 'قائمة', 'checklist'], 'check_circle'),
    (['ملاحظ', 'note', 'مذكرة', 'يوميات'], 'note'),
    (['مال', 'ميزاني', 'budget', 'finance', 'مصروف', 'wallet', 'expense'], 'account_balance_wallet'),
    (['ادخار', 'savings', 'توفير'], 'savings'),
    (['طبخ', 'وصف', 'recipe', 'مطعم', 'food', 'restaurant', 'اكل', 'أكل'], 'restaurant'),
    (['رياض', 'fitness', 'gym', 'تمرين', 'workout', 'لياق'], 'fitness_center'),
    (['تعليم', 'school', 'تعلم', 'study', 'دراس', 'مدرس', 'course', 'quiz', 'اختبار'], 'school'),
    (['موسيق', 'music', 'اغان', 'أغان', 'صوت', 'audio'], 'music_note'),
    (['فيديو', 'video', 'سينما', 'film', 'movie'], 'videocam'),
    (['صور', 'camera', 'photo', 'كاميرا'], 'photo_camera'),
    (['سفر', 'travel', 'رحل', 'flight', 'طيران', 'trip'], 'flight'),
    (['خريطة', 'map', 'موقع', 'location', 'gps'], 'map'),
    (['سيار', 'car', 'مركب', 'قيادة'], 'directions_car'),
    (['صح', 'health', 'طب', 'دواء', 'medical', 'مريض'], 'medical_services'),
    (['حيوان', 'pet', 'قطط', 'كلاب'], 'pets'),
    (['دردش', 'chat', 'رسائل', 'message', 'محادثة'], 'chat'),
    (['تقويم', 'calendar', 'موعد', 'appointment', 'حجز', 'booking'], 'calendar_today'),
    (['وقت', 'timer', 'مؤقت', 'pomodoro', 'تركيز', 'focus'], 'timer'),
    (['تسوق', 'shop', 'متجر', 'store', 'بيع', 'سوق', 'order', 'طلب'], 'shopping_cart'),
    (['عمل', 'work', 'وظيف', 'job', 'شرك', 'business', 'أعمال'], 'work'),
    (['طقس', 'weather', 'جو'], 'wb_sunny'),
    (['كرة', 'sport', 'مباراة', 'match', 'football', 'soccer'], 'sports_soccer'),
    (['لعب', 'game', 'العاب', 'ألعاب'], 'sports_esports'),
    (['ترجم', 'translate', 'لغة', 'language'], 'translate'),
    (['حاسب', 'calculator', 'حساب', 'calc'], 'calculate'),
    (['احصاء', 'إحصاء', 'chart', 'تقرير', 'report', 'analytics', 'تحليل'], 'bar_chart'),
    (['قهوة', 'coffee', 'كافيه', 'cafe'], 'local_cafe'),
    (['قانون', 'محام', 'law', 'legal', 'lawyer'], 'gavel'),
    (['ذكاء', 'ai ', 'assistant', 'مساعد'], 'auto_awesome'),
    (['طفل', 'kids', 'children', 'أطفال'], 'child_care'),
    (['نبات', 'plant', 'زراع', 'garden', 'بيئ'], 'eco'),
    (['مياه', 'water', 'ماء'], 'water_drop'),
    (['أمان', 'security', 'كلمات المرور', 'password', 'حماية'], 'lock'),
    (['برمج', 'code', 'dev', 'مطور'], 'code'),
    (['منزل', 'home', 'عقار', 'بيت', 'house'], 'home'),
  ];

  /// تخمين سريع من النص (احتياطي عند تعذر الذكاء الاصطناعي).
  static IconSpec heuristic(String text, {String label = ''}) {
    final t = text.toLowerCase();
    var icon = 'apps';
    outer:
    for (final entry in _keywords) {
      for (final k in entry.$1) { // raw-safe: r'
        if (t.contains(k)) {
          icon = entry.$2; // raw-safe: r'
          break outer;
        }
      }
    }
    final seed = t.runes.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
    final p = _palettes[seed % _palettes.length];
    return IconSpec(icon: icon, bg1: Color(p[0]), bg2: Color(p[1]), label: label);
  }

  static const String _system =
      'You are an app launcher-icon designer. Reply with ONE JSON object only, no prose, no code fences.';

  static String _prompt(String name, String idea) {
    final desc = idea.trim().length > 600 ? idea.trim().substring(0, 600) : idea.trim();
    return 'Design a launcher icon for this mobile app.\n'
        'App name: $name\n'
        'App description: $desc\n\n'
        'Pick the ONE glyph that best represents the app content from this exact list:\n'
        '${glyphs.keys.join(', ')}\n\n'
        'Pick two background colors for a diagonal gradient that fit the app mood '
        '(both must be DARK enough for a white glyph on top).\n'
        'Also give the short app display name (max 3 words, in the same language as the app name/description, '
        'no special characters) shown under the icon on the phone.\n'
        'Return exactly: {"icon":"<name from the list>","bg1":"#RRGGBB","bg2":"#RRGGBB","label":"<display name>"}';
  }

  static IconSpec? parse(String raw, IconSpec fallback) {
    final m = RegExp(r'\{[\s\S]*\}').firstMatch(raw);
    if (m == null) return null;
    try {
      final d = jsonDecode(m.group(0)!);
      if (d is! Map) return null;
      final icon = '${d['icon'] ?? ''}'.trim();
      final c1 = _color('${d['bg1'] ?? ''}');
      final c2 = _color('${d['bg2'] ?? ''}');
      final label = cleanLabel('${d['label'] ?? ''}');
      return IconSpec(
        icon: glyphs.containsKey(icon) ? icon : fallback.icon,
        bg1: c1 != null ? _ensureDark(c1) : fallback.bg1,
        bg2: c2 != null ? _ensureDark(c2) : fallback.bg2,
        label: label.isNotEmpty ? label : fallback.label,
        fromAi: true,
      );
    } catch (_) {
      return null;
    }
  }

  static Color? _color(String s) {
    final t = s.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(t)) return null;
    return Color(0xFF000000 | int.parse(t, radix: 16));
  }

  /// يضمن تبايناً كافياً مع الرمز الأبيض.
  static Color _ensureDark(Color c) {
    final hsl = HSLColor.fromColor(c);
    final l = math.min(hsl.lightness, 0.45);
    final s = math.max(hsl.saturation, 0.35);
    return hsl.withLightness(l).withSaturation(s).toColor();
  }

  /// يختار الرمز والألوان: بالذكاء الاصطناعي إن توفر، وإلا بالتخمين.
  static Future<IconSpec> design(AiRouter? router, String name, String idea) async {
    final guess = heuristic('$name $idea', label: humanize(name));
    if (router == null) return guess;
    try {
      final raw = await router.forRole(AiRole.enhance).complete(system: _system, user: _prompt(name, idea));
      return parse(raw, guess) ?? guess;
    } catch (_) {
      return guess;
    }
  }

  static String _hex(Color c) {
    final v = c.toARGB32() & 0xFFFFFF;
    return '#${v.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  static Future<Uint8List> _png(int size, void Function(ui.Canvas canvas, double s) paint) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    paint(canvas, size.toDouble());
    final image = await recorder.endRecording().toImage(size, size);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  static void _glyph(ui.Canvas canvas, double s, IconData icon, {required double scale}) {
    final fontSize = s * scale;
    void draw(Color color, Offset shift) {
      final tp = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(
            fontFamily: icon.fontFamily,
            package: icon.fontPackage,
            fontSize: fontSize,
            color: color,
          ),
        ),
      )..layout();
      tp.paint(canvas, Offset((s - tp.width) / 2, (s - tp.height) / 2) + shift);
      tp.dispose();
    }

    draw(const Color(0x33000000), Offset(0, s * 0.012));
    draw(Colors.white, Offset.zero);
  }

  /// يرسم أيقونتين: كاملة (بخلفية متدرجة) ومقدمة شفافة للأيقونة التكيفية.
  static Future<({Uint8List full, Uint8List foreground})> render(IconSpec spec) async {
    final icon = glyphs[spec.icon] ?? Icons.apps;
    final full = await _png(1024, (canvas, s) {
      final rect = Rect.fromLTWH(0, 0, s, s);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(
            const Offset(0, 0),
            Offset(s, s),
            [spec.bg1, spec.bg2],
          ),
      );
      canvas.drawCircle(
        Offset(s * 0.5, s * 0.5),
        s * 0.36,
        Paint()..color = const Color(0x1FFFFFFF),
      );
      _glyph(canvas, s, icon, scale: 0.5);
    });
    final fg = await _png(1024, (canvas, s) {
      _glyph(canvas, s, icon, scale: 0.42);
    });
    return (full: full, foreground: fg);
  }

  /// يضيف ملفات الأيقونة وإعدادها إلى pubspec.yaml. يرجع القائمة المحدّثة.
  static Future<List<ProjectFile>> applyTo(
    List<ProjectFile> files,
    IconSpec spec, {
    bool icon = true,
    bool label = true,
  }) async {
    var out = List<ProjectFile>.of(files);
    if (icon) {
      final rendered = await render(spec);
      out = out
          .where((f) => f.path != fullPath && f.path != foregroundPath)
          .toList()
        ..add(ProjectFile(fullPath, rendered.full))
        ..add(ProjectFile(foregroundPath, rendered.foreground));
      final i = out.indexWhere((f) => f.path == 'pubspec.yaml');
      if (i >= 0) {
        out[i] = ProjectFile.text('pubspec.yaml', patchPubspec(out[i].text, spec));
      }
    }
    if (label && spec.label.isNotEmpty) {
      out = out.where((f) => f.path != labelPath).toList()..add(ProjectFile.text(labelPath, '${spec.label}\n'));
    }
    return out;
  }

  /// يضيف flutter_launcher_icons وإعداده (إن لم يكن موجوداً).
  static String patchPubspec(String pubspec, IconSpec spec) {
    if (pubspec.contains('flutter_launcher_icons')) return pubspec;
    var text = pubspec;
    final header = RegExp(r'^dev_dependencies:[ \t]*$', multiLine: true);
    if (header.hasMatch(text)) {
      text = text.replaceFirst(header, 'dev_dependencies:\n  flutter_launcher_icons: ^0.14.4');
    } else {
      text = '$text\ndev_dependencies:\n  flutter_launcher_icons: ^0.14.4\n';
    }
    if (!text.endsWith('\n')) text = '$text\n';
    return '$text\nflutter_launcher_icons:\n'
        '  android: true\n'
        '  ios: false\n'
        '  image_path: "$fullPath"\n'
        '  adaptive_icon_background: "${_hex(spec.bg1)}"\n'
        '  adaptive_icon_foreground: "$foregroundPath"\n'
        '  min_sdk_android: 21\n';
  }
}
