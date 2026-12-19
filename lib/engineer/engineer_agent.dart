import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors.dart';
import '../models/project_file.dart';
import '../models/project_meta.dart';
import '../services/code_lint.dart';
import '../services/llm_client.dart';
import '../services/project_validator.dart';
import 'engineer_host.dart';

/// حالة اقتراح تعديل.
enum ChangeStatus { pending, applied, rejected, reverted }

/// تعديل يقترحه «المهندس» وينتظر موافقتك.
class EngineerChange {
  EngineerChange({
    required this.id,
    required this.path,
    required this.why,
    this.find,
    this.replace,
    this.newContent,
  });

  final int id;
  final String path;
  final String why;

  /// تعديل جزئي: النص القديم (يجب أن يرد مرة واحدة) → الجديد.
  final String? find;
  final String? replace;

  /// ملف كامل جديد أو استبدال كامل.
  final String? newContent;

  ChangeStatus status = ChangeStatus.pending;
  String note = '';

  bool get isWholeFile => newContent != null;
}

/// مرفق يرسله المستخدم (صورة مُحلَّلة أو ملف نصي/سجل).
class EngineerAttachment {
  EngineerAttachment({required this.name, required this.isImage, required this.text, this.bytes});

  final String name;
  final bool isImage;

  /// وصف الصورة (من نموذج الرؤية) أو محتوى الملف النصي.
  final String text;
  final Uint8List? bytes;
}

enum ActionKind { newProject, build }

/// إجراء كبير يقترحه «المهندس» (توليد مشروع / بناء) وينتظر ضغطة موافقة.
class EngineerAction {
  EngineerAction({required this.id, required this.kind, required this.title, this.idea = '', this.projectName = ''});

  final int id;
  final ActionKind kind;
  final String title;
  final String idea;
  final String projectName;
  ChangeStatus status = ChangeStatus.pending;
  String note = '';
  String? url;
  Uint8List? apk;
}

class EngineerMessage {
  EngineerMessage({
    required this.fromUser,
    required this.text,
    this.changes = const [],
    this.steps = const [],
    this.actions = const [],
    this.attachments = const [],
  });

  final bool fromUser;
  final String text;
  final List<EngineerChange> changes;
  final List<EngineerAction> actions;
  final List<EngineerAttachment> attachments;

  /// ما قام به «المهندس» أثناء الفحص (قراءة/بحث/فحص).
  final List<String> steps;
}

/// «المهندس»: مساعد عام (شات حر) يقرأ المشاريع ويعدّلها بموافقتك، ويولّد مشاريع من أفكار، ويتابع البناء. مشترك بين المصنع والتطبيق المستقل.
class EngineerController extends ChangeNotifier {
  EngineerController({required this.host, required this.client});

  final EngineerHost host;

  /// عميل النموذج (عادة `router.forRole(AiRole.fix)`).
  final LlmClient client;

  ProjectMeta? meta;
  Map<String, ProjectFile> _files = {};
  Map<String, ProjectFile?> _backups = {};
  final List<EngineerMessage> messages = [];
  int _nextId = 1;
  bool busy = false;

  /// ذاكرة عمل «المهندس»: الهدف الحالي والتقدّم والخطوة التالية (تُحفظ وتُمرَّر في كل رسالة).
  String workNotes = '';
  String _lastRequest = '';
  static const int _maxRounds = 10;
  String status = '';
  bool _cancel = false;
  CancelToken? _cancelToken;

  String get projectName => meta?.name ?? '';

  List<ProjectFile> get files => _files.values.toList()..sort((a, b) => a.path.compareTo(b.path));

  /// عدد الملفات التي عُدّلت منذ فتح الجلسة.
  int get touched => _backups.length;

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// يفتح آخر مشروع كان المهندس يعمل عليه (مع محادثته) أو يستعيد المحادثة العامة، حتى لا تبدأ المحادثة من الصفر.
  Future<void> restoreLast() async {
    try {
      final p = await SharedPreferences.getInstance();
      final id = p.getString('engineer_last_project');
      final m = (id == null || id.isEmpty) ? null : host.find(id);
      if (m != null) {
        await openProject(m);
        return;
      }
    } catch (_) {}
    await restoreChat();
  }

  void cancel() {
    _cancel = true;
    _cancelToken?.cancel();
  }

