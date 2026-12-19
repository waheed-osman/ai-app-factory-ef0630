import 'dart:typed_data';

import '../core/errors.dart';
import '../models/app_settings.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../providers/factory_controller.dart';
import '../providers/projects_controller.dart';
import 'project_packager.dart';
import 'quota_ledger.dart';

/// «حزمة المهندس»: ملف ZIP واحد فيه كل ما يلزم لفحص المصنع ومشاريعه (بدون أي مفاتيح أو توكنات).
class EngineerPack {
  EngineerPack._();

  static const int _maxProjectBytes = 6 * 1024 * 1024;

  static String _d(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).toLocal().toString().substring(0, 19);

  static String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_\-؀-ۿ]+'), '_');

  static String report(AppSettings s, FactoryController f, List<ProjectMeta> projects) {
    final b = StringBuffer()
      ..writeln('=== حزمة المهندس — مصنع التطبيقات ===')
      ..writeln('وقت الإنشاء: ${DateTime.now().toLocal().toString().substring(0, 19)}')
      ..writeln()
      ..writeln('## الإعدادات (دون مفاتيح)')
      ..writeln('GitHub: ${s.githubReady ? 'مُعدّ (${s.githubTokens.length} حساب)' : 'غير مُعدّ'}')
      ..writeln('GitLab: ${s.gitlabReady ? 'مُعدّ' : 'غير مُعدّ'} — أولوية GitLab: ${s.preferGitLab}')
      ..writeln('CircleCI: ${s.circleReady ? 'مُعدّ' : 'غير مُعدّ'}')
      ..writeln('Netlify: ${s.netlifyReady ? 'مُعدّ' : 'غير مُعدّ'}')
      ..writeln('أدوات الذكاء الاصطناعي: ${s.profiles.length}')
      ..writeln();
    for (final p in s.profiles) {
      b.writeln('- ${p.name} / ${p.model} (${p.enabled ? 'مفعّلة' : 'معطّلة'})');
    }
    b
      ..writeln()
      ..writeln('## المزوّدون (المراقب)');
    final led = QuotaLedger.instance;
    b.writeln('المزوّدون المسموحون: ${s.allowedBuildersLabel}');
    for (final id in [for (final t in s.githubTokens) if (s.builderAllowed('github')) QuotaLedger.githubKey(t)] +
        [if (s.builderAllowed('gitlab')) 'gitlab', if (s.builderAllowed('circleci')) 'circleci', if (s.builderAllowed('pc')) 'pc', if (s.builderAllowed('codemagic')) 'codemagic']) {
      b.writeln('- $id: ${led.blockedReason(id) ?? 'متاح'} — استهلاك الشهر ${led.minutesThisMonth(id).toStringAsFixed(0)} د');
    }
    b
      ..writeln()
      ..writeln('## آخر أحداث المراقب');
    for (final e in led.events.take(40)) {
      b.writeln('[${_d(e.t)}] ${e.provider}: ${e.kind} — ${e.reason}${e.minutes > 0 ? ' (${e.minutes.toStringAsFixed(1)}د)' : ''}');
    }
    b
      ..writeln()
      ..writeln('## ${ErrorJournal.report()}')
      ..writeln('## المشاريع (${projects.length})');
    for (final m in projects) {
      b.writeln('- ${m.name} [${m.sourceLabel}] ${m.statusLabel} — ${m.fileCount} ملف، ${(m.totalBytes / 1024).toStringAsFixed(0)}KB'
          '${m.repoFullName != null ? ' — ${m.repoFullName}' : ''}${m.idea != null ? '\n    الفكرة: ${m.idea}' : ''}');
    }
    b
      ..writeln()
      ..writeln('## حالة المصنع الآن: ${f.stageMessage} — المشروع: ${f.projectName}')
      ..writeln('خطأ حالي: ${f.error ?? 'لا يوجد'}')
      ..writeln()
      ..writeln('## سجل آخر عملية (حتى 400 سطر)');
    final logs = f.logs;
    for (final l in logs.skip(logs.length > 400 ? logs.length - 400 : 0)) {
      b.writeln(l);
    }
    b
      ..writeln()
      ..writeln('## سجل أحداث البناء السابقة');
    for (final h in f.history.take(30)) {
      b.writeln('- ${h.name}: ${h.success ? 'نجح' : 'فشل'}${h.error != null ? ' — ${h.error}' : ''}');
    }
    return b.toString();
  }

  /// يبني الحزمة: REPORT.txt + projects/<اسم>/... لكل مشروع محفوظ.
  static Future<Uint8List> build({
    required AppSettings settings,
    required FactoryController factory,
    required ProjectsController projects,
    Set<String>? onlyIds,
  }) async {
    final out = <ProjectFile>[];
    final metas = projects.items;
    out.add(ProjectFile.text('REPORT.txt', report(settings, factory, metas)));
    for (final m in metas) {
      if (onlyIds != null && !onlyIds.contains(m.id)) continue;
      try {
        final files = await projects.loadFiles(m.id);
        final size = files.fold<int>(0, (a, f) => a + f.size);
        final dir = 'projects/${_safe(m.name)}_${m.id.length > 6 ? m.id.substring(0, 6) : m.id}';
        if (size > _maxProjectBytes) {
          // نستبعد الملفات الثنائية الكبيرة ونُبقي الأكواد والإعدادات.
          for (final f in files) {
            if (f.isEditableText) out.add(ProjectFile('$dir/${f.path}', f.bytes));
          }
          out.add(ProjectFile.text('$dir/_NOTE.txt', 'المشروع كبير ($size بايت)؛ أُدرجت الملفات النصية فقط.'));
        } else {
          for (final f in files) {
            out.add(ProjectFile('$dir/${f.path}', f.bytes));
          }
        }
      } catch (e) {
        out.add(ProjectFile.text('projects/${_safe(m.name)}_ERROR.txt', 'تعذّر تحميل ملفات المشروع: $e'));
      }
    }
    return ProjectPackager.zip(out);
  }
}
