import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_controller.dart';
import '../screens/ai_tools_screen.dart';
import '../services/pc_builder.dart';
import '../widgets/pc_lab_card.dart';
import '../widgets/codemagic_card.dart';
import '../widgets/secret_field.dart';

/// إعدادات «المهندس» المستقل: مفاتيح الذكاء الاصطناعي + توكن GitHub + توكن CircleCI فقط.
class EngineerSettingsScreen extends StatefulWidget {
  const EngineerSettingsScreen({super.key});

  @override
  State<EngineerSettingsScreen> createState() => _EngineerSettingsScreenState();
}

class _EngineerSettingsScreenState extends State<EngineerSettingsScreen> {
  late final TextEditingController _github;
  late final TextEditingController _circle;
  late final TextEditingController _pcUrl;
  late final TextEditingController _pcToken;
  bool _pcFirst = true;
  late final TextEditingController _cmToken;
  late final TextEditingController _cmAppId;
  late final TextEditingController _cmRepo;
  late final TextEditingController _gitlab;
  bool _cmFirst = true;
  bool _hideGh = true;
  bool _hideCc = true;

  @override
  void initState() {
    super.initState();
    final s = context.read<SettingsController>().settings;
    _github = TextEditingController(text: s.githubToken);
    _circle = TextEditingController(text: s.circleToken);
    _pcUrl = TextEditingController(text: s.pcUrl);
    _pcToken = TextEditingController(text: s.pcToken);
    _pcFirst = s.pcFirst;
    _cmToken = TextEditingController(text: s.cmToken);
    _cmAppId = TextEditingController(text: s.cmAppId);
    _cmRepo = TextEditingController(text: s.cmRepo);
    _gitlab = TextEditingController(text: s.gitlabToken);
    _cmFirst = s.cmFirst;
  }

  @override
  void dispose() {
    _github.dispose();
    _circle.dispose();
    _pcUrl.dispose();
    _pcToken.dispose();
    _cmToken.dispose();
    _cmAppId.dispose();
    _cmRepo.dispose();
    _gitlab.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = context.read<SettingsController>();
    await c.update(c.settings.copyWith(
      githubToken: cleanSecret(_github.text),
      circleToken: cleanSecret(_circle.text),
      pcUrl: PcBuilder.normalizeUrl(_pcUrl.text),
      pcToken: cleanSecret(_pcToken.text),
      pcFirst: _pcFirst,
      cmToken: cleanSecret(_cmToken.text),
      cmAppId: _cmAppId.text.trim(),
      cmRepo: _cmRepo.text.trim(),
      gitlabToken: cleanSecret(_gitlab.text),
      cmFirst: _cmFirst,
    ));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم الحفظ ✅')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('إعدادات المهندس')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('الذكاء الاصطناعي', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text('أضف مفتاح Gemini أو Groq أو غيره (مجاني). المهندس بيتنقل بينهم تلقائياً. مفتاح Gemini مطلوب لقراءة الصور.'),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.smart_toy_outlined),
              label: const Text('أدوات الذكاء الاصطناعي والمفاتيح'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AiToolsScreen())),
            ),
            const Divider(height: 32),
            PcLabCard(
              url: _pcUrl,
              token: _pcToken,
              first: _pcFirst,
              onFirst: (v) => setState(() => _pcFirst = v),
            ),
            const Divider(height: 32),
            CodemagicCard(
              token: _cmToken,
              appId: _cmAppId,
              repo: _cmRepo,
              first: _cmFirst,
              onFirst: (v) => setState(() => _cmFirst = v),
            ),
            const SizedBox(height: 8),
            SecretField(
              controller: _gitlab,
              decoration: const InputDecoration(labelText: 'توكن GitLab (يلزم لـ Codemagic: صلاحية api)'),
            ),
            const Divider(height: 32),
            Text('البناء السحابي (احتياطي)', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text('محتاجهم فقط لو عايز المهندس يبني تطبيق ويتابع أخطاءه. GitHub بيخزّن الكود (خاص) وCircleCI بيبني الـ APK.'),
            const SizedBox(height: 12),
            TextField(
              controller: _github,
              obscureText: _hideGh,
              decoration: InputDecoration(
                labelText: 'توكن GitHub',
                helperText: 'GitHub ← Settings ← Developer settings ← Personal access tokens (صلاحية repo).',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(icon: Icon(_hideGh ? Icons.visibility : Icons.visibility_off), onPressed: () => setState(() => _hideGh = !_hideGh)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _circle,
              obscureText: _hideCc,
              decoration: InputDecoration(
                labelText: 'توكن CircleCI',
                helperText: 'circleci.com ← User Settings ← Personal API Tokens.',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(icon: Icon(_hideCc ? Icons.visibility : Icons.visibility_off), onPressed: () => setState(() => _hideCc = !_hideCc)),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(icon: const Icon(Icons.save_outlined), label: const Text('حفظ'), onPressed: _save),
          ],
        ),
      ),
    );
  }
}
