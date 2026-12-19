import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../providers/factory_controller.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/ai_router.dart';
import '../services/file_exporter.dart';
import '../services/http_transport.dart';
import '../services/project_importer.dart';
import '../services/code_lint.dart';
import '../services/project_inspector.dart';
import '../services/project_validator.dart';
import '../services/project_packager.dart';
import '../services/worker_service.dart';

/// قسم العمال: الفاحص (محلي) + العامل المكمّل (ذكاء اصطناعي) يكتب الجزء الناقص أو يحذف المعطوب.
class WorkersScreen extends StatefulWidget {
  const WorkersScreen({super.key, required this.selector});

  /// مُختار نوع البناء (من الشاشة الرئيسية).
  final Widget selector;

  @override
  State<WorkersScreen> createState() => _WorkersScreenState();
}

class _WorkersScreenState extends State<WorkersScreen> {
  List<ProjectFile>? _files;
  String _name = '';
  ProjectMeta? _meta;
  List<Finding> _findings = const [];
  WorkerMode _mode = WorkerMode.auto;
  final _extra = TextEditingController();
  WorkerPlan? _plan;
  Set<String> _selected = {};
  bool _busy = false;
  String? _error;
  String? _info;

  /// الملفات بعد تطبيق الخطة.
  List<ProjectFile>? _patched;

