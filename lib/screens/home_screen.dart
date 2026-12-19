import 'dart:io';
import '../widgets/copyable_text.dart';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/build_models.dart';
import '../providers/factory_controller.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/design_brief.dart';
import '../services/engineer_pack.dart';
import '../services/file_exporter.dart';
import '../services/kotlin_saver.dart';
import '../services/project_importer.dart';
import '../widgets/idea_helpers.dart';
import 'apk_tab.dart';
import 'design_preview_screen.dart';
import 'aistudio_import_screen.dart';
import 'guide_screen.dart';
import 'kotlin_project_screen.dart';
import 'lessons_screen.dart';
import 'vault_screen.dart';
import 'watchdog_screen.dart';
import 'workers_screen.dart';
import 'projects_screen.dart';
import 'settings_screen.dart';
import '../engineer/engineer_screen.dart';

void _snack(BuildContext context, String? message) {
  if (message == null || !context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// دالة مستقلة (بدون التقاط حالة الواجهة) لتشغيل القراءة في Isolate.
Future<ImportedProject> _importInIsolate(Uint8List bytes, bool keep) {
  return Isolate.run(
    () => ProjectImporter.fromZipBytes(bytes, keepPlatformFolders: keep),
  );
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final f = context.watch<FactoryController>();
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset('assets/icon/icon.png', width: 30, height: 30),
            ),
            const SizedBox(width: 8),
            const Text('مصنع التطبيقات'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'مشروعاتي',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ProjectsScreen()),
            ),
          ),
          IconButton(
            tooltip: 'استيراد من AI Studio / GitHub',
            icon: const Icon(Icons.cloud_download_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const AiStudioImportScreen()),
            ),
          ),
          IconButton(
            tooltip: 'خزنة التطبيقات',
            icon: const Icon(Icons.download_for_offline_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const VaultScreen()),
            ),
          ),
          IconButton(
            tooltip: 'المراقب (الحصص والأعطال)',
            icon: const Icon(Icons.monitor_heart_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const WatchdogScreen()),
            ),
          ),
          IconButton(
            tooltip: 'العمال',
            icon: const Icon(Icons.engineering_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const WorkersScreen(selector: _TargetSelector())),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'المزيد',
            onSelected: (v) => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => v == 'lessons' ? const LessonsScreen() : const GuideScreen(),
              ),
            ),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'lessons', child: Text('سجل الدروس')),
              PopupMenuItem(value: 'guide', child: Text('الدليل')),
            ],
          ),
          IconButton(
            tooltip: 'المهندس (شات عام)',
            icon: const Icon(Icons.engineering_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const EngineerScreen()),
            ),
          ),
          IconButton(
            tooltip: 'الإعدادات',
            icon: const Icon(Icons.settings_outlined),
            onPressed: f.working
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
                    ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'ask_claude_fab',
        onPressed: () => _sendProblemToClaude(context),
        icon: const Icon(Icons.support_agent),
        label: const Text('اسأل Claude'),
      ),
      body: SafeArea(
        child: f.phase == FactoryPhase.idle ? const _InputView() : const _RunView(),
      ),
    );
  }
}

// ======================================================================
// واجهة الإدخال: تبويبان (فكرة / مشروع جاهز) + اختيار نوع البناء
// ======================================================================

class _InputView extends StatelessWidget {
  const _InputView();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: () => _sendProblemToClaude(context),
                icon: const Icon(Icons.support_agent),
                label: const Text('اسأل Claude / ابعت مشكلة'),
              ),
            ),
          ),
          const TabBar(
            tabs: [
              Tab(icon: Icon(Icons.auto_awesome), text: 'من فكرة'),
              Tab(icon: Icon(Icons.folder_zip_outlined), text: 'رفع مشروع'),
              Tab(icon: Icon(Icons.android), text: 'من APK'),
            ],
          ),
          Expanded(
            child: TabBarView(children: [const _IdeaTab(), const _UploadTab(), ApkTab(selector: const _TargetSelector())]),
          ),
        ],
      ),
    );
  }
}

