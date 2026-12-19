import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../providers/factory_controller.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/engineer_pack.dart';
import '../services/file_exporter.dart';
import '../services/http_transport.dart';
import '../services/provider_probe.dart';
import '../services/quota_ledger.dart';

/// المراقب: يعرف حالة كل مزوّد (GitHub / GitLab / أدوات الذكاء الاصطناعي) وسبب أي توقف أو انتهاء حصة.
class WatchdogScreen extends StatefulWidget {
  const WatchdogScreen({super.key});

  @override
  State<WatchdogScreen> createState() => _WatchdogScreenState();
}

class _WatchdogScreenState extends State<WatchdogScreen> {
  bool _busy = false;
  List<ProbeLine> _lines = const [];

  /// توكنات GitHub المكررة (نفس الحساب): تُحسب بعد الفحص الحي.
  List<String> _dupLogins = const [];
  List<String> _keepTokens = const [];

  Future<void> _sendPack() async {
    setState(() => _busy = true);
    try {
      final bytes = await EngineerPack.build(
        settings: context.read<SettingsController>().settings,
        factory: context.read<FactoryController>(),
        projects: context.read<ProjectsController>(),
      );
      await FileExporter.shareFile('engineer_pack.zip', bytes);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذّر تجهيز الحزمة: ${friendlyError(e)}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _probe() async {
    final s = context.read<SettingsController>().settings;
    setState(() {
      _busy = true;
      _lines = const [];
    });
    final t = HttpTransport();
    try {
      final p = ProviderProbe(t);
      final out = <ProbeLine>[];
      final gts = s.githubTokens.isEmpty ? const [''] : s.githubTokens;
      final seen = <String, String>{};
      final keep = <String>[];
      final dups = <String>[];
      if (s.builderAllowed('github')) {
        for (final t in gts) {
          final lines = await p.github(t);
          out.addAll(lines);
          String? login;
          for (final l in lines) {
            final m = RegExp(r'الحساب ([^)\s]+)\)').firstMatch(l.detail);
            if (l.title == 'GitHub: التوكن' && l.ok && m != null) login = m.group(1);
          }
          if (login == null || t.isEmpty) {
            keep.add(t);
          } else if (seen.containsKey(login)) {
            dups.add(login);
          } else {
            seen[login] = t;
            keep.add(t);
          }
        }
      }
      _dupLogins = dups;
      _keepTokens = keep.where((e) => e.isNotEmpty).toList();
      if (s.builderAllowed('gitlab')) out.addAll(await p.gitlab(s.gitlabToken));
      if (s.builderAllowed('circleci')) out.addAll(await p.circle(s.circleToken));
      if (mounted) setState(() => _lines = out);
    } finally {
      t.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// ينبّه إن كان لأداتين أو أكثر نفس المفتاح أو نفس الشركة (حصة واحدة مشتركة).
  String? _sharedAiNote(List<dynamic> profiles) {
    final byKey = <String, List<String>>{};
    final byHost = <String, List<String>>{};
    for (final p in profiles) {
      if (!p.enabled) continue;
      final key = '${p.apiKey}'.trim();
      if (key.isNotEmpty) byKey.putIfAbsent(key, () => []).add('${p.name}');
      final host = Uri.tryParse('${p.baseUrl}')?.host ?? '';
      if (host.isNotEmpty) byHost.putIfAbsent(host, () => []).add('${p.name}');
    }
    final lines = <String>[];
    for (final e in byKey.values) {
      if (e.length > 1) lines.add('• نفس المفتاح بالضبط: ${e.join(' + ')} — حصة واحدة مشتركة.');
    }
    for (final e in byHost.values) {
      if (e.length > 1 && !byKey.values.any((k) => k.length == e.length && k.toSet().containsAll(e))) {
        lines.add('• نفس الشركة: ${e.join(' + ')} — غالباً حصة مشتركة، فإضافة شركة مختلفة أنفع.');
      }
    }
    if (lines.isEmpty) return null;
    return 'تنبيه: أدوات تتشارك نفس الحصة\n${lines.join('\n')}';
  }

  String _date(DateTime d) {
    final l = d.toLocal();
    return '${l.year}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  String _ago(int ms) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (d.inMinutes < 1) return 'الآن';
    if (d.inHours < 1) return 'منذ ${d.inMinutes} د';
    if (d.inDays < 1) return 'منذ ${d.inHours} س';
    return 'منذ ${d.inDays} يوم';
  }

  Widget _providerCard(ThemeData theme, String id, bool configured, {String? label}) {
    final led = QuotaLedger.instance;
    final blocked = led.blockedReason(id);
    final until = led.blockedUntil(id);
    final used = led.minutesThisMonth(id);
    final limit = QuotaLedger.monthlyFreeMinutes[id] ?? (id.startsWith('github:') ? 2000 : 0);
    final Color color;
    final String status;
    if (!configured) {
      color = Colors.grey;
      status = 'غير مُعدّ (لا يوجد توكن)';
    } else if (blocked != null) {
      color = Colors.red;
      status = 'موقوف مؤقتاً';
    } else {
      color = Colors.green;
      status = 'متاح';
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.circle, size: 12, color: color),
              const SizedBox(width: 8),
              Text(label ?? QuotaLedger.nameOf(id), style: theme.textTheme.titleMedium),
              const Spacer(),
              Text(status, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
            ]),
            if (blocked != null) ...[
              const SizedBox(height: 6),
              Text('السبب: $blocked', style: theme.textTheme.bodySmall),
              if (until != null) Text('يُعاد التجريب بعد: ${_date(until)}', style: theme.textTheme.bodySmall),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(onPressed: () => led.unblock(id), child: const Text('ارفع الإيقاف وجرّب الآن')),
              ),
            ],
            if (limit > 0) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: (used / limit).clamp(0.0, 1.0)),
              const SizedBox(height: 4),
              Text(
                'بنى المصنع ${used.toStringAsFixed(0)} دقيقة هذا الشهر (الحد المجاني التقريبي $limit). الرقم من قياس المصنع نفسه وقد يختلف عن عدّاد الموقع.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sc = context.watch<SettingsController>();
    final s = sc.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('المراقب (الحصص والأعطال)')),
      body: ListenableBuilder(
        listenable: QuotaLedger.instance,
        builder: (context, _) {
          final events = QuotaLedger.instance.events;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                color: theme.colorScheme.secondaryContainer,
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'المراقب يسجّل كل نجاح وفشل لكل مزوّد، ويعرف سبب التوقف (حصة منتهية، توكن، توثيق، حد طلبات، شبكة). '
                    'وقبل كل بناء يتجنب المصنع المزوّد الموقوف ويبني على البديل مع ذكر السبب في السجل.',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _sendPack,
                icon: const Icon(Icons.engineering),
                label: const Text('حزمة المهندس (كل المشاريع والسجلات في ملف واحد)'),
              ),
              const SizedBox(height: 8),
              if (s.builderAllowed('github'))
                if (s.githubTokens.isEmpty)
                  _providerCard(theme, 'github', false)
                else
                  for (var i = 0; i < s.githubTokens.length; i++)
                    _providerCard(theme, QuotaLedger.githubKey(s.githubTokens[i]), true, label: 'GitHub Actions — حساب ${i + 1}'),
              if (s.builderAllowed('gitlab')) _providerCard(theme, 'gitlab', s.gitlabReady),
              if (s.builderAllowed('circleci')) _providerCard(theme, 'circleci', s.circleReady),
              if (s.builderAllowed('pc')) _providerCard(theme, 'pc', s.pcReady),
              if (s.builderAllowed('codemagic')) _providerCard(theme, 'codemagic', s.cmReady),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy ? null : _probe,
                icon: const Icon(Icons.health_and_safety_outlined),
                label: const Text('افحص الآن (حي)'),
              ),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
              if (_dupLogins.isNotEmpty)
                Card(
                  color: Theme.of(context).colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${_dupLogins.length} من توكنات GitHub لنفس الحساب (${_dupLogins.toSet().join('، ')}) — لا فائدة منها: الحصة والحد واحد، والتبديل بينها لا يزيد شيئاً.'),
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: () async {
                            final sc = context.read<SettingsController>();
                            final cur = sc.settings;
                            final k = _keepTokens;
                            await sc.update(cur.copyWith(
                              githubToken: k.isEmpty ? '' : k.first,
                              githubExtraTokens: k.length > 1 ? k.skip(1).join('\n') : '',
                            ));
                            if (mounted) setState(() => _dupLogins = const []);
                          },
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('احذف التوكنات المكررة (أبقِ واحداً لكل حساب)'),
                        ),
                      ],
                    ),
                  ),
                ),
              for (final l in _lines)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(l.ok ? Icons.check_circle : Icons.error, color: l.ok ? Colors.green : Colors.red),
                  title: Text(l.title),
                  subtitle: Text('${l.detail}${l.advice.isEmpty ? '' : '\n➜ ${l.advice}'}'),
                  isThreeLine: l.advice.isNotEmpty,
                ),
              const Divider(height: 32),
              if (_sharedAiNote(s.profiles) != null)
                Card(
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(_sharedAiNote(s.profiles)!)),
                ),
              Text('أدوات الذكاء الاصطناعي', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              if (s.profiles.isEmpty) const Text('لا توجد أدوات مُضافة.'),
              for (final p in s.profiles)
                Builder(builder: (context) {
                  final st = sc.stats.stat(p.id);
                  final left = sc.stats.cooldownLeftSeconds(p.id);
                  final err = st.lastError;
                  final kind = err == null ? 'ok' : QuotaLedger.classify(err);
                  final quota = kind == 'quota' || (err != null && RegExp(r'quota|exceeded|resource_exhausted|insufficient|credit|429|حصة').hasMatch(err.toLowerCase()));
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      err == null ? Icons.check_circle_outline : (quota ? Icons.hourglass_disabled : Icons.error_outline),
                      color: err == null ? Colors.green : (quota ? Colors.orange : Colors.red),
                    ),
                    title: Text('${p.name} — ${p.model}'),
                    subtitle: Text(
                      err == null
                          ? 'سليمة (نجح ${st.ok} / فشل ${st.fail})'
                          : '${quota ? 'غالباً انتهت الحصة المجانية أو حد الطلبات. ' : ''}آخر خطأ: $err'
                              '${left > 0 ? '\nمتوقفة مؤقتاً ${left ~/ 60} دقيقة، ثم تُجرَّب تلقائياً.' : ''}',
                    ),
                    isThreeLine: err != null,
                  );
                }),
              const Divider(height: 32),
              Text('أخطاء التطبيق (للنسخ بدل الصور)', style: theme.textTheme.titleMedium),
              ValueListenableBuilder<int>(
                valueListenable: ErrorJournal.changes,
                builder: (context, _, __) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (ErrorJournal.entries.isEmpty)
                      const Padding(padding: EdgeInsets.only(top: 8), child: Text('لا أخطاء مسجّلة.'))
                    else ...[
                      for (final e in ErrorJournal.entries.take(8))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.bug_report_outlined),
                          title: Text(e.message, maxLines: 3, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${e.type} — ${_ago(e.t)}'),
                        ),
                      Wrap(spacing: 8, children: [
                        FilledButton.icon(
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: ErrorJournal.report()));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('نُسخ سجل الأخطاء. الصقه في المحادثة.')));
                            }
                          },
                          icon: const Icon(Icons.copy),
                          label: const Text('انسخ سجل الأخطاء'),
                        ),
                        TextButton(onPressed: ErrorJournal.clear, child: const Text('مسح')),
                      ]),
                    ],
                  ],
                ),
              ),
              const Divider(height: 32),
              Text('سجل الأحداث', style: theme.textTheme.titleMedium),
              if (events.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('لا أحداث بعد. سيمتلئ بعد أول بناء.')),
              for (final e in events.take(40))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    e.kind == 'ok' ? Icons.check_circle_outline : (e.kind == 'build' ? Icons.build_circle_outlined : Icons.report_problem_outlined),
                    color: e.kind == 'ok' ? Colors.green : (e.kind == 'build' ? Colors.blueGrey : Colors.orange),
                  ),
                  title: Text('${QuotaLedger.nameOf(e.provider)}: ${QuotaLedger.kindLabel(e.kind)}'),
                  subtitle: Text('${e.reason}${e.minutes > 0 ? ' (${e.minutes.toStringAsFixed(1)} د)' : ''} — ${_ago(e.t)}'),
                ),
            ],
          );
        },
      ),
    );
  }
}