  /// يفتح مشروعاً محفوظاً كمشروع حالي.
  Future<void> openProject(ProjectMeta m) async {
    final fs = await host.load(m.id);
    meta = m;
    _buildFails = 0;
    _files = {for (final f in fs) f.path: f};
    _backups = {};
    messages.clear();
    await restoreChat();
    notifyListeners();
  }

  String get _chatKey => 'engineer_chat_${meta?.id ?? 'general'}';

  Future<void> _saveChat() async {
    try {
      final recent = messages.length > 40 ? messages.sublist(messages.length - 40) : messages;
      final data = [
        for (final m in recent) {'u': m.fromUser, 't': m.text.length > 2000 ? m.text.substring(0, 2000) : m.text},
      ];
      final p = await SharedPreferences.getInstance();
      await p.setString(_chatKey, jsonEncode(data));
      await p.setString('${_chatKey}_notes', jsonEncode({'notes': workNotes, 'last': _lastRequest, 'project': meta?.name ?? ''}));
      if (meta != null) await p.setString('engineer_last_project', meta!.id);
    } catch (_) {}
  }

  /// يستعيد المحادثة المحفوظة (نص فقط) حتى لا ينسى المهندس ما دار بينكما.
  Future<void> restoreChat() async {
    try {
      final p = await SharedPreferences.getInstance();
      final nr = p.getString('${_chatKey}_notes');
      if (nr != null) {
        final n = jsonDecode(nr);
        if (n is Map) {
          workNotes = '${n['notes'] ?? ''}';
          _lastRequest = '${n['last'] ?? ''}';
        }
      }
      final raw = p.getString(_chatKey);
      if (raw == null) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      messages
        ..clear()
        ..addAll([
          for (final e in list.whereType<Map>()) EngineerMessage(fromUser: e['u'] == true, text: '${e['t']}'),
        ]);
      notifyListeners();
    } catch (_) {}
  }

  void closeProject() {
    SharedPreferences.getInstance().then((p) => p.remove('engineer_last_project')).catchError((_) => false);
    meta = null;
    _files = {};
    _backups = {};
    messages.clear();
    restoreChat();
    notifyListeners();
  }

  // ------------------------------------------------------------------ system

  static const String _system = '''
You are "المهندس", a general-purpose AI engineer assistant (like a chat assistant with coding tools) helping a NON-technical Egyptian user.
You can chat freely about anything related to apps/Flutter/ideas/errors. You may also work on projects stored in the app.
Reply in simple Egyptian Arabic in the "say" field. You MUST answer with a single JSON object and nothing else:
{"say":"message to the user","actions":[ ... ]}
For pure conversation return "actions":[].
Tools (each action is an object with "tool"):
- {"tool":"note","text":"short memory: current goal, what is done, what is next"}   save your WORK NOTES (replaces old notes; max 1500 chars)
- {"tool":"projects"}                               list saved projects (id, name, status)
- {"tool":"open","name":"project name or id"}       open a saved project as the CURRENT project
- {"tool":"list"}                                   list current project files
- {"tool":"read","path":"lib/x.dart","from":1,"to":120}   read lines (max 150 per call)
- {"tool":"search","query":"text"}                  find text in current project (max 20 hits)
- {"tool":"check"}                                  run the local static checker
- {"tool":"edit","path":"lib/x.dart","find":"exact old text","replace":"new text","why":"reason"}
- {"tool":"write","path":"lib/new.dart","content":"full file","why":"reason"}  NEW small files only
- {"tool":"new_project","name":"short name","idea":"detailed Arabic/English spec"}  generate a whole new Flutter project from an idea (user must tap approve)
- {"tool":"build"}                                  build the APK for the current project (on the user's own PC lab if connected, otherwise cloud CI) (user must tap approve). The log of a failure comes back to you automatically as a new message: then diagnose and propose edits, and propose build again.
Rules:
00. Be proactive and finish the job: do not stop after one step when more is needed; chain tools (open, read, search, check, edit, build) until the goal is met or you need the user's approval. Whenever you start or advance a task, call the note tool so you remember the goal, progress and next step in later messages. When the user says «كمّل» or «والنتيجة؟», read WORK NOTES and FACTORY STATE and continue from there instead of asking again. Follow production: compare FACTORY STATE (stage, errors, build status) with your notes and report what changed; if a build failed, diagnose from the log lines and propose the fix.
0. You live INSIDE the app factory. FACTORY STATE (when given) shows the project currently being built, its stage, errors and last log lines. Use it before saying you don't know. If the user asks about a project being built, check FACTORY STATE and the saved projects list first.
1. Investigate first (projects/open/list/read/search/check), then propose. Tool results come back to you; up to 10 rounds.
2. "edit.find" must be copied EXACTLY from a file you read and occur ONCE. Keep edits small. Never rewrite a whole existing file.
3. Never invent files, packages or APIs. If unsure, read more or say so honestly.
4. Never touch signing keys, tool/factory.keystore, or CI files (.github/, .circleci/, ci/).
5. User attachments appear under ATTACHMENTS: images are given as a text description produced by a vision model; files as text. Use them.
6. For new_project, write a rich idea: purpose, screens, features, RTL Arabic UI, data kept locally. If the user attached screenshots, include their description in the idea.
7. When you have nothing more to do, return actions:[] with your final explanation in "say". The user approves each edit/build; explain WHY briefly. Never claim code was compiled or tested before a real build succeeded.
''';

