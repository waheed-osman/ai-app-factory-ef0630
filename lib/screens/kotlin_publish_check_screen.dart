import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/project_file.dart';
import '../widgets/privacy_policy_card.dart';
import '../services/kotlin_release_info.dart';

enum _Level { ok, warn, bad }

class _Check {
  const _Check(this.level, this.title, this.detail);
  final _Level level;
  final String title;
  final String detail;
}

/// شاشة «جاهزية النشر»: فحص تلقائي لما في المشروع + قائمة تأشير لما يُعدّ في Google Play Console.
/// لا تغيّر أي ملف في المشروع.
class KotlinPublishCheckScreen extends StatefulWidget {
  const KotlinPublishCheckScreen({super.key, required this.projectId, required this.files});

  final String projectId;
  final List<ProjectFile> files;

  @override
  State<KotlinPublishCheckScreen> createState() => _KotlinPublishCheckScreenState();
}

class _KotlinPublishCheckScreenState extends State<KotlinPublishCheckScreen> {
  static const List<(String, String, String)> _manual = [
    ('account', 'حساب مطوّر Google Play', 'مفتوح ومُوثَّق الهوية (رسم التسجيل يُدفع مرة واحدة).'),
    ('privacy', 'رابط سياسة الخصوصية', 'صفحة على الإنترنت تفتح بدون تسجيل دخول، تذكر ما يجمعه التطبيق.'),
    ('icon', 'أيقونة 512×512 بكسل', 'PNG بحجم 512×512 لصفحة المتجر (غير أيقونة التطبيق نفسها).'),
    ('feature', 'صورة العرض 1024×500', 'صورة الغلاف في صفحة المتجر.'),
    ('shots', 'لقطات شاشة للهاتف', 'لا تقل عن 2 (يُفضّل 4 إلى 8).'),
    ('desc', 'الوصف المختصر والكامل', 'المختصر حتى 80 حرفاً، والكامل حتى 4000 حرف.'),
    ('safety', 'نموذج «أمان البيانات» (Data Safety)', 'تصرّح فيه بما يجمعه التطبيق ويشاركه.'),
    ('rating', 'تصنيف المحتوى', 'استبيان قصير داخل Play Console.'),
    ('ads', 'إعلان: هل التطبيق فيه إعلانات؟', 'إجابة صحيحة في «محتوى التطبيق».'),
    ('testers', 'اختبار مغلق: 12 مختبراً لمدة 14 يوماً', 'مطلوب للحسابات الشخصية الجديدة قبل طلب الإنتاج.'),
    ('signing', 'تفعيل Play App Signing', 'عند أول رفع ارفع الـ AAB الموقّع بمفتاح الرفع ودع جوجل تحتفظ بمفتاح التوقيع.'),
  ];

  final Set<String> _done = {};
  late final List<_Check> _auto;

  String get _key => 'publish_check_${widget.projectId}';

  @override
  void initState() {
    super.initState();
    _auto = _runChecks(widget.files);
    _loadDone();
  }

  Future<void> _loadDone() async {
    try {
      final p = await SharedPreferences.getInstance();
      final list = p.getStringList(_key) ?? const <String>[];
      if (mounted) setState(() => _done.addAll(list));
    } catch (_) {}
  }

