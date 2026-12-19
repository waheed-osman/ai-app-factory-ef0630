import '../core/errors.dart';
import '../models/ai_profile.dart';
import 'ai_router.dart';
import 'http_transport.dart';
import 'model_lister.dart';

/// نتيجة فحص أداة واحدة.
class ToolCheck {
  const ToolCheck({
    required this.profile,
    required this.ok,
    required this.message,
    this.ms = 0,
    this.newModel,
    this.fatal = false,
  });

  /// الأداة (بعد تحديث نموذجها إن تغيّر).
  final AiProfile profile;
  final bool ok;
  final String message;
  final int ms;

  /// النموذج الجديد الذي حلّ محل المنتهي (إن حدث).
  final String? newModel;

  /// مشكلة دائمة (مفتاح مرفوض) تستوجب تعطيل الأداة، لا مجرد انشغال مؤقت.
  final bool fatal;
}

/// صيانة أدوات الذكاء الاصطناعي: تحديث أسماء النماذج المتقاعدة، واختبار الأدوات.
class ToolMaintenance {
  ToolMaintenance._();

  static final RegExp _notChat = RegExp(
    r'embed|whisper|tts|audio|guard|moderation|image|imagen|veo|live|dall|rerank|transcribe|speech|vision-only|aqa',
    caseSensitive: false,
  );

  static bool isOpenRouter(AiProfile p) => p.baseUrl.toLowerCase().contains('openrouter.ai');

  /// يختار بديلاً للنموذج [old] من [models]، أو null إن لم يوجد مناسب.
  /// في OpenRouter لا يُختار إلا النماذج المجانية (المنتهية بـ :free).
  static String? pickReplacement(String old, List<String> models, {bool freeOnly = false}) {
    var pool = models.where((m) => m.trim().isNotEmpty && !_notChat.hasMatch(m)).toList();
    if (freeOnly) pool = pool.where((m) => m.endsWith(':free')).toList();
    if (pool.isEmpty) return null;

    final o = old.toLowerCase();
    int common(String a, String b) {
      final n = a.length < b.length ? a.length : b.length;
      var i = 0;
      while (i < n && a[i] == b[i]) {
        i++;
      }
      return i;
    }

    String? best;
    var bestScore = 0;
    for (final m in pool) {
      final s = common(o, m.toLowerCase());
      if (s > bestScore || (s == bestScore && best != null && m.length < best.length)) {
        best = m;
        bestScore = s;
      }
    }
    if (best != null && bestScore >= 5) return best;

    const prefer = ['flash-lite-latest', 'flash-latest', 'flash', 'llama', 'qwen', 'deepseek', 'mistral', 'gpt', 'sonnet'];
    for (final k in prefer) {
      final hit = pool.where((m) => m.toLowerCase().contains(k)).toList()..sort();
      if (hit.isNotEmpty) return hit.last;
    }
    return pool.first;
  }

  static bool _isAuthError(Object e) {
    if (e is ApiException) {
      final c = e.statusCode ?? 0;
      return c == 401 || c == 403;
    }
    return false;
  }

  /// يفحص أداة: يجلب نماذجها، يستبدل النموذج المنتهي، ثم (إن [runTest]) يجرّب طلباً حقيقياً.
  static Future<ToolCheck> checkOne(
    AiProfile p,
    HttpTransport t, {
    bool runTest = true,
    ProviderStats? stats,
  }) async {
    var profile = p;
    String? replaced;

    if (!p.isUsable) {
      return ToolCheck(profile: p, ok: false, message: 'غير مكتملة الإعداد (مفتاح أو نموذج ناقص).');
    }

    // 1) النماذج المتاحة.
    try {
      final models = await ModelLister.list(p, t);
      if (models.isNotEmpty && !models.contains(p.model.trim())) {
        final pick = pickReplacement(p.model, models, freeOnly: isOpenRouter(p));
        if (pick != null) {
          profile = p.copyWith(model: pick);
          replaced = pick;
        }
      }
    } catch (e) {
      if (_isAuthError(e)) {
        stats?.recordFailure(p.id, e);
        return ToolCheck(profile: p, ok: false, fatal: true, message: 'المفتاح مرفوض: ${friendlyError(e)}');
      }
      // أي خطأ آخر في جلب القائمة لا يمنع تجربة الطلب نفسه.
    }

    if (!runTest) {
      return ToolCheck(
        profile: profile,
        ok: true,
        newModel: replaced,
        message: replaced == null ? 'النموذج متاح.' : 'النموذج القديم لم يعد متاحاً، استُبدل بـ $replaced.',
      );
    }

    // 2) طلب حقيقي قصير.
    final sw = Stopwatch()..start();
    try {
      final client = AiRouter.clientFor(profile, t);
      final out = await client
          .complete(system: 'Reply with a single short word.', user: 'Say OK.')
          .timeout(const Duration(seconds: 45));
      sw.stop();
      if (out.trim().isEmpty) throw const FactoryException('رد فارغ');
      stats?.recordSuccess(p.id, sw.elapsedMilliseconds);
      return ToolCheck(
        profile: profile,
        ok: true,
        ms: sw.elapsedMilliseconds,
        newModel: replaced,
        message: replaced == null
            ? 'تعمل (${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}ث).'
            : 'تعمل بعد استبدال النموذج بـ $replaced (${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}ث).',
      );
    } catch (e) {
      sw.stop();
      stats?.recordFailure(p.id, e);
      return ToolCheck(
        profile: profile,
        ok: false,
        newModel: replaced,
        fatal: _isAuthError(e),
        message: friendlyError(e),
      );
    }
  }

  /// يحدّث أسماء النماذج فقط (بدون طلبات اختبار) لكل الأدوات المفعّلة. يرجع القائمة الجديدة وعدد ما تغيّر.
  static Future<({List<AiProfile> profiles, int changed})> refreshModels(
    List<AiProfile> profiles,
    HttpTransport t,
  ) async {
    var changed = 0;
    final out = <AiProfile>[];
    for (final p in profiles) {
      if (!p.enabled || !p.isUsable) {
        out.add(p);
        continue;
      }
      try {
        final r = await checkOne(p, t, runTest: false);
        if (r.newModel != null) changed++;
        out.add(r.profile);
      } catch (_) {
        out.add(p);
      }
    }
    return (profiles: out, changed: changed);
  }
}
