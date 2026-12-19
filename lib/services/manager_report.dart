/// لقطة مبسّطة لحالة المصنع من الداخل، يبني منها المدير الذكي تقريره (بدون اعتماد على الواجهة).
class BuildLine {
  const BuildLine({required this.label, required this.status, required this.attempt, this.note, this.url});

  final String label;
  final String status;
  final int attempt;
  final String? note;
  final String? url;
}

class ToolLine {
  const ToolLine({
    required this.name,
    required this.model,
    required this.enabled,
    required this.ok,
    required this.fail,
    required this.avgSeconds,
    required this.cooldownSeconds,
    this.lastError,
  });

  final String name;
  final String model;
  final bool enabled;
  final int ok;
  final int fail;
  final double avgSeconds;
  final int cooldownSeconds;
  final String? lastError;
}

class HistoryLine {
  const HistoryLine({required this.name, required this.success, this.error});

  final String name;
  final bool success;
  final String? error;
}

class FactorySnapshot {
  const FactorySnapshot({
    required this.working,
    required this.phase,
    required this.stageMessage,
    required this.projectName,
    required this.targetLabel,
    required this.builds,
    required this.error,
    required this.logs,
    required this.queue,
    required this.history,
    required this.tools,
    required this.githubAccounts,
    required this.netlify,
    required this.projectsCount,
    required this.lessonsCount,
  });

  final bool working;

  /// idle | working | success | failure
  final String phase;
  final String stageMessage;
  final String projectName;
  final String targetLabel;
  final List<BuildLine> builds;
  final String? error;
  final List<String> logs;
  final List<String> queue;
  final List<HistoryLine> history;
  final List<ToolLine> tools;
  final int githubAccounts;
  final bool netlify;
  final int projectsCount;
  final int lessonsCount;
}

class ManagerReport {
  ManagerReport._();

  static const String causeMark = '⚠ سبب الفشل:';

  /// الأسباب التي رصدها خط الإنتاج أثناء التشغيل (سطر لكل فشل).
  static List<String> causes(FactorySnapshot s) => [
        for (final l in s.logs)
          if (l.startsWith(causeMark)) l.substring(causeMark.length).trim(),
      ];

  /// الأحداث المهمة فقط (مراحل، أخطاء، تبديل حسابات، دروس).
  static List<String> keyEvents(List<String> logs, {int max = 25}) {
    final out = <String>[
      for (final l in logs)
        if (l.startsWith('▶') ||
            l.startsWith('✖') ||
            l.startsWith('⚠') ||
            l.startsWith('🔁') ||
            l.startsWith('🧠') ||
            l.startsWith('■') ||
            l.contains('فشل') ||
            l.contains('نجح'))
          l,
    ];
    return out.length > max ? out.sublist(out.length - max) : out;
  }

  static String phaseLabel(FactorySnapshot s) {
    switch (s.phase) {
      case 'working':
        return 'يعمل الآن';
      case 'success':
        return 'انتهى بنجاح';
      case 'failure':
        return 'فشل';
      default:
        return 'جاهز (لا مشروع جارٍ)';
    }
  }

  /// تقرير عربي كامل يُعرض ويُنسخ (لا يحتاج ذكاءً اصطناعياً).
  static String text(FactorySnapshot s) {
    final b = StringBuffer();
    b.writeln('📊 حالة المصنع: ${phaseLabel(s)}');
    if (s.phase != 'idle') {
      b.writeln('المشروع: ${s.projectName} • الهدف: ${s.targetLabel}');
      if (s.stageMessage.isNotEmpty) b.writeln('المرحلة: ${s.stageMessage}');
    }
    if (s.builds.isNotEmpty) {
      b.writeln('\nالبناء:');
      for (final x in s.builds) {
        b.writeln('• ${x.label}: ${x.status} (محاولة ${x.attempt})${x.note == null ? '' : ' — ${x.note}'}');
      }
    }
    if (s.error != null && s.phase == 'failure') {
      b.writeln('\nنتيجة الفشل: ${s.error}');
    }
    final c = causes(s);
    if (c.isNotEmpty) {
      b.writeln('\nأسباب الفشل المرصودة:');
      for (final x in c.take(6)) {
        b.writeln('• $x');
      }
    }
    if (s.queue.isNotEmpty) {
      b.writeln('\nالطابور (${s.queue.length}): ${s.queue.join(' ، ')}');
    }
    if (s.history.isNotEmpty) {
      b.writeln('\nآخر المشاريع المنتهية:');
      for (final h in s.history.take(5)) {
        b.writeln('• ${h.name}: ${h.success ? 'نجح ✔' : 'فشل ✖${h.error == null ? '' : ' — ${h.error!.split('\n').first}'}'}');
      }
    }
    b.writeln('\nالنظام من الداخل:');
    b.writeln('• حسابات GitHub: ${s.githubAccounts} • Netlify: ${s.netlify ? 'مفعّل' : 'غير مفعّل'} • مشاريع محفوظة: ${s.projectsCount} • دروس متعلَّمة: ${s.lessonsCount}');
    for (final t in s.tools) {
      final state = !t.enabled
          ? 'معطّلة'
          : t.cooldownSeconds > 0
              ? 'موقوفة مؤقتاً ${t.cooldownSeconds}ث'
              : 'جاهزة';
      final perf = (t.ok + t.fail) == 0 ? 'لم تُستخدم' : 'نجاح ${t.ok} / فشل ${t.fail} • ${t.avgSeconds.toStringAsFixed(1)}ث';
      b.writeln('• ${t.name} (${t.model}) — $state — $perf${t.lastError == null ? '' : ' — آخر خطأ: ${_cut(t.lastError!, 80)}'}');
    }
    return b.toString().trimRight();
  }

  /// سياق يُرسل للذكاء الاصطناعي مع سؤال المستخدم.
  static String contextForAi(FactorySnapshot s, {String lessons = ''}) {
    final b = StringBuffer(text(s));
    final ev = keyEvents(s.logs, max: 30);
    if (ev.isNotEmpty) {
      b.writeln('\n\nآخر الأحداث:');
      for (final e in ev) {
        b.writeln(_cut(e, 260));
      }
    }
    if (lessons.trim().isNotEmpty) {
      b.writeln('\n\nالدروس المسجّلة:\n${lessons.trim()}');
    }
    return b.toString();
  }

  static String _cut(String s, int n) => s.length > n ? '${s.substring(0, n)}…' : s;
}
