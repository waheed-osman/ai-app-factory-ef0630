import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/aab_inspector.dart';

/// بطاقة نتيجة فحص ملف AAB بعد بنائه.
class AabReportCard extends StatelessWidget {
  const AabReportCard({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    final r = AabInspector.inspect(bytes);
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(r.allOk ? 'فحص الملف: سليم ✔' : 'فحص الملف: فيه ملاحظات', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            for (final c in r.checks)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      c.ok ? (c.warn ? Icons.info_outline : Icons.check_circle_outline) : (c.warn ? Icons.warning_amber : Icons.cancel_outlined),
                      size: 18,
                      color: c.ok && !c.warn ? Colors.green : (c.warn ? Colors.orange : theme.colorScheme.error),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text('${c.title}: ${c.detail}')),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            Text('هذا فحص أولي محلي؛ Google Play تفحص الملف بنفسها عند الرفع.', style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
