import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:yaml/yaml.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import 'project_packager.dart';
import 'project_validator.dart';

/// نتيجة قراءة ZIP مشروع جاهز.
class ImportedProject {
  const ImportedProject({
    required this.name,
    required this.files,
    required this.skipped,
    required this.notes,
    required this.warnings,
  });

  final String name;
  final List<ProjectFile> files;

  /// ملفات/مجلدات استُبعدت (build, .git, ...).
  final List<String> skipped;

  /// تعديلات أُجريت تلقائياً (مثل تحديث قيد sdk).
  final List<String> notes;

  /// تنبيهات من الفحص (واجهات قديمة...).
  final List<String> warnings;

  int get totalBytes => files.fold<int>(0, (s, f) => s + f.size);
}

/// يقرأ ZIP مشروع Flutter، ينظّفه ويجهّزه للرفع.
class ProjectImporter {
  ProjectImporter._();

  static const int maxFileBytes = 30 * 1024 * 1024;
  static const int maxTotalBytes = 80 * 1024 * 1024;

  static const Set<String> _excludedDirs = {
    '.git', '.dart_tool', 'build', '.idea', '.vscode', '.gradle',
    '.github', 'node_modules', '__MACOSX', '.fvm', '.pub-cache',
  };

  static const Set<String> _platformDirs = {
    'android', 'ios', 'web', 'linux', 'macos', 'windows',
  };

  static const Set<String> _excludedFiles = {
    'pubspec.lock', '.flutter-plugins', '.flutter-plugins-dependencies',
    '.packages', '.metadata', 'local.properties', '.DS_Store', 'Thumbs.db',
  };

  static const Set<String> _excludedExtensions = {'.apk', '.aab', '.iml', '.ipa'};

  /// قراءة ZIP في Isolate منفصل حتى لا تتجمد الواجهة.
  static Future<ImportedProject> importInBackground(
    Uint8List bytes, {
    bool keepPlatformFolders = false,
  }) {
    return Isolate.run(
      () => fromZipBytes(bytes, keepPlatformFolders: keepPlatformFolders),
    );
  }

  static ImportedProject fromZipBytes(
    Uint8List bytes, {
    bool keepPlatformFolders = false,
  }) {
    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FactoryException('الملف ليس مجلداً مضغوطاً (ZIP) صالحاً.');
    }

