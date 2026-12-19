import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../providers/factory_controller.dart';
import '../services/vision_service.dart';

/// بطاقة «أرفق صوراً»: من المعرض أو الكاميرا، ثم تُحوَّل الصور إلى وصف مكتوب يُضاف لخانة الفكرة/التعديل.
class ScreenshotsCard extends StatefulWidget {
  const ScreenshotsCard({super.key, required this.onDescription, this.title = 'أرفق صوراً توضّح الفكرة (اختياري)'});

  /// يُستدعى بنص الوصف الناتج ليُضاف للخانة.
  final void Function(String description) onDescription;
  final String title;

  @override
  State<ScreenshotsCard> createState() => _ScreenshotsCardState();
}

class _ScreenshotsCardState extends State<ScreenshotsCard> {
  static const _max = 6;
  final _picker = ImagePicker();
  final List<PickedImage> _images = [];
  final _hint = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _hint.dispose();
    super.dispose();
  }

  Future<void> _gallery() async {
    try {
      final files = await _picker.pickMultiImage(maxWidth: 1400, imageQuality: 80);
      await _add(files);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر فتح المعرض: ${friendlyError(e)}');
    }
  }

  Future<void> _camera() async {
    try {
      final f = await _picker.pickImage(source: ImageSource.camera, maxWidth: 1400, imageQuality: 80);
      if (f != null) await _add([f]);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر فتح الكاميرا: ${friendlyError(e)}');
    }
  }

  Future<void> _add(List<XFile> files) async {
    for (final f in files) {
      if (_images.length >= _max) break;
      final Uint8List bytes = await f.readAsBytes();
      _images.add(PickedImage(bytes, mime: PickedImage.mimeFromName(f.path), name: f.name));
    }
    if (mounted) setState(() => _error = null);
  }

  Future<void> _analyze() async {
    final f = context.read<FactoryController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final text = await f.describeImages(List<PickedImage>.of(_images), hint: _hint.text);
      if (!mounted) return;
      widget.onDescription(text);
      setState(() {
        _images.clear();
        _hint.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.add_photo_alternate_outlined),
              const SizedBox(width: 8),
              Expanded(child: Text(widget.title, style: theme.textTheme.titleSmall)),
            ]),
            const SizedBox(height: 4),
            Text(
              'صوّر شاشات تطبيق يعجبك أو ارسم الفكرة على ورقة وصوّرها. يقرأ الذكاء الاصطناعي الصور ويكتب وصفاً مفصلاً '
              'يُضاف للخانة فتراجعه وتعدّله قبل التنفيذ. (يحتاج مفتاح Gemini المجاني أو Claude.)',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: _busy || _images.length >= _max ? null : _gallery,
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('من المعرض'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _images.length >= _max ? null : _camera,
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('بالكاميرا'),
              ),
            ]),
            if (_images.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 84,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _images.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => Stack(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(_images[i].bytes, width: 84, height: 84, fit: BoxFit.cover),
                    ),
                    PositionedDirectional(
                      top: 0,
                      end: 0,
                      child: InkWell(
                        onTap: _busy ? null : () => setState(() => _images.removeAt(i)),
                        child: const CircleAvatar(radius: 11, child: Icon(Icons.close, size: 14)),
                      ),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _hint,
                decoration: const InputDecoration(
                  labelText: 'ملاحظة للصور (اختياري)',
                  hintText: 'مثال: أريد نفس الشكل لكن لمدرسة، وأضف الطباعة',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _analyze,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.visibility_outlined),
                label: Text(_busy ? 'جارٍ قراءة الصور...' : 'اقرأ الصور واكتب الوصف (${_images.length})'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}

/// «العامل الشخصي»: يفحص الفكرة/الكود وقابليتها للبناء قبل أمر التنفيذ.
class PreflightReviewCard extends StatefulWidget {
  const PreflightReviewCard({super.key, required this.run, this.onUseSimplified});

  /// ينفّذ الفحص ويُرجع التقرير.
  final Future<String> Function(FactoryController f) run;

  /// إن وُجدت «نسخة مبسطة مقترحة» يمكن وضعها مكان الفكرة.
  final void Function(String simplified)? onUseSimplified;

  @override
  State<PreflightReviewCard> createState() => _PreflightReviewCardState();
}

class _PreflightReviewCardState extends State<PreflightReviewCard> {
  bool _busy = false;
  String? _report;
  String? _error;

  String? get _simplified {
    final r = _report;
    if (r == null) return null;
    final i = r.indexOf('نسخة مبسطة مقترحة:');
    if (i < 0) return null;
    var t = r.substring(i + 'نسخة مبسطة مقترحة:'.length);
    final end = t.indexOf('\nنتائج الفحص الآلي');
    if (end >= 0) t = t.substring(0, end);
    t = t.trim();
    return t.length < 20 ? null : t;
  }

  Future<void> _go() async {
    final f = context.read<FactoryController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await widget.run(f);
      if (mounted) setState(() => _report = r);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final simple = _simplified;
    return Card(
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.fact_check_outlined, color: theme.colorScheme.onTertiaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text('العامل الشخصي: افحص قبل التنفيذ',
                    style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onTertiaryContainer)),
              ),
            ]),
            const SizedBox(height: 4),
            Text(
              'يراجع الفكرة والكود وقابليتهما للبناء، ويكشف المخاطر قبل أن تستهلك دقائق البناء المجانية.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onTertiaryContainer),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _go,
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.search),
              label: Text(_busy ? 'جارٍ الفحص...' : 'افحص الآن'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (_report != null) ...[
              const SizedBox(height: 8),
              SelectableText(_report!, style: theme.textTheme.bodyMedium),
              if (simple != null && widget.onUseSimplified != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () {
                    widget.onUseSimplified!(simple);
                    setState(() => _report = null);
                  },
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('استخدم النسخة المبسطة'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