/// عند الإرسال من شاشة «إضافة إلى الطابور» (مسار فوق الرئيسية) نغلقها ونُظهر تأكيداً.
void _afterSubmit(BuildContext context, FactoryController f, int queueBefore) {
  final isOverlay = !(ModalRoute.of(context)?.isFirst ?? true);
  final messenger = ScaffoldMessenger.of(context);
  final queued = f.queue.length > queueBefore;
  if (isOverlay) Navigator.of(context).pop();
  if (queued) {
    messenger.showSnackBar(
      SnackBar(content: Text('أُضيف إلى الطابور (الترتيب ${f.queue.length}). يبدأ تلقائياً بعد انتهاء الجاري.')),
    );
  }
}

class _TargetSelector extends StatelessWidget {
  const _TargetSelector();

  @override
  Widget build(BuildContext context) {
    final f = context.watch<FactoryController>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('نوع البناء', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final o in const [
                [BuildTarget.apk, 'APK', Icons.android],
                [BuildTarget.aab, 'AAB (Google Play)', Icons.shop_two_outlined],
                [BuildTarget.web, 'ويب', Icons.language],
                [BuildTarget.both, 'APK + ويب', Icons.layers_outlined],
                [BuildTarget.windows, 'ويندوز', Icons.desktop_windows_outlined],
                [BuildTarget.zip, 'ZIP', Icons.folder_zip_outlined],
              ])
                ChoiceChip(
                  avatar: Icon(o[2] as IconData, size: 18),
                  label: Text(o[1] as String),
                  selected: f.target == o[0],
                  onSelected: (_) => f.setTarget(o[0] as BuildTarget),
                ),
            ],
          ),
        ),
        if (f.target.isZipOnly)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'بدون GitHub وبدون بناء: يُولَّد المشروع ويُكمَّل ويُصدَّر ZIP جاهزاً لتبنيه على الكمبيوتر (مع المفتاح الثابت وتعليمات البناء).',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _IdeaTab extends StatefulWidget {
  const _IdeaTab();

  @override
  State<_IdeaTab> createState() => _IdeaTabState();
}

class _IdeaTabState extends State<_IdeaTab> {
  final _controller = TextEditingController();
  final _draft = TextEditingController();
  final _tweak = TextEditingController();
  bool _enhancing = false;
  bool _hasDraft = false;
  String? _enhanceError;

  @override
  void dispose() {
    _controller.dispose();
    _draft.dispose();
    _tweak.dispose();
    super.dispose();
  }

  void _start() {
    final f = context.read<FactoryController>();
    final idea = _controller.text.trim();
    if (idea.length < 8) {
      _snack(context, 'اكتب وصفاً أوضح لفكرة التطبيق.');
      return;
    }
    final problem = f.preflight(needsLlm: true);
    if (problem != null) {
      _snack(context, problem);
      return;
    }
    final before = f.queue.length;
    f.startFromIdea(idea);
    _afterSubmit(context, f, before);
  }

  /// يعرض معاينة الشكل (ألوان وتنسيق) ثم يبدأ التصنيع بالهوية المعتمدة.
  Future<void> _startWithPreview() async {
    final f = context.read<FactoryController>();
    final idea = _controller.text.trim();
    if (idea.length < 8) {
      _snack(context, 'اكتب وصفاً أوضح لفكرة التطبيق.');
      return;
    }
    final problem = f.preflight(needsLlm: true);
    if (problem != null) {
      _snack(context, problem);
      return;
    }
    final brief = await Navigator.of(context).push<DesignBrief>(
      MaterialPageRoute(builder: (_) => DesignPreviewScreen(idea: idea)),
    );
    if (brief == null || !mounted) return;
    final before = f.queue.length;
    f.startFromIdea(idea, design: brief);
    _afterSubmit(context, f, before);
  }

