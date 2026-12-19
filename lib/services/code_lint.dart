import '../models/project_file.dart';
import 'project_inspector.dart';

/// فحوص عميقة محلية (بلا ذكاء اصطناعي) لأخطاء تفشل التجميع فعلاً:
/// توازن الأقواس، تعريفات مكررة، غياب main.
class CodeLint {
  CodeLint._();

  static const Map<String, String> _pairs = {')': '(', ']': '[', '}': '{'};

  /// يرجع (سطر, وصف) لأول عدم توازن في [src] أو null.
  static (int, String)? bracketProblem(String src) {
    final stack = <(String, int)>[];
    var line = 1;
    var i = 0;
    final n = src.length;
    while (i < n) {
      final c = src[i];
      if (c == '\n') {
        line++;
        i++;
        continue;
      }
      // تعليقات.
      if (c == '/' && i + 1 < n && src[i + 1] == '/') {
        while (i < n && src[i] != '\n') {
          i++;
        }
        continue;
      }
      if (c == '/' && i + 1 < n && src[i + 1] == '*') {
        i += 2;
        while (i + 1 < n && !(src[i] == '*' && src[i + 1] == '/')) {
          if (src[i] == '\n') line++;
          i++;
        }
        i += 2;
        continue;
      }
      // نصوص.
      if (c == "'" || c == '"') {
        final r = _skipString(src, i, line);
        i = r.$1; // raw-safe: r'
        line = r.$2; // raw-safe: r'
        continue;
      }
      if (c == 'r' && i + 1 < n && (src[i + 1] == "'" || src[i + 1] == '"') && (i == 0 || !_isWord(src[i - 1]))) {
        final r = _skipString(src, i + 1, line, raw: true);
        i = r.$1; // raw-safe: r'
        line = r.$2; // raw-safe: r'
        continue;
      }
      if (c == '(' || c == '[' || c == '{') {
        stack.add((c, line));
      } else if (c == ')' || c == ']' || c == '}') {
        if (stack.isEmpty) return (line, 'قوس إغلاق زائد «$c»');
        final top = stack.removeLast();
        if (top.$1 != _pairs[c]) { // raw-safe: r'
          return (line, 'القوس «${top.$1}» المفتوح في السطر ${top.$2} أُغلق بـ «$c»'); // raw-safe: r'
        }
      }
      i++;
    }
    if (stack.isNotEmpty) {
      final t = stack.last;
      return (t.$2, 'القوس «${t.$1}» المفتوح هنا لم يُغلق'); // raw-safe: r'
    }
    return null;
  }

  static bool _isWord(String c) => RegExp(r'\w').hasMatch(c);

  /// يتخطى نصاً يبدأ عند [start] ويرجع (الفهرس بعده, السطر).
  static (int, int) _skipString(String s, int start, int line, {bool raw = false}) {
    final n = s.length;
    final q = s[start];
    final triple = start + 2 < n && s[start + 1] == q && s[start + 2] == q;
    var i = start + (triple ? 3 : 1);
    while (i < n) {
      final c = s[i];
      if (c == '\n') {
        line++;
        if (!triple) return (i + 1, line); // نص غير مغلق: لا نكمل لنتجنب ابتلاع الملف.
        i++;
        continue;
      }
      if (!raw && c == '\\') {
        i += 2;
        continue;
      }
      if (!raw && c == r'$' && i + 1 < n && s[i + 1] == '{') {
        var depth = 1;
        i += 2;
        while (i < n && depth > 0) {
          final d = s[i];
          if (d == '{') {
            depth++;
          } else if (d == '}') {
            depth--;
          } else if (d == "'" || d == '"') {
            final r = _skipString(s, i, line);
            i = r.$1; // raw-safe: r'
            line = r.$2; // raw-safe: r'
            continue;
          } else if (d == '\n') {
            line++;
          }
          i++;
        }
        continue;
      }
      if (c == q) {
        if (!triple) return (i + 1, line);
        if (i + 2 < n && s[i + 1] == q && s[i + 2] == q) return (i + 3, line);
      }
      i++;
    }
    return (i, line);
  }

  static final RegExp _typeDef = RegExp(
    r'^(?:abstract\s+|final\s+|base\s+|sealed\s+|interface\s+|mixin\s+)*(?:class|enum|mixin|typedef|extension\s+type)\s+([A-Z]\w*)',
    multiLine: true,
  );

  /// الفحص الكامل: الاستيراد والحزم والأصول + الأقواس والتعريفات المكررة وmain.
  static List<Finding> deep(List<ProjectFile> files) => [...ProjectInspector.inspect(files), ...inspect(files)];

  /// فحوص الأخطاء المؤكدة فقط (لا تحذيرات): تُستخدم مع الفاحص الأساسي.
  static List<Finding> inspect(List<ProjectFile> files) {
    final out = <Finding>[];
    final defs = <String, List<String>>{};
    for (final f in files) {
      if (!f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('.g.dart') || f.path.endsWith('.freezed.dart')) continue;
      final src = f.text;
      final p = bracketProblem(src);
      if (p != null) {
        out.add(Finding(
          kind: FindingKind.syntax,
          file: f.path,
          message: '${f.path} (سطر ${p.$1}): ${p.$2}', // raw-safe: r'
          target: '${p.$1}', // raw-safe: r'
        ));
      }
      if (f.path.startsWith('lib/')) {
        // نتجاهل النصوص متعددة الأسطر (قوالب كود مكتوبة كنص) كي لا تُحسب تعريفات حقيقية.
        final code = src.replaceAll(RegExp(r"'''[\s\S]*?'''" + r'|"""[\s\S]*?"""'), '');
        for (final m in _typeDef.allMatches(code)) {
          defs.putIfAbsent(m.group(1)!, () => []).add(f.path);
        }
      }
    }
    for (final e in defs.entries) {
      final paths = e.value.toSet().toList();
      if (paths.length > 1) {
        out.add(Finding(
          kind: FindingKind.duplicate,
          file: paths.last,
          target: e.key,
          message: 'التعريف «${e.key}» مكرر في ${paths.join(' و ')} (يسبب Ambiguous import / تعريف مزدوج)',
        ));
      }
    }
    for (final f in files) {
      if (f.path == 'lib/main.dart') {
        final t = f.text;
        if (!RegExp(r'\bmain\s*\(').hasMatch(t) || !t.contains('runApp')) {
          out.add(Finding(
            kind: FindingKind.structure,
            file: f.path,
            message: 'lib/main.dart لا يحوي دالة main() تستدعي runApp(...)',
          ));
        }
      }
    }
    return out;
  }
}
