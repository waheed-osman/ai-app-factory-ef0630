import 'dart:convert';

import '../core/errors.dart';
import '../models/ai_profile.dart';
import 'http_transport.dart';

/// وسوم التخصص المعروضة في شاشة اقتراح الأدوات.
class ProviderTags {
  ProviderTags._();

  static const String coding = 'برمجة';
  static const String fast = 'سريع';
  static const String longContext = 'سياق كبير';
  static const String general = 'عام';
  static const String variety = 'نماذج متنوعة';

  static const List<String> filters = [coding, fast, longContext, general];

  /// وسوم كل قالب (بالاسم الظاهر في AiPreset).
  static const Map<String, List<String>> byPreset = {
    'Gemini (مجاني)': [longContext, general],
    'Groq (الأسرع)': [fast],
    'OpenRouter (نماذج :free)': [variety, coding],
    'Groq (قراءة الصور)': [fast],
    'NVIDIA NIM': [general, coding],
    'SambaNova (سريع)': [fast],
    'Hugging Face': [variety, coding],
    'Cohere (تجريبي)': [general],
  };

  /// القوالب المقترحة (المجانية/التجريبية) دون المدفوع والمحلي.
  static List<AiPreset> suggestions() => [
        for (final p in AiPreset.all)
          if (byPreset.containsKey(p.name)) p,
      ];

  static List<String> tagsOf(AiPreset p) => byPreset[p.name] ?? const [];
}

/// نموذج مجاني حيّ من قائمة OpenRouter العامة.
class FreeModel {
  const FreeModel({required this.id, required this.name, required this.contextLength, required this.coder});

  final String id;
  final String name;
  final int contextLength;
  final bool coder;

  String get contextLabel {
    if (contextLength <= 0) return 'سياق غير معروف';
    if (contextLength >= 1000000) return 'سياق ${(contextLength / 1000000).toStringAsFixed(1)}M';
    return 'سياق ${(contextLength / 1000).round()}K';
  }
}

/// يجلب قائمة النماذج المجانية الحالية من OpenRouter (واجهة عامة لا تحتاج مفتاحاً).
class FreeModelCatalog {
  FreeModelCatalog._();

  static final Uri endpoint = Uri.parse('https://openrouter.ai/api/v1/models');

  static List<FreeModel> parse(String body) {
    final d = jsonDecode(body);
    final data = d is Map && d['data'] is List ? d['data'] as List : const [];
    final out = <FreeModel>[];
    for (final m in data.whereType<Map>()) {
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;
      final pricing = m['pricing'];
      var free = id.endsWith(':free');
      if (pricing is Map) {
        final a = double.tryParse('${pricing['prompt']}');
        final b = double.tryParse('${pricing['completion']}');
        free = free || (a == 0 && b == 0);
      }
      if (!free) continue;
      if (RegExp(r'embed|whisper|tts|audio|image|moderation|guard|rerank', caseSensitive: false).hasMatch(id)) continue;
      final mod = m['architecture'];
      if (mod is Map && mod['output_modalities'] is List && !(mod['output_modalities'] as List).contains('text')) continue;
      final name = '${m['name'] ?? id}';
      out.add(FreeModel(
        id: id,
        name: name,
        contextLength: (m['context_length'] as num?)?.toInt() ?? 0,
        coder: RegExp(r'coder|code|devstral|codestral', caseSensitive: false).hasMatch('$id $name'),
      ));
    }
    out.sort((a, b) {
      if (a.coder != b.coder) return a.coder ? -1 : 1;
      return b.contextLength.compareTo(a.contextLength);
    });
    return out;
  }

  static Future<List<FreeModel>> fetch(HttpTransport t) async {
    final res = await t.send('GET', endpoint, timeout: const Duration(seconds: 20), retries: 1);
    if (res.statusCode != 200) {
      throw ApiException('تعذر جلب قائمة OpenRouter [${res.statusCode}]', statusCode: res.statusCode);
    }
    final list = parse(utf8.decode(res.bodyBytes));
    if (list.isEmpty) throw const FactoryException('لم تُرجع القائمة نماذج مجانية الآن.');
    return list;
  }
}
