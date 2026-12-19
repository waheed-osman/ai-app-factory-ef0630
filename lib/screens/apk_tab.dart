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
import '../services/apk_analyzer.dart';
import '../services/file_exporter.dart';
import '../services/lesson_store.dart';
import '../services/project_importer.dart';
import '../services/project_packager.dart';

/// تبويب «من APK»: تحليل تطبيق جاهز واستخراج أفكاره ثم بناء نسخة مشابهة/معدّلة أو تصدير ZIP.
class ApkTab extends StatefulWidget {
  const ApkTab({super.key, required this.selector});

  /// مُختار نوع البناء (يُمرَّر من الشاشة الرئيسية).
  final Widget selector;

  @override
  State<ApkTab> createState() => _ApkTabState();
}

class _ApkTabState extends State<ApkTab> {
  ApkReport? _report;
  String? _error;
  bool _loading = false;
  final _note = TextEditingController();
  ImportedProject? _src;
  String _srcWhere = '';
  Uint8List? _srcZip;
  ProjectMeta? _srcMeta;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _pick() async {
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.any, withData: false);
      if (result == null || result.files.isEmpty) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final picked = result.files.first;
      if (!picked.name.toLowerCase().endsWith('.apk')) {
        throw const FactoryException('اختر ملفاً بامتداد .apk');
      }
      Uint8List? bytes = picked.bytes;
      if (bytes == null && picked.path != null) {
        bytes = await File(picked.path!).readAsBytes();
      }
      if (bytes == null) throw const FactoryException('تعذر قراءة الملف المحدد.');
      final report = await ApkAnalyzer.analyzeInBackground(bytes, picked.name);
      if (!mounted) return;
      context.read<LessonStore>().recordApkPackages(report.packages);
      final projects = context.read<ProjectsController>();
      await _locateSource(report, projects);
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _report = null;
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  /// يبحث عن المشروع الأصلي: مضمَّن داخل الـ APK (من المصنع) أو مطابق في «مشروعاتي».
  Future<void> _locateSource(ApkReport r, ProjectsController projects) async {
    _src = null;
    _srcZip = null;
    _srcMeta = null;
    _srcWhere = '';
    try {
      final emb = r.embeddedSource;
      if (emb != null) {
        final proj = await ProjectImporter.importInBackground(emb);
        _src = proj;
        _srcZip = emb;
        _srcWhere = 'من داخل الـ APK نفسه (نسخة كاملة من المشروع كما بناها المصنع)';
        return;
      }
      String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      final names = <String>{
        if (r.ownPackage != null) norm(r.ownPackage!),
        if (r.packageName != null) norm(r.packageName!.split('.').last),
      }..remove('');
      final libs = {for (final l in r.dartLibraries) l.replaceFirst(RegExp(r'^.*?lib/'), '')};
      var bestScore = 0.0;
      ProjectMeta? best;
      List<ProjectFile>? bestFiles;
      String why = '';
      for (final m in projects.items.take(120)) {
        final files = await projects.loadFiles(m.id);
        final pub = files.where((f) => f.path == 'pubspec.yaml');
        var score = 0.0;
        var reason = '';
        if (pub.isNotEmpty) {
          final n = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pub.first.text)?.group(1);
          final nn = n == null ? '' : norm(n);
          if (nn.isNotEmpty && names.any((x) => x == nn)) {
            score = 1;
            reason = 'اسم الحزمة مطابق';
          } else if (nn.length >= 4 && names.any((x) => x.contains(nn) || nn.contains(x))) {
            score = 0.7;
            reason = 'اسم الحزمة مشابه';
          }
        }
        if (libs.isNotEmpty) {
          final mine = {for (final f in files) if (f.path.startsWith('lib/') && f.path.endsWith('.dart')) f.path.substring(4)};
          final hit = libs.where(mine.contains).length / libs.length;
          if (hit >= 0.5 && hit > score) {
            score = hit;
            reason = 'تطابق ${(hit * 100).round()}% من ملفات الكود';
          }
        }
        if (score > bestScore) {
          bestScore = score;
          best = m;
          bestFiles = files;
          why = reason;
        }
      }
      if (best != null && bestFiles != null && bestScore >= 0.5) {
        _src = ImportedProject(name: best.name, files: bestFiles, skipped: const [], notes: const [], warnings: const []);
        _srcMeta = best;
        _srcWhere = 'من «مشروعاتي» ($why)';
        return;
      }
    } catch (_) {}
  }

  /// اختيار المشروع الأصلي يدوياً من «مشروعاتي» حين لا يُعثر عليه تلقائياً.
  Future<void> _pickSource() async {
    final projects = context.read<ProjectsController>();
    final m = await showModalBottomSheet<ProjectMeta>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('اختر المشروع الأصلي لهذا التطبيق')),
            for (final p in projects.items)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(p.name),
                onTap: () => Navigator.of(ctx).pop(p),
              ),
          ],
        ),
      ),
    );
    if (m == null) return;
    final files = await projects.loadFiles(m.id);
    if (!mounted) return;
    setState(() {
      _src = ImportedProject(name: m.name, files: files, skipped: const [], notes: const [], warnings: const []);
      _srcMeta = m;
      _srcWhere = 'اخترته من «مشروعاتي»';
    });
  }

  Future<void> _exportSource() async {
    final p = _src;
    if (p == null) return;
    try {
      final zip = _srcZip ?? ProjectPackager.zip(p.files);
      await FileExporter.shareFile('${p.name}_source.zip', zip);
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  Future<void> _saveSource() async {
    final p = _src;
    if (p == null) return;
    try {
      final now = DateTime.now();
      await context.read<ProjectsController>().save(
            ProjectMeta(
              id: now.microsecondsSinceEpoch.toString(),
              name: p.name,
              createdAt: now,
              updatedAt: now,
              source: 'upload',
            ),
            p.files,
          );
      _snack('حُفظ «${p.name}» في «مشروعاتي».');
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  void _rebuildSource() {
    final p = _src;
    if (p == null) return;
    final f = context.read<FactoryController>();
    final problem = f.preflight(needsLlm: false);
    if (problem != null) {
      _snack(problem);
      return;
    }
    final m = _srcMeta;
    if (m != null) {
      f.startFromLibrary(m, p.files, f.target);
    } else {
      f.startFromProject(p);
    }
    _snack('بدأ بناء المشروع الأصلي.');
  }

  Future<void> _exportZip() async {
    final r = _report;
    if (r == null) return;
    try {
      final base = r.fileName.replaceAll(RegExp(r'\.apk$', caseSensitive: false), '');
      await FileExporter.shareFile('${base}_analysis.zip', r.buildZip(note: _note.text));
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  void _build() {
    final r = _report;
    if (r == null) return;
    final f = context.read<FactoryController>();
    final problem = f.preflight(needsLlm: true);
    if (problem != null) {
      _snack(problem);
      return;
    }
    final before = f.queue.length;
    f.startFromIdea(r.toIdea(note: _note.text), extraFiles: r.cloneAssets());
    if (f.queue.length > before) {
      _snack('أُضيف إلى الطابور (الترتيب ${f.queue.length}). يبدأ تلقائياً بعد انتهاء الجاري.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = _report;
    final projects0 = context.watch<ProjectsController>();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: theme.colorScheme.surfaceContainerHighest,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'اختر ملف APK لتطبيق (تطبيقك أو تطبيق تريد الاستفادة من فكرته). يحلّل المصنع بنيته وأذوناته ونصوصه '
              'ثم يبني لك تطبيقاً جديداً مشابهاً بهوية جديدة، ويمكنك طلب تعديلات عليه. '
              'تنبيه: لا يمكن استرجاع الكود الأصلي من الـ APK (كوده مُترجَم)، لذلك النتيجة «نسخة مُستوحاة» وليست نسخة طبق الأصل.',
            ),
          ),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: _loading ? null : _pick,
          icon: const Icon(Icons.android),
          label: Text(r == null ? 'اختيار ملف APK' : 'تغيير الملف'),
        ),
        if (_loading) ...[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          const Text('جاري التحليل... قد يستغرق دقيقة للملفات الكبيرة.'),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
            ),
          ),
        ],
        if (r != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (r.icon != null)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 12),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.memory(r.icon!, width: 48, height: 48, errorBuilder: (_, __, ___) => const SizedBox(width: 48, height: 48)),
                          ),
                        ),
                      Expanded(child: Text(r.fileName, style: theme.textTheme.titleSmall)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('الحزمة: ${r.packageName ?? 'غير معروفة'}'),
                  Text('النوع: ${r.isFlutter ? 'Flutter' : 'أندرويد أصلي'} • الحجم: ${(r.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB'),
                  if (r.versionName != null) Text('الإصدار: ${r.versionName}'),
                  Text('الأذونات: ${r.permissions.length} • نصوص واجهة مرصودة: ${r.uiStrings.length}'),
                  if (r.featureHints.isNotEmpty) Text('إمكانات مستنتجة: ${r.featureHints.join('، ')}'),
                  if (r.screenGuesses.isNotEmpty) Text('شاشات مُخمَّنة: ${r.screenGuesses.take(12).join('، ')}'),
                  if (r.packages.isNotEmpty) Text('حزم مستخدمة: ${r.packages.take(15).join('، ')}'),
                  if (!r.isFlutter)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'هذا تطبيق أندرويد أصلي: تتوفر الأذونات والنصوص فقط، وستكون النسخة المُولَّدة تخميناً أقل دقة.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  if (r.uiStrings.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text('نصوص الواجهة (${r.uiStrings.length})'),
                      children: [
                        for (final s in r.uiStrings.take(40))
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text('• $s', style: theme.textTheme.bodySmall),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          if (_src != null) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('✓ وُجد المشروع الأصلي: ${_src!.name}', style: theme.textTheme.titleSmall),
                    Text('$_srcWhere • ${_src!.files.length} ملفاً'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _exportSource,
                          icon: const Icon(Icons.folder_zip_outlined),
                          label: const Text('تصدير المشروع الأصلي ZIP'),
                        ),
                        if (_srcMeta == null)
                          OutlinedButton.icon(
                            onPressed: _saveSource,
                            icon: const Icon(Icons.save_outlined),
                            label: const Text('حفظ في مشروعاتي'),
                          ),
                        OutlinedButton.icon(
                          onPressed: _rebuildSource,
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('أعد بناءه'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ] else if (projects0.items.isNotEmpty || !r.isFlutter || r.ownPackage != null) ...[
            const SizedBox(height: 12),
            Text(
              'لم يُعثر تلقائياً على المشروع الأصلي لهذا الـ APK (بُني قبل ميزة التضمين). '
              'إن كان مشروعه عندك في «مشروعاتي» فاختره يدوياً لتستخرجه أو تعيد بناءه، '
              'وإلا سيُبنى تطبيق مشابه من تحليل الـ APK. أي APK يبنيه المصنع من الآن يحمل مشروعه كاملاً داخله.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (projects0.items.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _pickSource,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('اختر المشروع الأصلي من مشروعاتي'),
              ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 6,
            textInputAction: TextInputAction.newline,
            decoration: const InputDecoration(
              labelText: 'تعديلات أو إضافات على النسخة الجديدة (اختياري)',
              hintText: 'مثال: نفس الفكرة لكن بألوان خضراء، وأضف وضعاً ليلياً وشاشة إحصاءات',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 8),
          widget.selector,
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _build,
            icon: const Icon(Icons.auto_awesome),
            label: const Text('ابنِ تطبيقاً مشابهاً بالذكاء الاصطناعي'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _exportZip,
            icon: const Icon(Icons.folder_zip_outlined),
            label: const Text('تصدير ZIP (التحليل + الأصول + البرومبت)'),
          ),
          const SizedBox(height: 6),
          Text(
            'ملف ZIP يحوي تقرير التحليل وبرومبت جاهزاً وأصول التطبيق (صور/خطوط/بيانات). '
            'استخدم الأصول والأفكار لتطبيقاتك أو لما تملك حق استخدامه فقط.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
