import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// ينظّف مفتاحاً/توكن ملصوقاً: يحذف المسافات والأسطر والرموز الخفية والاقتباس وكلمة Bearer.
String cleanSecret(String raw) {
  var t = raw.trim();
  t = t.replaceFirst(RegExp(r'^(Bearer|Token)\s+', caseSensitive: false), '');
  t = t.replaceAll(RegExp('[\\s\\u200B-\\u200F\\u202A-\\u202E\\u2060\\uFEFF]'), '');
  t = t.replaceAll(RegExp('^["\'`“”‘’]+|["\'`“”‘’]+\$'), '');
  return t;
}

/// حقل مفتاح/توكن: إظهار وإخفاء، زر لصق (ينظّف تلقائياً)، زر نسخ، ولصق/نسخ يدوي من القائمة المنبثقة.
class SecretField extends StatefulWidget {
  const SecretField({super.key, required this.controller, required this.decoration});

  final TextEditingController controller;
  final InputDecoration decoration;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  bool _hide = true;

  void _toast(String m) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = cleanSecret(data?.text ?? '');
    if (text.isEmpty) {
      _toast('الحافظة فارغة. انسخ المفتاح أولاً.');
      return;
    }
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _toast('تم لصق المفتاح (${text.length} حرفاً) وتنظيفه من المسافات.');
  }

  Future<void> _copy() async {
    final t = widget.controller.text;
    if (t.isEmpty) {
      _toast('لا يوجد شيء لنسخه.');
      return;
    }
    await Clipboard.setData(ClipboardData(text: t));
    _toast('تم نسخ المفتاح.');
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: _hide,
      enableInteractiveSelection: true,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      textDirection: TextDirection.ltr,
      inputFormatters: [
        TextInputFormatter.withFunction((oldValue, newValue) {
          final cleaned = cleanSecret(newValue.text);
          if (cleaned == newValue.text) return newValue;
          return TextEditingValue(text: cleaned, selection: TextSelection.collapsed(offset: cleaned.length));
        }),
      ],
      decoration: widget.decoration.copyWith(
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'لصق',
              icon: const Icon(Icons.content_paste),
              onPressed: _paste,
            ),
            IconButton(
              tooltip: 'نسخ',
              icon: const Icon(Icons.copy),
              onPressed: _copy,
            ),
            IconButton(
              tooltip: _hide ? 'إظهار' : 'إخفاء',
              icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _hide = !_hide),
            ),
          ],
        ),
      ),
    );
  }
}
