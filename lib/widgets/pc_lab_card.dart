import 'package:flutter/material.dart';

import '../core/errors.dart';
import '../services/pc_builder.dart';
import 'secret_field.dart';

/// إعدادات «معمل الكمبيوتر»: العنوان والرمز وزر اختبار الاتصال (تُستخدم في المصنع والمهندس المستقل).
class PcLabCard extends StatefulWidget {
  const PcLabCard({
    super.key,
    required this.url,
    required this.token,
    required this.first,
    required this.onFirst,
  });

  final TextEditingController url;
  final TextEditingController token;
  final bool first;
  final ValueChanged<bool> onFirst;

  @override
  State<PcLabCard> createState() => _PcLabCardState();
}

class _PcLabCardState extends State<PcLabCard> {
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
      final b = PcBuilder(url: widget.url.text, token: cleanSecret(widget.token.text));
      msg = await b.check();
      ok = true;
    } on NetworkException {
      msg = PcBuilder.unreachableHint;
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
        Text('معمل الكمبيوتر (بناء غير محدود على جهازك)', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'شغّل 3_server.bat على الكمبيوتر، ثم اكتب هنا عنوانه ورمزه. للعمل من أي مكان ثبّت Tailscale على الجهازين واستخدم عنوان الكمبيوتر الذي يبدأ بـ 100.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: widget.url,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'عنوان المعمل',
            hintText: 'http://100.x.y.z:8765',
          ),
        ),
        const SizedBox(height: 8),
        SecretField(
          controller: widget.token,
          decoration: const InputDecoration(labelText: 'رمز الدخول (Token)'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('ابنِ على الكمبيوتر أولاً'),
          subtitle: const Text('إن كان الكمبيوتر مغلقاً أو لا يرد، يحوّل المصنع تلقائياً إلى GitHub/GitLab/CircleCI.'),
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
