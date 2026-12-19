import '../services/gradle_wrapper_jar.dart';
import '../services/kotlin_activity.dart';
import 'package:flutter/material.dart';
import '../widgets/aab_report_card.dart';
import '../widgets/copyable_text.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/app_settings.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/ai_router.dart';
import '../services/aistudio_import.dart';
import '../services/factory_manual.dart';
import '../services/file_exporter.dart';
import '../services/github_builder.dart';
import '../services/gitlab_builder.dart';
import '../services/http_transport.dart';
import '../services/kotlin_ai.dart';
import '../services/kotlin_gitlab_builder.dart';
import '../services/kotlin_release_info.dart';
import '../services/pc_builder.dart';
import '../services/project_packager.dart';
import '../services/stable_debug_key.dart';
import 'file_editor_screen.dart';
import 'kotlin_publish_check_screen.dart';
import 'kotlin_release_screen.dart';

/// مشروع أندرويد Kotlin محفوظ في «مشروعاتي»: عرض الملفات وتعديلها وإعادة البناء على نفس المستودع.
class KotlinProjectScreen extends StatefulWidget {
  const KotlinProjectScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<KotlinProjectScreen> createState() => _KotlinProjectScreenState();
}

class _KotlinProjectScreenState extends State<KotlinProjectScreen> {
  List<ProjectFile>? _files;
  String? _loadError;
  bool _busy = false;
  String _status = '';
  String? _error;
  String _filter = '';
  AiStudioBuildResult? _result;
  String? _savedPath;
  CancelToken? _cancel;
  List<ProjectFile>? _undo;
  bool _hasGood = false;
  final TextEditingController _instr = TextEditingController();
  String _pcWhy = '';
  String _glWhy = '';

  @override
  void dispose() {
    KotlinActivity.mark(this, false);
    _instr.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final f = List<ProjectFile>.of(await context.read<ProjectsController>().loadFiles(widget.projectId));
      if (!mounted) return;
      f.sort((a, b) => a.path.compareTo(b.path));
      setState(() => _files = f);
      final g = await context.read<ProjectsController>().hasGood(widget.projectId);
      if (mounted) setState(() => _hasGood = g);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = friendlyError(e));
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _persist(ProjectMeta meta, List<ProjectFile> files) async {
    await context.read<ProjectsController>().save(meta, files);
    if (mounted) setState(() => _files = files);
  }