  Future<void> _enhance({bool refine = false}) async {
    final f = context.read<FactoryController>();
    final rough = _controller.text.trim();
    if (rough.length < 4) {
      _snack(context, 'اكتب فكرة مختصرة أولاً (ولو بجملة واحدة).');
      return;
    }
    setState(() {
      _enhancing = true;
      _enhanceError = null;
    });
    try {
      final out = await f.enhancePrompt(
        rough,
        previous: refine ? _draft.text : null,
        instruction: refine ? _tweak.text : null,
      );
      if (!mounted) return;
      setState(() {
        _draft.text = out;
        _hasDraft = true;
        _enhancing = false;
        if (refine) _tweak.clear();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _enhanceError = friendlyError(e);
        _enhancing = false;
      });
    }
  }

  void _useDraft() {
    setState(() {
      _controller.text = _draft.text.trim();
      _hasDraft = false;
      _draft.clear();
    });
    _snack(context, 'تم وضع البرومبت في خانة الفكرة. راجعه ثم ابدأ التصنيع.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _controller,
          minLines: 5,
          maxLines: 12,
          decoration: const InputDecoration(
            labelText: 'ما التطبيق الذي تريد صنعه؟',
            hintText: 'مثال: تطبيق لتتبع المصروفات اليومية مع رسوم بيانية...',
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 12),
        ScreenshotsCard(
          onDescription: (d) {
            final cur = _controller.text.trim();
            setState(() => _controller.text = cur.isEmpty ? d : '$cur\n\nوصف من الصور المرفقة:\n$d');
            _snack(context, 'أُضيف وصف الصور لخانة الفكرة. راجعه وعدّله.');
          },
        ),
        const SizedBox(height: 12),
        Card(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_fix_high, color: theme.colorScheme.onSecondaryContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'مساعد البرومبتات الاحترافية',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'اكتب فكرتك بجملة بسيطة ودع الذكاء الاصطناعي يحوّلها إلى برومبت مفصّل '
                  '(المزايا، الشاشات، البيانات، التصميم) قبل التصنيع.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _enhancing ? null : () => _enhance(),
                  icon: _enhancing && !_hasDraft
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome),
                  label: Text(_hasDraft ? 'إنشاء برومبت جديد من الفكرة' : 'حوّل فكرتي إلى برومبت احترافي'),
                ),
                if (_enhanceError != null) ...[
                  const SizedBox(height: 8),
                  Text(_enhanceError!, style: TextStyle(color: theme.colorScheme.error)),
                ],
              ],
            ),
          ),
        ),
        if (_hasDraft) ...[
          const SizedBox(height: 12),
          Text('البرومبت المقترح (يمكنك تعديله يدوياً)', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          TextField(
            controller: _draft,
            minLines: 8,
            maxLines: 20,
            decoration: const InputDecoration(alignLabelWithHint: true),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tweak,
            decoration: const InputDecoration(
              labelText: 'تعديل مطلوب (اختياري)',
              hintText: 'مثال: أضف وضعاً داكناً وتصدير PDF',
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _enhancing ? null : _useDraft,
                icon: const Icon(Icons.check),
                label: const Text('استخدم هذا البرومبت'),
              ),
              OutlinedButton.icon(
                onPressed: _enhancing ? null : () => _enhance(refine: true),
                icon: _enhancing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: const Text('إعادة التوليد بالتعديل'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        PreflightReviewCard(
          run: (f) => f.reviewBeforeBuild(idea: _controller.text),
          onUseSimplified: (t) => setState(() => _controller.text = t),
        ),
        const SizedBox(height: 16),
        const _TargetSelector(),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.rocket_launch_outlined),
          label: const Text('ابدأ التصنيع'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _startWithPreview,
          icon: const Icon(Icons.palette_outlined),
          label: const Text('شوف الشكل أولاً ثم ابدأ'),
        ),
      ],
    );
  }
}

class _UploadTab extends StatefulWidget {
  const _UploadTab();

  @override
  State<_UploadTab> createState() => _UploadTabState();
}

class _UploadTabState extends State<_UploadTab> {
  ImportedProject? _project;
  String? _fileName;
  String? _error;
  bool _loading = false;
  bool _keepPlatforms = false;
  final _changes = TextEditingController();
  Uint8List? _zipBytes;

