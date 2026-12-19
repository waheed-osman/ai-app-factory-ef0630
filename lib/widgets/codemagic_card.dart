import 'package:flutter/material.dart';

import '../core/errors.dart';
import '../services/codemagic_builder.dart';
import 'secret_field.dart';

/// إعدادات Codemagic: التوكن ومعرّف التطبيق ومسار مستودع GitLab الثابت + اختبار الاتصال.
class CodemagicCard extends StatefulWidget {
  const CodemagicCard({
    super.key,
    required this.token,
    required this.appId,
    required this.repo,
    required this.first,
    required this.onFirst,
  });

  final TextEditingController token;
  final TextEditingController appId;
  final TextEditingController repo;
  final bool first;
  final ValueChanged<bool> onFirst;

  @override
  State<CodemagicCard> createState() => _CodemagicCardState();
}

class _CodemagicCardState extends State<CodemagicCard> {
  bool _testing = false;
  String? _result;
  bool _ok = false;

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    String msg;
    var ok = false;
    try {
      final b = CodemagicBuilder(token: cleanSecret(widget.token.text), appId: widget.appId.text);
      msg = await b.check();
      ok = true;
    } on FactoryException catch (e) {
      msg = e.message;
    } catch (e) {
      msg = '$e';
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = msg;
      _ok = ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Codemagic (بناء سحابي مجاني على ماك، 500 دقيقة شهرياً)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'يرفع المصنع الكود إلى مستودع GitLab ثابت ثم يشغّل Codemagic البناء منه. يلزم توكن GitLab أيضاً. '
          'التوكن: codemagic.io/settings ← Account settings ← API token ← Show. معرّف التطبيق هو app_id في رابط صفحة البناء (codemagic.io/builds?app_id=...).',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        SecretField(
          controller: widget.token,
          decoration: const InputDecoration(labelText: 'توكن Codemagic API'),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: widget.appId,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'معرّف التطبيق (App ID)'),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: widget.repo,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'مستودع GitLab المربوط بـ Codemagic',
            hintText: 'username/repo',
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('ابنِ على Codemagic قبل GitHub وGitLab'),
          subtitle: const Text('يُستخدم بعد معمل الكمبيوتر، وعند تعذّره يحوّل المصنع تلقائياً للمزوّدات الأخرى.'),
          value: widget.first,
          onChanged: widget.onFirst,
        ),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _testing ? null : _test,
              icon: _testing
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.wifi_tethering),
              label: const Text('اختبار الاتصال'),
            ),
            const SizedBox(width: 12),
            if (_result != null)
              Expanded(
                child: Text(
                  _result!,
                  style: TextStyle(color: _ok ? Colors.green.shade700 : theme.colorScheme.error),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
