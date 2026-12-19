import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../providers/settings_controller.dart';
import '../services/build_vault.dart';
import '../services/file_exporter.dart';

/// خزنة التطبيقات: كل ما بُني سابقاً، يُنزَّل ويُثبَّت مجدداً في أي وقت.
class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  String? _busyId;

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  static String _size(int b) {
    if (b <= 0) return '';
    if (b >= 1048576) return '${(b / 1048576).toStringAsFixed(1)} MB';
    return '${(b / 1024).round()} KB';
  }

  static String _date(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final l = d.toLocal();
    return '${l.year}/${two(l.month)}/${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  Future<void> _share(VaultEntry e) async {
    final vault = context.read<BuildVault>();
    final tokens = context.read<SettingsController>().settings.githubTokens;
    setState(() => _busyId = e.id);
    try {
      await vault.share(e, tokens);
    } catch (err) {
      _snack(friendlyError(err));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _delete(VaultEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('حذف من الخزنة'),
        content: Text('سيُحذف الملف المحفوظ لـ «${e.name}» من الجهاز. لن يتأثر المستودع على GitHub.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok == true && mounted) await context.read<BuildVault>().remove(e.id);
  }

  @override
  Widget build(BuildContext context) {
    final vault = context.watch<BuildVault>();
    final theme = Theme.of(context);
    final items = vault.items;
    return Scaffold(
      appBar: AppBar(title: const Text('خزنة التطبيقات')),
      body: SafeArea(
        child: items.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'لا توجد تطبيقات بعد. كل تطبيق ينجح بناؤه يُحفظ هنا تلقائياً، وتستطيع تنزيله أو تثبيته في أي وقت.',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    color: theme.colorScheme.surfaceContainerHighest,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text(
                        'كل تطبيق يُحفظ هنا تلقائياً عند نجاح بنائه، فلا يضيع إن فشل التنزيل أو أغلقت الصفحة. '
                        'إن لم تكن النسخة على الجهاز يُنزَّل الملف من GitHub (يحتفظ به 90 يوماً).',
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final e in items)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(e.isApk ? Icons.android : (e.isAab ? Icons.shop_two_outlined : Icons.language)),
                                const SizedBox(width: 8),
                                Expanded(child: Text(e.name, style: theme.textTheme.titleMedium)),
                                PopupMenuButton<String>(
                                  onSelected: (v) {
                                    if (v == 'del') _delete(e);
                                    if (v == 'repo' && e.repoFullName != null) {
                                      FileExporter.openUrl('https://github.com/${e.repoFullName}');
                                    }
                                    if (v == 'web' && e.webUrl != null) FileExporter.openUrl(e.webUrl!);
                                  },
                                  itemBuilder: (_) => [
                                    if (e.repoFullName != null)
                                      const PopupMenuItem(value: 'repo', child: Text('فتح المستودع')),
                                    if (e.webUrl != null) const PopupMenuItem(value: 'web', child: Text('فتح الموقع')),
                                    const PopupMenuItem(value: 'del', child: Text('حذف من الخزنة')),
                                  ],
                                ),
                              ],
                            ),
                            Text(
                              '${e.isApk ? 'APK' : (e.isAab ? 'AAB (Google Play)' : 'ويب')} • ${_date(e.createdAt)}'
                              '${_size(e.sizeBytes).isEmpty ? '' : ' • ${_size(e.sizeBytes)}'}',
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  label: Text(e.hasLocal ? 'محفوظ على الجهاز ✓' : 'على GitHub فقط'),
                                ),
                                const Spacer(),
                                FilledButton.icon(
                                  onPressed: _busyId != null ? null : () => _share(e),
                                  icon: _busyId == e.id
                                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                                      : const Icon(Icons.download),
                                  label: Text(e.isApk ? 'تحميل / تثبيت' : 'تحميل'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
