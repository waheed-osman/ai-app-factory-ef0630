import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/factory_controller.dart';
import '../providers/manager_controller.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../screens/lessons_screen.dart';
import '../services/lesson_store.dart';
import '../services/kotlin_activity.dart';
import '../services/manager_report.dart';

/// طبقة فوق كل الشاشات تحمل زر المدير الذكي العائم (قابل للسحب).
class ManagerOverlay extends StatefulWidget {
  const ManagerOverlay({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<ManagerOverlay> createState() => _ManagerOverlayState();
}

class _ManagerOverlayState extends State<ManagerOverlay> {
  static const double _size = 54;
  Offset? _pos;

  void _open() {
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null) return;
    showModalBottomSheet<void>(
      context: ctx,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const FractionallySizedBox(heightFactor: 0.94, child: ManagerSheet()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = context.watch<FactoryController>();
    final kt = context.watch<KotlinActivity>().working;
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final maxX = size.width - _size - 4;
    final maxY = size.height - mq.padding.bottom - _size - 4;
    final raw = _pos ?? Offset(12, size.height - mq.padding.bottom - 190);
    final pos = Offset(raw.dx.clamp(4.0, maxX < 4 ? 4.0 : maxX).toDouble(), raw.dy.clamp(mq.padding.top + 4, maxY < 8 ? 8.0 : maxY).toDouble());
    final cs = Theme.of(context).colorScheme;

    final Color bg;
    final IconData icon;
    switch (kt && f.phase == FactoryPhase.idle ? FactoryPhase.working : f.phase) {
      case FactoryPhase.working:
        bg = cs.primary;
        icon = Icons.support_agent;
      case FactoryPhase.failure:
        bg = cs.error;
        icon = Icons.report_problem_outlined;
      case FactoryPhase.success:
        bg = Colors.green.shade700;
        icon = Icons.check_circle_outline;
      case FactoryPhase.idle:
        bg = cs.secondary;
        icon = Icons.support_agent;
    }

    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        Positioned(
          left: pos.dx,
          top: pos.dy,
          child: GestureDetector(
            onTap: _open,
            onPanUpdate: (d) => setState(() => _pos = Offset(pos.dx + d.delta.dx, pos.dy + d.delta.dy)),
            child: Material(
              elevation: 6,
              shape: const CircleBorder(),
              color: bg,
              child: SizedBox(
                width: _size,
                height: _size,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (f.working || kt)
                      const SizedBox(
                        width: _size - 6,
                        height: _size - 6,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white70),
                      ),
                    Icon(icon, color: Colors.white, size: 26),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// لوحة المدير: تقرير مباشر + محادثة + دروس.
class ManagerSheet extends StatelessWidget {
  const ManagerSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.dashboard_outlined), text: 'التقرير'),
              Tab(icon: Icon(Icons.chat_outlined), text: 'اسأل المدير'),
              Tab(icon: Icon(Icons.school_outlined), text: 'الدروس'),
            ],
          ),
          const Expanded(
            child: TabBarView(children: [_ReportTab(), _ChatTab(), LessonsBody()]),
          ),
        ],
      ),
    );
  }
}

FactorySnapshot _snap(BuildContext context) => buildSnapshot(
      context.watch<FactoryController>(),
      context.watch<SettingsController>(),
      context.watch<ProjectsController>(),
      context.watch<LessonStore>(),
    );

class _ReportTab extends StatelessWidget {
  const _ReportTab();