  Future<void> _pick() async {
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'apk'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final picked = result.files.first;
      Uint8List? bytes = picked.bytes;
      if (bytes == null && picked.path != null) {
        bytes = await File(picked.path!).readAsBytes();
      }
      if (bytes == null) {
        throw const FactoryException('تعذر قراءة الملف المحدد.');
      }
      _zipBytes = bytes;
      _fileName = picked.name;
      await _parse();
    } catch (e) {
      if (mounted) {
        setState(() {
          _project = null;
          _error = friendlyError(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _parse() async {
    final bytes = _zipBytes;
    if (bytes == null) return;
    final keep = _keepPlatforms;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // مشروع أندرويد Kotlin (من AI Studio)؟ يُحفظ في «مشروعاتي» ويُفتح بشاشته الخاصة.
      final kt = await saveKotlinIfAny(context.read<ProjectsController>(), bytes);
      if (!mounted) return;
      if (kt != null) {
        setState(() {
          _project = null;
          _loading = false;
        });
        _snack(context, 'هذا مشروع أندرويد Kotlin؛ حُفظ في «مشروعاتي» وفتحته لك.');
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => KotlinProjectScreen(projectId: kt.id)),
        );
        return;
      }
      final project = await _importInIsolate(bytes, keep);
      if (!mounted) return;
      setState(() {
        _project = project;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _project = null;
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  void _start() {
    final f = context.read<FactoryController>();
    final project = _project;
    if (project == null) return;
    final wantsChanges = _changes.text.trim().isNotEmpty;
    final problem = f.preflight(needsLlm: wantsChanges);
    if (problem != null) {
      _snack(context, problem);
      return;
    }
    final before = f.queue.length;
    f.startFromProject(project, changes: _changes.text);
    _afterSubmit(context, f, before);
  }

  @override
  void dispose() {
    _changes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final project = _project;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: theme.colorScheme.surfaceContainerHighest,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'اختر ملف ZIP لمشروعك (حتى لو كان ناقصاً): يكمل التطبيق تلقائياً ما ينقص مثل pubspec.yaml وlib/main.dart ومجلد android، '
              'سيقرأ التطبيق الملفات وينظّفها (build / .git ...) ثم يرفعها إلى مستودع جديد '
              'على حسابك ويبني المشروع على GitHub Actions.',
            ),
          ),
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: _loading ? null : _pick,
          icon: const Icon(Icons.upload_file),
          label: Text(_fileName == null ? 'اختيار ملف ZIP' : 'تغيير الملف'),
        ),
        if (_loading) ...[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ),
        ],
        if (project != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_fileName ?? '', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Text('اسم المشروع: ${project.name}'),
                  Text('عدد الملفات: ${project.files.length}'),
                  Text('الحجم: ${_formatBytes(project.totalBytes)}'),
                  if (project.skipped.isNotEmpty)
                    Text('ملفات مستبعدة: ${project.skipped.length}'),
                  for (final n in project.notes) Text('• $n'),
                  if (project.warnings.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text('تنبيهات (${project.warnings.length})'),
                      children: [
                        for (final w in project.warnings.take(30))
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text('• $w', style: theme.textTheme.bodySmall),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        ScreenshotsCard(
          title: 'أرفق صوراً توضّح التعديل المطلوب (اختياري)',
          onDescription: (d) {
            final cur = _changes.text.trim();
            setState(() => _changes.text = cur.isEmpty ? d : '$cur\n\nوصف من الصور المرفقة:\n$d');
            _snack(context, 'أُضيف وصف الصور لخانة التعديلات. راجعه وعدّله.');
          },
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _changes,
          onChanged: (_) => setState(() {}),
          minLines: 3,
          maxLines: 8,
          textInputAction: TextInputAction.newline,
          decoration: const InputDecoration(
            labelText: 'التعديلات أو الإضافات المطلوبة (اختياري)',
            hintText: 'مثال: أضف شاشة إعدادات بوضع ليلي، وأصلح زر الحفظ، وغيّر لون التطبيق إلى الأخضر',
            helperText: 'يعدّل الذكاء الاصطناعي المشروع حسب وصفك ثم يبنيه. اتركها فارغة لبناء المشروع كما هو.',
            helperMaxLines: 3,
            border: OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('الاحتفاظ بمجلدات المنصات (android / web)'),
          subtitle: const Text(
            'افتراضياً تُولَّد من جديد بأحدث قالب لتفادي أخطاء البناء. فعّلها فقط إن كانت لديك إعدادات أصلية مخصصة.',
          ),
          value: _keepPlatforms,
          onChanged: _loading
              ? null
              : (v) {
                  setState(() => _keepPlatforms = v);
                  if (_zipBytes != null) _parse();
                },
        ),
        const SizedBox(height: 8),
        if (project != null)
          PreflightReviewCard(
            run: (f) => f.reviewBeforeBuild(changes: _changes.text, files: project.files),
          ),
        const SizedBox(height: 8),
        const _TargetSelector(),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: (project == null || _loading) ? null : _start,
          icon: const Icon(Icons.cloud_upload_outlined),
          label: Text(_changes.text.trim().isEmpty ? 'رفع المشروع وبناؤه' : 'تنفيذ التعديلات ثم البناء'),
        ),
      ],
    );
  }
}

// ======================================================================
// واجهة التنفيذ: التقدم + حالة كل منصة + المخرجات
// ======================================================================

class _RunView extends StatelessWidget {
  const _RunView();

  @override
  Widget build(BuildContext context) {
    final f = context.watch<FactoryController>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    Color headerColor;
    IconData headerIcon;
    String headerTitle;
    switch (f.phase) {
      case FactoryPhase.success:
        headerColor = cs.primaryContainer;
        headerIcon = Icons.check_circle_outline;
        headerTitle = 'اكتمل بنجاح';
        break;
      case FactoryPhase.failure:
        headerColor = cs.errorContainer;
        headerIcon = Icons.error_outline;
        headerTitle = 'فشلت العملية';
        break;
      default:
        headerColor = cs.surfaceContainerHighest;
        headerIcon = Icons.hourglass_top;
        headerTitle = 'قيد التنفيذ';
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (f.working) ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: cs.onError),
            onPressed: f.cancel,
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(f.queue.isEmpty ? 'إلغاء البناء الآن' : 'إلغاء الجاري (ثم يبدأ التالي)'),
          ),
          const SizedBox(height: 12),
        ],
        Card(
          color: headerColor,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(headerIcon),
                    const SizedBox(width: 8),
                    Text(headerTitle, style: theme.textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: 8),
                Text(f.working ? f.stageMessage : f.stage.label),
                if (f.working) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
                if (f.error != null) ...[
                  const SizedBox(height: 8),
                  Text(f.error!, style: TextStyle(color: cs.error)),
                ],
                if (f.canRetry) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: f.retry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('إعادة المحاولة (بنفس الطلب)'),
                  ),
                ],
                if (f.phase == FactoryPhase.failure) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _sendProblemToClaude(context),
                    icon: const Icon(Icons.support_agent),
                    label: const Text('ابعت المشكلة لـ Claude'),
                  ),
                ],
              ],
            ),
          ),
        ),
        for (final b in f.builds) ...[
          const SizedBox(height: 12),
          _BuildCard(info: b),
        ],
        if (f.repo != null) ...[
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.source_outlined),
              title: Text(f.repo!.fullName),
              subtitle: const Text('مستودع GitHub'),
              trailing: IconButton(
                tooltip: 'فتح',
                icon: const Icon(Icons.open_in_new),
                onPressed: () async => _snack(context, await f.openUrl(f.repo!.htmlUrl)),
              ),
            ),
          ),
        ],
        if (f.queue.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.format_list_numbered),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('الطابور (${f.queue.length})', style: theme.textTheme.titleMedium),
                      ),
                      TextButton(onPressed: f.clearQueue, child: const Text('مسح الطابور')),
                    ],
                  ),
                  for (var i = 0; i < f.queue.length; i++)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(radius: 12, child: Text('${i + 1}', style: const TextStyle(fontSize: 12))),
                      title: Text(f.queue[i].title),
                      subtitle: Text(f.queue[i].target.label),
                      trailing: IconButton(
                        tooltip: 'إزالة',
                        icon: const Icon(Icons.close),
                        onPressed: () => f.removeQueued(i),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        if (f.history.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text('نتائج المشاريع السابقة (${f.history.length})', style: theme.textTheme.titleMedium),
              ),
              TextButton(onPressed: f.clearHistory, child: const Text('مسح')),
            ],
          ),
          for (final r in f.history)
            Card(
              child: ExpansionTile(
                leading: Icon(
                  r.success ? Icons.check_circle : Icons.cancel,
                  color: r.success ? cs.primary : cs.error,
                ),
                title: Text(r.name),
                subtitle: r.error != null ? Text(r.error!, maxLines: 2, overflow: TextOverflow.ellipsis) : null,
                childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                children: [
                  for (final b in r.builds) _BuildCard(info: b, result: r),
                  if (r.repo != null)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.source_outlined),
                      title: Text(r.repo!.fullName),
                      trailing: IconButton(
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () async => _snack(context, await f.openUrl(r.repo!.htmlUrl)),
                      ),
                    ),
                  if (r.files.isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: () async => _snack(context, await f.exportProject(from: r)),
                        icon: const Icon(Icons.archive_outlined),
                        label: const Text('تصدير المشروع (ZIP)'),
                      ),
                    ),
                ],
              ),
            ),
        ],
        if (f.files.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.inventory_2_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'حُفظ المشروع في «مشروعاتي» ويمكنك تعديله وإعادة بنائه.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        ExpansionTile(
          initiallyExpanded: f.phase != FactoryPhase.success,
          title: Text('السجل (${f.logs.length})'),
          children: [
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 280),
              padding: const EdgeInsets.all(8),
              color: cs.surfaceContainerHighest,
              child: SingleChildScrollView(
                reverse: true,
                child: CopyableText(
                  f.logs.join('\n'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (f.working) ...[
          FilledButton.tonalIcon(
            onPressed: () => _openAddToQueue(context),
            icon: const Icon(Icons.playlist_add),
            label: const Text('إضافة مشروع إلى الطابور'),
          ),
          const SizedBox(height: 8),
          if (f.lastZipPath != null) ...[
            SelectableText('💾 نسخة المصدر محفوظة: ${f.lastZipPath}', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
          ],
          if (f.files.isNotEmpty) ...[
            FilledButton.tonalIcon(
              onPressed: () async => _snack(context, await f.exportProject()),
              icon: const Icon(Icons.archive_outlined),
              label: const Text('احفظ نسخة ZIP من المصدر الآن (قبل اكتمال البناء)'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed: f.cancel,
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(f.queue.isEmpty ? 'إلغاء' : 'إلغاء الجاري (ثم يبدأ التالي)'),
          ),
          if (f.queue.isNotEmpty) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: f.cancelAll,
              icon: const Icon(Icons.clear_all),
              label: const Text('إلغاء الجاري ومسح الطابور'),
            ),
          ],
        ] else ...[
          if (f.files.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () async => _snack(context, await f.exportProject()),
              icon: const Icon(Icons.archive_outlined),
              label: const Text('تصدير المشروع (ZIP)'),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: f.reset,
            icon: const Icon(Icons.add),
            label: const Text('مشروع جديد'),
          ),
        ],
      ],
    );
  }
}

/// شاشة مستقلة لإضافة مشروع جديد إلى الطابور أثناء تشغيل مشروع آخر.
void _openAddToQueue(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('إضافة إلى الطابور')),
        body: const SafeArea(child: _InputView()),
      ),
    ),
  );
}

