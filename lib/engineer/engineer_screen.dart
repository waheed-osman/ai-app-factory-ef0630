import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/build_models.dart';
import '../providers/factory_controller.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/file_exporter.dart';
import '../services/project_importer.dart';
import '../services/vision_service.dart';
import 'engineer_agent.dart';
import 'engineer_host.dart';

/// شاشة «المهندس»: شات عام بشكل بسيط (يعمل داخل المصنع وفي التطبيق المستقل).
/// [projectId] اختياري: إن وُجد يُفتح هذا المشروع تلقائياً.
class EngineerScreen extends StatefulWidget {
  const EngineerScreen({super.key, this.projectId, this.extraActions = const []});

  final String? projectId;

  /// أزرار إضافية في الشريط العلوي (مثل الإعدادات في التطبيق المستقل).
  final List<Widget> extraActions;

  @override
  State<EngineerScreen> createState() => _EngineerScreenState();
}

class _EngineerScreenState extends State<EngineerScreen> {
  EngineerController? _c;
  EngineerHost? _host;
  String? _error;
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<EngineerAttachment> _pending = [];
  bool _attaching = false;

  static const _quick = <String>[
    'عندي فكرة تطبيق وعايزك تحوّلها لمشروع كامل: ',
    'ابنِ مشروعي وتابع الأخطاء معايا',
    'افتح مشروع من مشاريعي وافحصه',
    'الـ build فشل وده الخطأ: ',
  ];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final projects = context.read<ProjectsController>();
    final settings = context.read<SettingsController>();
    try {
      final factory = context.read<FactoryController>();
      final host = EngineerHost(
        projects: projects,
        settings: settings,
        factoryBuild: (meta, files, onStatus, cancel) async {
          final f = factory;
          if (f.working || f.queue.isNotEmpty) {
            throw const FactoryException('المصنع مشغول بعملية أخرى. انتظر حتى تنتهي أو ألغها من الصفحة الرئيسية ثم أعد المحاولة.');
          }
          onStatus('تسليم المشروع لخط إنتاج المصنع (يظهر في تبويب البناء)...');
          final timer = Timer.periodic(const Duration(seconds: 1), (_) {
            if (cancel != null && cancel.isCancelled) f.cancelAll();
            final m = f.stageMessage;
            if (m.isNotEmpty) onStatus(m);
          });
          try {
            await f.startFromLibrary(meta, files, BuildTarget.apk);
          } finally {
            timer.cancel();
          }
          if (f.queue.isNotEmpty) {
            // المصنع كان في لحظة تبديل مهمة فدخل طلبنا الطابور بدل أن يبدأ: نسحبه ولا نبلّغ بنتيجة قديمة.
            f.clearQueue();
            throw const FactoryException('المصنع كان مشغولاً لحظة طلب البناء فلم يبدأ. أعد الموافقة بعد ثوانٍ.');
          }
          if (cancel != null && cancel.isCancelled) throw const CancelledException();
          final lg = f.logs;
          final tail = lg.skip(lg.length > 60 ? lg.length - 60 : 0).join('\n');
          String? url;
          for (final t in f.builds) {
            if (t.runUrl != null) url = t.runUrl;
          }
          if (f.phase == FactoryPhase.success) {
            return EngineerBuildOutcome(success: true, message: 'نجح البناء ✅ حمّل الـ APK من تبويب البناء في المصنع.', url: url);
          }
          return EngineerBuildOutcome(
            success: false,
            message: f.error ?? 'فشل البناء',
            log: '${f.error ?? ''}\n$tail',
            url: url,
          );
        },
        factoryContext: () {
          final b = StringBuffer()
            ..writeln('المشروع في المصنع: ${factory.projectName} | الحالة: ${factory.phase.name} | المرحلة: ${factory.stageMessage}')
            ..writeln('الخطأ الحالي: ${factory.error ?? 'لا يوجد'}');
          for (final t in factory.builds) {
            b.writeln('بناء ${t.target.label}: ${t.status.name} على ${t.provider}${t.note == null ? '' : ' — ${t.note}'}');
          }
          final l = factory.logs;
          for (final x in l.skip(l.length > 40 ? l.length - 40 : 0)) {
            b.writeln(x);
          }
          return b.toString();
        },
      );
      final router = host.router();
      if (router == null) {
        throw const FactoryException('لا توجد أداة ذكاء اصطناعي جاهزة. أضف مفتاحاً من الإعدادات ← أدوات الذكاء الاصطناعي.');
      }
      final c = EngineerController(host: host, client: router.forRole(AiRole.fix));
      c.addListener(_scrollDown);
      final id = widget.projectId;
      if (id != null) {
        final m = projects.byId(id);
        if (m != null) await c.openProject(m);
      } else {
        await c.restoreLast();
      }
      if (mounted) {
        setState(() {
          _host = host;
          _c = c;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  @override
  void dispose() {
    _c?.removeListener(_scrollDown);
    _c?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  void _send([String? text]) {
    final t = (text ?? _input.text).trim();
    final c = _c;
    if (c == null || c.busy || _attaching || (t.isEmpty && _pending.isEmpty)) return;
    final att = List<EngineerAttachment>.of(_pending);
    _pending.clear();
    _input.clear();
    setState(() {});
    c.send(t.isEmpty ? 'اقرأ المرفقات وقولّي رأيك واقترح الخطوة التالية.' : t, attachments: att);
  }

  // ---------------------------------------------------------------- مرفقات

  Future<void> _attachImages(ImageSource source) async {
    final host = _host;
    if (host == null) return;
    setState(() => _attaching = true);
    try {
      final picker = ImagePicker();
      final List<XFile> picked;
      if (source == ImageSource.camera) {
        final one = await picker.pickImage(source: source, imageQuality: 85, maxWidth: 1800);
        picked = one == null ? <XFile>[] : <XFile>[one];
      } else {
        picked = await picker.pickMultiImage(imageQuality: 85, maxWidth: 1800, limit: 6);
      }
      if (picked.isEmpty) return;
      final images = <PickedImage>[];
      for (final f in picked) {
        images.add(PickedImage(await f.readAsBytes(), mime: PickedImage.mimeFromName(f.path), name: f.name));
      }
      final vision = host.vision();
      if (!vision.available) {
        throw const FactoryException('قراءة الصور تحتاج مفتاح Gemini (مجاني) أو نموذج يدعم الصور في أدوات الذكاء الاصطناعي.');
      }
      _toast('جاري قراءة ${images.length} صورة...');
      final desc = await vision.describe(images, hint: _input.text.trim().isEmpty ? null : _input.text.trim());
      setState(() {
        _pending.add(EngineerAttachment(
          name: images.length == 1 ? images.first.name : '${images.length} صور',
          isImage: true,
          text: desc,
          bytes: images.first.bytes,
        ));
      });
    } catch (e) {
      _toast(friendlyError(e));
    } finally {
      if (mounted) setState(() => _attaching = false);
    }
  }

  Future<void> _attachFile() async {
    setState(() => _attaching = true);
    try {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, withData: true);
      if (r == null) return;
      for (final f in r.files) {
        Uint8List? bytes = f.bytes;
        if (bytes == null && f.path != null) bytes = await File(f.path!).readAsBytes();
        if (bytes == null) continue;
        final lower = f.name.toLowerCase();
        if (lower.endsWith('.zip')) {
          await _importZip(bytes, f.name);
          continue;
        }
        final cut = bytes.length > 200000 ? bytes.sublist(0, 200000) : bytes;
        final text = cut.contains(0) ? '' : utf8.decode(cut, allowMalformed: true);
        if (text.trim().isEmpty) {
          _toast('تعذّر قراءة ${f.name} كنص.');
          continue;
        }
        setState(() => _pending.add(EngineerAttachment(name: f.name, isImage: false, text: text)));
      }
    } catch (e) {
      _toast(friendlyError(e));
    } finally {
      if (mounted) setState(() => _attaching = false);
    }
  }

  Future<void> _importZip(Uint8List bytes, String name) async {
    final host = _host;
    final c = _c;
    if (host == null || c == null) return;
    _toast('جاري فتح المشروع المضغوط...');
    final project = await ProjectImporter.importInBackground(bytes);
    final meta = await host.create(project.name, project.files, source: 'upload');
    await c.openProject(meta);
    _toast('تم فتح «${meta.name}» (${project.files.length} ملفاً) كمشروع حالي.');
  }

  void _attachMenu() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('صور من المعرض'),
              onTap: () {
                Navigator.pop(ctx);
                _attachImages(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('تصوير بالكاميرا'),
              onTap: () {
                Navigator.pop(ctx);
                _attachImages(ImageSource.camera);
              },
            ),
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: const Text('ملف (سجل أخطاء / كود / نص) أو مشروع ZIP'),
              onTap: () {
                Navigator.pop(ctx);
                _attachFile();
              },
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- مشاريع

  Future<void> _pickProject() async {
    final c = _c;
    final host = _host;
    if (c == null || host == null) return;
    final list = host.list;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            if (list.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Text('لا توجد مشاريع محفوظة بعد. أرفق ZIP أو اطلب مني مشروعاً جديداً.')),
            for (final m in list)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(m.name),
                subtitle: Text('${m.fileCount} ملف'),
                onTap: () => Navigator.pop(ctx, m.id),
              ),
            if (c.meta != null)
              ListTile(
                leading: const Icon(Icons.close),
                title: const Text('إغلاق المشروع الحالي'),
                onTap: () => Navigator.pop(ctx, ''),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    if (chosen.isEmpty) {
      c.closeProject();
      return;
    }
    final m = host.projects.byId(chosen);
    if (m != null) await c.openProject(m);
  }

  Future<void> _shareOne(EngineerController c, String path) async {
    try {
      final f = c.files.where((x) => x.path == path).toList();
      if (f.isEmpty) {
        _toast('الملف غير موجود في المشروع الحالي.');
        return;
      }
      await FileExporter.shareFile(path.split('/').last, f.first.bytes);
    } catch (e) {
      _toast(friendlyError(e));
    }
  }

  Future<void> _export() async {
    final c = _c;
    if (c == null || c.meta == null) {
      _toast('افتح أو أنشئ مشروعاً أولاً.');
      return;
    }
    try {
      await FileExporter.shareProjectZip(c.files, c.meta!.name);
    } catch (e) {
      _toast(friendlyError(e));
    }
  }

  // ------------------------------------------------------------------ واجهة

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: theme.brightness == Brightness.light ? const Color(0xFFFAF9F5) : null,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          title: c == null
              ? const Text('المهندس')
              : AnimatedBuilder(
                  animation: c,
                  builder: (_, __) => ActionChip(
                    avatar: const Icon(Icons.folder_open, size: 18),
                    label: Text(c.meta == null ? 'بدون مشروع' : c.meta!.name, overflow: TextOverflow.ellipsis),
                    onPressed: _pickProject,
                  ),
                ),
          actions: [
            if (c != null)
              AnimatedBuilder(
                animation: c,
                builder: (_, __) => IconButton(
                  tooltip: 'تراجع عن كل تعديلات هذه الجلسة',
                  icon: const Icon(Icons.undo),
                  onPressed: c.touched == 0 || c.busy ? null : () => c.undoAll(),
                ),
              ),
            ...widget.extraActions,
            IconButton(tooltip: 'حفظ المشروع كـ ZIP', icon: const Icon(Icons.archive_outlined), onPressed: c == null ? null : _export),
          ],
        ),
        body: _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: () {
                          setState(() => _error = null);
                          _init();
                        },
                        child: const Text('إعادة المحاولة (بعد إضافة المفتاح)'),
                      ),
                    ],
                  ),
                ),
              )
            : c == null
                ? const Center(child: CircularProgressIndicator())
                : _body(c, theme),
      ),
    );
  }

  Widget _body(EngineerController c, ThemeData theme) {
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        return Column(
          children: [
            Expanded(
              child: c.messages.isEmpty
                  ? _welcome(c, theme)
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      itemCount: c.messages.length,
                      itemBuilder: (_, i) => _message(c, c.messages[i], theme),
                    ),
            ),
            if (c.busy)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                child: Row(
                  children: [
                    const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(c.status.isEmpty ? 'المهندس بيفكّر...' : c.status, style: theme.textTheme.bodySmall)),
                    TextButton(onPressed: c.cancel, child: const Text('إيقاف')),
                  ],
                ),
              ),
            _composer(c, theme),
          ],
        );
      },
    );
  }

  Widget _composer(EngineerController c, ThemeData theme) {
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: Container(
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.light ? Colors.white : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: scheme.outlineVariant),
          ),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_pending.isNotEmpty || _attaching)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Wrap(
                      spacing: 6,
                      children: [
                        for (final a in _pending)
                          InputChip(
                            avatar: Icon(a.isImage ? Icons.image_outlined : Icons.description_outlined, size: 18),
                            label: Text(a.name, overflow: TextOverflow.ellipsis),
                            onDeleted: () => setState(() => _pending.remove(a)),
                          ),
                        if (_attaching) const Chip(label: Text('جاري القراءة...')),
                      ],
                    ),
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(tooltip: 'إرفاق', icon: const Icon(Icons.add_circle_outline), onPressed: c.busy ? null : _attachMenu),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 6,
                      enabled: !c.busy,
                      textInputAction: TextInputAction.newline,
                      decoration: const InputDecoration(
                        hintText: 'اسأل المهندس أو اطلب منه أي حاجة...',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  IconButton.filled(onPressed: c.busy || _attaching ? null : _send, icon: const Icon(Icons.arrow_upward)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _welcome(EngineerController c, ThemeData theme) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const SizedBox(height: 24),
        Icon(Icons.auto_awesome, size: 36, color: theme.colorScheme.primary),
        const SizedBox(height: 12),
        Text('أهلاً، أنا المهندس', style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          'اتكلم معايا عادي. ابعتلي صور أو ملفات أو سجل أخطاء، قولّي فكرة أحوّلها لمشروع ZIP كامل، '
          'أو افتح مشروعك وأنا أفحصه، أعدّله بموافقتك، وأبنيه وأتابع الأخطاء معاك لحد ما ينجح.\n'
          'أنا بنموذج مجاني فممكن أغلط: راجع أي تعديل قبل ما توافق.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 20),
        for (final q in _quick)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ActionChip(
              label: Text(q, softWrap: true),
              onPressed: () {
                if (q.endsWith(': ')) {
                  _input.text = q;
                  _input.selection = TextSelection.collapsed(offset: q.length);
                } else {
                  _send(q);
                }
              },
            ),
          ),
      ],
    );
  }

  Widget _message(EngineerController c, EngineerMessage m, ThemeData theme) {
    final scheme = theme.colorScheme;
    if (m.fromUser) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: Container(
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.85),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(18)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (m.attachments.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final a in m.attachments)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(a.isImage ? Icons.image_outlined : Icons.description_outlined, size: 16),
                        label: Text(a.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              if (m.text.isNotEmpty) SelectableText(m.text),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (m.steps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(m.steps.toSet().join('  •  '), style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
            ),
          if (m.text.isNotEmpty) SelectableText(m.text, style: theme.textTheme.bodyLarge?.copyWith(height: 1.55)),
          for (final ch in m.changes) _changeCard(c, ch, theme),
          for (final a in m.actions) _actionCard(c, a, theme),
          if (m.text.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: IconButton(
                tooltip: 'نسخ',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.copy, size: 16),
                onPressed: () => Clipboard.setData(ClipboardData(text: m.text)),
              ),
            ),
          if (m.text.length > 300)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('حفظ الرد كملف'),
                onPressed: () => FileExporter.shareFile('engineer_note.md', Uint8List.fromList(utf8.encode(m.text))),
              ),
            ),
        ],
      ),
    );
  }

  Widget _actionCard(EngineerController c, EngineerAction a, ThemeData theme) {
    final pending = a.status == ChangeStatus.pending;
    final label = {
      ChangeStatus.pending: 'بانتظار موافقتك',
      ChangeStatus.applied: '✅ تم',
      ChangeStatus.rejected: '🚫 لم يتم',
      ChangeStatus.reverted: '↩️',
    }[a.status]!;
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(a.title, style: const TextStyle(fontWeight: FontWeight.bold)),
            if (a.kind == ActionKind.newProject)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(a.idea.length > 500 ? '${a.idea.substring(0, 500)}...' : a.idea, style: theme.textTheme.bodySmall),
              ),
            const SizedBox(height: 6),
            Text(a.note.isEmpty ? label : '$label — ${a.note}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
            Wrap(
              spacing: 8,
              children: [
                if (pending) FilledButton(onPressed: c.busy ? null : () => c.runAction(a), child: Text(a.kind == ActionKind.build ? 'ابنِ الآن' : 'ابدأ التوليد')),
                if (pending) OutlinedButton(onPressed: () => c.rejectAction(a), child: const Text('إلغاء')),
                if (a.kind == ActionKind.newProject && a.status == ChangeStatus.applied)
                  FilledButton.icon(
                    icon: const Icon(Icons.archive_outlined),
                    label: const Text('تنزيل المشروع ZIP'),
                    onPressed: _export,
                  ),
                if (a.apk != null)
                  FilledButton.icon(
                    icon: const Icon(Icons.android),
                    label: const Text('مشاركة الـ APK'),
                    onPressed: () => FileExporter.shareFile('${c.meta?.name ?? 'app'}.apk', a.apk!),
                  ),
                if (a.url != null) TextButton(onPressed: () => FileExporter.openUrl(a.url!), child: const Text('فتح صفحة البناء')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _changeCard(EngineerController c, EngineerChange ch, ThemeData theme) {
    final scheme = theme.colorScheme;
    final pending = ch.status == ChangeStatus.pending;
    final label = {
      ChangeStatus.pending: 'بانتظار موافقتك',
      ChangeStatus.applied: '✅ تم التطبيق',
      ChangeStatus.rejected: '🚫 مرفوض',
      ChangeStatus.reverted: '↩️ تم التراجع',
    }[ch.status]!;
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ch.isWholeFile ? 'ملف جديد: ${ch.path}' : ch.path,
                textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            if (ch.why.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(ch.why, style: theme.textTheme.bodySmall)),
            const SizedBox(height: 6),
            if (!ch.isWholeFile) _diff(ch.find!, '− ', Colors.red.shade700, Colors.red.withValues(alpha: 0.08)),
            _diff(ch.isWholeFile ? ch.newContent! : ch.replace!, '+ ', Colors.green.shade700, Colors.green.withValues(alpha: 0.08)),
            const SizedBox(height: 6),
            Text(ch.note.isEmpty ? label : '$label — ${ch.note}', style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
            if (ch.status == ChangeStatus.applied)
              TextButton.icon(
                icon: const Icon(Icons.ios_share, size: 18),
                label: const Text('مشاركة/حفظ الملف'),
                onPressed: () => _shareOne(c, ch.path),
              ),
            if (pending)
              Row(
                children: [
                  FilledButton(onPressed: c.busy ? null : () => c.apply(ch), child: const Text('موافق')),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: () => c.reject(ch), child: const Text('ارفض')),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _diff(String text, String prefix, Color fg, Color bg) {
    final shown = text.length > 1200 ? '${text.substring(0, 1200)}\n...' : text;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(6),
      color: bg,
      child: Text(
        shown.split('\n').map((l) => '$prefix$l').join('\n'),
        textDirection: TextDirection.ltr,
        style: TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: fg),
      ),
    );
  }
}
