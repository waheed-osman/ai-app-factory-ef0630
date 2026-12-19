import 'dart:typed_data';

import '../models/project_meta.dart';
import '../providers/projects_controller.dart';
import 'aistudio_import.dart';

/// إن كان الـ ZIP مشروع أندرويد Kotlin يحفظه في «مشروعاتي» (ويحدّث الموجود بنفس الاسم) ويرجع بياناته، وإلا null.
Future<ProjectMeta?> saveKotlinIfAny(ProjectsController projects, Uint8List bytes) async {
  AiStudioProject? kt;
  try {
    final k = await AiStudioImporter.inspectInBackground(bytes);
    if (k.kind == AiStudioKind.android) kt = k;
  } catch (_) {
    return null;
  }
  if (kt == null) return null;
  final now = DateTime.now();
  ProjectMeta? same;
  for (final m in projects.items) {
    if (m.source == 'kotlin' && m.name == kt.name) {
      same = m;
      break;
    }
  }
  final meta = same != null
      ? same.copyWith(updatedAt: now)
      : ProjectMeta(id: now.microsecondsSinceEpoch.toString(), name: kt.name, createdAt: now, updatedAt: now, source: 'kotlin');
  final saved = await projects.save(meta, kt.files);
  // الملفات الأصلية من AI Studio تُحفظ كأول «نسخة سليمة» يُرجع إليها عند الحاجة.
  try {
    await projects.saveGood(saved.id, kt.files);
  } catch (_) {}
  return saved;
}