class _BuildCard extends StatelessWidget {
  const _BuildCard({required this.info, this.result});

  final TargetBuild info;

  /// عند عرض نتيجة سابقة من السجل (تنزيل من مستودعها لا من المشروع الجاري).
  final JobResult? result;

  @override
  Widget build(BuildContext context) {
    final f = context.watch<FactoryController>();
    final cs = Theme.of(context).colorScheme;
    final b = info;

    Color chipColor;
    IconData icon;
    switch (b.status) {
      case BuildStatus.success:
        chipColor = cs.primaryContainer;
        icon = Icons.check_circle;
        break;
      case BuildStatus.failure:
        chipColor = cs.errorContainer;
        icon = Icons.cancel;
        break;
      case BuildStatus.cancelled:
        chipColor = cs.surfaceContainerHighest;
        icon = Icons.block;
        break;
      case BuildStatus.inProgress:
        chipColor = cs.tertiaryContainer;
        icon = Icons.autorenew;
        break;
      default:
        chipColor = cs.surfaceContainerHighest;
        icon = Icons.schedule;
    }

    final webLink = b.pagesUrl;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(b.target == SingleTarget.apk ? Icons.android : (b.target == SingleTarget.aab ? Icons.shop_two_outlined : (b.target == SingleTarget.windows ? Icons.desktop_windows_outlined : Icons.language))),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    b.target.label,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Chip(
                  avatar: Icon(icon, size: 18),
                  label: Text(b.status.label),
                  backgroundColor: chipColor,
                  side: BorderSide.none,
                ),
              ],
            ),
            if (b.attempt > 1) Text('المحاولة ${b.attempt}'),
            if (b.note != null) ...[
              const SizedBox(height: 4),
              Text(b.note!, style: Theme.of(context).textTheme.bodySmall),
            ],
            if (b.status == BuildStatus.inProgress || b.status == BuildStatus.queued) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (b.status == BuildStatus.success) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (b.hasArtifact)
                    FilledButton.icon(
                      onPressed: f.busy
                          ? null
                          : () async => _snack(context, await f.shareBuild(b, from: result)),
                      icon: f.busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download),
                      label: Text(
                        b.target.isAndroid
                            ? 'تنزيل ${b.target.fileExt.toUpperCase()}${b.artifactSize != null ? ' (${_formatBytes(b.artifactSize!)})' : ''}'
                            : (b.target == SingleTarget.windows ? 'تنزيل نسخة ويندوز (ZIP)' : 'تنزيل نسخة الويب (ZIP)'),
                      ),
                    ),
                  if (webLink != null) ...[
                    FilledButton.tonalIcon(
                      onPressed: () async => _snack(context, await f.openUrl(webLink)),
                      icon: const Icon(Icons.public),
                      label: const Text('فتح الموقع'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async => _snack(context, await f.shareLink(webLink, 'رابط الموقع')),
                      icon: const Icon(Icons.share),
                      label: const Text('مشاركة الرابط'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: webLink));
                        if (context.mounted) _snack(context, 'تم نسخ الرابط');
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('نسخ الرابط'),
                    ),
                  ],
                ],
              ),
            ],
            if (b.runUrl != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () async => _snack(context, await f.openUrl(b.runUrl!)),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('عرض التشغيل على GitHub'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}


/// يجهّز حزمة المشكلة (التقرير + السجل + المشاريع، بلا مفاتيح) ويفتح المشاركة لإرسالها لـ Claude.
Future<void> _sendProblemToClaude(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('اسأل Claude'),
      content: const Text(
        'سأجهّز لك ملف engineer_pack.zip بحالة المصنع وسجل الأخطاء.\n\n'
        'الملف لا يصل لـ Claude تلقائياً. بعد التجهيز:\n'
        '1) اختر تطبيق Claude من قائمة المشاركة، أو احفظه.\n'
        '2) افتح محادثة المصنع مع Claude (نفس المحادثة القديمة).\n'
        '3) اضغط + ثم أرفق الملف (تجده أيضاً في Download/AppFactory).\n'
        '4) اكتب سطراً يشرح المشكلة وأرسل.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('جهّز الملف')),
      ],
    ),
  );
  if (go != true) return;
  try {
    final bytes = await EngineerPack.build(
      settings: context.read<SettingsController>().settings,
      factory: context.read<FactoryController>(),
      projects: context.read<ProjectsController>(),
    );
    await FileExporter.shareFile('engineer_pack.zip', bytes);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('تعذّر تجهيز الحزمة: ${friendlyError(e)}')));
  }
}