  // --------------------------------------------------------------------- run

  /// يرسل رسالة المستخدم ويشغّل حلقة الفحص (حتى 10 جولات).
  Future<void> send(String text, {List<EngineerAttachment> attachments = const [], String? shown}) async {
    final q = text.trim();
    if ((q.isEmpty && attachments.isEmpty) || busy) return;
    messages.add(EngineerMessage(fromUser: true, text: shown ?? q, attachments: attachments));
    final prevReq = _lastRequest;
    busy = true;
    _cancel = false;
    status = 'المهندس يفحص...';
    notifyListeners();

    final steps = <String>[];
    final proposals = <EngineerChange>[];
    final acts = <EngineerAction>[];
    final scratch = StringBuffer();
    var say = '';
    try {
      for (var round = 0; round < _maxRounds; round++) {
        if (_cancel) throw const CancelledException();
        final raw = await client.complete(system: _system, user: _userPrompt(q, scratch.toString(), round));
        final parsed = _parse(raw);
        if (parsed == null) {
          say = raw.trim();
          break;
        }
        say = (parsed['say'] ?? '').toString().trim().isEmpty ? say : parsed['say'].toString().trim();
        final actions = parsed['actions'];
        if (actions is! List || actions.isEmpty) break;
        final obs = StringBuffer();
        var observed = false;
        _pendingOpen = null;
        for (final a in actions.whereType<Map>()) {
          final tool = '${a['tool']}';
          if (tool == 'new_project' || tool == 'build') {
            final r = _proposeAction(tool, Map<String, dynamic>.from(a), acts);
            obs.writeln('[$tool] $r');
            steps.add(r.startsWith('OK') ? (tool == 'build' ? '🏗️ اقترح بناء' : '🆕 اقترح مشروع جديد') : '⚠️ $r');
            observed = true;
          } else if (tool == 'edit' || tool == 'write') {
            final r = _propose(Map<String, dynamic>.from(a), proposals);
            obs.writeln('[$tool ${a['path']}] $r');
            steps.add(r.startsWith('OK') ? '✏️ اقترح تعديل ${a['path']}' : '⚠️ تعديل مرفوض تلقائياً: ${a['path']}');
            observed = true;
          } else {
            final r = _readTool(tool, Map<String, dynamic>.from(a));
            obs.writeln('[$tool${a['path'] != null ? ' ${a['path']}' : ''}${a['query'] != null ? ' "${a['query']}"' : ''}]\n$r');
            steps.add(_stepLabel(tool, a));
            observed = true;
          }
        }
        if (_pendingOpen != null) {
          await openProject(_pendingOpen!);
          obs.writeln('[project opened] ${_files.length} files');
        }
        status = steps.isEmpty ? status : steps.last;
        notifyListeners();
        if (!observed) break;
        scratch.writeln('--- round ${round + 1} results ---');
        scratch.writeln(_clip(obs.toString(), 5000));
        if ((proposals.isNotEmpty || acts.isNotEmpty) && round >= 1 && actions.every((a) => a is Map && (a['tool'] == 'edit' || a['tool'] == 'write' || a['tool'] == 'build' || a['tool'] == 'new_project'))) {
          // اقترح ولم يبقَ ما يفحصه: نُنهي بعد جولة تأكيد واحدة.
          break;
        }
      }
      if (proposals.isEmpty &&
          acts.isEmpty &&
          RegExp(r'ضفت|أضفت|اضفت|عدلت|عدّلت|أنشأت|انشأت|اتضاف|تمت إضافة|تم تعديل|تم إضافة|حدّثت|حدثت').hasMatch(say)) {
        say = '$say\n\n⚠️ تنبيه: مفيش أي تعديل فعلي اتجهّز في الرد ده، فالكلام اللي فوق مش متنفّذ. قولّي «نفّذ» وهجهّز التعديل كبطاقة تقدر توافق عليها.';
      }
      final claimsBuild = RegExp(r'(بدأت|بدأ|بدء|جاري|جارٍ|شغّال|شغال|اشتغل|أطلقت|اطلقت|ابتدى).{0,20}(البناء|بناء|build)|(البناء|بناء).{0,15}(بدأ|شغّال|شغال|جاري|جارٍ|اشتغل)', caseSensitive: false).hasMatch(say);
      if (claimsBuild && !acts.any((a) => a.kind == ActionKind.build)) {
        say = '$say\n\n⚠️ تنبيه: مفيش بناء بدأ فعلاً. البناء بيبدأ بس لما أجهّز بطاقة «بناء» وانت توافق عليها. قولّي «ابنِ» وهجهّزها.';
      } else if (acts.any((a) => a.kind == ActionKind.build && a.status == ChangeStatus.pending)) {
        say = '$say\n\n⏳ البناء لسه ما بدأش: هيبدأ لما تضغط «موافقة» على بطاقة البناء تحت.';
      }
      if (say.isEmpty) say = proposals.isEmpty && acts.isEmpty ? 'لم أجد ما أقترحه. وضّح لي المطلوب أكثر.' : 'جهّزت لك ${proposals.length} تعديل للمراجعة.';
      messages.add(EngineerMessage(fromUser: false, text: say, changes: proposals, actions: acts, steps: steps));
      _lastRequest = q.isEmpty ? prevReq : q;
    } on CancelledException {
      messages.add(EngineerMessage(fromUser: false, text: 'تم الإيقاف.', changes: proposals, actions: acts, steps: steps));
    } catch (e) {
      messages.add(EngineerMessage(
        fromUser: false,
        text: '⛔ تعذّر الاتصال بالنموذج:\n${friendlyError(e)}',
        changes: proposals,
        actions: acts,
        steps: steps,
      ));
    } finally {
      busy = false;
      status = '';
      notifyListeners();
      await _saveChat();
    }
  }

