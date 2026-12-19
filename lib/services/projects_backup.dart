import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../providers/projects_controller.dart';

/// نتيجة الاستيراد.
class BackupImportResult {
  BackupImportResult(this.added, this.updated, this.skipped);
  final int added;
  final int updated;
  final int skipped;
}

/// تصدير/استيراد كل المشروعات في ملف ZIP واحد (بدون أي مفاتيح أو إعدادات).
class ProjectsBackup {
  ProjectsBackup._();

  static const String marker = 'factory_backup.json';

  static Future<Uint8List> exportAll(ProjectsController c) async {
    final archive = Archive();
    final head = utf8.encode(jsonEncode({'kind': 'app_factory_backup', 'version': 1, 'count': c.items.length}));
    archive.addFile(ArchiveFile(marker, head.length, head));
    for (final m in List<ProjectMeta>.from(c.items)) {
      final meta = utf8.encode(jsonEncode(m.toJson()));
      archive.addFile(ArchiveFile('projects/${m.id}/meta.json', meta.length, meta));
      final files = await c.loadFiles(m.id);
      for (final f in files) {
        archive.addFile(ArchiveFile('projects/${m.id}/files/${f.path}', f.size, f.bytes));
      }
    }
    final raw = ZipEncoder().encode(archive);
    return Uint8List.fromList(raw ?? const <int>[]);
  }

  /// يرجع null لو الملف ليس نسخة احتياطية من المصنع.
  static Future<BackupImportResult?> importAll(ProjectsController c, Uint8List bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    if (archive.findFile(marker) == null) return null;
    final metas = <String, ProjectMeta>{};
    final files = <String, List<ProjectFile>>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final c0 = f.content;
      if (c0 is! List<int>) continue;
      final parts = f.name.split('/');
      if (parts.length < 3 || parts[0] != 'projects') continue;
      final id = parts[1];
      if (parts[2] == 'meta.json' && parts.length == 3) {
        try {
          metas[id] = ProjectMeta.fromJson(jsonDecode(utf8.decode(c0)) as Map<String, dynamic>);
        } catch (_) {}
      } else if (parts[2] == 'files' && parts.length > 3) {
        files.putIfAbsent(id, () => []).add(ProjectFile(parts.sublist(3).join('/'), Uint8List.fromList(c0)));
      }
    }
    var added = 0, updated = 0, skipped = 0;
    for (final e in metas.entries) {
      final incoming = e.value;
      final existing = c.byId(incoming.id);
      if (existing != null && !incoming.updatedAt.isAfter(existing.updatedAt)) {
        skipped++;
        continue;
      }
      await c.save(incoming, files[e.key] ?? const <ProjectFile>[]);
      if (existing == null) {
        added++;
      } else {
        updated++;
      }
    }
    return BackupImportResult(added, updated, skipped);
  }
}
