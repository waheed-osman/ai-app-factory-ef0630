import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import '../models/ai_profile.dart';
import '../services/ai_router.dart';
import '../services/http_transport.dart';
import '../services/tool_maintenance.dart';
import '../services/settings_store.dart';

class SettingsController extends ChangeNotifier {
  SettingsController({SettingsStore? store}) : _store = store ?? SettingsStore();

  final SettingsStore _store;

  /// إحصاءات أداء أدوات الذكاء الاصطناعي (للترتيب التلقائي).
  final ProviderStats stats = ProviderStats();

  AppSettings _settings = const AppSettings();
  bool _loaded = false;

  AppSettings get settings => _settings;

  bool get loaded => _loaded;

  Future<void> load() async {
    _settings = await _store.load();
    stats.loadJsonString(await _store.loadStats());
    stats.onChanged = () {
      _store.saveStats(stats.toJsonString());
      notifyListeners();
    };
    _loaded = true;
    notifyListeners();
  }

  bool _refreshing = false;

  /// تحديث أسماء النماذج المتقاعدة تلقائياً، مرة كل ~20 ساعة، في الخلفية وبصمت.
  Future<void> refreshModelsIfDue() async {
    final s = _settings;
    if (_refreshing || !s.autoRefreshModels) return;
    if (!s.profiles.any((p) => p.enabled && p.isUsable)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - s.modelsRefreshedAt < const Duration(hours: 20).inMilliseconds) return;
    _refreshing = true;
    final transport = HttpTransport();
    try {
      final r = await ToolMaintenance.refreshModels(s.profiles, transport);
      // نبني على أحدث إعدادات حالية حتى لا نُلغي تعديلاً أجراه المستخدم أثناء الانتظار.
      final cur = _settings;
      final byId = {for (final p in r.profiles) p.id: p};
      final merged = [
        for (final p in cur.profiles)
          (byId[p.id] != null && byId[p.id]!.model != p.model && p.model == s.profiles.firstWhere((x) => x.id == p.id, orElse: () => p).model)
              ? p.copyWith(model: byId[p.id]!.model)
              : p,
      ];
      await update(cur.copyWith(profiles: merged, modelsRefreshedAt: now));
    } catch (_) {
      // فشل صامت: سيُعاد المحاولة عند الفتح التالي.
    } finally {
      transport.close();
      _refreshing = false;
    }
  }

  /// يفحص كل الأدوات المفعّلة (نماذج + طلب حقيقي) ويطبّق الاستبدال والتعطيل. يرجع النتائج.
  Future<List<ToolCheck>> checkAllTools({void Function(int done, int total)? onProgress}) async {
    final list = _settings.profiles.where((p) => p.enabled).toList();
    final transport = HttpTransport();
    final results = <ToolCheck>[];
    try {
      for (var i = 0; i < list.length; i++) {
        onProgress?.call(i, list.length);
        results.add(await ToolMaintenance.checkOne(list[i], transport, stats: stats));
      }
      onProgress?.call(list.length, list.length);
    } finally {
      transport.close();
    }
    final byId = {for (final r in results) r.profile.id: r};
    final next = [
      for (final p in _settings.profiles)
        if (byId[p.id] case final r?)
          r.profile.copyWith(enabled: !r.fatal)
        else
          p,
    ];
    await update(_settings.copyWith(profiles: next, modelsRefreshedAt: DateTime.now().millisecondsSinceEpoch));
    return results;
  }

  Future<void> update(AppSettings next) async {
    _settings = next;
    notifyListeners();
    await _store.save(next);
  }
}
