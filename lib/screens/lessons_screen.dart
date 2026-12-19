import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/fix_book.dart';
import '../services/lesson_store.dart';

String _catLabel(String c) {
  switch (c) {
    case 'dependency':
      return 'حزم';
    case 'dart':
      return 'كود Dart';
    case 'gradle':
      return 'Gradle';
    case 'sdk':
      return 'SDK';
    case 'test':
      return 'اختبار';
    case 'network':
      return 'شبكة';
    case 'memory':
      return 'ذاكرة';
    case 'infra':
      return 'حساب GitHub';
    case 'validator':
      return 'فحص محلي';
    default:
      return 'أخرى';
  }
}

String _ago(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inMinutes < 1) return 'الآن';
  if (d.inHours < 1) return 'منذ ${d.inMinutes} د';
  if (d.inDays < 1) return 'منذ ${d.inHours} س';
  return 'منذ ${d.inDays} يوم';
}

/// شاشة سجل الدروس (الأخطاء السابقة وما أصلحها).
class LessonsScreen extends StatelessWidget {
  const LessonsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجل الدروس')),
      body: const SafeArea(child: LessonsBody()),
    );
  }
}

class LessonsBody extends StatelessWidget {
  const LessonsBody({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LessonStore>();
    final theme = Theme.of(context);
    final items = [...store.items]..sort((a, b) => b.lastAt.compareTo(a.lastAt));
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: theme.colorScheme.surfaceContainerHighest,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'كلما فشل بناء يسجّل المصنع سببه، وإن نجح الإصلاح يحفظ ما أصلحه. أهم الدروس تُرسل تلقائياً للذكاء الاصطناعي '
              'قبل كل توليد أو إصلاح لتفادي تكرار نفس الخطأ.',
            ),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('التعلّم التلقائي من الأخطاء'),
          subtitle: const Text('عند الإيقاف يتوقف التسجيل وحقن الدروس (تبقى الدروس الثابتة).'),
          value: store.enabled,
          onChanged: store.setEnabled,
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('مرجع الإصلاح التلقائي (يعالج دون ذكاء اصطناعي)'),
          subtitle: const Text('قواعد تُطبَّق فور ظهور العطل المعروف، ثم يتولى العامل الذكي ما لا تغطيه'),
          children: [
            for (final t in FixBook.ruleTitles)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('• $t', style: theme.textTheme.bodySmall)),
              ),
          ],
        ),
        if (store.knownPackages.isNotEmpty || store.apkPackages.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('حزم مجرَّبة (${store.knownPackages.length}) • من تطبيقات APK (${store.apkPackages.length})'),
            subtitle: const Text('إصدارات نجح بناؤها تُفضَّل تلقائياً عند التوليد والإصلاح'),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  [
                    for (final e in store.knownPackages.entries) '${e.key} ${e.value.version} (×${e.value.count})',
                  ].join('\n'),
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              if (store.apkPackages.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'من APK: ${store.apkPackages.keys.take(40).join(', ')}',
                      textDirection: TextDirection.ltr,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
              TextButton(onPressed: store.clearKnown, child: const Text('مسح الحزم المجرَّبة')),
            ],
          ),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text('لا توجد دروس بعد. ستظهر هنا بعد أول فشل بناء.')),
          ),
        for (final l in items)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Chip(
                        label: Text(_catLabel(l.category)),
                        visualDensity: VisualDensity.compact,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'تكرر ${l.count} مرة • أُصلح ${l.fixedCount}${l.autoCount > 0 ? ' • طُبّق آلياً ${l.autoCount}' : ''} • ${_ago(l.lastAt)}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => store.remove(l.id),
                      ),
                    ],
                  ),
                  Text(l.cause, style: theme.textTheme.titleSmall),
                  if (l.sample.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        l.sample,
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                      ),
                    ),
                  if (l.fix.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('✔ ما أصلحه: ${l.fix}', style: theme.textTheme.bodySmall),
                    ),
                ],
              ),
            ),
          ),
        if (items.isNotEmpty)
          TextButton.icon(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('مسح كل الدروس؟'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('مسح')),
                  ],
                ),
              );
              if (ok == true) await store.clear();
            },
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('مسح كل الدروس'),
          ),
      ],
    );
  }
}
