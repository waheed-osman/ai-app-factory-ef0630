import '../models/project_file.dart';

/// نتيجة تطبيق رقعة على ملف واحد.
class PatchResult {
  const PatchResult({required this.content, required this.applied, required this.failed});

  final String content;
  final int applied;

  /// أسباب الكتل التي لم تُطبَّق.
  final List<String> failed;
}

/// «جراحة الكود»: تعديلات دقيقة (استبدال/إضافة/حذف مقطع) بدل إعادة كتابة الملف كاملاً.
///
/// صيغة الرد من النموذج:
///   ### PATCH: lib/screens/home.dart
///   <<<<<<< FIND
///   النص الموجود حالياً حرفياً
///   =======
///   النص الجديد (فارغ = حذف)
///   >>>>>>> REPLACE
/// ويمكن تكرار الكتلة لعدة تعديلات في الملف نفسه. للإضافة: ضع سطر مرجعي في FIND وكرّره مع الإضافة في REPLACE.
class CodeSurgeon {
  CodeSurgeon._();

  static final RegExp header = RegExp(r'^[ \t]*###\s*(FILE|DELETE|PATCH):[ \t]*(.*?)[ \t]*$', multiLine: true);

  static final RegExp _block = RegExp(
    r'<<<<<<<[ \t]*FIND[ \t]*\r?\n([\s\S]*?)\r?\n=======[ \t]*\r?\n([\s\S]*?)\r?\n?>>>>>>>[ \t]*REPLACE',
  );

  /// أقسام PATCH في النص: المسار → كتل (find, replace). و[rest] هو النص بعد حذف تلك الأقسام.
  static ({Map<String, List<MapEntry<String, String>>> patches, String rest}) split(String raw) {
    final ms = header.allMatches(raw).toList();
    final patches = <String, List<MapEntry<String, String>>>{};
    if (ms.isEmpty) return (patches: patches, rest: raw);
    final rest = StringBuffer(raw.substring(0, ms.first.start));
    for (var i = 0; i < ms.length; i++) {
      final m = ms[i];
      final end = i + 1 < ms.length ? ms[i + 1].start : raw.length;
      final section = raw.substring(m.start, end);
      if (m.group(1) == 'PATCH') {
        final path = m.group(2)!.replaceAll('`', '').trim();
        final list = patches.putIfAbsent(path, () => []);
        for (final b in _block.allMatches(section)) {
          list.add(MapEntry(b.group(1)!, b.group(2)!));
        }
      } else {
        rest.write(section);
      }
    }
    return (patches: patches, rest: rest.toString());
  }

  /// يطبّق الكتل على [source] بالترتيب.
  static PatchResult apply(String source, List<MapEntry<String, String>> blocks) {
    var text = source;
    var applied = 0;
    final failed = <String>[];
    for (final b in blocks) {
      final find = b.key;
      final rep = b.value;
      if (find.trim().isEmpty) {
        failed.add('كتلة FIND فارغة');
        continue;
      }
      final i = text.indexOf(find);
      if (i >= 0) {
        text = text.replaceRange(i, i + find.length, rep);
        applied++;
        continue;
      }
      final r = _fuzzy(text, find, rep);
      if (r != null) {
        text = r;
        applied++;
      } else {
        final first = find.trim().split('\n').first.trim();
        failed.add('لم يُعثر على المقطع: ${first.length > 70 ? '${first.substring(0, 70)}…' : first}');
      }
    }
    return PatchResult(content: text, applied: applied, failed: failed);
  }

  /// مطابقة تتجاهل اختلاف المسافات البادئة/النهائية بين السطور.
  static String? _fuzzy(String text, String find, String rep) {
    final lines = text.split('\n');
    final want = find.split('\n').map((l) => l.trim()).toList();
    while (want.isNotEmpty && want.last.isEmpty) {
      want.removeLast();
    }
    while (want.isNotEmpty && want.first.isEmpty) {
      want.removeAt(0);
    }
    if (want.isEmpty) return null;
    for (var s = 0; s + want.length <= lines.length; s++) {
      var ok = true;
      for (var k = 0; k < want.length; k++) {
        if (lines[s + k].trim() != want[k]) {
          ok = false;
          break;
        }
      }
      if (!ok) continue;
      final indent = RegExp(r'^[ \t]*').firstMatch(lines[s])!.group(0)!;
      final repLines = rep.isEmpty ? <String>[] : rep.split('\n');
      // نحافظ على مسافة السطر الأول إن كان النص البديل بلا مسافة بادئة.
      final fixed = [
        for (var j = 0; j < repLines.length; j++)
          (j == 0 && !repLines[j].startsWith(RegExp(r'[ \t]')) && repLines[j].isNotEmpty) ? '$indent${repLines[j]}' : repLines[j],
      ];
      return [...lines.sublist(0, s), ...fixed, ...lines.sublist(s + want.length)].join('\n');
    }
    return null;
  }

  /// يطبّق رقعة على ملف مشروع. يرجع null إن لم يُطبَّق شيء.
  static ProjectFile? patchFile(ProjectFile f, List<MapEntry<String, String>> blocks, List<String> notes) {
    final r = apply(f.text, blocks);
    for (final x in r.failed) {
      notes.add('${f.path}: $x');
    }
    if (r.applied == 0) return null;
    return ProjectFile.text(f.path, r.content);
  }
}
