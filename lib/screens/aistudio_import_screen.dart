import '../services/gradle_wrapper_jar.dart';
import '../services/kotlin_activity.dart';
import 'dart:io';
import '../widgets/copyable_text.dart';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/project_meta.dart';
import '../providers/projects_controller.dart';
import '../providers/settings_controller.dart';
import '../services/aistudio_import.dart';
import '../services/file_exporter.dart';
import '../models/app_settings.dart';
import '../models/project_file.dart';
import '../services/http_transport.dart';
import '../services/pc_builder.dart';
import '../services/project_packager.dart';
import '../services/stable_debug_key.dart';
import '../services/github_builder.dart';

/// استيراد مشروع من Google AI Studio (ZIP) وبناؤه على GitHub.
class AiStudioImportScreen extends StatefulWidget {
  const AiStudioImportScreen({super.key});

  @override
  State<AiStudioImportScreen> createState() => _AiStudioImportScreenState();
}

class _AiStudioImportScreenState extends State<AiStudioImportScreen> {
  AiStudioProject? _project;
  String? _error;
  bool _busy = false;
  CancelToken? _cancel;
  String _status = '';
  AiStudioBuildResult? _result;
  String? _savedPath;
  final TextEditingController _repoCtl = TextEditingController();
  List<({String fullName, bool isPrivate, String pushedAt})> _repos = const [];
  bool _reposLoading = false;
  String _source = '';
  String _sourceRepo = '';
  String? _savedId;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadRepos());
  }

  String _token() {
    final s = context.read<SettingsController>().settings;
    return s.githubTokens.isNotEmpty ? s.githubTokens.first : s.githubToken;
  }

  Future<void> _loadRepos() async {
    final token = _token();
    if (token.trim().isEmpty) return;
    setState(() => _reposLoading = true);
    try {
      final r = await GitHubBuilder(token: token).listMyRepos();
      if (!mounted) return;
      setState(() {
        _repos = r;
        _reposLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _reposLoading = false;
        _error = e is FactoryException ? e.message : 'تعذر قراءة المستودعات: $e';
      });
    }
  }

  Future<void> _importRepo(String fullName) {
    _repoCtl.text = fullName;
    return _fromGithub();
  }

  Future<void> _pick() async {
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'قراءة الملف…';
    });
    try {
      // withData:false: لا نمرّر الملف الكبير عبر قناة المنصة؛ نقرأه من مساره مباشرة.
      final r = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        withData: false,
      );
      if (r == null || r.files.isEmpty) {
        if (mounted) setState(() => _busy = false); KotlinActivity.mark(this, false);
        return;
      }
      final f = r.files.first;
      Uint8List? bytes = f.bytes;
      if (bytes == null && f.path != null) bytes = await File(f.path!).readAsBytes();
      if (bytes == null) throw const FactoryException('تعذر قراءة الملف.');
      if (mounted) setState(() => _status = 'فحص الملفات (${(bytes!.length / 1048576).toStringAsFixed(1)} ميغابايت)…');
      final p = await AiStudioImporter.inspectInBackground(bytes);
      if (!mounted) return;
      setState(() {
        _project = p;
        _savedId = null;
        _sourceRepo = '';
        _source = 'ملف ZIP: ${f.name}';
        _busy = false; KotlinActivity.mark(this, false);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _project = null;
        _error = e is FactoryException ? e.message : 'تعذر فحص الملف: $e';
        _busy = false; KotlinActivity.mark(this, false);
      });
    }
  }

  @override
  void dispose() {
    KotlinActivity.mark(this, false);
    _repoCtl.dispose();
    super.dispose();
  }

  Future<void> _fromGithub() async {
    var name = _repoCtl.text.trim();
    name = name.replaceAll(RegExp(r'^https?://github\.com/'), '').replaceAll(RegExp(r'(\.git)?/?$'), '');
    if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(name)) {
      setState(() => _error = 'اكتب المستودع بالشكل owner/name أو الصق رابطه.');
      return;
    }
    final s = context.read<SettingsController>().settings;
    final token = s.githubTokens.isNotEmpty ? s.githubTokens.first : s.githubToken;
    if (token.trim().isEmpty) {
      setState(() => _error = 'أضف توكن GitHub من الإعدادات أولاً.');
      return;
    }
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'تنزيل المستودع…';
    });
    try {
      final bytes = await GitHubBuilder(token: token).downloadRepoZip(name);
      final p = await AiStudioImporter.inspectInBackground(bytes);
      if (!mounted) return;
      setState(() {
        _project = p;
        _savedId = null;
        _sourceRepo = name;
        _source = 'مستودع GitHub: $name';
        _busy = false; KotlinActivity.mark(this, false);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _project = null;
        _error = e is FactoryException ? e.message : 'تعذر استيراد المستودع: $e';
        _busy = false; KotlinActivity.mark(this, false);
      });
    }
  }

  Future<void> _save({RepoRef? repo, String status = 'never'}) async {
    final p = _project;
    if (p == null) return;
    final projects = context.read<ProjectsController>();
    final now = DateTime.now();
    String? existingId;
    for (final m in projects.items) {
      if (m.source == 'kotlin' && m.name == p.name) {
        existingId = m.id;
        break;
      }
    }
    final id = _savedId ?? existingId ?? now.microsecondsSinceEpoch.toString();
    final meta = ProjectMeta(
      id: id,
      name: p.name,
      createdAt: now,
      updatedAt: now,
      source: 'kotlin',
      repoFullName: repo?.fullName,
      repoUrl: repo?.htmlUrl,
      lastStatus: status,
    );
    await projects.save(meta, p.files);
    if (mounted) setState(() => _savedId = id);
  }

  Future<void> _fetchLatest() async {
    final token = _token();
    if (token.trim().isEmpty || _sourceRepo.isEmpty) return;
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'بدء…';
    });
    try {
      final res = await fetchLatestBinaries(
        GitHubBuilder(token: token),
        _sourceRepo,
        onStatus: (m) {
          if (mounted) setState(() => _status = m);
        },
      );
      String? saved;
      if (res.success && res.binaries.isNotEmpty) {
        final b = res.binaries.first;
        saved = await FileExporter.saveToDownloads(b.path, b.bytes);
      }
      if (!mounted) return;
      setState(() {
        _result = res;
        _savedPath = saved;
        _busy = false; KotlinActivity.mark(this, false);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is FactoryException ? e.message : 'حدث خطأ: $e';
        _busy = false; KotlinActivity.mark(this, false);
      });
    }
  }

  /// يبني على معمل الكمبيوتر (لمشاريع أندرويد). يرجع null إن تعذّر المعمل، والسبب في [why].
  Future<AiStudioBuildResult?> _tryPc(AiStudioProject p, AppSettings s, CancelToken cancel, void Function(String) why) async {
    final pc = PcBuilder(url: s.pcUrl, token: s.pcToken, transport: HttpTransport(), cancel: cancel);
    if (mounted) setState(() => _status = 'فحص معمل الكمبيوتر…');
    final problem = await pc.kotlinSupportProblem();
    if (problem != null) {
      why(problem);
      return null;
    }
    final zip = ProjectPackager.zip(GradleWrapperJar.forceTls12(GradleWrapperJar.inject(StableDebugKey.inject(p.files))));
    final slug = p.name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_');
    late PcBuildResult r;
    for (var attempt = 1;; attempt++) {
      r = await pc.build(
        zip,
        slug.isEmpty ? 'app' : slug,
        onStatus: (st, sec, tail) {
          if (!mounted) return;
          setState(() => _status = st == 'queued' ? 'في طابور الكمبيوتر…' : 'البناء على الكمبيوتر ($sec ثانية)…');
        },
      );
      if (r.success || r.infra || attempt >= 3 || !PcBuilder.isNetworkFailure(r.log)) break;
      if (mounted) setState(() => _status = 'مشكلة شبكة أثناء التحميل على الكمبيوتر، إعادة المحاولة ($attempt من 3)…');
    }
    final apk = r.apk;
    if (r.success && apk != null) {
      final id = p.applicationId ?? 'app';
      return AiStudioBuildResult(success: true, repo: null, binaries: [ProjectFile('$id-debug.apk', apk)], builtOn: 'pc');
    }
    if (r.infra) {
      why(r.message);
      return null;
    }
    final log = r.log;
    final shortLog = log.length > 6000 ? log.substring(log.length - 6000) : log;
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

  Future<void> _build() async {
    final p = _project;
    if (p == null || !p.canBuild) return;
    final s = context.read<SettingsController>().settings;
    final token = s.githubTokens.isNotEmpty ? s.githubTokens.first : s.githubToken;
    final usePc = p.kind == AiStudioKind.android && s.pcReady && s.builderAllowed('pc');
    final useGh = token.trim().isNotEmpty && s.builderAllowed('github');
    if (!usePc && !useGh) {
      setState(() => _error = 'لا يوجد بنّاء جاهز: شغّل معمل الكمبيوتر من الإعدادات، أو أضف توكن GitHub.');
      return;
    }
    setState(() {
      _error = null;
      _result = null;
      _savedPath = null;
      _busy = true; KotlinActivity.mark(this, true);
      _status = 'بدء…';
    });
    try {
      final cancel = CancelToken();
      _cancel = cancel;
      var pcWhy = '';
      AiStudioBuildResult? res;
      if (usePc) {
        res = await _tryPc(p, s, cancel, (w) => pcWhy = w);
        if (res == null) {
          if (!useGh) throw FactoryException(pcWhy);
          if (mounted) setState(() => _status = 'معمل الكمبيوتر غير متاح ($pcWhy)، سأبني على GitHub…');
        }
      }
      if (res == null) {
        final builder = AiStudioBuilder(github: GitHubBuilder(token: token, cancel: cancel));
        res = await builder.build(
          p,
          privateRepo: s.privateRepos,
          onStatus: (m) {
            if (mounted) setState(() => _status = m);
          },
        );
      }
      final done = res;
      try {
        await _save(repo: done.repo, status: done.success ? 'success' : 'failure');
      } catch (_) {}
      String? saved;
      if (done.success && done.binaries.isNotEmpty) {
        final b = done.binaries.first;
        saved = await FileExporter.saveToDownloads(b.path, b.bytes);
      }
      if (!mounted) return;
      setState(() {
        _result = done;
        _savedPath = saved;
        _busy = false; KotlinActivity.mark(this, false);
        _cancel = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is FactoryException ? e.message : 'حدث خطأ: $e';
        _busy = false; KotlinActivity.mark(this, false);
        _cancel = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = _project;
    final res = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('استيراد من AI Studio')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'نزّل مشروعك من AI Studio كملف ZIP (من قائمة المشروع ثم Download) واخترّه هنا. '
                'سأفحص نوعه، وإن كان تطبيق أندرويد (Kotlin) سأبنيه على معمل الكمبيوتر إن كان شغّالاً، وإلا على GitHub، وأحفظ الـ APK في التنزيلات. '
                'مشاريع الويب (React / Vite) أبنيها كـ APK بغلاف WebView على GitHub (لا تُبنى على معمل الكمبيوتر).',
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.folder_zip_outlined),
            label: const Text('اختيار ملف ZIP'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => FileExporter.openUrl('https://aistudio.google.com/apps'),
            icon: const Icon(Icons.open_in_new),
            label: const Text('فتح Google AI Studio (لتنزيل مشروعك)'),
          ),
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
                icon: const Icon(Icons.close),
                label: const Text('إلغاء'),
              ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: CopyableText(_error!),
              ),
            ),
          ],
          if (p != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (_source.isNotEmpty) Text('المصدر: $_source', textDirection: TextDirection.ltr),
                    Text('النوع: ${p.kindLabel}'),
                    Text('الملفات: ${p.files.length} (${(p.totalBytes / 1024).round()} ك.ب)'),
                    if (p.applicationId != null) Text('اسم الحزمة: ${p.applicationId}'),
                    if (p.workflowFile.isNotEmpty) Text('ملف البناء: ${p.workflowFile}'),
                    for (final n in p.notes) Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $n')),
                    for (final w in p.warnings)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('⚠ $w', style: TextStyle(color: theme.colorScheme.error)),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (p.canBuild)
              FilledButton.tonalIcon(
                onPressed: _busy
                    ? null
                    : () async {
                        await _save();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('حُفظ المشروع في «مشروعاتي»')),
                          );
                        }
                      },
                icon: Icon(_savedId == null ? Icons.save_outlined : Icons.check_circle_outline),
                label: Text(_savedId == null ? 'حفظ في مشروعاتي' : 'محفوظ في مشروعاتي'),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => FileExporter.shareProjectZip(p.files, p.name.replaceAll(RegExp(r'[^\w.-]+'), '_')),
              icon: const Icon(Icons.archive_outlined),
              label: const Text('حفظ نسخة ZIP من الملفات للتعديل'),
            ),
            const SizedBox(height: 8),
            if (_sourceRepo.isNotEmpty) ...[
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _fetchLatest,
                icon: const Icon(Icons.download_done_outlined),
                label: const Text('جلب آخر APK جاهز من المستودع (بدون بناء)'),
              ),
              const SizedBox(height: 8),
            ],
            if (p.canBuild)
              FilledButton.icon(
                onPressed: _busy ? null : _build,
                icon: const Icon(Icons.rocket_launch_outlined),
                label: const Text('ابنِ APK'),
              ),
          ],
          if (res != null) ...[
            const SizedBox(height: 16),
            Card(
              color: res.success ? theme.colorScheme.primaryContainer : theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(res.success ? 'اكتمل البناء ✔' : 'فشل البناء', style: theme.textTheme.titleMedium),
                    if (res.repo != null) ...[
                      const SizedBox(height: 6),
                      CopyableText('المستودع: ${res.repo!.htmlUrl}', ltr: true),
                    ],
                    if (res.runUrl != null) CopyableText('التشغيل: ${res.runUrl}', ltr: true),
                    if (res.error != null) ...[
                      const SizedBox(height: 8),
                      CopyableText(res.error!),
                    ],
                    if (res.success) ...[
                      const SizedBox(height: 8),
                      Text(_savedPath != null ? 'حُفظ الملف في: $_savedPath' : 'تعذر الحفظ في التنزيلات؛ استخدم زر المشاركة.'),
                      const SizedBox(height: 8),
                      FilledButton.tonalIcon(
                        onPressed: () {
                          final b = res.binaries.first;
                          FileExporter.shareFile(b.path, b.bytes);
                        },
                        icon: const Icon(Icons.share),
                        label: const Text('مشاركة / تثبيت الملف'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: Text('مستودعاتك على GitHub', style: theme.textTheme.titleMedium)),
              IconButton(
                tooltip: 'تحديث',
                onPressed: (_busy || _reposLoading) ? null : _loadRepos,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (_token().trim().isEmpty)
            const Text('أضف توكن GitHub من الإعدادات لتظهر مستودعاتك هنا.')
          else if (_reposLoading)
            const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))
          else ...[
            TextField(
              decoration: const InputDecoration(
                hintText: 'بحث باسم المستودع (ليس رابطاً)',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            for (final r in _repos.where((r) => _filter.isEmpty || r.fullName.toLowerCase().contains(_filter)))
              Card(
                child: ListTile(
                  leading: Icon(r.isPrivate ? Icons.lock_outline : Icons.public),
                  title: Text(r.fullName, textDirection: TextDirection.ltr),
                  trailing: const Icon(Icons.chevron_left),
                  enabled: !_busy,
                  onTap: () => _importRepo(r.fullName),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
