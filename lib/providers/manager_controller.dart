import 'package:flutter/foundation.dart';

import '../core/errors.dart';
import '../models/ai_profile.dart';
import '../models/app_settings.dart';
import '../models/build_models.dart';
import '../services/ai_router.dart';
import '../services/http_transport.dart';
import '../services/lesson_store.dart';
import '../services/manager_report.dart';
import 'factory_controller.dart';
import 'projects_controller.dart';
import 'settings_controller.dart';

class ChatMessage {
  const ChatMessage({required this.fromUser, required this.text});

  final bool fromUser;
  final String text;
}

/// يبني لقطة من الحالة الحالية للمصنع من الداخل.
FactorySnapshot buildSnapshot(
  FactoryController f,
  SettingsController s,
  ProjectsController p,
  LessonStore l,
) {
  final st = s.settings;
  final phase = f.phase == FactoryPhase.working
      ? 'working'
      : f.phase == FactoryPhase.success
          ? 'success'
          : f.phase == FactoryPhase.failure
              ? 'failure'
              : 'idle';
  return FactorySnapshot(
    working: f.working,
    phase: phase,
    stageMessage: f.stageMessage,
    projectName: f.projectName,
    targetLabel: f.target.label,
    builds: [
      for (final b in f.builds)
        BuildLine(
          label: b.target.label,
          status: b.status.label,
          attempt: b.attempt,
          note: b.note,
          url: b.runUrl,
        ),
    ],
    error: f.error,
    logs: List<String>.of(f.logs),
    queue: [for (final q in f.queue) q.title],
    history: [for (final h in f.history) HistoryLine(name: h.name, success: h.success, error: h.error)],
    tools: [
      for (final pr in st.profiles)
        ToolLine(
          name: pr.name,
          model: pr.model,
          enabled: pr.enabled,
          ok: s.stats.stat(pr.id).ok,
          fail: s.stats.stat(pr.id).fail,
          avgSeconds: s.stats.stat(pr.id).avgMs / 1000.0,
          cooldownSeconds: s.stats.cooldownLeftSeconds(pr.id),
          lastError: s.stats.stat(pr.id).lastError,
        ),
    ],
    githubAccounts: st.githubTokens.length,
    netlify: st.netlifyReady,
    projectsCount: p.items.length,
    lessonsCount: l.items.length,
  );
}

/// محادثة المدير الذكي: يجيب عن حالة المصنع وأسباب الفشل بالاعتماد على لقطة حيّة.
class ManagerChat extends ChangeNotifier {
  final List<ChatMessage> messages = [];
  bool busy = false;

  static const String _system = '''
You are the "factory manager" assistant inside an app that generates Flutter apps with AI and builds them on GitHub Actions.
You are given a live report of the factory (current job, builds, failure causes, AI tools health, queue, history, learned lessons).
Answer in simple Egyptian Arabic, short and practical. Explain WHY something failed in plain words, then give 1-3 concrete next steps the user can do inside the app.
Never invent facts that are not in the report; say what is unknown. Never ask the user to paste secret keys or tokens in chat.
''';

  Future<void> ask(String question, {required AppSettings settings, required ProviderStats stats, required String context}) async {
    final q = question.trim();
    if (q.isEmpty || busy) return;
    messages.add(ChatMessage(fromUser: true, text: q));
    busy = true;
    notifyListeners();
    final transport = HttpTransport();
    try {
      final router = AiRouter.create(settings: settings, transport: transport, stats: stats);
      if (router == null) {
        throw const FactoryException('أضف أداة ذكاء اصطناعي واحدة على الأقل في الإعدادات ليتمكن المدير من الرد.');
      }
      final history = messages.length > 7 ? messages.sublist(messages.length - 7, messages.length - 1) : messages.sublist(0, messages.length - 1);
      final b = StringBuffer('LIVE REPORT:\n$context\n\n');
      if (history.isNotEmpty) {
        b.writeln('CHAT SO FAR:');
        for (final m in history) {
          b.writeln('${m.fromUser ? 'User' : 'Manager'}: ${m.text}');
        }
        b.writeln();
      }
      b.write('USER QUESTION: $q');
      final out = await router.forRole(AiRole.enhance).complete(system: _system, user: b.toString());
      messages.add(ChatMessage(fromUser: false, text: out.trim()));
    } catch (e) {
      messages.add(ChatMessage(fromUser: false, text: '⚠ ${friendlyError(e)}'));
    } finally {
      transport.close();
      busy = false;
      notifyListeners();
    }
  }

  void clear() {
    messages.clear();
    notifyListeners();
  }
}
