import 'package:flutter/material.dart';
import '../widgets/copyable_text.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import '../services/kotlin_release_info.dart';

/// شاشة «بيانات النشر»: اسم الحزمة، رقم النسخة، اسم النسخة، اسم التطبيق لمشروع Kotlin.
/// تُرجع قائمة الملفات بعد التعديل، أو null إن لم يتغيّر شيء.
class KotlinReleaseScreen extends StatefulWidget {
  const KotlinReleaseScreen({super.key, required this.files});

  final List<ProjectFile> files;

  @override
  State<KotlinReleaseScreen> createState() => _KotlinReleaseScreenState();
}

class _KotlinReleaseScreenState extends State<KotlinReleaseScreen> {
  late final KotlinReleaseInfo _info;
  late final TextEditingController _id;
  late final TextEditingController _code;
  late final TextEditingController _name;
  late final TextEditingController _app;
  String? _error;

  @override
  void initState() {
    super.initState();
    _info = KotlinReleaseInfo.read(widget.files);
    _id = TextEditingController(text: _info.applicationId ?? '');
    _code = TextEditingController(text: _info.versionCode?.toString() ?? '');
    _name = TextEditingController(text: _info.versionName ?? '');
    _app = TextEditingController(text: _info.appName ?? '');
  }

  @override
  void dispose() {
    _id.dispose();
    _code.dispose();
    _name.dispose();
    _app.dispose();
    super.dispose();
  }

  void _apply() {
    final id = _id.text.trim();
    final code = _code.text.trim();
    final name = _name.text.trim();
    final app = _app.text.trim();

    // نمرّر فقط ما تغيّر، حتى لا نلمس ما لم يطلبه المستخدم.
    final newId = id != (_info.applicationId ?? '') ? id : null;
    final newName = name != (_info.versionName ?? '') ? name : null;
    final newApp = app != (_info.appName ?? '') ? app : null;
    int? newCode;
    if (code != (_info.versionCode?.toString() ?? '')) {
      final bad = KotlinReleaseInfo.validateVersionCode(code);
      if (bad != null) {
        setState(() => _error = bad);
        return;
      }
      newCode = int.parse(code);
    }

    if (newId == null && newCode == null && newName == null && newApp == null) {
      setState(() => _error = 'لم تغيّر أي قيمة.');
      return;
    }

    try {
      final out = KotlinReleaseInfo.apply(
        widget.files,
        applicationId: newId,
        versionCode: newCode,
        versionName: newName,
        appName: newApp,
      );
      Navigator.of(context).pop(out);
    } catch (e) {
      setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warnings = KotlinReleaseInfo.warningsFor(_id.text);
    return Scaffold(
      appBar: AppBar(title: const Text('بيانات النشر (Google Play)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'هذه القيم تُكتب في ملفات المشروع نفسها. بعد التطبيق اضغط «حدّث المستودع وأعد البناء» لتظهر في التطبيق.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _app,
            decoration: const InputDecoration(
              labelText: 'اسم التطبيق (يظهر تحت الأيقونة)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _id,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'اسم الحزمة (applicationId)',
              helperText: 'يُحدَّد مرة واحدة قبل أول رفع على Google Play ولا يتغيّر بعدها.',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
          ),
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              color: theme.colorScheme.tertiaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [for (final w in warnings) Text('⚠ $w')],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Card(
            color: theme.colorScheme.secondaryContainer,
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'تنبيه: تغيير اسم الحزمة يجعل أندرويد يعتبره تطبيقاً جديداً، فلن يُثبَّت فوق النسخة القديمة وستحتاج حذفها أولاً.',
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _code,
            keyboardType: TextInputType.number,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              labelText: 'رقم النسخة (versionCode)',
              helperText: 'رقم صحيح. كل رفع جديد على Google Play يجب أن يكون أكبر من السابق.',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'اسم النسخة (versionName)',
              helperText: 'ما يراه المستخدم، مثل 1.0.3',
              border: OutlineInputBorder(),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(padding: const EdgeInsets.all(12), child: CopyableText(_error!)),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _apply,
            icon: const Icon(Icons.check),
            label: const Text('تطبيق على المشروع'),
          ),
        ],
      ),
    );
  }
}
