import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/errors.dart';
import 'file_exporter.dart';
import 'github_builder.dart';
import 'http_transport.dart';

/// سجل تطبيق جاهز: يُحفظ تلقائياً عند نجاح البناء ويمكن تنزيله مجدداً في أي وقت.
class VaultEntry {
  const VaultEntry({
    required this.id,
    required this.name,
    required this.fileBase,
    required this.target,
    required this.createdAt,
    this.repoFullName,
    this.runId,
    this.artifactId,
    this.sizeBytes = 0,
    this.localName,
    this.webUrl,
  });

  final String id;
  final String name;

  /// اسم الملف عند المشاركة (دون الامتداد).
  final String fileBase;

  /// apk | web
  final String target;
  final DateTime createdAt;
  final String? repoFullName;
  final int? runId;
  final int? artifactId;
  final int sizeBytes;

  /// اسم الملف المحفوظ محلياً (null إن لم يُحفظ بعد).
  final String? localName;
  final String? webUrl;

  bool get isApk => target == 'apk';
  bool get isAab => target == 'aab';
  bool get hasLocal => localName != null;
  String get ext => isApk ? 'apk' : (isAab ? 'aab' : 'zip');
  String get shareName => isApk ? '$fileBase.apk' : (isAab ? '$fileBase.aab' : '$fileBase-web.zip');

  VaultEntry copyWith({String? localName, int? sizeBytes}) => VaultEntry(
        id: id,
        name: name,
        fileBase: fileBase,
        target: target,
        createdAt: createdAt,
        repoFullName: repoFullName,
        runId: runId,
        artifactId: artifactId,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        localName: localName ?? this.localName,
        webUrl: webUrl,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'fileBase': fileBase,
        'target': target,
        'createdAt': createdAt.toIso8601String(),
        'repo': repoFullName,
        'runId': runId,
        'artifactId': artifactId,
        'size': sizeBytes,
        'local': localName,
        'webUrl': webUrl,
      };

  static VaultEntry fromJson(Map<String, dynamic> m) => VaultEntry(
        id: '${m['id']}',
        name: '${m['name'] ?? 'app'}',
        fileBase: '${m['fileBase'] ?? 'app'}',
        target: '${m['target'] ?? 'apk'}',
        createdAt: DateTime.tryParse('${m['createdAt']}') ?? DateTime.now(),
        repoFullName: m['repo'] as String?,
        runId: (m['runId'] as num?)?.toInt(),
        artifactId: (m['artifactId'] as num?)?.toInt(),
        sizeBytes: (m['size'] as num?)?.toInt() ?? 0,
        localName: m['local'] as String?,
        webUrl: m['webUrl'] as String?,
      );
}

/// خزنة التطبيقات: كل APK أو موقع اكتمل بناؤه يُحفظ على الجهاز ويظل متاحاً للتنزيل.
class BuildVault extends ChangeNotifier {
  BuildVault({Directory? root}) : _rootOverride = root;

  final Directory? _rootOverride;
  List<VaultEntry> _items = const [];
  bool loaded = false;

  List<VaultEntry> get items => _items;

  Future<Directory> _dir() async {
    final base = _rootOverride ?? await getApplicationDocumentsDirectory();
    final d = Directory(p.join(base.path, 'vault'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<File> _index() async => File(p.join((await _dir()).path, 'index.json'));

  Future<void> load() async {
    try {
      final f = await _index();
      if (await f.exists()) {
        final d = jsonDecode(await f.readAsString());
        if (d is List) {
          _items = [
            for (final m in d.whereType<Map>()) VaultEntry.fromJson(Map<String, dynamic>.from(m)),
          ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        }
      }
    } catch (_) {}
    loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final f = await _index();
      await f.writeAsString(jsonEncode([for (final e in _items) e.toJson()]), flush: true);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> add(VaultEntry e) async {
    _items = [e, ..._items.where((x) => x.id != e.id)];
    await _save();
  }

  Future<File?> fileOf(VaultEntry e) async {
    final n = e.localName;
    if (n == null) return null;
    final f = File(p.join((await _dir()).path, n));
    return await f.exists() ? f : null;
  }

  /// يحفظ بايتات الملف محلياً ويربطها بالسجل.
  Future<void> attachFile(String id, Uint8List bytes) async {
    final i = _items.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final e = _items[i];
    final name = '${e.id}.${e.ext}';
    await File(p.join((await _dir()).path, name)).writeAsBytes(bytes, flush: true);
    _items = List.of(_items)..[i] = e.copyWith(localName: name, sizeBytes: bytes.length);
    await _save();
  }

  Future<void> remove(String id) async {
    final i = _items.indexWhere((e) => e.id == id);
    if (i < 0) return;
    try {
      final f = await fileOf(_items[i]);
      if (f != null) await f.delete();
    } catch (_) {}
    _items = List.of(_items)..removeAt(i);
    await _save();
  }

  /// يضمن وجود نسخة محلية: يستعملها إن وُجدت، وإلا ينزّلها من GitHub (جرّب كل الحسابات).
  Future<Uint8List> bytesOf(VaultEntry e, List<String> tokens) async {
    final f = await fileOf(e);
    if (f != null) return f.readAsBytes();
    final full = e.repoFullName;
    final aid = e.artifactId;
    if (full == null || aid == null || !full.contains('/')) {
      throw const FactoryException('لا توجد نسخة محفوظة ولا بيانات لتنزيلها من GitHub. أعد بناء التطبيق.');
    }
    final parts = full.split('/');
    final repo = RepoRef(owner: parts[0], name: parts[1], branch: 'main', htmlUrl: 'https://github.com/$full');
    Object? last;
    for (final t in (tokens.isEmpty ? const [''] : tokens)) {
      final transport = HttpTransport();
      try {
        final zip = await GitHubBuilder(token: t, transport: transport).downloadArtifact(repo, aid);
        final bytes = e.isApk ? FileExporter.extractApk(zip) : (e.isAab ? FileExporter.extractFile(zip, 'aab') : zip);
        await attachFile(e.id, bytes);
        return bytes;
      } catch (err) {
        last = err;
      } finally {
        transport.close();
      }
    }
    final msg = last == null ? '' : friendlyError(last);
    throw FactoryException(
      'تعذر التنزيل من GitHub (قد تكون صلاحية الملف انتهت بعد 90 يوماً، أو المستودع حُذف). $msg\nأعد بناء التطبيق من «مشروعاتي».',
    );
  }

  Future<void> share(VaultEntry e, List<String> tokens) async {
    final bytes = await bytesOf(e, tokens);
    await FileExporter.shareFile(e.shareName, bytes);
  }
}
