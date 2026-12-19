import 'package:flutter/foundation.dart';

/// يعرف الزر العائم أن بناءً (Kotlin) شغال في شاشة مشروع/استيراد، لأن هذه الشاشات لا تمرّ على FactoryController.
class KotlinActivity extends ChangeNotifier {
  KotlinActivity._();
  static final KotlinActivity instance = KotlinActivity._();

  final Set<Object> _owners = <Object>{};
  bool get working => _owners.isNotEmpty;

  static void mark(Object owner, bool on) {
    final i = instance;
    final changed = on ? i._owners.add(owner) : i._owners.remove(owner);
    if (changed) {
      // نؤجل الإشعار لما بعد الإطار الحالي لتفادي النداء أثناء البناء.
      Future<void>.microtask(i.notifyListeners);
    }
  }
}
