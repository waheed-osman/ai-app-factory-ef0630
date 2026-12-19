import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/app_settings.dart';
import 'http_transport.dart';

/// صورة مرفقة (بايتات + نوعها).
class PickedImage {
  PickedImage(this.bytes, {this.mime = 'image/jpeg', this.name = ''});

  final Uint8List bytes;
  final String mime;
  final String name;

  static String mimeFromName(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }
}

/// أداة قادرة على قراءة الصور.
class _VisionTool {
  _VisionTool(this.name, this.kind, this.apiKey, this.model, this.baseUrl);

  final String name;
  final AiKind kind;
  final String apiKey;
  final String model;
  final String baseUrl;
}

/// يحوّل صور شاشات تطبيق إلى وصف مكتوب دقيق، يُضاف لفكرة المشروع قبل توليد الكود.
class VisionService {
  VisionService(this.settings, this.transport, {this.onLog});

  final AppSettings settings;
  final HttpTransport transport;
  final void Function(String line)? onLog;

  static final _visionModel = RegExp(r'vision|scout|maverick|4o|gemini|llava|pixtral|mistral-(small|medium|large)|qwen.*vl|claude', caseSensitive: false);

  static const _system =
      'أنت محلل واجهات تطبيقات. ستصلك صور شاشات (لقطات شاشة أو صور من كاميرا) لتطبيق. '
      'اكتب وصفاً دقيقاً بالعربية يصلح كمواصفات لمبرمج سيعيد بناء التطبيق، دون اختراع ما لا يظهر في الصور. '
      'رتّب الوصف هكذا: ١) الغرض العام للتطبيق ٢) قائمة الشاشات (لكل شاشة: العنوان، العناصر، الأزرار وما تفعله، '
      'البطاقات والإحصاءات، الحقول) ٣) طريقة التنقل بين الشاشات والأدوار/الصلاحيات إن ظهرت ٤) الألوان والخطوط والاتجاه (RTL) والشكل العام '
      '٥) الميزات الظاهرة (طباعة، رفع ملفات، ذكاء اصطناعي...). اذكر النصوص العربية الظاهرة كما هي. '
      'لا تنقل أي بيانات شخصية أو كلمات مرور أو مفاتيح ظاهرة في الصور (اكتب «بيانات مخفية» بدلاً منها). '
      'لا تكتب كوداً. لا تزد عن 700 كلمة.';

  List<_VisionTool> _tools() {
    final out = <_VisionTool>[];
    for (final p in settings.profiles.where((p) => p.isUsable)) {
      if (p.kind == AiKind.gemini || p.kind == AiKind.anthropic || _visionModel.hasMatch(p.model)) {
        out.add(_VisionTool(p.name, p.kind, p.apiKey.trim(), p.model.trim(), p.baseUrl));
      }
    }
    if (settings.geminiKey.trim().isNotEmpty) {
      out.add(_VisionTool('Gemini', AiKind.gemini, settings.geminiKey.trim(), settings.geminiModel, ''));
    }
    if (settings.anthropicKey.trim().isNotEmpty) {
      out.add(_VisionTool('Claude', AiKind.anthropic, settings.anthropicKey.trim(), settings.anthropicModel, ''));
    }
    // Gemini أولاً (مجاني ويقرأ الصور جيداً).
    out.sort((a, b) => (a.kind == AiKind.gemini ? 0 : 1).compareTo(b.kind == AiKind.gemini ? 0 : 1));
    return out;
  }

  bool get available => _tools().isNotEmpty;

  Future<String> describe(List<PickedImage> images, {String? hint}) async {
    if (images.isEmpty) throw const FactoryException('أضف صورة واحدة على الأقل.');
    final tools = _tools();
    if (tools.isEmpty) {
      throw const FactoryException(
        'قراءة الصور تحتاج أداة تدعم الصور: أضف مفتاح Gemini (مجاني من Google AI Studio) في الإعدادات ← أدوات الذكاء الاصطناعي.',
      );
    }
    final note = (hint ?? '').trim();
    final user = 'هذه ${images.length} صورة/صور لتطبيق. حلّلها واكتب المواصفات.'
        '${note.isEmpty ? '' : '\nملاحظة من صاحب الفكرة: $note'}';
    final errors = <String>[];
    for (var round = 0; round < 3; round++) {
      var transient = false;
      for (final t in tools) {
        onLog?.call('🖼️ تحليل الصور بواسطة ${t.name}...');
        try {
          final text = await _call(t, user, images).timeout(const Duration(minutes: 4));
          if (text.trim().length < 40) throw const FactoryException('وصف قصير جداً');
          return text.trim();
        } on CancelledException {
          rethrow;
        } catch (e) {
          final code = e is ApiException ? (e.statusCode ?? 0) : 0;
          if (code == 429 || code >= 500 || e is TimeoutException || e is NetworkException) transient = true;
          if (round == 0) errors.add('${t.name}: ${friendlyError(e)}');
        }
      }
      if (!transient || round == 2) break;
      await Future<void>.delayed(Duration(seconds: round == 0 ? 10 : 30));
    }
    throw FactoryException('تعذر تحليل الصور:\n${errors.map((e) => '• $e').join('\n')}');
  }