  @override
  Widget build(BuildContext context) {
    final s = _snap(context);
    final theme = Theme.of(context);
    final causes = ManagerReport.causes(s);
    final events = ManagerReport.keyEvents(s.logs);
    final Color statusColor = s.phase == 'failure'
        ? theme.colorScheme.error
        : s.phase == 'success'
            ? Colors.green.shade700
            : theme.colorScheme.primary;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.circle, size: 12, color: statusColor),
                    const SizedBox(width: 8),
                    Text(ManagerReport.phaseLabel(s), style: theme.textTheme.titleMedium),
                  ],
                ),
                if (s.phase != 'idle') ...[
                  const SizedBox(height: 6),
                  Text('المشروع: ${s.projectName} • ${s.targetLabel}'),
                  if (s.stageMessage.isNotEmpty) Text('المرحلة: ${s.stageMessage}'),
                  if (s.working) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                ],
                for (final b in s.builds)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('• ${b.label}: ${b.status} (محاولة ${b.attempt})'),
                  ),
                if (s.queue.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('في الطابور: ${s.queue.join(' ، ')}'),
                  ),
              ],
            ),
          ),
        ),
        if (causes.isNotEmpty)
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('أسباب الفشل المرصودة', style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onErrorContainer)),
                  const SizedBox(height: 6),
                  for (final c in causes.take(6))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $c', style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                    ),
                ],
              ),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.icon(
              onPressed: () {
                DefaultTabController.of(context).animateTo(1);
                _askAi(context, 'حلّل الوضع الحالي: إيه اللي حصل؟ وليه فشل (لو فشل)؟ وإيه الخطوة الجاية؟');
              },
              icon: const Icon(Icons.psychology_outlined),
              label: const Text('تحليل ذكي للوضع'),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: ManagerReport.text(s)));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(const SnackBar(content: Text('تم نسخ التقرير')));
              },
              icon: const Icon(Icons.copy),
              label: const Text('نسخ التقرير'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ExpansionTile(
          initiallyExpanded: s.working,
          tilePadding: EdgeInsets.zero,
          title: const Text('الخط الزمني المباشر'),
          children: [
            if (events.isEmpty) const Align(alignment: AlignmentDirectional.centerStart, child: Text('لا أحداث بعد.')),
            for (final e in events)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(e, style: theme.textTheme.bodySmall),
                ),
              ),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('النظام من الداخل (الأدوات والحسابات)'),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'حسابات GitHub: ${s.githubAccounts} • Netlify: ${s.netlify ? 'مفعّل' : 'غير مفعّل'}\n'
                'مشاريع محفوظة: ${s.projectsCount} • دروس: ${s.lessonsCount}',
                style: theme.textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 6),
            for (final t in s.tools)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '• ${t.name} — ${!t.enabled ? 'معطّلة' : t.cooldownSeconds > 0 ? 'موقوفة ${t.cooldownSeconds}ث' : 'جاهزة'}'
                    ' — نجاح ${t.ok} / فشل ${t.fail}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
          ],
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.open_in_new),
          title: const Text('فتح سجل الدروس كشاشة كاملة'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LessonsScreen())),
        ),
      ],
    );
  }
}

void _askAi(BuildContext context, String question) {
  final f = context.read<FactoryController>();
  final s = context.read<SettingsController>();
  final p = context.read<ProjectsController>();
  final l = context.read<LessonStore>();
  final snap = buildSnapshot(f, s, p, l);
  context.read<ManagerChat>().ask(
        question,
        settings: s.settings,
        stats: s.stats,
        context: ManagerReport.contextForAi(snap, lessons: l.promptBlock(limit: 6, maxChars: 1500)),
      );
}

class _ChatTab extends StatefulWidget {
  const _ChatTab();

  @override
  State<_ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends State<_ChatTab> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send([String? text]) {
    final q = (text ?? _input.text).trim();
    if (q.isEmpty) return;
    _input.clear();
    _askAi(context, q);
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final chat = context.watch<ManagerChat>();
    final theme = Theme.of(context);
    return Column(
      children: [
        Expanded(
          child: chat.messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('اسأل المدير عن أي شيء في المصنع: حالة المشروع، سبب الفشل، أدوات الذكاء الاصطناعي...', textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final q in const ['ليه فشل؟', 'إيه الخطوة الجاية؟', 'لخّص الوضع'])
                              ActionChip(label: Text(q), onPressed: () => _send(q)),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (final m in chat.messages)
                      Align(
                        alignment: m.fromUser ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.all(10),
                          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.85),
                          decoration: BoxDecoration(
                            color: m.fromUser ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: SelectableText(m.text),
                        ),
                      ),
                    if (chat.busy) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
                  ],
                ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(12, 4, 12, 8 + MediaQuery.of(context).viewInsets.bottom),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(hintText: 'اكتب سؤالك للمدير...', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: chat.busy ? null : () => _send(),
                icon: const Icon(Icons.send),
              ),
              if (chat.messages.isNotEmpty)
                IconButton(onPressed: chat.busy ? null : chat.clear, icon: const Icon(Icons.delete_outline)),
            ],
          ),
        ),
      ],
    );
  }
}
