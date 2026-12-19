import '../models/project_file.dart';

/// الملاذ الأخير لخط الإنتاج: تطبيق مبسّط مضمون البناء (Flutter SDK فقط، بلا أي حزمة خارجية)
/// حتى لا يخرج خط الإنتاج بلا منتج. يُحفظ الكود الكامل الفاشل مع المشروع للرجوع إليه.
class SafeSkeleton {
  SafeSkeleton._();

  static String _lit(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$')
      .replaceAll('\r', ' ')
      .replaceAll('\n', ' ');

  static String _ownName(String pubspec) =>
      RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? 'app';

  static String _sdk(String pubspec) {
    final m = RegExp(r'^\s{2}sdk:\s*(.+)$', multiLine: true).firstMatch(pubspec);
    final v = m?.group(1)?.trim() ?? '';
    return v.isEmpty || v == 'flutter' ? '">=3.0.0 <4.0.0"' : v;
  }

  /// يبني ملفات المشروع المبسّط من ملفات المشروع الفاشل.
  static List<ProjectFile> build(List<ProjectFile> failed, {String title = '', String description = ''}) {
    final pubFile = failed.where((f) => f.path == 'pubspec.yaml');
    final pub = pubFile.isEmpty ? '' : pubFile.first.text;
    final name = _ownName(pub);
    final label = failed.where((f) => f.path == 'tool/app_label.txt');
    final shownTitle = title.trim().isNotEmpty
        ? title.trim()
        : (label.isNotEmpty && label.first.text.trim().isNotEmpty ? label.first.text.trim() : name.replaceAll('_', ' '));
    final desc = description.trim();

    final pubspec = '''
name: $name
description: Simplified safe build.
publish_to: "none"
version: 1.0.0+1

environment:
  sdk: ${_sdk(pub)}

dependencies:
  flutter:
    sdk: flutter

dev_dependencies:
  flutter_test:
    sdk: flutter

flutter:
  uses-material-design: true
''';

    final main = '''
import 'package:flutter/material.dart';

const String kAppTitle = '${_lit(shownTitle)}';
const String kAppDescription = '${_lit(desc)}';

void main() => runApp(const SafeApp());

class SafeApp extends StatelessWidget {
  const SafeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: kAppTitle,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF4B4FD0), useMaterial3: true),
      builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child ?? const SizedBox()),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final List<String> _items = <String>[];
  final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _add() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    setState(() => _items.insert(0, text));
    _input.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(kAppTitle)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (kAppDescription.isNotEmpty) Text(kAppDescription),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _input,
                    onSubmitted: (_) => _add(),
                    decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'أضف عنصراً'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _add, child: const Text('إضافة')),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _items.isEmpty
                  ? const Center(child: Text('لا توجد عناصر بعد'))
                  : ListView.builder(
                      itemCount: _items.length,
                      itemBuilder: (BuildContext context, int i) => Card(
                        child: ListTile(
                          title: Text(_items[i]),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => setState(() => _items.removeAt(i)),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
''';

    // الكود الكامل الفاشل يُحفظ بامتداد .txt حتى لا يُفحص ولا يكسر البناء.
    final keep = <ProjectFile>[
      for (final f in failed)
        if ((f.path.startsWith('lib/') || f.path == 'pubspec.yaml') && f.isEditableText)
          ProjectFile.text('full_version_failed/${f.path}.txt', f.text),
      for (final f in failed)
        if (f.path.startsWith('tool/') || f.path.startsWith('.github/') || f.path.startsWith('assets/')) f,
    ];
    return [
      ...keep,
      ProjectFile.text('pubspec.yaml', pubspec),
      ProjectFile.text('lib/main.dart', main),
    ];
  }
}
