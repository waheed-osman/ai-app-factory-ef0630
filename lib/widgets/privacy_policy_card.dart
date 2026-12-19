import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import '../providers/settings_controller.dart';
import '../services/file_exporter.dart';
import '../services/http_transport.dart';
import '../services/kotlin_release_info.dart';
import '../services/pages_publisher.dart';
import '../services/privacy_policy.dart';

/// بطاقة «سياسة الخصوصية»: تعرض ما اكتُشف في الكود وتولّد index.html. تعمل لمشاريع Kotlin وFlutter.
class PrivacyPolicyCard extends StatefulWidget {
  const PrivacyPolicyCard({super.key, required this.files, this.appName});

  final List<ProjectFile> files;
  final String? appName;

  @override
  State<PrivacyPolicyCard> createState() => _PrivacyPolicyCardState();
}

class _PrivacyPolicyCardState extends State<PrivacyPolicyCard> {
  final TextEditingController _email = TextEditingController();
  String? _msg;
  String? _url;
  bool _publishing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final em = p.getString('policy_email');
      if (em != null && _email.text.isEmpty && mounted) setState(() => _email.text = em);
    } catch (_) {}
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final mail = _email.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(mail)) {
      setState(() => _msg = 'اكتب بريداً إلكترونياً صحيحاً للتواصل (تشترطه Google Play).');
      return;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('policy_email', mail);
    } catch (_) {}
    final bytes = Uint8List.fromList(
      utf8.encode(PrivacyPolicy.build(widget.files, email: mail, appNameOverride: widget.appName)),
    );
    final saved = await FileExporter.saveToDownloads('index.html', bytes);
    if (!mounted) return;
    setState(() => _msg = saved == null
        ? 'تعذّر الحفظ، استخدم المشاركة.'
        : 'اتحفظ الملف: $saved\nارفعه باسم index.html على استضافة مجانية (مثل GitHub Pages) وضع الرابط في Play Console.');
    await FileExporter.shareFile('index.html', bytes);
  }

  Future<void> _publish() async {
    final mail = _email.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(mail)) {
      setState(() => _msg = 'اكتب بريداً إلكترونياً صحيحاً للتواصل أولاً.');
      return;
    }
    final s = context.read<SettingsController>().settings;
    final token = s.githubTokens.isNotEmpty ? s.githubTokens.first : s.githubToken;
    if (token.trim().isEmpty) {
      setState(() => _msg = 'أضف توكن GitHub من الإعدادات أولاً.');
      return;
    }
    // المجلد باسم الحزمة الكامل إن وُجد (فريد لكل تطبيق)، وإلا باسم المشروع.
    final pkg = KotlinReleaseInfo.read(widget.files).applicationId;
    final slug = PagesPublisher.slugOf(pkg ?? widget.appName ?? 'app');
    final html = PrivacyPolicy.build(widget.files, email: mail, appNameOverride: widget.appName);
    setState(() {
      _publishing = true;
      _msg = 'جارٍ النشر على GitHub Pages…';
      _url = null;
    });
    final transport = HttpTransport();
    try {
      final url = await PagesPublisher(token: token, transport: transport).publish(slug: slug, html: html);
      if (!mounted) return;
      setState(() {
        _url = url;
        _msg = 'تم النشر. قد يحتاج الرابط دقيقة إلى بضع دقائق حتى يفتح لأول مرة.';
      });
    } catch (e) {
      if (mounted) setState(() => _msg = friendlyError(e));
    } finally {
      transport.close();
      if (mounted) setState(() => _publishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = PrivacyPolicy.scan(widget.files);
    final svc = f.services.isEmpty ? 'لا يتصل بأي خدمة خارجية' : f.services.keys.join('، ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('سياسة الخصوصية (تُولَّد من مشروعك)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'ما اكتشفته في الكود: خدمات خارجية: $svc. إعلانات: ${f.ads ? 'نعم' : 'لا'}. تحليلات: ${f.analytics ? 'نعم' : 'لا'}. أذونات: ${f.perms.length}.\nراجع الصفحة بعد توليدها، فهي تصف ما وجدته فقط.',
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _email,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'بريد التواصل (يظهر في الصفحة)', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _make,
          icon: const Icon(Icons.policy_outlined),
          label: const Text('ولّد صفحة سياسة الخصوصية (index.html)'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _publishing ? null : _publish,
          icon: const Icon(Icons.public),
          label: const Text('انشرها على GitHub Pages واحصل على الرابط'),
        ),
        if (_msg != null) ...[const SizedBox(height: 8), Text(_msg!)],
        if (_url != null) ...[
          const SizedBox(height: 8),
          SelectableText(_url!, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            OutlinedButton(onPressed: () => FileExporter.openUrl(_url!), child: const Text('فتح')),
            OutlinedButton(onPressed: () => FileExporter.shareText(_url!), child: const Text('مشاركة الرابط')),
          ]),
        ],
      ],
    );
  }
}