    final entries = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final path = _normalize(f.name);
      if (path == null) continue;
      entries[path] = f;
    }
    if (entries.isEmpty) {
      throw const FactoryException('الملف المضغوط فارغ.');
    }

    // ملف APK بناه المصنع: نسترجع المشروع كاملاً من النسخة المضمَّنة داخله.
    final hasPubspec = entries.keys.any((p) => p == 'pubspec.yaml' || p.endsWith('/pubspec.yaml'));
    if (!hasPubspec && entries.containsKey('AndroidManifest.xml')) {
      for (final e in entries.entries) {
        if (e.key.endsWith('flutter_assets/assets/factory/source.zip')) {
          final inner = e.value.content;
          if (inner is List<int>) {
            final r = fromZipBytes(Uint8List.fromList(inner), keepPlatformFolders: keepPlatformFolders);
            return ImportedProject(
              name: r.name,
              files: r.files,
              skipped: r.skipped,
              notes: ['استُرجع المشروع كاملاً من داخل ملف APK بناه المصنع.', ...r.notes],
              warnings: r.warnings,
            );
          }
        }
      }
      throw const FactoryException(
        'هذا الملف APK وليس مشروعاً، ولا يحمل نسخة من الكود (بُني قبل ميزة التضمين). '
        'إن كان المشروع في «مشروعاتي» فافتحه من هناك، أو استخدم تبويب «من APK» ليبحث عن المشروع المطابق أو يعيد بناء تطبيق مشابه.',
      );
    }

    // إيجاد جذر المشروع: أقرب pubspec.yaml للجذر.
    String? root;
    for (final path in entries.keys) {
      if (path == 'pubspec.yaml' || path.endsWith('/pubspec.yaml')) {
        final dir = path == 'pubspec.yaml'
            ? ''
            : path.substring(0, path.length - 'pubspec.yaml'.length);
        if (_excludedPath(dir)) continue;
        if (root == null || dir.length < root.length) root = dir;
      }
    }
    final notes = <String>[];
    if (root == null) {
      // لا يوجد pubspec.yaml: نبحث عن مجلد lib أو ملفات Dart ونكمل الناقص تلقائياً.
      root = _guessRoot(entries.keys);
      if (root == null) {
        throw FactoryException(
          entries.keys.any((k) => k.endsWith('settings.gradle.kts') || k.endsWith('settings.gradle') || k.endsWith('.kt'))
              ? 'هذا مشروع أندرويد أصلي (Kotlin / Gradle) من AI Studio وليس Flutter. استورده من أيقونة السحابة في أعلى الرئيسية («استيراد من AI Studio / GitHub»).'
              : 'لم يُعثر في الملف على أي كود Flutter (لا pubspec.yaml ولا ملفات .dart).',
        );
      }
      notes.add('لم يوجد pubspec.yaml فأُنشئ تلقائياً.');
    }

    final skipped = <String>[];
    final files = <ProjectFile>[];
    var total = 0;

    for (final entry in entries.entries) {
      if (!entry.key.startsWith(root)) continue;
      final rel = entry.key.substring(root.length);
      if (rel.isEmpty) continue;

      final reason = _exclusionReason(rel, keepPlatformFolders);
      if (reason != null) {
        skipped.add(rel);
        continue;
      }
      final raw = entry.value.content;
      if (raw is! List<int>) continue;
      if (raw.length > maxFileBytes) {
        skipped.add('$rel (أكبر من ${maxFileBytes ~/ (1024 * 1024)}MB)');
        continue;
      }
      total += raw.length;
      if (total > maxTotalBytes) {
        throw FactoryException(
          'حجم المشروع يتجاوز ${maxTotalBytes ~/ (1024 * 1024)}MB. احذف الملفات الكبيرة (فيديو/صوت) وأعد المحاولة.',
        );
      }
      files.add(ProjectFile(rel, Uint8List.fromList(raw)));
    }

    _complete(files, notes, rootFolder: root);

    final index = files.indexWhere((f) => f.path == 'pubspec.yaml');

    final fixed = _fixSdkConstraint(files[index].text);
    if (fixed != null) {
      files[index] = ProjectFile.text('pubspec.yaml', fixed);
      notes.add('تم تحديث قيد sdk في pubspec.yaml ليتوافق مع أحدث Flutter.');
    }

    final validation = ProjectValidator.validate(files);
    if (validation.hasFatal) {
      throw FactoryException(
        'المشروع غير صالح: ${validation.fatal.join(' | ')}',
      );
    }

    final name = validation.packageName ??
        ProjectPackager.sanitizePackageName('project');
    return ImportedProject(
      name: name,
      files: files,
      skipped: skipped,
      notes: notes,
      warnings: [...validation.issues, ...validation.warnings],
    );
  }

  /// أقرب مجلد يحوي lib/ (أو ملفات dart) لاعتباره جذر المشروع عند غياب pubspec.yaml.
  static String? _guessRoot(Iterable<String> paths) {
    String? best;
    for (final path in paths) {
      if (!path.endsWith('.dart')) continue;
      String? dir;
      if (path.startsWith('lib/')) {
        dir = '';
      } else {
        final i = path.indexOf('/lib/');
        if (i >= 0) dir = path.substring(0, i + 1);
      }
      if (dir == null || _excludedPath(dir)) continue;
      if (best == null || dir.length < best.length) best = dir;
    }
    if (best != null) return best;
    for (final path in paths) {
      if (!path.endsWith('.dart')) continue;
      final i = path.lastIndexOf('/');
      final dir = i < 0 ? '' : path.substring(0, i + 1);
      if (_excludedPath(dir)) continue;
      if (best == null || dir.length < best.length) best = dir;
    }
    return best;
  }

  /// يكمل النواقص تلقائياً: pubspec.yaml، تبعية flutter، وlib/main.dart.
  static void _complete(List<ProjectFile> files, List<String> notes, {required String rootFolder}) {
    // ملفات dart خارج lib/ (حين يكون الجذر مجلد الكود نفسه) تُنقل إلى lib/.
    if (!files.any((f) => f.path.startsWith('lib/')) && files.any((f) => f.path.endsWith('.dart'))) {
      for (var i = 0; i < files.length; i++) {
        if (files[i].path.endsWith('.dart') && !files[i].path.startsWith('test/')) {
          files[i] = ProjectFile('lib/${files[i].path}', files[i].bytes);
        }
      }
      notes.add('نُقلت ملفات Dart إلى مجلد lib/.');
    }

    final idx = files.indexWhere((f) => f.path == 'pubspec.yaml');
    if (idx < 0) {
      final parts = rootFolder.split('/').where((e) => e.isNotEmpty).toList();
      final pkg = ProjectPackager.sanitizePackageName(parts.isEmpty ? 'my_app' : parts.last);
      final third = <String>{};
      final re = RegExp(r'package:([a-z0-9_]+)/');
      for (final f in files.where((f) => f.path.endsWith('.dart'))) {
        for (final m in re.allMatches(f.text)) {
          final n = m.group(1)!;
          if (n != 'flutter' && n != pkg) third.add(n);
        }
      }
      final deps = StringBuffer();
      for (final n in third.toList()..sort()) {
        deps.writeln('  $n: any');
      }
      files.add(ProjectFile.text('pubspec.yaml', '''
name: $pkg
description: Flutter project
publish_to: "none"
version: 1.0.0+1

environment:
  sdk: ">=3.5.0 <4.0.0"

dependencies:
  flutter:
    sdk: flutter
$deps
dev_dependencies:
  flutter_test:
    sdk: flutter

flutter:
  uses-material-design: true
'''));
      if (third.isNotEmpty) {
        notes.add('أُضيفت الحزم المستخدمة إلى pubspec.yaml: ${third.toList().join(', ')}.');
      }
    } else {
      final text = files[idx].text;
      var patched = text;
      try {
        final doc = loadYaml(text);
        final deps = doc is YamlMap ? doc['dependencies'] : null;
        final hasFlutter = deps is YamlMap && deps['flutter'] != null;
        if (!hasFlutter) {
          final header = RegExp(r'^dependencies:[ \t]*$', multiLine: true);
          if (header.hasMatch(text)) {
            patched = text.replaceFirst(header, 'dependencies:\n  flutter:\n    sdk: flutter');
          } else {
            patched = '$text\ndependencies:\n  flutter:\n    sdk: flutter\n';
          }
          notes.add('أُضيفت تبعية flutter إلى pubspec.yaml.');
        }
      } catch (_) {}
      if (patched != text) files[idx] = ProjectFile.text('pubspec.yaml', patched);
    }

    if (!files.any((f) => f.path == 'lib/main.dart')) {
      ProjectFile? holder;
      final mainRe = RegExp(r'\bmain\s*\(');
      for (final f in files) {
        if (f.path.startsWith('lib/') && f.path.endsWith('.dart') && mainRe.hasMatch(f.text)) {
          holder = f;
          break;
        }
      }
      if (holder != null) {
        final rel = holder.path.substring('lib/'.length);
        files.add(ProjectFile.text('lib/main.dart', "export '$rel' show main;\n"));
        notes.add('أُنشئ lib/main.dart ليشير إلى نقطة البدء في ${holder.path}.');
      } else {
        files.add(ProjectFile.text('lib/main.dart', _placeholderMain));
        notes.add('لم توجد نقطة بدء (main) فأُنشئ lib/main.dart مؤقتاً؛ اشرح في خانة التعديلات كيف تريد ربط الشاشات.');
      }
    }
  }

  static const String _placeholderMain = '''
import 'package:flutter/material.dart';

void main() => runApp(const _FactoryApp());

class _FactoryApp extends StatelessWidget {
  const _FactoryApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(useMaterial3: true),
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: Center(child: Text('تطبيق Flutter'))),
    );
  }
}
''';

  static String? _normalize(String raw) {
    var p = raw.replaceAll('\\', '/');
    while (p.startsWith('./')) {
      p = p.substring(2);
    }
    if (p.isEmpty || p.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(p)) {
      return null;
    }
    if (p.split('/').contains('..')) return null;
    return p;
  }

  static bool _excludedPath(String dir) {
    return dir.split('/').any(_excludedDirs.contains);
  }

  static String? _exclusionReason(String rel, bool keepPlatform) {
    final parts = rel.split('/');
    final name = parts.last;
    for (var i = 0; i < parts.length - 1; i++) {
      if (_excludedDirs.contains(parts[i])) return 'dir';
    }
    if (!keepPlatform && parts.length > 1 && _platformDirs.contains(parts.first)) {
      return 'platform';
    }
    if (_excludedFiles.contains(name)) return 'file';
    final dot = name.lastIndexOf('.');
    if (dot > 0 && _excludedExtensions.contains(name.substring(dot).toLowerCase())) {
      return 'ext';
    }
    return null;
  }

  /// يرفع قيد sdk إذا كان قديماً (<3.5 أو سقفه <4). يرجع null إن لم يلزم تعديل.
  static String? _fixSdkConstraint(String pubspec) {
    const wanted = '>=3.5.0 <4.0.0';
    try {
      final doc = loadYaml(pubspec);
      if (doc is! YamlMap) return null;
      final env = doc['environment'];
      final sdk = env is YamlMap ? env['sdk'] : null;
      if (sdk is! String) return null;
      final lower = RegExp(r'>=\s*(\d+)\.(\d+)').firstMatch(sdk);
      final upper = RegExp(r'<\s*(\d+)\.').firstMatch(sdk);
      var needs = false;
      if (lower != null) {
        final major = int.parse(lower.group(1)!);
        final minor = int.parse(lower.group(2)!);
        if (major < 3 || (major == 3 && minor < 5)) needs = true;
      }
      if (upper != null && int.parse(upper.group(1)!) < 4) needs = true;
      if (!needs) return null;
      final lines = pubspec.split('\n');
      var inEnv = false;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (RegExp(r'^environment\s*:').hasMatch(line)) {
          inEnv = true;
          continue;
        }
        if (inEnv) {
          if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('\t')) {
            inEnv = false;
            continue;
          }
          if (RegExp(r'^\s+sdk\s*:').hasMatch(line)) {
            lines[i] = line.replaceFirst(RegExp(r'sdk\s*:.*$'), 'sdk: "$wanted"');
            return lines.join('\n');
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}
