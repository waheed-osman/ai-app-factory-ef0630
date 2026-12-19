import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/settings_controller.dart';
import '../services/factory_manual.dart';
import '../services/file_exporter.dart';

/// دليل المصنع الكامل (يتحدّث تلقائياً من الإعدادات والكود الحالي).
class GuideScreen extends StatelessWidget {
  const GuideScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsController>().settings;
    final sections = FactoryManual.build(settings);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('دليل المصنع ${FactoryManual.version}'),
        actions: [
          IconButton(
            tooltip: 'نسخ الدليل',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: FactoryManual.asText(settings)));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم نسخ الدليل')));
              }
            },
          ),
          IconButton(
            tooltip: 'مشاركة كملف نصي',
            icon: const Icon(Icons.share),
            onPressed: () async {
              try {
                await FileExporter.shareFile('app_factory_guide.txt', Uint8List.fromList(utf8.encode(FactoryManual.asText(settings))));
              } catch (_) {}
            },
          ),
        ],
      ),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: sections.length,
          itemBuilder: (context, i) {
            final s = sections[i];
            return Card(
              child: ExpansionTile(
                initiallyExpanded: i == 0,
                title: Text(s.title, style: theme.textTheme.titleMedium),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [SelectableText(s.body, style: theme.textTheme.bodyMedium?.copyWith(height: 1.6))],
              ),
            );
          },
        ),
      ),
    );
  }
}
