import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/project_file.dart';
import '../services/kotlin_release_info.dart';
import '../services/privacy_policy.dart';
import '../widgets/privacy_policy_card.dart';

enum _Level { ok, warn, bad }

class _Check {
  const _Check(this.level, this.title, this.detail);
  final _Level level;
  final String title;
  final String detail;
}

/// «جاهزية النشر» لمشاريع Flutter: فحص تلقائي لـ pubspec وما حوله، تعيين اسم الحزمة النهائي (tool/app_id.txt)،
/// رفع رقم البناء، وقائمة تأشير لما يُعدّ في Google Play Console.
class FlutterPublishCheckScreen extends StatefulWidget {
  const FlutterPublishCheckScreen({super.key, required this.projectId, required this.files, required this.onSave, this.appName});

  final String projectId;
  final List<ProjectFile> files;
  final String? appName;

  /// يحفظ قائمة الملفات المعدّلة في المشروع.
  final Future<void> Function(List<ProjectFile> files) onSave;

  @override
  State<FlutterPublishCheckScreen> createState() => _FlutterPublishCheckScreenState();
}

class _FlutterPublishCheckScreenState extends State<FlutterPublishCheckScreen> {
  static const String appIdPath = 'tool/app_id.txt';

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
    ('signing', 'تفعيل Play App Signing', 'عند أول رفع ارفع الـ AAB ودع جوجل تحتفظ بمفتاح التوقيع.'),
  ];

  late List<ProjectFile> _files;
  final Set<String> _done = {};
  final TextEditingController _idCtl = TextEditingController();
  String? _idError;

  String get _key => 'publish_check_${widget.projectId}';

  @override
  void initState() {
    super.initState();
    _files = List<ProjectFile>.of(widget.files);
    _idCtl.text = _file(appIdPath)?.text.trim() ?? '';
    _loadDone();
  }

  @override
  void dispose() {
    _idCtl.dispose();
    super.dispose();
  }

  ProjectFile? _file(String path) {
    for (final f in _files) {
      if (f.path == path) return f;
    }
    return null;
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

  Future<void> _save(List<ProjectFile> next) async {
    await widget.onSave(next);
    if (mounted) setState(() => _files = next);
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _saveAppId() async {
    final v = _idCtl.text.trim();
    final bad = KotlinReleaseInfo.validateApplicationId(v);
    if (bad != null) {
      setState(() => _idError = bad);
      return;
    }
    final warn = KotlinReleaseInfo.warningsFor(v);
    if (warn.isNotEmpty) {
      setState(() => _idError = warn.join(' '));
      return;
    }
    setState(() => _idError = null);
    final next = [..._files.where((f) => f.path != appIdPath), ProjectFile.text(appIdPath, '$v\n')];
    await _save(next);
    _toast('اتحفظ اسم الحزمة. يُطبَّق عند البناء التالي.');
  }

  /// يرفع رقم البناء في pubspec (الجزء بعد +) بمقدار 1.
  Future<void> _bumpBuild() async {
    final pub = _file('pubspec.yaml');
    if (pub == null) return;
    final re = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?\s*$', multiLine: true);
    final m = re.firstMatch(pub.text);
    if (m == null) {
      _toast('لم أجد سطر version بصيغة 1.0.0+1 في pubspec.yaml.');
      return;
    }
    final next = (int.tryParse(m.group(2) ?? '') ?? 0) + 1;
    final text = pub.text.replaceRange(m.start, m.end, 'version: ${m.group(1)}+$next');
    await _save([..._files.where((f) => f.path != 'pubspec.yaml'), ProjectFile.text('pubspec.yaml', text)]);
    _toast('رقم البناء بقى $next.');
  }

  List<_Check> _runChecks() {
    final out = <_Check>[];
    final pub = _file('pubspec.yaml')?.text ?? '';
    if (pub.isEmpty) {
      return const [_Check(_Level.bad, 'pubspec.yaml', 'لم أجد الملف. هذا ليس مشروع Flutter.')];
    }

    // اسم الحزمة
    final id = _file(appIdPath)?.text.trim() ?? '';
    final pname = RegExp(r'^name:\s*([A-Za-z0-9_]+)', multiLine: true).firstMatch(pub)?.group(1) ?? 'app';
    if (id.isEmpty) {
      out.add(_Check(_Level.bad, 'اسم الحزمة (Application ID)',
          'غير محدّد، فسيُبنى التطبيق باسم com.example.$pname وGoogle Play ترفضه. اكتب اسمك النهائي في الخانة أدناه (مثل com.waheed.$pname).'));
    } else {
      final bad = KotlinReleaseInfo.validateApplicationId(id);
      final warns = KotlinReleaseInfo.warningsFor(id);
      if (bad != null) {
        out.add(_Check(_Level.bad, 'اسم الحزمة: $id', bad));
      } else if (warns.isNotEmpty) {
        out.add(_Check(_Level.bad, 'اسم الحزمة: $id', warns.join(' ')));
      } else {
        out.add(_Check(_Level.ok, 'اسم الحزمة: $id', 'لا يتغيّر بعد أول رفع على Play.'));
      }
    }

    // النسخة
    final v = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$', multiLine: true).firstMatch(pub);
    if (v == null) {
      out.add(const _Check(_Level.bad, 'النسخة', 'سطر version في pubspec.yaml لازم يكون بصيغة 1.0.0+1 (الرقم بعد + هو رقم البناء).'));
    } else {
      out.add(_Check(_Level.ok, 'النسخة ${v.group(1)} (رقم البناء ${v.group(2)})',
          'لازم يزيد رقم البناء مع كل رفع جديد على Play. استخدم زر «ارفع رقم البناء» أدناه.'));
    }

    // الوصف
    if (!RegExp(r'^description:\s*\S', multiLine: true).hasMatch(pub)) {
      out.add(const _Check(_Level.warn, 'وصف المشروع', 'لا يوجد description في pubspec.yaml.'));
    }

    // اسم التطبيق على الشاشة
    final label = _file('tool/app_label.txt')?.text.trim() ?? '';
    final shown = label.isNotEmpty ? label : (widget.appName ?? '');
    if (shown.isEmpty) {
      out.add(const _Check(_Level.warn, 'اسم التطبيق', 'غير محدّد؛ سيظهر باسم المشروع التقني.'));
    } else if (shown.length > 30) {
      out.add(_Check(_Level.bad, 'اسم التطبيق: $shown', 'اسم التطبيق في Play حتى 30 حرفاً.'));
    } else {
      out.add(_Check(_Level.ok, 'اسم التطبيق: $shown', 'حتى 30 حرفاً في المتجر.'));
    }

    // الأيقونة
    final hasIcon = _file('assets/icon/app_icon.png') != null;
    out.add(hasIcon
        ? const _Check(_Level.ok, 'أيقونة التطبيق', 'مصمَّمة داخل المشروع.')
        : const _Check(_Level.warn, 'أيقونة التطبيق', 'لا توجد أيقونة مخصّصة، فستظهر أيقونة فلاتر الافتراضية. صمّمها من المصنع.'));

    // الصلاحيات والخدمات (مستنتجة من الحزم)
    final f = PrivacyPolicy.scan(_files);
    if (f.perms.isEmpty) {
      out.add(const _Check(_Level.ok, 'الصلاحيات', 'لا أتوقع أن التطبيق يطلب صلاحيات حسّاسة.'));
    } else {
      out.add(_Check(_Level.warn, 'الصلاحيات المتوقعة (${f.perms.length})',
          '${f.perms.join('، ')}\nمستنتجة من الحزم المستخدمة. صرّح بها في «أمان البيانات» وسياسة الخصوصية.'));
    }
    if (f.ads) {
      out.add(const _Check(_Level.warn, 'إعلانات', 'المشروع يستخدم حزمة إعلانات: أجب «نعم» في إعلان التطبيق على Play.'));
    }
    if (f.analytics) {
      out.add(const _Check(_Level.warn, 'تحليلات', 'المشروع يستخدم حزمة تحليلات: صرّح بها في أمان البيانات.'));
    }
    out.add(const _Check(_Level.ok, 'targetSdk', 'يتحدّد من نسخة Flutter المستخدمة وقت البناء. تأكد من نجاح بناء AAB حديث.'));
    return out;
  }

  Color _color(BuildContext c, _Level l) => l == _Level.ok
      ? Colors.green.shade700
      : (l == _Level.warn ? Colors.orange.shade800 : Theme.of(c).colorScheme.error);

  IconData _icon(_Level l) =>
      l == _Level.ok ? Icons.check_circle : (l == _Level.warn ? Icons.warning_amber_rounded : Icons.cancel);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final checks = _runChecks();
    final bad = checks.where((c) => c.level == _Level.bad).length;
    final warn = checks.where((c) => c.level == _Level.warn).length;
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
                  ? 'يوجد $bad أمر يمنع النشر. أصلحه من هذه الشاشة.'
                  : warn > 0
                      ? 'لا شيء يمنع النشر، لكن راجع $warn ملاحظة.'
                      : 'المشروع جاهز للنشر.'),
            ),
          ),
          const SizedBox(height: 16),
          Text('فحص تلقائي للمشروع', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          for (final c in checks)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(_icon(c.level), color: _color(context, c.level)),
              title: Text(c.title),
              subtitle: Text(c.detail),
            ),
          const Divider(height: 32),
          Text('اسم الحزمة النهائي', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'اسم فريد لتطبيقك على Google Play، مثل com.waheed.myapp. بعد أول رفع لا يمكن تغييره أبداً، فاختره بعناية. يُطبَّق عند بناء الـ APK/AAB على GitHub.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _idCtl,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'com.yourname.appname',
              errorText: _idError,
              errorMaxLines: 4,
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: _saveAppId, icon: const Icon(Icons.save_outlined), label: const Text('حفظ اسم الحزمة')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: _bumpBuild, icon: const Icon(Icons.exposure_plus_1), label: const Text('ارفع رقم البناء +1')),
          const Divider(height: 32),
          PrivacyPolicyCard(files: _files, appName: widget.appName),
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
          Text('هذه القائمة مجرد تذكير، التأشير فيها لا يرسل شيئاً لجوجل.', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