  Future<void> _toggle(String id, bool v) async {
    setState(() => v ? _done.add(id) : _done.remove(id));
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_key, _done.toList());
    } catch (_) {}
  }

  static ProjectFile? _file(List<ProjectFile> files, String path) {
    for (final f in files) {
      if (f.path == path) return f;
    }
    return null;
  }

  static List<_Check> _runChecks(List<ProjectFile> files) {
    final out = <_Check>[];
    final info = KotlinReleaseInfo.read(files);
    final (target, minSdk) = KotlinReleaseInfo.readSdk(files);

    // اسم الحزمة
    final id = info.applicationId;
    if (id == null) {
      out.add(const _Check(_Level.bad, 'اسم الحزمة', 'لم أجد applicationId في ملف gradle.'));
    } else {
      final bad = KotlinReleaseInfo.validateApplicationId(id);
      final warns = KotlinReleaseInfo.warningsFor(id);
      if (bad != null) {
        out.add(_Check(_Level.bad, 'اسم الحزمة: $id', bad));
      } else if (warns.isNotEmpty) {
        out.add(_Check(_Level.bad, 'اسم الحزمة: $id', warns.join(' ')));
      } else {
        out.add(_Check(_Level.ok, 'اسم الحزمة: $id', 'لا يتغيّر بعد أول رفع.'));
      }
    }

    // targetSdk
    if (target == null) {
      out.add(const _Check(_Level.warn, 'targetSdk', 'لم أستطع قراءته من ملف gradle.'));
    } else if (target < 36) {
      out.add(_Check(_Level.bad, 'targetSdk = $target', 'Google Play تشترط 36 على الأقل للتطبيقات الجديدة والتحديثات.'));
    } else {
      out.add(_Check(_Level.ok, 'targetSdk = $target', 'يطابق شرط Google Play.'));
    }
    if (minSdk != null) {
      out.add(_Check(_Level.ok, 'minSdk = $minSdk', 'أقل نسخة أندرويد مدعومة.'));
    }

    // النسخة
    if (info.versionCode == null || info.versionName == null) {
      out.add(const _Check(_Level.bad, 'رقم واسم النسخة', 'لم أجد versionCode أو versionName.'));
    } else {
      out.add(_Check(_Level.ok, 'النسخة ${info.versionName} (رقم ${info.versionCode})',
          'زر «ابنِ AAB» يزيد الرقم تلقائياً مع كل بناء.'));
    }

    // اسم التطبيق
    final app = info.appName;
    if (app == null || app.isEmpty) {
      out.add(const _Check(_Level.warn, 'اسم التطبيق', 'لم أجد app_name في strings.xml.'));
    } else if (KotlinReleaseInfo.validateAppName(app) != null) {
      out.add(_Check(_Level.bad, 'اسم التطبيق: $app', KotlinReleaseInfo.validateAppName(app)!));
    } else {
      out.add(_Check(_Level.ok, 'اسم التطبيق: $app', 'حتى 30 حرفاً في المتجر.'));
    }

    // الأيقونة
    final manifest = _file(files, 'app/src/main/AndroidManifest.xml');
    final mtext = manifest?.text ?? '';
    final hasIconAttr = mtext.contains('android:icon');
    final hasIconRes = files.any((f) => f.path.startsWith('app/src/main/res/') && f.path.contains('ic_launcher'));
    if (manifest == null) {
      out.add(const _Check(_Level.warn, 'AndroidManifest.xml', 'لم أجد الملف.'));
    } else if (!hasIconAttr || !hasIconRes) {
      out.add(const _Check(_Level.warn, 'أيقونة التطبيق', 'لا أجد أيقونة مخصّصة (ic_launcher). سيظهر التطبيق بأيقونة أندرويد الافتراضية.'));
    } else {
      out.add(const _Check(_Level.ok, 'أيقونة التطبيق', 'موجودة في المشروع.'));
    }

    // الصلاحيات (للتصريح عنها في أمان البيانات)
    final perms = RegExp(r'<uses-permission[^>]*android:name="([^"]+)"')
        .allMatches(mtext)
        .map((m) => m.group(1)!.split('.').last)
        .toList();
    if (perms.isEmpty) {
      out.add(const _Check(_Level.ok, 'الصلاحيات', 'التطبيق لا يطلب صلاحيات.'));
    } else {
      out.add(_Check(_Level.warn, 'الصلاحيات المطلوبة (${perms.length})',
          '${perms.join('، ')}\nصرّح بما يتعلق بها في «أمان البيانات» وسياسة الخصوصية.'));
    }
    if (perms.any((p) => p == 'READ_MEDIA_VIDEO' || p == 'READ_MEDIA_IMAGES' || p == 'READ_EXTERNAL_STORAGE' ||
        p == 'MANAGE_EXTERNAL_STORAGE' || p == 'CAMERA' || p == 'RECORD_AUDIO' || p == 'ACCESS_FINE_LOCATION')) {
      out.add(const _Check(_Level.warn, 'صلاحيات حسّاسة',
          'بعض الصلاحيات تحتاج إعلاناً أو تبريراً في Play Console. إن أمكن استخدم أداة اختيار الملفات بدل صلاحية التخزين.'));
    }

    // التطبيقات القابلة للتتبّع
    if (mtext.contains('android:debuggable="true"')) {
      out.add(const _Check(_Level.bad, 'debuggable', 'الـ Manifest يفعّل debuggable، وGoogle Play ترفضه.'));
    }
    if (mtext.contains('android:usesCleartextTraffic="true"')) {
      out.add(const _Check(_Level.warn, 'اتصال غير مشفّر', 'التطبيق يسمح بـ HTTP العادي. الأفضل HTTPS فقط.'));
    }
    return out;
  }

  Color _color(BuildContext c, _Level l) {
    switch (l) {
      case _Level.ok:
        return Colors.green.shade700;
      case _Level.warn:
        return Colors.orange.shade800;
      case _Level.bad:
        return Theme.of(c).colorScheme.error;
    }
  }

  IconData _icon(_Level l) {
    switch (l) {
      case _Level.ok:
        return Icons.check_circle;
      case _Level.warn:
        return Icons.warning_amber_rounded;
      case _Level.bad:
        return Icons.cancel;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bad = _auto.where((c) => c.level == _Level.bad).length;
    final warn = _auto.where((c) => c.level == _Level.warn).length;
    return Scaffold(
      appBar: AppBar(title: const Text('جاهزية النشر')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: bad > 0 ? theme.colorScheme.errorContainer : theme.colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(bad > 0
                  ? 'يوجد $bad أمر يمنع النشر. أصلحه من «بيانات النشر» أو من الملفات.'
                  : warn > 0
                      ? 'لا شيء يمنع النشر، لكن راجع $warn ملاحظة.'
                      : 'ملفات المشروع جاهزة للنشر.'),
            ),
          ),
          const SizedBox(height: 16),
          Text('فحص تلقائي للمشروع', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          for (final c in _auto)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(_icon(c.level), color: _color(context, c.level)),
              title: Text(c.title),
              subtitle: Text(c.detail),
            ),
          const Divider(height: 32),
          PrivacyPolicyCard(files: widget.files),
          const Divider(height: 32),
          Text('ما تُجهّزه في Google Play Console', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('${_done.length} من ${_manual.length} تمّ', style: theme.textTheme.bodySmall),
          for (final m in _manual)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _done.contains(m.$1),
              onChanged: (v) => _toggle(m.$1, v ?? false),
              title: Text(m.$2),
              subtitle: Text(m.$3),
            ),
          const SizedBox(height: 8),
          Text(
            'هذه القائمة مجرد تذكير، التأشير فيها لا يرسل شيئاً لجوجل.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