  String _userPrompt(String task, String scratch, int round) {
    final b = StringBuffer();
    if (meta == null) {
      b.writeln('CURRENT PROJECT: none (use projects/open to pick one, or new_project)');
    } else {
      b
        ..writeln('CURRENT PROJECT: ${meta!.name} (${_files.length} files, repo: ${meta!.repoFullName ?? 'none yet'})')
        ..writeln('Important files: ${_files.keys.where((p) => p == 'pubspec.yaml' || p == 'lib/main.dart').join(', ')}');
    }
    if (workNotes.trim().isNotEmpty) b.writeln('\nWORK NOTES (your own memory from earlier; keep them current with the note tool):\n${_clip(workNotes, 1500)}');
    if (_lastRequest.isNotEmpty) b.writeln('LAST USER REQUEST BEFORE THIS ONE: ${_clip(_lastRequest, 300)}');
    final fc = host.factoryContext;
    if (fc != null) {
      String t = '';
      try {
        t = fc();
      } catch (_) {}
      if (t.trim().isNotEmpty) b.writeln('\nFACTORY STATE (live, from the app factory you live inside; the user may refer to the project being built or its failure — use this, do not ask them to repeat it):\n${_clip(t, 3500)}');
    }
    final hist = messages.length > 1 ? messages.sublist(0, messages.length - 1) : const <EngineerMessage>[];
    final recent = hist.length > 14 ? hist.sublist(hist.length - 14) : hist;
    if (recent.isNotEmpty) {
      b.writeln('\nConversation so far:');
      for (final m in recent) {
        b.writeln('${m.fromUser ? 'USER' : 'YOU'}: ${_clip(m.text, 350)}');
        for (final c in m.changes) {
          b.writeln('  (change ${c.path}: ${c.status.name})');
        }
        for (final c in m.actions) {
          b.writeln('  (action ${c.kind.name}: ${c.status.name}${c.note.isEmpty ? '' : ' - ${_clip(c.note, 200)}'})');
        }
      }
    }
    final last = messages.isEmpty ? null : messages.last;
    if (last != null && last.fromUser && last.attachments.isNotEmpty) {
      b.writeln('\nATTACHMENTS:');
      for (final a in last.attachments) {
        b.writeln('--- ${a.isImage ? 'IMAGE (described by vision model)' : 'FILE'}: ${a.name} ---');
        b.writeln(_clip(a.text, 6000));
      }
    }
    b.writeln('\nUSER REQUEST: $task');
    if (scratch.isNotEmpty) b.writeln('\nTool results so far:\n${_clip(scratch, 8000)}');
    if (round == _maxRounds - 1) b.writeln('\nThis is your last round: give the final answer now.');
    return _clip(b.toString(), 16000);
  }

