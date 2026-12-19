import 'package:flutter/material.dart';

import '../services/design_brief.dart';

/// معاينة ثابتة (بدون ضغط أو تشغيل) لشكل التطبيق: 3 شاشات تقريبية بالألوان والتنسيق المقترحين.
/// الغرض عرض الهوية (الألوان، الزوايا، الكروت، الأزرار، الشريط السفلي) لا محتوى التطبيق الفعلي.
class DesignPreview extends StatelessWidget {
  const DesignPreview({super.key, required this.brief, required this.dark});

  final DesignBrief brief;
  final bool dark;

  static ThemeData themeFor(DesignBrief b, bool dark) {
    final s = b.surfaces(dark);
    final bg = Color(DesignBrief.argb(s[0]));
    final border = Color(DesignBrief.argb(s[2]));
    final scheme = ColorScheme.fromSeed(
      seedColor: Color(DesignBrief.argb(b.seed)),
      brightness: dark ? Brightness.dark : Brightness.light,
    ).copyWith(
      secondary: Color(DesignBrief.argb(b.secondary)),
      tertiary: Color(DesignBrief.argb(b.tertiary)),
      surface: bg,
      outlineVariant: border,
    );
    return ThemeData(useMaterial3: true, colorScheme: scheme, scaffoldBackgroundColor: bg);
  }

  @override
  Widget build(BuildContext context) {
    final rtl = RegExp(r'[؀-ۿ]').hasMatch('${brief.appName}${brief.tabs.join()}');
    return Theme(
      data: themeFor(brief, dark),
      child: Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: SizedBox(
          height: 470,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            children: [
              for (var i = 0; i < 3; i++) ...[
                _Phone(brief: brief, dark: dark, page: i),
                const SizedBox(width: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Phone extends StatelessWidget {
  const _Phone({required this.brief, required this.dark, required this.page});

  final DesignBrief brief;
  final bool dark;
  final int page;

  Color _c(String hex) => Color(DesignBrief.argb(hex));

  static const List<IconData> _rowIcons = [Icons.event_rounded, Icons.task_alt_rounded, Icons.bookmark_rounded, Icons.bolt_rounded];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final s = brief.surfaces(dark);
    final card = _c(s[1]);
    final border = _c(s[2]);
    return Container(
      width: 220,
      decoration: BoxDecoration(
        color: t.scaffoldBackgroundColor,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: c.outlineVariant, width: 2),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: IgnorePointer(
        child: Column(
          children: [
            const SizedBox(height: 20),
            Expanded(
              child: ClipRect(
                child: SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: page == 0
                      ? _home(c, card, border)
                      : page == 1
                          ? _list(c, card, border)
                          : _settings(c, card, border),
                ),
              ),
            ),
            _nav(c, card, border),
          ],
        ),
      ),
    );
  }

  Widget _iconBox(ColorScheme c, IconData icon, {Color? color}) {
    final col = color ?? c.primary;
    return Container(
      padding: const EdgeInsets.all(7),
      decoration: BoxDecoration(color: col.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(12)),
      child: Icon(icon, size: 16, color: col),
    );
  }

  BoxDecoration _cardBox(Color card, Color border) => BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(brief.cardRadius),
        border: Border.all(color: border),
      );

  Widget _home(ColorScheme c, Color card, Color border) {
    final tabs = brief.tabs;
    final items = brief.items;
    Widget chip(String text) => Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(99)),
            child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 10)),
          ),
        );
    Widget tile(IconData icon, String label, Color tint) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: _cardBox(card, border),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _iconBox(c, icon, color: tint),
                const SizedBox(height: 8),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [_c(brief.seed), _c(brief.secondary)],
            ),
            borderRadius: BorderRadius.circular(brief.cardRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(brief.appName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(items[0], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 11)),
              const SizedBox(height: 10),
              Row(children: [chip(items[1]), const SizedBox(width: 6), chip(tabs[0])]),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(tabs[1], style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Row(
          children: [
            tile(Icons.insights_rounded, tabs[1], c.primary),
            const SizedBox(width: 8),
            tile(Icons.favorite_rounded, tabs[tabs.length - 1], c.tertiary),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            tile(Icons.event_rounded, items[0], c.secondary),
            const SizedBox(width: 8),
            tile(Icons.star_rounded, items[1], c.primary),
          ],
        ),
      ],
    );
  }

  Widget _list(ColorScheme c, Color card, Color border) {
    final items = brief.items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(brief.tabs[1], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        for (var i = 0; i < 4; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: _cardBox(card, border),
            child: Row(
              children: [
                _iconBox(c, _rowIcons[i]),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(items[i % items.length], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 5),
                      Container(height: 6, width: 70, decoration: BoxDecoration(color: c.onSurface.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(3))),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(color: c.tertiary.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(99)),
                  child: Icon(Icons.check_rounded, size: 12, color: c.tertiary),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _settings(ColorScheme c, Color card, Color border) {
    final tabs = brief.tabs;
    final items = brief.items;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(brief.buttonRadius));
    Widget row(IconData icon, String label, bool on) => Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: _cardBox(card, border),
          child: Row(
            children: [
              _iconBox(c, icon),
              const SizedBox(width: 8),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
              Switch(value: on, onChanged: (_) {}),
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tabs[tabs.length - 1], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: card,
            borderRadius: BorderRadius.circular(brief.fieldRadius),
            border: Border.all(color: border),
          ),
          child: Text(items[0], maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: c.onSurface.withValues(alpha: 0.55))),
        ),
        row(Icons.notifications_rounded, items[1], true),
        row(Icons.dark_mode_rounded, items[0], false),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: () {},
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10), shape: shape, textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                child: Text(tabs[0], maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: () {},
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10), shape: shape, side: BorderSide(color: border), textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                child: Text(tabs[1], maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _nav(ColorScheme c, Color card, Color border) {
    final tabs = brief.tabs;
    final selected = page == 2 ? tabs.length - 1 : page;
    IconData iconFor(int i) {
      if (i == 0) return Icons.home_rounded;
      if (i == tabs.length - 1) return Icons.settings_rounded;
      return i == 1 ? Icons.list_alt_rounded : Icons.insights_rounded;
    }

    return Container(
      height: 54,
      decoration: BoxDecoration(color: card, border: Border(top: BorderSide(color: border))),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 40,
                    height: 22,
                    decoration: BoxDecoration(
                      color: i == selected ? c.primary.withValues(alpha: 0.18) : Colors.transparent,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Icon(iconFor(i), size: 16, color: i == selected ? c.primary : c.onSurface.withValues(alpha: 0.6)),
                  ),
                  const SizedBox(height: 2),
                  Text(tabs[i], maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: i == selected ? c.primary : c.onSurface.withValues(alpha: 0.6))),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