  Future<void> _edit(ProjectMeta meta, ProjectFile f) async {
    if (!f.isEditableText) {
      _toast('هذا الملف ليس نصاً قابلاً للتعديل.');
      return;
    }
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => FileEditorScreen(path: f.path, initialText: f.text)),
    );
    if (text == null || !mounted) return;
    final files = List<ProjectFile>.of(_files!);
    final i = files.indexWhere((e) => e.path == f.path);
    if (i >= 0) files[i] = ProjectFile.text(f.path, text);
    await _persist(meta, files);
    _toast('تم حفظ ${f.path}');
  }

  AiRouter? _router(HttpTransport transport) {
    final sc = context.read<SettingsController>();
    return AiRouter.create(settings: sc.settings, transport: transport, stats: sc.stats);
  }

  Future<void> _aiEdit(ProjectMeta meta) async {
    final files = _files;
    final text = _instr.text.trim();
    if (files == null || text.isEmpty) return;
    setState(() {
      _error = null;
      _result = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'الذكاء الاصطناعي يعدّل المشروع…';
    });
    final transport = HttpTransport();
    try {
      final router = _router(transport);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات أولاً.');
      }
      final changes = await KotlinAi.edit(router, AiRole.edit, files, text);
      if (changes.isEmpty) throw const FactoryException('لم يُرجع الذكاء الاصطناعي أي تعديل. وضّح الطلب أكثر وأعد المحاولة.');
      final merged = ProjectPackager.merge(files, changes);
      await _persist(meta.copyWith(updatedAt: DateTime.now()), merged);
      if (!mounted) return;
      setState(() {
        _undo = files;
        _instr.clear();
      });
      _toast('تم تعديل ${changes.length} ملفاً: ${changes.map((e) => e.path).join('، ')}');
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      transport.close();
      if (mounted) setState(() => _busy = false); KotlinActivity.mark(this, false);
    }
  }

  Future<void> _openRelease(ProjectMeta meta) async {
    final files = _files;
    if (files == null) return;
    final changed = await Navigator.of(context).push<List<ProjectFile>>(
      MaterialPageRoute(builder: (_) => KotlinReleaseScreen(files: files)),
    );
    if (changed == null || !mounted) return;
    final sorted = List<ProjectFile>.of(changed)..sort((a, b) => a.path.compareTo(b.path));
    await _persist(meta.copyWith(updatedAt: DateTime.now()), sorted);
    if (!mounted) return;
    setState(() => _undo = files);
    _toast('تم حفظ بيانات النشر. اضغط «حدّث المستودع وأعد البناء».');
  }

  Future<void> _delete(ProjectMeta meta) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف المشروع؟'),
        content: Text('سيُحذف «${meta.name}» من الجهاز (مستودع GitHub لن يتأثر).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final projects = context.read<ProjectsController>();
    final nav = Navigator.of(context);
    nav.pop();
    await projects.remove(meta.id);
  }

  Future<void> _undoLast(ProjectMeta meta) async {
    final prev = _undo;
    if (prev == null) return;
    await _persist(meta.copyWith(updatedAt: DateTime.now()), prev);
    if (mounted) setState(() => _undo = null);
    _toast('تم التراجع عن آخر تعديل.');
  }

  Future<void> _restoreGood(ProjectMeta meta) async {
    final projects = context.read<ProjectsController>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('الرجوع لآخر نسخة سليمة؟'),
        content: const Text('ستُستبدل ملفات المشروع الحالية (بما فيها تعديلاتك بعد آخر بناء ناجح) بآخر نسخة اشتغلت.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('ارجع')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final good = await projects.loadGood(meta.id);
    if (good == null) {
      _toast('لا توجد نسخة سليمة محفوظة.');
      return;
    }
    final sorted = List<ProjectFile>.of(good)..sort((a, b) => a.path.compareTo(b.path));
    await _persist(meta.copyWith(updatedAt: DateTime.now()), sorted);
    if (mounted) setState(() => _undo = null);
    _toast('تم الرجوع لآخر نسخة سليمة. اضغط «حدّث المستودع وأعد البناء».');
  }

  /// يبني على معمل الكمبيوتر. يرجع null إن تعذّر الوصول للمعمل (فيصلح التحويل إلى GitHub)، والسبب في [_pcWhy].
  Future<AiStudioBuildResult?> _buildOnPc(
    ProjectMeta meta,
    List<ProjectFile> current,
    AppSettings s,
    CancelToken cancel,
    HttpTransport transport, {
    bool aab = false,
  }) async {
    final pc = PcBuilder(url: s.pcUrl, token: s.pcToken, transport: transport, cancel: cancel);
    if (mounted) setState(() => _status = 'فحص معمل الكمبيوتر…');
    final problem = aab ? await pc.aabSupportProblem() : await pc.kotlinSupportProblem();
    if (problem != null) {
      _pcWhy = problem;
      return null;
    }
    final zip = ProjectPackager.zip(GradleWrapperJar.forceTls12(GradleWrapperJar.inject(StableDebugKey.inject(current))));
    final slug = meta.name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_');
    late PcBuildResult r;
    for (var attempt = 1;; attempt++) {
      r = await pc.build(
        zip,
        slug.isEmpty ? 'app' : slug,
        aab: aab,
        onStatus: (st, sec, tail) {
          if (!mounted) return;
          final label = st == 'queued'
              ? 'في طابور الكمبيوتر…'
              : 'البناء على الكمبيوتر ($sec ثانية)…';
          setState(() => _status = label);
        },
      );
      if (r.success || r.infra || attempt >= 3 || !PcBuilder.isNetworkFailure(r.log)) break;
      if (mounted) setState(() => _status = 'مشكلة شبكة أثناء التحميل على الكمبيوتر، إعادة المحاولة ($attempt من 3)…');
    }
    final apk = r.apk;
    if (r.success && apk != null) {
      final id = KotlinReleaseInfo.read(current).applicationId ?? 'app';
      return AiStudioBuildResult(
        success: true,
        repo: null,
        binaries: [ProjectFile(aab ? '$id-release.aab' : '$id-debug.apk', apk)],
        builtOn: 'pc',
      );
    }
    if (r.infra) {
      _pcWhy = r.message;
      return null;
    }
    final log = r.log;
    final shortLog = log.length > 6000 ? log.substring(log.length - 6000) : log;
    // فشل تحميل Gradle أو SDK أو انقطاع الشبكة ليس خطأً في كود المشروع: لا إصلاح ذاتي، بل إعادة محاولة.
    final netFail = PcBuilder.isNetworkFailure(log);
    return AiStudioBuildResult(
      success: false,
      repo: null,
      error: netFail
          ? 'تعذّر تحميل أدوات البناء على الكمبيوتر (مشكلة شبكة)، وليس خطأً في الكود. أعد المحاولة.\n\n$shortLog'
          : 'فشل البناء على الكمبيوتر:\n$shortLog',
      codeError: !netFail,
      builtOn: 'pc',
    );
  }

  /// يبني على GitLab. يرجع null إن تعذّر (حساب/حصة/مشغّل)، والسبب في [_glWhy].
  Future<AiStudioBuildResult?> _buildOnGitLab(
    ProjectMeta meta,
    List<ProjectFile> current,
    AppSettings s,
    CancelToken cancel,
    HttpTransport transport,
  ) async {
    final gl = GitLabBuilder(token: s.gitlabToken, transport: transport, cancel: cancel);
    final out = await KotlinGitLabBuilder(gl).build(
      current,
      projectId: meta.id,
      onStatus: (m) {
        if (mounted) setState(() => _status = m);
      },
    );
    final res = out.result;
    if (res == null) {
      _glWhy = out.unavailableReason ?? 'تعذر البناء على GitLab.';
      return null;
    }
    return res;
  }

  /// نص واحد يجمع كل ما يلزم لشرح المشكلة (لتلصقه في المحادثة).
  String _report(ProjectMeta meta) {
    final res = _result;
    final b = StringBuffer()
      ..writeln('تقرير مشكلة من مصنع التطبيقات')
      ..writeln('إصدار المصنع: ${FactoryManual.version}')
      ..writeln('المشروع: ${meta.name} (${meta.sourceLabel})')
      ..writeln('مستودع GitHub: ${meta.repoFullName ?? '-'}')
      ..writeln('آخر حالة: ${meta.statusLabel}');
    if (_pcWhy.isNotEmpty) b.writeln('سبب تعذّر معمل الكمبيوتر: $_pcWhy');
    if (_glWhy.isNotEmpty) b.writeln('سبب تعذّر GitLab: $_glWhy');
    if (res != null) {
      b.writeln('بُني على: ${res.builtOn ?? 'غير محدد'}');
      if (res.runUrl != null) b.writeln('رابط التشغيل: ${res.runUrl}');
      if (res.error != null) b.writeln('خطأ البناء:\n${res.error}');
    }
    if (_error != null) b.writeln('رسالة الخطأ:\n$_error');
    final out = b.toString();
    return out.length > 12000 ? out.substring(0, 12000) : out;
  }

  Future<void> _copyReport(ProjectMeta meta) async {
    await Clipboard.setData(ClipboardData(text: _report(meta)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم نسخ تقرير المشكلة. الصقه في المحادثة.')));
  }

  /// يبني ملف AAB موقّعاً بمفتاح الرفع (محفوظ على الكمبيوتر فقط) لرفعه على Google Play. لا بديل سحابي: المفتاح لا يغادر الكمبيوتر.
  Future<void> _buildAab(ProjectMeta meta) async {
    var files = _files;
    if (files == null) return;
    final s = context.read<SettingsController>().settings;
    if (!(s.pcReady && s.builderAllowed('pc'))) {
      setState(() => _error = 'بناء AAB للنشر يتم على معمل الكمبيوتر فقط (مفتاح الرفع يبقى عليه). فعّل معمل الكمبيوتر من الإعدادات أولاً.');
      return;
    }
    _pcWhy = '';
    _glWhy = '';
    // كل بناء AAB يرفع versionCode بواحد تلقائياً (Google Play ترفض رقماً مكرراً أو أصغر).
    final bumped = KotlinReleaseInfo.bumpVersionCode(files);
    if (bumped != null) {
      final nextFiles = List<ProjectFile>.of(bumped.$1)..sort((a, b) => a.path.compareTo(b.path));
      await _persist(meta.copyWith(updatedAt: DateTime.now()), nextFiles);
      files = nextFiles;
      _toast('رقم النسخة (versionCode) صار ${bumped.$2}');
    }
    if (!mounted) return;
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true;
      KotlinActivity.mark(this, true);
      _status = 'بدء بناء AAB…';
    });
    final cancel = CancelToken();
    _cancel = cancel;
    final transport = HttpTransport();
    try {
      final res = await _buildOnPc(meta, files, s, cancel, transport, aab: true);
      if (res == null) throw FactoryException(_pcWhy);
      String? saved;
      if (res.success && res.binaries.isNotEmpty) {
        final b = res.binaries.first;
        saved = await FileExporter.saveToDownloads(b.path, b.bytes);
      }
      if (!mounted) return;
      setState(() {
        _result = res;
        _savedPath = saved;
        _busy = false;
        KotlinActivity.mark(this, false);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is CancelledException ? 'تم الإلغاء.' : friendlyError(e);
        _busy = false;
        KotlinActivity.mark(this, false);
      });
    } finally {
      transport.close();
      _cancel = null;
    }
  }

  Future<void> _rebuild(ProjectMeta meta) async {
    final files = _files;
    if (files == null) return;
    final s = context.read<SettingsController>().settings;
    final token = s.githubTokens.isNotEmpty ? s.githubTokens.first : s.githubToken;
    // الترتيب: معمل الكمبيوتر ← GitLab ← GitHub (الأول لا يستهلك أي حصة، والأخير حصته تخلص بسرعة).
    final usePc = s.pcReady && s.builderAllowed('pc');
    final useGl = s.gitlabReady && s.builderAllowed('gitlab');
    final useGh = token.trim().isNotEmpty && s.builderAllowed('github');
    if (!usePc && !useGl && !useGh) {
      setState(() => _error = 'فعّل معمل الكمبيوتر أو أضف توكن GitLab أو GitHub من الإعدادات أولاً.');
      return;
    }
    _pcWhy = '';
    _glWhy = '';
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'بدء…';
    });
    final cancel = CancelToken();
    _cancel = cancel;
    final transport = HttpTransport();
    try {
      var current = files;
      var repoName = meta.repoFullName;
      late AiStudioBuildResult res;
      var pcDown = !usePc;
      var glDown = !useGl;
      for (var attempt = 0; attempt < 3; attempt++) {
        AiStudioBuildResult? built;
        if (!pcDown) {
          built = await _buildOnPc(meta, current, s, cancel, transport);
          if (built == null) {
            pcDown = true;
            if (glDown && !useGh) throw FactoryException(_pcWhy);
            if (mounted) {
              setState(() => _status = glDown ? 'معمل الكمبيوتر غير متاح، سأبني على GitHub…' : 'معمل الكمبيوتر غير متاح، سأبني على GitLab…');
            }
          }
        }
        if (built == null && !glDown) {
          built = await _buildOnGitLab(meta, current, s, cancel, transport);
          if (built == null) {
            glDown = true;
            if (!useGh) {
              throw FactoryException([if (_pcWhy.isNotEmpty) _pcWhy, if (_glWhy.isNotEmpty) _glWhy].join('\n'));
            }
            if (mounted) setState(() => _status = 'GitLab غير متاح ($_glWhy)، سأبني على GitHub…');
          }
        }
        if (built != null) {
          res = built;
        } else {
          final project = AiStudioImporter.inspect(ProjectPackager.zip(current));
          res = await AiStudioBuilder(github: GitHubBuilder(token: token, cancel: cancel)).build(
            project,
            privateRepo: s.privateRepos,
            existingRepo: repoName,
            onRepo: (r) {
              // نحفظ المستودع فور إنشائه، حتى لا يُنشأ مستودع جديد مع كل محاولة فاشلة.
              repoName = r.fullName;
              context.read<ProjectsController>().saveMeta(meta.copyWith(repoFullName: r.fullName, repoUrl: r.htmlUrl));
            },
            onStatus: (m) {
              if (mounted) setState(() => _status = m);
            },
          );
        }
        repoName = res.repo?.fullName ?? repoName;
        if (res.success || !res.codeError || attempt == 2) break;
        final router = _router(transport);
        if (router == null) break;
        if (mounted) setState(() => _status = 'الإصلاح الذاتي ${attempt + 1} من 2…');
        final changes = await KotlinAi.run(router, AiRole.fix, KotlinAi.fixPrompt(current, res.error ?? ''), current: current);
        if (changes.isEmpty) break;
        current = ProjectPackager.merge(current, changes);
        await _persist(meta.copyWith(updatedAt: DateTime.now()), current);
      }
      if (res.success && mounted) {
        // هذا الكود بُني بنجاح: نحفظه كـ«آخر نسخة سليمة».
        try {
          await context.read<ProjectsController>().saveGood(meta.id, current);
          if (mounted) setState(() => _hasGood = true);
        } catch (_) {}
      }
      String? saved;
      if (res.success && res.binaries.isNotEmpty) {
        final b = res.binaries.first;
        saved = await FileExporter.saveToDownloads(b.path, b.bytes);
      }
      if (!mounted) return;
      await context.read<ProjectsController>().saveMeta(
            meta.copyWith(
              updatedAt: DateTime.now(),
              repoFullName: res.repo?.fullName,
              repoUrl: res.repo?.htmlUrl,
              lastStatus: res.success ? 'success' : 'failure',
            ),
          );
      if (!mounted) return;
      setState(() {
        _result = res;
        _savedPath = saved;
        _busy = false; KotlinActivity.mark(this, false);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is CancelledException ? 'تم الإلغاء.' : friendlyError(e);
        _busy = false; KotlinActivity.mark(this, false);
      });
    } finally {
      transport.close();
      _cancel = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final meta = context.watch<ProjectsController>().byId(widget.projectId);
    if (meta == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('المشروع غير موجود.')));
    }
    final files = _files;
    final res = _result;
    return Scaffold(
      appBar: AppBar(
        title: Text(meta.name),
        actions: [
          IconButton(tooltip: 'حذف المشروع', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(meta)),
        ],
      ),
      body: _loadError != null
          ? Center(child: Text(_loadError!))
          : files == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${meta.sourceLabel} • ${files.length} ملفاً'),
                            Text(meta.statusLabel),
                            if (meta.repoFullName != null)
                              CopyableText('المستودع: ${meta.repoFullName}', ltr: true)
                            else
                              const Text('لم يُرفع لمستودع بعد؛ أول بناء سينشئ مستودعاً خاصاً.'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _rebuild(meta),
                      icon: const Icon(Icons.rocket_launch_outlined),
                      label: Text(meta.repoFullName == null ? 'ارفع وابنِ APK' : 'حدّث المستودع وأعد البناء'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => FileExporter.shareProjectZip(
                        files,
                        meta.name.replaceAll(RegExp(r'[^\w.-]+'), '_'),
                      ),
                      icon: const Icon(Icons.archive_outlined),
                      label: const Text('نسخة ZIP من الملفات'),
                    ),
                    if (KotlinReleaseInfo.supported(files)) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _openRelease(meta),
                        icon: const Icon(Icons.storefront_outlined),
                        label: const Text('بيانات النشر (Google Play)'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _buildAab(meta),
                        icon: const Icon(Icons.inventory_2_outlined),
                        label: const Text('ابنِ AAB للنشر (على الكمبيوتر)'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context).push(MaterialPageRoute(
                                  builder: (_) => KotlinPublishCheckScreen(projectId: meta.id, files: files),
                                )),
                        icon: const Icon(Icons.fact_check_outlined),
                        label: const Text('جاهزية النشر (قائمة فحص)'),
                      ),
                    ],
                    if (_busy) ...[
                      const SizedBox(height: 16),
                      const LinearProgressIndicator(),
                      const SizedBox(height: 8),
                      Text(_status, textAlign: TextAlign.center),
                      if (_cancel != null)
                        TextButton.icon(
                          onPressed: () {
                            _cancel?.cancel();
                            setState(() => _status = 'جارٍ الإلغاء…');
                          },
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('إلغاء'),
                        ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Card(
                        color: theme.colorScheme.errorContainer,
                        child: Padding(padding: const EdgeInsets.all(12), child: CopyableText(_error!)),
                      ),
                    ],
                    if (res != null) ...[
                      const SizedBox(height: 12),
                      Card(
                        color: res.success ? theme.colorScheme.primaryContainer : theme.colorScheme.errorContainer,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(res.success ? 'اكتمل البناء ✔' : 'فشل البناء', style: theme.textTheme.titleMedium),
                              if (res.runUrl != null) CopyableText('التشغيل: ${res.runUrl}'),
                              if (res.success && res.builtOn == 'gitlab')
                                const Text('بُني على GitLab (بدون استهلاك GitHub).')
                              else if (res.repo == null && res.success)
                                const Text('بُني على معمل الكمبيوتر (بدون استهلاك GitHub).'),
                              if (res.error != null) CopyableText(res.error!),
                              if (res.success) ...[
                                const SizedBox(height: 8),
                                Text(_savedPath != null ? 'حُفظ الملف في: $_savedPath' : 'تعذر الحفظ في التنزيلات.'),
                                if (res.binaries.first.path.endsWith('.aab'))
                                  const Text(
                                    'ملف AAB للرفع على Google Play فقط (لا يُثبَّت على الهاتف). مفتاح الرفع محفوظ على الكمبيوتر في C:\\buildfarm\\keys، فخذ منه نسختين احتياطيتين في مكانين مختلفين ولا ترسله لأحد.',
                                  ),
                                if (res.binaries.first.path.endsWith('.aab'))
                                  AabReportCard(bytes: res.binaries.first.bytes),
                                FilledButton.tonalIcon(
                                  onPressed: () {
                                    final b = res.binaries.first;
                                    FileExporter.shareFile(b.path, b.bytes);
                                  },
                                  icon: const Icon(Icons.share),
                                  label: Text(res.binaries.first.path.endsWith('.aab') ? 'مشاركة الملف' : 'مشاركة / تثبيت الملف'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (!_busy && (_error != null || (res != null && !res.success))) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () => _copyReport(meta),
                        icon: const Icon(Icons.copy_all_outlined),
                        label: const Text('انسخ تقرير المشكلة'),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text('تعديل بالذكاء الاصطناعي', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _instr,
                      minLines: 2,
                      maxLines: 5,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        hintText: 'اكتب التعديل المطلوب بالعربي، مثال: غيّر لون الشريط العلوي إلى الأخضر',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : () => _aiEdit(meta),
                      icon: const Icon(Icons.auto_fix_high),
                      label: const Text('نفّذ التعديل'),
                    ),
                    if (_undo != null)
                      TextButton.icon(
                        onPressed: _busy ? null : () => _undoLast(meta),
                        icon: const Icon(Icons.undo),
                        label: const Text('تراجع عن آخر تعديل'),
                      ),
                    if (_hasGood)
                      TextButton.icon(
                        onPressed: _busy ? null : () => _restoreGood(meta),
                        icon: const Icon(Icons.history),
                        label: const Text('ارجع لآخر نسخة سليمة'),
                      ),
                    const SizedBox(height: 16),
                    Text('الملفات (اضغط لتعديل النص)', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'بحث باسم الملف',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
                    ),
                    const SizedBox(height: 8),
                    for (final f in files.where((f) => _filter.isEmpty || f.path.toLowerCase().contains(_filter)))
                      Card(
                        child: ListTile(
                          dense: true,
                          leading: Icon(f.isEditableText ? Icons.description_outlined : Icons.insert_drive_file_outlined),
                          title: Text(f.path, textDirection: TextDirection.ltr),
                          subtitle: Text('${(f.size / 1024).toStringAsFixed(1)} KB'),
                          enabled: !_busy,
                          onTap: () => _edit(meta, f),
                        ),
                      ),
                  ],
                ),
    );
  }
}
