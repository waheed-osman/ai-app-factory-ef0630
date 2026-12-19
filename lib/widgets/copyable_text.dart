import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// نص قابل للتحديد مع زر نسخ ظاهر بجانبه (النسخ بالضغط المطوّل صعب على الهاتف).
class CopyableText extends StatelessWidget {
  const CopyableText(this.text, {super.key, this.style, this.ltr = false});

  final String text;
  final TextStyle? style;
  final bool ltr;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('تم النسخ'), duration: Duration(seconds: 2)));
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SelectableText(text, style: style, textDirection: ltr ? TextDirection.ltr : null),
        ),
        IconButton(
          tooltip: 'نسخ',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.copy_rounded, size: 20),
          onPressed: () => _copy(context),
        ),
      ],
    );
  }
}