  String _stepLabel(String tool, Map a) {
    switch (tool) {
      case 'list':
        return '📂 عرض الملفات';
      case 'read':
        return '📖 قراءة ${a['path']}';
      case 'search':
        return '🔎 بحث عن «${a['query']}»';
      case 'check':
        return '🧪 فحص المشروع';
      case 'projects':
        return '🗂️ عرض المشاريع';
      case 'open':
        return '📂 فتح ${a['name']}';
    }
    return '❔ $tool';
  }

  // ------------------------------------------------------------------- tools

  String _readTool(String tool, Map<String, dynamic> a) {
    switch (tool) {
      case 'note':
        final t = '${a['text'] ?? ''}'.trim();
        workNotes = t.length > 1500 ? t.substring(0, 1500) : t;
        return 'OK notes saved';
      case 'projects':
        final l = host.list;
        if (l.isEmpty) return 'no saved projects';
        return l.map((m) => '${m.id} | ${m.name} | ${m.fileCount} files | status ${m.lastStatus}').join('\n');
      case 'open':
        final m = host.find('${a['name'] ?? a['id'] ?? ''}');
        if (m == null) return 'ERROR: no such project. Use projects to see names.';
        _pendingOpen = m;
        return 'OK opening "${m.name}" (files will be visible next round)';
      case 'list':
        if (_files.isEmpty) return 'ERROR: no project open';
        final fs = files;
        final shown = fs.take(150).map((f) => '${f.path} (${f.size}B)').join('\n');
        return fs.length > 150 ? '$shown\n... +${fs.length - 150} more' : shown;
      case 'read':
        return _read('${a['path'] ?? ''}', _int(a['from']), _int(a['to']));
      case 'search':
        return _search('${a['query'] ?? ''}');
      case 'check':
        return _check();
    }
    return 'ERROR: unknown tool "$tool"';
  }

  static int? _int(Object? v) => v is int ? v : int.tryParse('${v ?? ''}');

  ProjectMeta? _pendingOpen;

  /// عدد مرات فشل البناء المتتالية على المشروع الحالي (بعد 3 نتوقف ونعترف).
  int _buildFails = 0;

  String _read(String path, int? from, int? to) {
    if (_files.isEmpty) return 'ERROR: no project open';
    final f = _files[path];
    if (f == null) {
      final near = _files.keys.where((p) => p.split('/').last == path.split('/').last).take(3).toList();
      return 'ERROR: no such file.${near.isEmpty ? '' : ' Did you mean: ${near.join(', ')}'}';
    }
    if (!f.isEditableText) return 'ERROR: binary or too large (${f.size}B).';
    final lines = f.text.split('\n');
    final start = ((from ?? 1) - 1).clamp(0, lines.length);
    final end = (to ?? (start + 150)).clamp(start, lines.length);
    final cap = (end - start) > 150 ? start + 150 : end;
    final out = StringBuffer('${lines.length} lines total; showing ${start + 1}-$cap\n');
    for (var i = start; i < cap; i++) {
      out.writeln('${i + 1}| ${lines[i]}');
    }
    return _clip(out.toString(), 8000);
  }

