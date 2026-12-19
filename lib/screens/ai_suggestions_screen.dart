import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../providers/settings_controller.dart';
import '../services/file_exporter.dart';
import '../services/http_transport.dart';
import '../services/provider_catalog.dart';
import 'ai_profile_editor_screen.dart';

/// اقتراح أدوات ذكاء اصطناعي مجانية متخصصة، مع قائمة نماذج مجانية حيّة. أنت تضيف المفتاح فقط.
class AiSuggestionsScreen extends StatefulWidget {
  const AiSuggestionsScreen({super.key});

  @override
  State<AiSuggestionsScreen> createState() => _AiSuggestionsScreenState();
}

class _AiSuggestionsScreenState extends State<AiSuggestionsScreen> {
  String? _filter;
  List<FreeModel>? _free;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadFree();
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _loadFree() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final t = HttpTransport();
    try {
      final list = await FreeModelCatalog.fetch(t);
      if (mounted) setState(() => _free = list);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      t.close();
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _added(AiPreset p, List<AiProfile> profiles) {
    for (final pr in profiles) {
      if (AiPreset.matchFor(pr)?.name == p.name && pr.apiKey.trim().isNotEmpty) return true;
    }
    return false;
  }

  Future<void> _openEditor(AiProfile profile, {String? note}) async {
    final c = context.read<SettingsController>();
    final result = await Navigator.of(context).push<AiEditorResult>(
      MaterialPageRoute(
        builder: (_) => AiProfileEditorScreen(profile: profile, presetNote: note, canDelete: false),
      ),
    );
    if (result == null || result.profile == null) return;
    final s = c.settings;
    final list = List<AiProfile>.of(s.profiles);
    final i = list.indexWhere((p) => p.id == profile.id);
    if (i >= 0) {
      list[i] = result.profile!;
    } else {
      list.add(result.profile!);
    }
    await c.update(s.copyWith(profiles: list));
    _snack('تمت إضافة الأداة. اضغط «اختبار الكل» في شاشة الأدوات للتأكد منها.');
  }

  Future<void> _add(AiPreset p) {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    return _openEditor(p.toProfile(id), note: p.note);
  }

  /// يضبط نموذجاً مجانياً حيّاً على أداة OpenRouter الموجودة، أو ينشئ الأداة إن لم توجد.
  Future<void> _useFree(FreeModel m) async {
    final c = context.read<SettingsController>();
    final s = c.settings;
    final idx = s.profiles.indexWhere((p) => p.baseUrl.toLowerCase().contains('openrouter.ai'));
    if (idx >= 0) {
      final list = List<AiProfile>.of(s.profiles);
      list[idx] = list[idx].copyWith(model: m.id);
      await c.update(s.copyWith(profiles: list));
      _snack('ضُبط نموذج OpenRouter على ${m.id}');
      return;
    }
    final preset = AiPreset.all.firstWhere((x) => x.name.startsWith('OpenRouter'));
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    await _openEditor(preset.toProfile(id).copyWith(model: m.id), note: 'ألصق مفتاح OpenRouter ليعمل النموذج ${m.id}.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profiles = context.watch<SettingsController>().settings.profiles;
    final all = ProviderTags.suggestions();
    final shown = _filter == null ? all : all.where((p) => ProviderTags.tagsOf(p).contains(_filter)).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('اقتراح أدوات مجانية')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: theme.colorScheme.surfaceContainerHighest,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'أدوات مجانية أو بحصة تجريبية، مرتّبة حسب التخصص. اضغط «أضفها» ثم افتح صفحة المفتاح وانسخه والصقه، '
                  'والتطبيق يتحقق من المفتاح ويجلب النماذج المتاحة. الحدود المجانية تتغير، فتأكد منها في صفحة المزود.',
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(label: const Text('الكل'), selected: _filter == null, onSelected: (_) => setState(() => _filter = null)),
                for (final f in ProviderTags.filters)
                  ChoiceChip(label: Text(f), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)),
              ],
            ),
            const SizedBox(height: 8),
            for (final p in shown)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(p.name, style: theme.textTheme.titleMedium)),
                          if (_added(p, profiles))
                            const Chip(label: Text('مضافة ✓'), visualDensity: VisualDensity.compact),
                        ],
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final t in ProviderTags.tagsOf(p))
                            Chip(label: Text(t), visualDensity: VisualDensity.compact),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(p.note, style: theme.textTheme.bodySmall),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _add(p),
                            icon: const Icon(Icons.add),
                            label: const Text('أضفها'),
                          ),
                          if (p.keyUrl.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: () => FileExporter.openUrl(p.keyUrl),
                              icon: const Icon(Icons.vpn_key_outlined),
                              label: const Text('صفحة المفتاح'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: Text('نماذج مجانية متاحة الآن (OpenRouter)', style: theme.textTheme.titleMedium)),
                IconButton(onPressed: _loading ? null : _loadFree, icon: const Icon(Icons.refresh)),
              ],
            ),
            const Text('قائمة حيّة تُجلب من الإنترنت، نماذج البرمجة أولاً. تحتاج مفتاح OpenRouter مجاني.'),
            if (_loading) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (_free != null)
              for (final m in _free!.take(30))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(m.id, textDirection: TextDirection.ltr, style: theme.textTheme.bodyMedium),
                  subtitle: Text('${m.contextLabel}${m.coder ? ' • متخصص برمجة' : ''}'),
                  trailing: TextButton(onPressed: () => _useFree(m), child: const Text('استخدمه')),
                ),
          ],
        ),
      ),
    );
  }
}
