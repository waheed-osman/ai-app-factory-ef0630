import 'package:flutter/material.dart';
import 'guide_screen.dart';
import 'package:provider/provider.dart';

import '../models/app_settings.dart';
import '../core/errors.dart';
import '../models/build_models.dart';
import '../providers/settings_controller.dart';
import '../services/background_service.dart';
import '../services/http_transport.dart';
import '../services/llm_client.dart';
import '../services/pc_builder.dart';
import '../widgets/pc_lab_card.dart';
import '../widgets/codemagic_card.dart';
import '../widgets/secret_field.dart';
import 'ai_tools_screen.dart';
import 'diagnostics_dialogs.dart';
import 'diagnostics_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late AppSettings _s;
  late final TextEditingController _anthropic;
  late final TextEditingController _gemini;
  late final TextEditingController _github;
  late final TextEditingController _netlify;
  late final TextEditingController _gh2;
  late final TextEditingController _gh3;
  late final TextEditingController _gitlab;
  late final TextEditingController _circle;
  late final TextEditingController _pcUrl;
  late final TextEditingController _pcToken;
  late final TextEditingController _cmToken;
  late final TextEditingController _cmAppId;
  late final TextEditingController _cmRepo;
  late final TextEditingController _anthropicModel;
  late final TextEditingController _geminiModel;
  late final TextEditingController _omniUrl;
  late final TextEditingController _omniKey;
  late final TextEditingController _omniModel;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _s = context.read<SettingsController>().settings;
    _anthropic = TextEditingController(text: _s.anthropicKey);
    _gemini = TextEditingController(text: _s.geminiKey);
    _github = TextEditingController(text: _s.githubToken);
    _netlify = TextEditingController(text: _s.netlifyToken);
    _gitlab = TextEditingController(text: _s.gitlabToken);
    _circle = TextEditingController(text: _s.circleToken);
    _pcUrl = TextEditingController(text: _s.pcUrl);
    _pcToken = TextEditingController(text: _s.pcToken);
    _cmToken = TextEditingController(text: _s.cmToken);
    _cmAppId = TextEditingController(text: _s.cmAppId);
    _cmRepo = TextEditingController(text: _s.cmRepo);
    final extras = _s.githubExtraTokens.split(RegExp(r'[\n,;\s]+')).where((e) => e.trim().isNotEmpty).toList();
    _gh2 = TextEditingController(text: extras.isNotEmpty ? extras[0] : '');
    _gh3 = TextEditingController(text: extras.length > 1 ? extras[1] : '');
    _anthropicModel = TextEditingController(text: _s.anthropicModel);
    _geminiModel = TextEditingController(text: _s.geminiModel);
    _omniUrl = TextEditingController(text: _s.omnirouteUrl);
    _omniKey = TextEditingController(text: _s.omnirouteKey);
    _omniModel = TextEditingController(text: _s.omnirouteModel);
  }

  @override
  void dispose() {
    _anthropic.dispose();
    _gemini.dispose();
    _github.dispose();
    _netlify.dispose();
    _gh2.dispose();
    _gh3.dispose();
    _gitlab.dispose();
    _circle.dispose();
    _pcUrl.dispose();
    _pcToken.dispose();
    _cmToken.dispose();
    _cmAppId.dispose();
    _cmRepo.dispose();
    _anthropicModel.dispose();
    _geminiModel.dispose();
    _omniUrl.dispose();
    _omniKey.dispose();
    _omniModel.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    // قائمة الأدوات والتنقل التلقائي تُعدَّل من شاشة أخرى؛ نأخذ آخر نسخة.
    final latest = context.read<SettingsController>().settings;
    final next = _s.copyWith(
      profiles: latest.profiles,
      smartRouting: latest.smartRouting,
      anthropicKey: cleanSecret(_anthropic.text),
      geminiKey: cleanSecret(_gemini.text),
      omnirouteUrl: _omniUrl.text.trim(),
      omnirouteKey: cleanSecret(_omniKey.text),
      omnirouteModel: _omniModel.text.trim(),
      githubToken: cleanSecret(_github.text),
      netlifyToken: cleanSecret(_netlify.text),
      gitlabToken: cleanSecret(_gitlab.text),
      circleToken: cleanSecret(_circle.text),
      pcUrl: PcBuilder.normalizeUrl(_pcUrl.text),
      pcToken: cleanSecret(_pcToken.text),
      cmToken: cleanSecret(_cmToken.text),
      cmAppId: _cmAppId.text.trim(),
      cmRepo: _cmRepo.text.trim(),
      githubExtraTokens: [cleanSecret(_gh2.text), cleanSecret(_gh3.text)].where((e) => e.isNotEmpty).join('\n'),
      anthropicModel: _anthropicModel.text.trim().isEmpty
          ? const AppSettings().anthropicModel
          : _anthropicModel.text.trim(),
      geminiModel: _geminiModel.text.trim().isEmpty
          ? const AppSettings().geminiModel
          : _geminiModel.text.trim(),
    );
    await context.read<SettingsController>().update(next);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حفظ الإعدادات')),
    );
    Navigator.of(context).pop();
  }

  /// يرسل طلباً قصيراً بالإعدادات الحالية في الشاشة (دون حفظها).
  Future<String> _testLegacy() async {
    final temp = _s.copyWith(
      anthropicKey: cleanSecret(_anthropic.text),
      geminiKey: cleanSecret(_gemini.text),
      anthropicModel: _anthropicModel.text.trim(),
      geminiModel: _geminiModel.text.trim(),
      omnirouteUrl: _omniUrl.text.trim(),
      omnirouteKey: cleanSecret(_omniKey.text),
      omnirouteModel: _omniModel.text.trim(),
    );
    final transport = HttpTransport();
    try {
      final client = LlmClient.fromSettings(temp, transport);
      if (client == null) {
        throw const FactoryException('أكمل المفتاح واسم النموذج أولاً.');
      }
      final out = await client
          .complete(system: 'Reply with a single short word.', user: 'Say OK.')
          .timeout(const Duration(seconds: 60));
      return out.trim().length > 80 ? out.trim().substring(0, 80) : out.trim();
    } finally {
      transport.close();
    }
  }

  Future<void> _testOmni() async {
    final transport = HttpTransport();
    setState(() => _testing = true);
    try {
      final client = OmniRouteClient(
        baseUrl: _omniUrl.text,
        apiKey: cleanSecret(_omniKey.text),
        model: _omniModel.text.trim(),
        transport: transport,
        label: 'Mistral',
      );
      final models = await client.listModels();
      if (!mounted) return;
      if (models.isEmpty) {
        _toast('الاتصال ناجح لكن لا توجد نماذج مُعرَّفة. اكتب اسم النموذج يدوياً.');
        return;
      }
      final picked = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('الاتصال ناجح (${models.length} نموذج) — اختر نموذجاً'),
          children: [
            SizedBox(
              width: double.maxFinite,
              height: 360,
              child: ListView(
                children: [
                  for (final m in models)
                    ListTile(
                      dense: true,
                      title: Text(m),
                      onTap: () => Navigator.of(ctx).pop(m),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      if (picked != null && mounted) setState(() => _omniModel.text = picked);
    } catch (e) {
      if (mounted) _toast('فشل الاتصال: ${friendlyError(e)}');
    } finally {
      transport.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  void _toast(String m) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = context.watch<SettingsController>().settings;
    return Scaffold(
      appBar: AppBar(title: const Text('الإعدادات')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.alt_route),
                title: const Text('أدوات الذكاء الاصطناعي (تنقل تلقائي)'),
                subtitle: Text(
                  s.smartRouting
                      ? '${s.profiles.where((p) => p.isUsable).length} أداة جاهزة — توزيع المهام والتبديل التلقائي'
                      : 'معطّل',
                ),
                trailing: const Icon(Icons.chevron_left),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const AiToolsScreen()),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.network_check),
                title: const Text('فحص الاتصال والمفاتيح'),
                subtitle: const Text('يحدد سبب فشل أدوات الذكاء الاصطناعي: الشبكة أم المفتاح أم النموذج'),
                trailing: const Icon(Icons.chevron_left),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen()),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text('الأداة الافتراضية (خيار أخير)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<LlmProvider>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: LlmProvider.anthropic, label: Text('Claude')),
                  ButtonSegment(value: LlmProvider.gemini, label: Text('Gemini')),
                  ButtonSegment(
                    value: LlmProvider.omniroute,
                    label: FittedBox(fit: BoxFit.scaleDown, child: Text('Mistral')),
                  ),
                ],
                selected: {_s.provider},
                onSelectionChanged: (v) => setState(() => _s = _s.copyWith(provider: v.first)),
              ),
            ),
            const SizedBox(height: 12),
            if (_s.provider == LlmProvider.anthropic) ...[
              SecretField(
                controller: _anthropic,
                decoration: const InputDecoration(labelText: 'مفتاح Anthropic API'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _anthropicModel,
                decoration: const InputDecoration(labelText: 'النموذج'),
              ),
            ] else if (_s.provider == LlmProvider.gemini) ...[
              SecretField(
                controller: _gemini,
                decoration: const InputDecoration(labelText: 'مفتاح Gemini API'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _geminiModel,
                decoration: const InputDecoration(labelText: 'النموذج'),
              ),
            ] else ...[
              TextField(
                controller: _omniUrl,
                keyboardType: TextInputType.url,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'رابط واجهة المزوّد (متوافق مع OpenAI)',
                  helperText: 'الافتراضي Mistral: https://api.mistral.ai/v1 (يصلح أيضاً لـ OpenRouter وGroq)',
                ),
              ),
              const SizedBox(height: 12),
              SecretField(
                controller: _omniKey,
                decoration: const InputDecoration(
                  labelText: 'مفتاح API',
                  helperText: 'مفتاح Mistral من console.mistral.ai/api-keys (المستوى المجاني Experiment)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _omniModel,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'النموذج',
                  helperText: 'استخدم «اختبار الاتصال» لعرض النماذج المتاحة',
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: _testing ? null : _testOmni,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_tethering),
                  label: const Text('اختبار الاتصال وجلب النماذج'),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: () => showToolTest(context, _testLegacy),
                icon: const Icon(Icons.science_outlined),
                label: const Text('اختبار الأداة الافتراضية'),
              ),
            ),
            const Divider(height: 32),
            Text('GitHub', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SecretField(
              controller: _github,
              decoration: const InputDecoration(
                labelText: 'Personal Access Token',
                helperText: 'يلزم: repo + workflow (Classic) — راجع الدليل',
              ),
            ),
            const SizedBox(height: 8),
            SecretField(
              controller: _gh2,
              decoration: const InputDecoration(
                labelText: 'توكن حساب GitHub إضافي 2 (اختياري)',
                helperText: 'يُستخدم تلقائياً إن فشل الحساب الأول (حد الطلبات أو انتهاء دقائق Actions).',
              ),
            ),
            const SizedBox(height: 8),
            SecretField(
              controller: _gh3,
              decoration: const InputDecoration(labelText: 'توكن حساب GitHub إضافي 3 (اختياري)'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('حفظ نسخة ZIP من المصدر تلقائياً'),
              subtitle: const Text('بعد كل بناء ناجح فقط يُحفظ المصدر في مجلد التنزيلات ← AppFactory (البناءات الفاشلة لا تُحفظ).'),
              value: _s.autoSaveZip,
              onChanged: (v) => setState(() => _s = _s.copyWith(autoSaveZip: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('مستودعات خاصة'),
              subtitle: const Text(
                'يسري على المستودعات الجديدة فقط. الخاصة: حصة تخزين GitHub المجانية محدودة (500 ميغا) وقد تتوقف عن رفع الـ APK. '
                'العامة: لا تُحسب غالباً على هذه الحصة، لكن الكود ومفتاح توقيع الـ debug يصيران ظاهرين لأي شخص. '
                'GitHub Pages قد لا يعمل مع الخاصة في الحسابات المجانية.',
              ),
              value: _s.privateRepos,
              onChanged: (v) => setState(() => _s = _s.copyWith(privateRepos: v)),
            ),
            const Divider(height: 32),
            Card(
              child: ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('دليل المصنع'),
                subtitle: const Text('شرح كامل يتحدّث تلقائياً مع الإعدادات والإصدار'),
                trailing: const Icon(Icons.chevron_left),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GuideScreen())),
              ),
            ),
            const SizedBox(height: 16),
            Text('مزوّدو البناء المسموحون', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text('المصنع يبني فقط على المزوّدين المعلَّمين. لو فشل أحدهم تتوقف العملية ويظهر السبب الحقيقي، ولا يُحوَّل لمزوّد آخر.'),
            for (final b in const [
              ['pc', 'الكمبيوتر (PC)'],
              ['codemagic', 'Codemagic'],
              ['github', 'GitHub Actions'],
              ['gitlab', 'GitLab CI'],
              ['circleci', 'CircleCI'],
            ])
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(b[1]),
                value: _s.builderAllowed(b[0]),
                onChanged: (v) => setState(() {
                  final set = _s.allowedBuilders.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
                  v == true ? set.add(b[0]) : set.remove(b[0]);
                  _s = _s.copyWith(allowedBuilders: set.join(','));
                }),
              ),
            const Divider(height: 32),
            PcLabCard(
              url: _pcUrl,
              token: _pcToken,
              first: _s.pcFirst,
              onFirst: (v) => setState(() => _s = _s.copyWith(pcFirst: v)),
            ),
            const Divider(height: 32),
            CodemagicCard(
              token: _cmToken,
              appId: _cmAppId,
              repo: _cmRepo,
              first: _s.cmFirst,
              onFirst: (v) => setState(() => _s = _s.copyWith(cmFirst: v)),
            ),
            const Divider(height: 32),
            Text('GitLab (بناء APK احتياطي — موصى به)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SecretField(
              controller: _gitlab,
              decoration: const InputDecoration(
                labelText: 'GitLab Personal Access Token',
                helperText: 'من gitlab.com: Preferences ← Access tokens ← Add new token، فعّل صلاحية api فقط. يُستخدم تلقائياً إذا تعطل GitHub.',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('البناء على CircleCI فقط'),
              subtitle: const Text('يوقف البناء على GitHub Actions وGitLab (مفيد عند انتهاء دقائقهما). يعمل مع «APK فقط»، وGitHub يبقى لاستضافة الكود فقط.'),
              value: _s.circleOnly,
              onChanged: (v) => setState(() => _s = _s.copyWith(circleOnly: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('ابنِ على GitLab أولاً'),
              subtitle: const Text('مفيد لو GitHub متعطل أو حسابه موقوف. يبني APK فقط (الويب يبقى على GitHub).'),
              value: _s.preferGitLab,
              onChanged: (v) => setState(() => _s = _s.copyWith(preferGitLab: v)),
            ),
            const Divider(height: 32),
            Text('CircleCI (بناء APK احتياطي ثالث — حصة كبيرة)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SecretField(
              controller: _circle,
              decoration: const InputDecoration(
                labelText: 'CircleCI Personal API Token',
                helperText: 'سجّل في circleci.com بحساب GitHub، ثم User Settings ← Personal API Tokens. يبني من مستودع GitHub (الاستضافة مجانية حتى لو انتهت دقائق Actions). يُستخدم تلقائياً بعد GitHub وGitLab.',
              ),
            ),
            const Divider(height: 32),
            Text('Netlify (رابط الويب الجاهز — اختياري)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SecretField(
              controller: _netlify,
              decoration: const InputDecoration(
                labelText: 'Netlify Personal Access Token',
                helperText: 'من netlify.com: User settings ← Applications ← Personal access tokens. اتركه فارغاً لتعطيله.',
              ),
            ),
            const Divider(height: 32),
            Text('البناء', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('الإصلاح الذاتي'),
              subtitle: const Text('عند فشل البناء يُرسل السجل للنموذج ويُعاد البناء تلقائياً.'),
              value: _s.autoFix,
              onChanged: (v) => setState(() => _s = _s.copyWith(autoFix: v)),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('أقصى محاولات الإصلاح: ${_s.maxFixAttempts}'),
              subtitle: Slider(
                min: 1,
                max: 5,
                divisions: 4,
                value: _s.maxFixAttempts.toDouble(),
                onChanged: (v) => setState(() => _s = _s.copyWith(maxFixAttempts: v.round())),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('العمل في الخلفية'),
              subtitle: const Text(
                'يُبقي التصنيع والبناء مستمراً عند قفل الشاشة أو الخروج من التطبيق (يظهر إشعار دائم أثناء العمل).',
              ),
              value: _s.backgroundMode,
              onChanged: (v) async {
                setState(() => _s = _s.copyWith(backgroundMode: v));
                if (v) await BackgroundService.requestPermissions();
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('سؤال البناء بعد كل تعديل'),
              subtitle: const Text(
                'بعد كل تعديل يُحفظ في «مشروعاتي» تظهر نافذة تختار منها: APK أو ويب أو الاثنان أو لاحقاً.',
              ),
              value: _s.autoRebuildOnEdit,
              onChanged: (v) => setState(() => _s = _s.copyWith(autoRebuildOnEdit: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('نشر نسخة الويب على GitHub Pages'),
              subtitle: const Text('يعطيك رابط موقع جاهز للمشاركة بعد نجاح بناء الويب.'),
              value: _s.publishWebToPages,
              onChanged: (v) => setState(() => _s = _s.copyWith(publishWebToPages: v)),
            ),
            const SizedBox(height: 8),
            Text('النوع الافتراضي للبناء', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<BuildTarget>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: BuildTarget.apk, label: Text('APK')),
                  ButtonSegment(value: BuildTarget.aab, label: Text('AAB')),
                  ButtonSegment(value: BuildTarget.web, label: Text('ويب')),
                  ButtonSegment(value: BuildTarget.both, label: Text('الاثنان')),
                  ButtonSegment(value: BuildTarget.zip, label: Text('ZIP')),
                ],
                selected: {_s.defaultTarget},
                onSelectionChanged: (v) => setState(() => _s = _s.copyWith(defaultTarget: v.first)),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}