  String _search(String q) {
    if (q.trim().isEmpty) return 'ERROR: empty query';
    final hits = <String>[];
    for (final f in files) {
      if (!f.isEditableText) continue;
      final lines = f.text.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains(q)) {
          hits.add('${f.path}:${i + 1}: ${_clip(lines[i].trim(), 160)}');
          if (hits.length >= 20) return '${hits.join('\n')}\n(first 20 hits)';
        }
      }
    }
    return hits.isEmpty ? 'no matches' : hits.join('\n');
  }

  String _check() {
    final list = files;
    final v = ProjectValidator.validate(list);
    final out = StringBuffer();
    for (final e in v.fatal) {
      out.writeln('FATAL: $e');
    }
    for (final e in v.issues.take(15)) {
      out.writeln('ISSUE: $e');
    }
    final deep = CodeLint.deep(list);
    for (final f in deep.take(15)) {
      out.writeln('${f.kindLabel}: ${f.file}: ${f.message}');
    }
    if (v.warnings.isNotEmpty) out.writeln('warnings: ${v.warnings.length} (deprecated APIs etc.)');
    return out.isEmpty ? 'no problems found by the local checker (this is NOT a compile)' : out.toString();
  }

  /// يتحقق من الاقتراح فوراً ليتمكن النموذج من تصحيحه.
  String _propose(Map<String, dynamic> a, List<EngineerChange> out) {
    final path = '${a['path'] ?? ''}'.trim();
    final why = '${a['why'] ?? ''}'.trim();
    if (path.isEmpty || path.startsWith('/') || path.contains('..')) return 'ERROR: bad path';
    final lower = path.toLowerCase();
    if (lower.endsWith('.keystore') || lower.startsWith('.github/') || lower.startsWith('.circleci/') || lower.startsWith('ci/')) {
      return 'ERROR: this file is protected';
    }
    if (meta == null) return 'ERROR: no project open';
    if ('${a['tool']}' == 'write') {
      final c = a['content'];
      if (c is! String || c.trim().isEmpty) return 'ERROR: empty content';
      if (_files.containsKey(path)) return 'ERROR: file exists; use edit with find/replace instead';
      if (c.length > 20000) return 'ERROR: new file too large';
      out.add(EngineerChange(id: _nextId++, path: path, why: why, newContent: c));
      return 'OK queued (new file)';
    }
    if (meta == null) return 'ERROR: no project open';
    final f = _files[path];
    if (f == null) return 'ERROR: no such file';
    final find = a['find'];
    final rep = a['replace'];
    if (find is! String || find.isEmpty || rep is! String) return 'ERROR: need find and replace strings';
    final text = _currentText(path, out);
    final n = _count(text, find);
    if (n == 0) return 'ERROR: "find" text not found. Read the file again and copy exactly.';
    if (n > 1) return 'ERROR: "find" occurs $n times; include more surrounding text to make it unique.';
    if (rep.length > 6000) return 'ERROR: replacement too large; make smaller edits.';
    out.add(EngineerChange(id: _nextId++, path: path, why: why, find: find, replace: rep));
    return 'OK queued';
  }

  String _proposeAction(String tool, Map<String, dynamic> a, List<EngineerAction> out) {
    if (tool == 'build') {
      if (meta == null) return 'ERROR: no project open';
      if (!host.canBuild) return 'ERROR: no build provider is set in Settings (PC lab, or GitHub+CircleCI tokens); tell the user.';
      if (_buildFails >= 3) {
        return 'ERROR: 3 builds in a row failed. STOP proposing builds. Tell the user honestly that you could not fix it, summarise the remaining error, and suggest sending the project ZIP + build log to Claude for help.';
      }
      out.add(EngineerAction(id: _nextId++, kind: ActionKind.build, title: 'بناء APK لمشروع «${meta!.name}»'));
      return 'OK queued; waiting for user approval';
    }
    final idea = '${a['idea'] ?? ''}'.trim();
    if (idea.length < 15) return 'ERROR: idea too short';
    final name = '${a['name'] ?? ''}'.trim();
    out.add(EngineerAction(
      id: _nextId++,
      kind: ActionKind.newProject,
      title: 'توليد مشروع جديد: ${name.isEmpty ? 'تطبيق' : name}',
      idea: idea,
      projectName: name.isEmpty ? 'تطبيق جديد' : name,
    ));
    return 'OK queued; waiting for user approval';
  }

  /// ينفّذ إجراءً وافق عليه المستخدم.
  Future<void> runAction(EngineerAction act) async {
    if (act.status != ChangeStatus.pending || busy) return;
    busy = true;
    _cancel = false;
    _cancelToken = CancelToken();
    notifyListeners();
    var followUp = '';
    try {
      if (act.kind == ActionKind.newProject) {
        status = 'توليد المشروع...';
        notifyListeners();
        final fs = await host.generate(act.idea, onStatus: (s) {
          status = s;
          notifyListeners();
        });
        final m = await host.create(act.projectName, fs, idea: act.idea);
        await openProject(m);
        act.status = ChangeStatus.applied;
        act.note = 'تم إنشاء «${m.name}» (${fs.length} ملفاً) وفتحه كمشروع حالي.';
        messages.add(EngineerMessage(fromUser: false, text: '✅ ${act.note}\nتقدر تحفظه ZIP من الزر فوق، أو أبنيه، أو نعدّل فيه.'));
      } else {
        final m = meta!;
        final out = await host.build(m, files, cancel: _cancelToken, onStatus: (s) {
          status = s;
          notifyListeners();
        });
        meta = host.projects.byId(m.id) ?? meta;
        if (host.factoryBuild != null) {
          // المصنع قد يكون عدّل الملفات أثناء البناء (إصلاح ذاتي): نقرأ آخر نسخة محفوظة لنبقى متزامنين.
          try {
            final latest = await host.load(m.id);
            if (latest.isNotEmpty) _files = {for (final f in latest) f.path: f};
          } catch (_) {}
        }
        act.url = out.url;
        final fixed = out.fixedFiles;
        if (fixed != null && out.autoFixed.isNotEmpty) {
          _files = {for (final f in fixed) f.path: f};
          meta = await host.save(meta!, fixed);
          messages.add(EngineerMessage(
            fromUser: false,
            text: '🔧 صحّحت تلقائياً أسماء/واجهات قديمة في: ${out.autoFixed.join('، ')}',
          ));
        }
        if (out.success) {
          _buildFails = 0;
          act.status = ChangeStatus.applied;
          act.apk = out.apk;
          act.note = 'نجح البناء ✅';
          messages.add(EngineerMessage(fromUser: false, text: '✅ نجح البناء! اضغط «مشاركة الـ APK» لتثبيته.'));
        } else {
          act.status = ChangeStatus.rejected;
          act.note = out.message;
          if (!out.preflightOnly) _buildFails++;
          messages.add(EngineerMessage(
            fromUser: false,
            text: out.preflightOnly
                ? '🛑 ${out.message}\nماصرفتش وقت بناء. هصلّح المشاكل دي الأول...'
                : '❌ فشل البناء (${_buildFails}/3): ${out.message}\nبقرأ السجل وأحاول أصلحه...',
          ));
          followUp = '${out.preflightOnly ? 'The LOCAL pre-build check REJECTED the build (nothing was pushed).' : 'The build FAILED.'} Diagnose from this log, read the relevant files, and propose minimal edits, then propose build again. Fix ALL listed problems together in one round (several edit actions), not one at a time.\nLOG:\n${_clip(out.log.isEmpty ? out.message : out.log, 9000)}';
        }
      }
    } on CancelledException {
      act.note = 'تم الإيقاف.';
      act.status = ChangeStatus.rejected;
    } catch (e) {
      act.status = ChangeStatus.rejected;
      act.note = friendlyError(e);
      messages.add(EngineerMessage(fromUser: false, text: '⛔ ${friendlyError(e)}'));
    } finally {
      busy = false;
      status = '';
      _cancelToken = null;
      notifyListeners();
      await _saveChat();
    }
    if (followUp.isNotEmpty) await send(followUp, shown: '📋 سجل فشل البناء (أُرسل للمهندس تلقائياً)');
  }

  void rejectAction(EngineerAction a) {
    if (a.status == ChangeStatus.pending) {
      a.status = ChangeStatus.rejected;
      notifyListeners();
    }
  }

  /// النص كما سيكون بعد تطبيق التعديلات المعلّقة السابقة على نفس الملف (لتفادي تعارض الاقتراحات).
  String _currentText(String path, List<EngineerChange> pending) {
    var t = _files[path]?.text ?? '';
    for (final c in pending.where((c) => c.path == path && c.find != null)) {
      final i = t.indexOf(c.find!);
      if (i >= 0) t = t.replaceRange(i, i + c.find!.length, c.replace!);
    }
    return t;
  }

  static int _count(String text, String sub) {
    var n = 0;
    var i = 0;
    while (true) {
      i = text.indexOf(sub, i);
      if (i < 0) return n;
      n++;
      i += sub.length;
    }
  }

  // ----------------------------------------------------------------- approve

  /// يطبّق تعديلاً بعد موافقة المستخدم، مع فحص الأقواس وتراجع تلقائي عند الخلل.
  Future<String?> apply(EngineerChange c) async {
    if (c.status != ChangeStatus.pending) return null;
    final before = _files[c.path];
    String newText;
    if (c.isWholeFile) {
      if (before != null) {
        c.note = 'الملف موجود الآن';
        return c.note;
      }
      newText = c.newContent!;
    } else {
      if (before == null) {
        c.note = 'الملف لم يعد موجوداً';
        return c.note;
      }
      final t = before.text;
      final n = _count(t, c.find!);
      if (n != 1) {
        c.note = n == 0 ? 'النص القديم لم يعد موجوداً (تغيّر الملف). اطلب اقتراحاً جديداً.' : 'النص القديم مكرر $n مرة.';
        return c.note;
      }
      final i = t.indexOf(c.find!);
      newText = t.replaceRange(i, i + c.find!.length, c.replace!);
    }
    if (c.path.endsWith('.dart')) {
      final p = CodeLint.bracketProblem(newText);
      final old = before == null ? null : CodeLint.bracketProblem(before.text);
      if (p != null && old == null) {
        c.status = ChangeStatus.rejected;
        c.note = 'رُفض تلقائياً: التعديل يخلّ بالأقواس (سطر ${p.$1}: ${p.$2}).'; // raw-safe: r'
        notifyListeners();
        return c.note;
      }
    }
    _backups.putIfAbsent(c.path, () => before);
    _files[c.path] = ProjectFile.text(c.path, newText);
    c.status = ChangeStatus.applied;
    c.note = 'تم التطبيق';
    notifyListeners();
    try {
      meta = await host.save(meta!, files);
      final disk = await host.load(meta!.id);
      final onDisk = disk.where((f) => f.path == c.path).toList();
      if (onDisk.isEmpty) {
        c.note = '⚠️ طُبّق في الجلسة لكن الملف غير موجود بعد الحفظ! لا تعتمد عليه.';
      } else {
        c.note = 'تم التطبيق وتم التحقق: الملف محفوظ (${disk.length} ملف في المشروع)';
      }
    } catch (e) {
      c.note = 'طُبّق في الجلسة لكن تعذّر الحفظ: ${friendlyError(e)}';
    }
    notifyListeners();
    return c.note;
  }

  void reject(EngineerChange c) {
    if (c.status == ChangeStatus.pending) {
      c.status = ChangeStatus.rejected;
      notifyListeners();
    }
  }

  /// يتراجع عن كل التعديلات المطبّقة في هذه الجلسة.
  Future<void> undoAll() async {
    _backups.forEach((path, original) {
      if (original == null) {
        _files.remove(path);
      } else {
        _files[path] = original;
      }
    });
    _backups.clear();
    for (final m in messages) {
      for (final c in m.changes.where((c) => c.status == ChangeStatus.applied)) {
        c.status = ChangeStatus.reverted;
        c.note = 'تم التراجع';
      }
    }
    notifyListeners();
    if (meta != null) meta = await host.save(meta!, files);
  }

  // ------------------------------------------------------------------ parse

  static Map<String, dynamic>? _parse(String raw) {
    var s = raw.trim();
    final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(s);
    if (fence != null) s = fence.group(1)!.trim();
    final start = s.indexOf('{');
    if (start < 0) return null;
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (var i = start; i < s.length; i++) {
      final ch = s[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch == '\\') {
          esc = true;
        } else if (ch == '"') {
          inStr = false;
        }
        continue;
      }
      if (ch == '"') {
        inStr = true;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) {
          try {
            final d = jsonDecode(s.substring(start, i + 1));
            return d is Map ? Map<String, dynamic>.from(d) : null;
          } catch (_) {
            return null;
          }
        }
      }
    }
    return null;
  }

  static String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}\n...[cut]';
}