  @override
  void dispose() {
    _extra.dispose();
    super.dispose();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  void _load(String name, List<ProjectFile> files, ProjectMeta? meta) {
    setState(() {
      _name = name;
      _files = files;
      _meta = meta;
      _findings = CodeLint.deep(files);
      _plan = null;
      _info = null;
      _selected = {};
      _patched = null;
      _error = null;
    });
  }

  Future<void> _pickFromLibrary() async {
    final projects = context.read<ProjectsController>();
    final meta = await showModalBottomSheet<ProjectMeta>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: projects.items.isEmpty
            ? const Padding(padding: EdgeInsets.all(24), child: Text('لا توجد مشاريع محفوظة بعد.'))
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final m in projects.items)
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(m.name),
                      subtitle: Text('${m.statusLabel} • ${m.fileCount} ملف'),
                      onTap: () => Navigator.pop(c, m),
                    ),
                ],
              ),
      ),
    );
    if (meta == null) return;
    setState(() => _busy = true);
    try {
      final files = await projects.loadFiles(meta.id);
      _load(meta.name, files, meta);
    } catch (e) {
      _snack(friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickZip() async {
    setState(() => _busy = true);
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['zip', 'apk'], withData: false);
      if (r == null || r.files.isEmpty) return;
      final picked = r.files.first;
      Uint8List? bytes = picked.bytes;
      if (bytes == null && picked.path != null) bytes = await File(picked.path!).readAsBytes();
      if (bytes == null) throw const FactoryException('تعذر قراءة الملف.');
      final p = await ProjectImporter.importInBackground(bytes);
      _load(p.name, p.files, null);
    } catch (e) {
      _snack(friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// مراجعة المشروع كله بالذكاء الاصطناعي (أخطاء تجميع لا يلتقطها الفاحص المحلي).
  Future<void> _runReview() async {
    final files = _files;
    if (files == null) return;
    final s = context.read<SettingsController>();
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
      _plan = null;
      _patched = null;
    });
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: s.settings, transport: transport, stats: s.stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات.');
      }
      final plan = await ProjectWorker.review(router: router, files: files);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _selected = {
          for (final f in plan.adds) f.path,
          for (final f in plan.modifies) f.path,
          ...plan.deletes,
        };
        if (plan.isEmpty) {
          _info = plan.notes.isEmpty
              ? 'راجع العامل كل الملفات ولم يجد أخطاء تفشل البناء.'
              : 'اقترح العامل رقعاً لكن لم تنطبق على الكود:\n${plan.notes.take(6).join('\n')}';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      transport.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runWorker() async {
    final files = _files;
    if (files == null || _findings.isEmpty) return;
    final s = context.read<SettingsController>();
    setState(() {
      _busy = true;
      _error = null;
      _plan = null;
      _patched = null;
    });
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: s.settings, transport: transport, stats: s.stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات.');
      }
      final plan = await ProjectWorker.run(
        router: router,
        files: files,
        findings: _findings,
        mode: _mode,
        extra: _extra.text,
      );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _selected = {
          for (final f in plan.adds) f.path,
          for (final f in plan.modifies) f.path,
          ...plan.deletes,
        };
        if (plan.isEmpty) _error = 'لم يقترح العامل أي تغيير. جرّب وضعاً آخر أو أضف تعليمات.';
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      transport.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// تقرير بما فُحص فعلاً (بدل رسالة ثابتة).
  String _checksReport(List<ProjectFile> files) {
    final dart = files.where((f) => f.path.endsWith('.dart')).length;
    final warn = ProjectValidator.validate(files).warnings.length;
    return '✔ فُحص $dart ملف Dart و${files.length} ملفاً إجمالاً:\n'
        '• الاستيراد والملفات الناقصة • الحزم غير المُعلنة • الأصول\n'
        '• توازن الأقواس والصياغة • التعريفات المكررة • وجود main()\n'
        '${warn > 0 ? '• تنبيهات واجهات قديمة (غير مانعة للبناء): $warn\n' : ''}'
        'لم يظهر خطأ محلي. أخطاء المنطق والأنواع لا يلتقطها الفحص المحلي، استخدم «المراجعة العميقة» أدناه.';
  }

  void _apply() {
    final files = _files;
    final plan = _plan;
    if (files == null || plan == null) return;
    final patched = ProjectWorker.apply(files, plan, only: _selected);
    setState(() {
      _patched = patched;
      _findings = CodeLint.deep(patched);
    });
  }

  Future<void> _export({required bool patchOnly}) async {
    final plan = _plan;
    final patched = _patched;
    try {
      if (patchOnly && plan != null) {
        final files = ProjectWorker.patchFiles(plan, only: _selected);
        await FileExporter.shareFile('${_name}_worker_patch.zip', ProjectPackager.zip(files));
      } else if (patched != null) {
        await FileExporter.shareProjectZip(patched, _name);
      }
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  Future<void> _saveToLibrary() async {
    final meta = _meta;
    final patched = _patched;
    if (meta == null || patched == null) return;
    try {
      await context.read<ProjectsController>().save(meta, patched);
      _snack('تم حفظ النسخة المصحَّحة في «مشروعاتي».');
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  void _build() {
    final patched = _patched ?? _files;
    if (patched == null) return;
    final f = context.read<FactoryController>();
    final problem = f.preflight(needsLlm: false);
    if (problem != null) {
      _snack(problem);
      return;
    }
    final meta = _meta;
    if (meta != null) {
      f.startFromLibrary(meta, patched, f.target);
    } else {
      f.startFromProject(ImportedProject(name: _name, files: patched, skipped: const [], notes: const [], warnings: const []));
    }
    Navigator.of(context).pop();
  }

  IconData _planIcon(String kind) => kind == 'add'
      ? Icons.add_circle_outline
      : kind == 'delete'
          ? Icons.delete_outline
          : Icons.edit_outlined;

  String _planLabel(String kind) => kind == 'add' ? 'إضافة' : (kind == 'delete' ? 'حذف' : 'تعديل');

  Widget _planTile(String kind, String path, ProjectFile? file) {
    final theme = Theme.of(context);
    final text = file?.text ?? '';
    final preview = text.split('\n').take(70).join('\n');
    return Card(
      child: ExpansionTile(
        leading: Checkbox(
          value: _selected.contains(path),
          onChanged: _patched != null
              ? null
              : (v) => setState(() {
                    if (v == true) {
                      _selected.add(path);
                    } else {
                      _selected.remove(path);
                    }
                  }),
        ),
        title: Text(path, textDirection: TextDirection.ltr, style: theme.textTheme.bodyMedium),
        subtitle: Text(_planLabel(kind)),
        trailing: Icon(_planIcon(kind)),
        children: [
          if (file != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: SelectableText(
                  preview,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan;
    final applied = _patched != null;
    return Scaffold(
      appBar: AppBar(title: const Text('العمال')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: theme.colorScheme.surfaceContainerHighest,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'العامل يعمل الآن تلقائياً داخل كل بناء: يفحص مشروعك قبل الرفع ويصلح الناقص، وإذا فشل البناء يقرأ سجل الخطأ '
                  'ويعدّل أو يضيف أو يحذف ثم يعيد البناء، ويبسّط التطبيق بحذف الجزء المعطّل إن تكرر الفشل. '
                  'يعدّل بالرقع الدقيقة (مقطع محدد لا الملف كله)، وحارس الجودة يرفض أي تعديل يكسر أقواس الكود. '
                  'هذه الشاشة لفحص مشروعك ومراجعته يدوياً قبل البناء إن أردت.',
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickFromLibrary,
                  icon: const Icon(Icons.folder_outlined),
                  label: const Text('من مشروعاتي'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickZip,
                  icon: const Icon(Icons.folder_zip_outlined),
                  label: const Text('رفع ZIP'),
                ),
              ],
            ),
            if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
            if (_files != null) ...[
              const SizedBox(height: 16),
              Text('المشروع: $_name (${_files!.length} ملف)', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              if (_findings.isEmpty)
                Card(
                  color: Colors.green.shade50,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_checksReport(_files!)),
                  ),
                )
              else ...[
                Text('مشاكل مكتشفة (${_findings.length})', style: theme.textTheme.titleSmall),
                for (final x in _findings.take(40))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
                    title: Text(x.message, style: theme.textTheme.bodySmall),
                    subtitle: Text(x.kindLabel),
                  ),
                const SizedBox(height: 8),
                if (!applied) ...[
                  DropdownButtonFormField<WorkerMode>(
                    value: _mode,
                    decoration: const InputDecoration(labelText: 'طريقة العامل', border: OutlineInputBorder()),
                    items: [
                      for (final m in WorkerMode.values) DropdownMenuItem(value: m, child: Text(m.label)),
                    ],
                    onChanged: _busy ? null : (v) => setState(() => _mode = v ?? _mode),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _extra,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'تعليمات إضافية للعامل (اختياري)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _busy ? null : _runWorker,
                    icon: const Icon(Icons.engineering_outlined),
                    label: const Text('شغّل العامل المكمّل'),
                  ),
                ],
              ],
            ],
            if (_files != null && !applied) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _runReview,
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('مراجعة عميقة بالذكاء الاصطناعي (تلتقط أخطاء التجميع)'),
              ),
            ],
            if (_info != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Card(
                  color: Colors.green.shade50,
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(_info!)),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Card(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_error!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                  ),
                ),
              ),
            if (plan != null && !plan.isEmpty) ...[
              const SizedBox(height: 16),
              Text('اقتراح العامل (${plan.total})${plan.patched > 0 ? ' — منها ${plan.patched} برقع دقيقة' : ''}', style: theme.textTheme.titleSmall),
              for (final n in plan.notes.take(5))
                Padding(padding: const EdgeInsets.only(top: 2), child: Text('⚠ $n', style: theme.textTheme.bodySmall)),
              for (final f in plan.adds) _planTile('add', f.path, f),
              for (final f in plan.modifies) _planTile('modify', f.path, f),
              for (final d in plan.deletes) _planTile('delete', d, null),
              const SizedBox(height: 8),
              if (!applied)
                FilledButton.icon(
                  onPressed: _selected.isEmpty ? null : _apply,
                  icon: const Icon(Icons.done_all),
                  label: Text('طبّق المحدَّد (${_selected.length})'),
                ),
            ],
            if (applied) ...[
              const SizedBox(height: 12),
              Card(
                color: _findings.isEmpty ? Colors.green.shade50 : theme.colorScheme.tertiaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _findings.isEmpty
                        ? '✔ طُبّق التغيير ولم يعد الفاحص يجد نقصاً.'
                        : 'طُبّق التغيير لكن بقي ${_findings.length} مشكلة. شغّل العامل مرة أخرى أو أكمل البناء ليحاول الإصلاح الذاتي.',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              widget.selector,
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _build,
                icon: const Icon(Icons.play_arrow),
                label: const Text('أكمل البناء بالنسخة المصحَّحة'),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _export(patchOnly: true),
                    icon: const Icon(Icons.note_add_outlined),
                    label: const Text('تنزيل ملفات الإضافة فقط'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _export(patchOnly: false),
                    icon: const Icon(Icons.folder_zip_outlined),
                    label: const Text('تنزيل المشروع المصحَّح'),
                  ),
                  if (_meta != null)
                    OutlinedButton.icon(
                      onPressed: _saveToLibrary,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('حفظ في مشروعاتي'),
                    ),
                ],
              ),
            ],
            if (_files != null && _findings.isEmpty && !applied) ...[
              const SizedBox(height: 12),
              widget.selector,
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _build,
                icon: const Icon(Icons.play_arrow),
                label: const Text('ابنِ هذا المشروع'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
