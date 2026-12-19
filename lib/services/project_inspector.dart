import '../models/project_file.dart';

enum FindingKind { missingFile, missingPackage, missingAsset, syntax, duplicate, structure }

/// مشكلة محددة اكتشفها الفاحص المحلي (بدون ذكاء اصطناعي).
class Finding {
  const Finding({required this.kind, required this.file, required this.message, this.target});

  final FindingKind kind;

  /// الملف الذي يحوي المشكلة (المستورِد).
  final String file;
  final String message;

  /// المسار أو الحزمة أو الأصل المفقود.
  final String? target;

  String get kindLabel {
    switch (kind) {
      case FindingKind.missingFile:
        return 'ملف ناقص';
      case FindingKind.missingPackage:
        return 'حزمة غير مُعلنة';
      case FindingKind.missingAsset:
        return 'أصل غير موجود';
      case FindingKind.syntax:
        return 'خطأ أقواس/صياغة';
      case FindingKind.duplicate:
        return 'تعريف مكرر';
      case FindingKind.structure:
        return 'خلل في هيكل المشروع';
    }
  }
}

/// فاحص ثابت للمشروع: يجد الملفات والحزم والأصول التي يشير إليها الكود ولا وجود لها.
class ProjectInspector {
  ProjectInspector._();

  static final RegExp _import = RegExp(
    r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
    multiLine: true,
  );

  static List<Finding> inspect(List<ProjectFile> files) {
    final paths = {for (final f in files) f.path};
    final out = <Finding>[];

    String pubspec = '';
    for (final f in files) {
      if (f.path == 'pubspec.yaml') pubspec = f.text;
    }
    final own = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)?.group(1) ?? '';
    final declared = <String>{
      'flutter',
      'flutter_test',
      'flutter_localizations',
      if (own.isNotEmpty) own,
      for (final m in RegExp(r'^\s{2}([a-z_0-9]+):', multiLine: true).allMatches(pubspec)) m.group(1)!,
    };

    for (final f in files) {
      if (!f.path.endsWith('.dart')) continue;
      final reportedPkgs = <String>{};
      for (final m in _import.allMatches(f.text)) {
        final uri = m.group(1)!;
        if (uri.startsWith('dart:')) continue;
        if (uri.startsWith('package:')) {
          final rest = uri.substring('package:'.length);
          final i = rest.indexOf('/');
          if (i < 0) continue;
          final pkg = rest.substring(0, i);
          final sub = rest.substring(i + 1);
          if (own.isNotEmpty && pkg == own) {
            final target = 'lib/$sub';
            if (!paths.contains(target)) out.add(_missing(f.path, uri, target));
          } else if (!declared.contains(pkg) && reportedPkgs.add(pkg)) {
            out.add(Finding(
              kind: FindingKind.missingPackage,
              file: f.path,
              target: pkg,
              message: '${f.path} يستورد حزمة «$pkg» وهي غير مُعلنة في pubspec.yaml',
            ));
          }
        } else if (!uri.contains(':')) {
          final target = _resolve(f.path, uri);
          if (!paths.contains(target)) out.add(_missing(f.path, uri, target));
        }
      }
    }

    // أصول pubspec.
    var inAssets = false;
    for (final line in pubspec.split('\n')) {
      if (RegExp(r'^\s*assets:\s*$').hasMatch(line)) {
        inAssets = true;
        continue;
      }
      if (!inAssets) continue;
      final m = RegExp(r'^\s*-\s+(\S+)\s*$').firstMatch(line);
      if (m != null) {
        final a = m.group(1)!;
        if (a.startsWith('packages/')) continue;
        final exists = a.endsWith('/') ? paths.any((p) => p.startsWith(a)) : paths.contains(a);
        if (!exists) {
          out.add(Finding(
            kind: FindingKind.missingAsset,
            file: 'pubspec.yaml',
            target: a,
            message: 'pubspec.yaml يعلن الأصل «$a» وهو غير موجود في المشروع',
          ));
        }
      } else if (line.trim().isNotEmpty && !line.trim().startsWith('#')) {
        inAssets = false;
      }
    }
    return out;
  }

  static Finding _missing(String file, String uri, String target) {
    final generated = target.endsWith('.g.dart') || target.endsWith('.freezed.dart');
    return Finding(
      kind: FindingKind.missingFile,
      file: file,
      target: target,
      message: generated
          ? '$file يستورد «$uri» وهو ملف مُولَّد بـ build_runner وغير موجود ($target)'
          : '$file يستورد «$uri» ولا يوجد الملف المقصود ($target)',
    );
  }

  static String _resolve(String fromFile, String uri) {
    final parts = fromFile.split('/');
    if (parts.isNotEmpty) parts.removeLast();
    for (final seg in uri.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return parts.join('/');
  }
}