  Future<String> _call(_VisionTool t, String user, List<PickedImage> images) async {
    switch (t.kind) {
      case AiKind.gemini:
        return _gemini(t, user, images);
      case AiKind.anthropic:
        return _claude(t, user, images);
      case AiKind.openai:
        return _openai(t, user, images);
    }
  }

  ApiException _err(http.Response res, String who) {
    var detail = '';
    try {
      final d = jsonDecode(utf8.decode(res.bodyBytes));
      if (d is Map && d['error'] is Map && (d['error'] as Map)['message'] is String) {
        detail = (d['error'] as Map)['message'] as String;
      }
    } catch (_) {}
    return ApiException('خطأ من $who [${res.statusCode}]${detail.isEmpty ? '' : ': $detail'}', statusCode: res.statusCode);
  }

  Future<String> _gemini(_VisionTool t, String user, List<PickedImage> images) async {
    final res = await transport.send(
      'POST',
      Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/${t.model}:generateContent'),
      headers: {'content-type': 'application/json; charset=utf-8', 'x-goog-api-key': t.apiKey},
      body: jsonEncode({
        'systemInstruction': {
          'parts': [
            {'text': _system},
          ],
        },
        'contents': [
          {
            'role': 'user',
            'parts': [
              for (final i in images)
                {
                  'inline_data': {'mime_type': i.mime, 'data': base64Encode(i.bytes)},
                },
              {'text': user},
            ],
          },
        ],
        'generationConfig': {'maxOutputTokens': 4096, 'temperature': 0.2},
      }),
      timeout: const Duration(minutes: 3),
      retries: 1,
    );
    if (res.statusCode != 200) throw _err(res, 'Gemini');
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final cands = data is Map ? data['candidates'] : null;
    if (cands is! List || cands.isEmpty || cands.first is! Map) {
      throw const FactoryException('لم يُرجع Gemini نتيجة (قد تكون الصورة محظورة).');
    }
    final content = (cands.first as Map)['content'];
    final sb = StringBuffer();
    if (content is Map && content['parts'] is List) {
      for (final p in content['parts'] as List) {
        if (p is Map && p['text'] is String) sb.write(p['text'] as String);
      }
    }
    return sb.toString();
  }

  Future<String> _claude(_VisionTool t, String user, List<PickedImage> images) async {
    final res = await transport.send(
      'POST',
      Uri.parse('https://api.anthropic.com/v1/messages'),
      headers: {
        'content-type': 'application/json; charset=utf-8',
        'x-api-key': t.apiKey,
        'anthropic-version': '2023-06-01',
      },
      body: jsonEncode({
        'model': t.model,
        'max_tokens': 4096,
        'system': _system,
        'messages': [
          {
            'role': 'user',
            'content': [
              for (final i in images)
                {
                  'type': 'image',
                  'source': {'type': 'base64', 'media_type': i.mime, 'data': base64Encode(i.bytes)},
                },
              {'type': 'text', 'text': user},
            ],
          },
        ],
      }),
      timeout: const Duration(minutes: 3),
      retries: 1,
    );
    if (res.statusCode != 200) throw _err(res, 'Claude');
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final sb = StringBuffer();
    final blocks = data is Map ? data['content'] : null;
    if (blocks is List) {
      for (final b in blocks) {
        if (b is Map && b['type'] == 'text' && b['text'] is String) sb.write(b['text'] as String);
      }
    }
    return sb.toString();
  }

  Future<String> _openai(_VisionTool t, String user, List<PickedImage> images) async {
    var base = t.baseUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final res = await transport.send(
      'POST',
      Uri.parse('$base/chat/completions'),
      headers: {
        'content-type': 'application/json; charset=utf-8',
        if (t.apiKey.isNotEmpty) 'authorization': 'Bearer ${t.apiKey}',
      },
      body: jsonEncode({
        'model': t.model,
        'max_tokens': 4096,
        'temperature': 0.2,
        'messages': [
          {'role': 'system', 'content': _system},
          {
            'role': 'user',
            'content': [
              for (final i in images)
                {
                  'type': 'image_url',
                  'image_url': {'url': 'data:${i.mime};base64,${base64Encode(i.bytes)}'},
                },
              {'type': 'text', 'text': user},
            ],
          },
        ],
      }),
      timeout: const Duration(minutes: 3),
      retries: 1,
    );
    if (res.statusCode != 200) throw _err(res, t.name);
    final data = jsonDecode(utf8.decode(res.bodyBytes));
    final choices = data is Map ? data['choices'] : null;
    if (choices is List && choices.isNotEmpty && choices.first is Map) {
      final m = (choices.first as Map)['message'];
      if (m is Map && m['content'] is String) return m['content'] as String;
    }
    return '';
  }
}
