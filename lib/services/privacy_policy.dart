import '../models/project_file.dart';
import 'kotlin_release_info.dart';

/// يولّد صفحة «سياسة الخصوصية» (عربي + إنجليزي) لأي مشروع أندرويد/Flutter بقراءة ما يفعله الكود فعلاً:
/// الأذونات، والخدمات الخارجية التي يتصل بها، ووجود إعلانات أو تحليلات. لا يخمّن: ما لم يُكتشف لا يُذكر،
/// وما اكتُشف وليس له وصف معروف يُذكر باسم النطاق ليراجعه صاحب التطبيق.
class PrivacyPolicy {
  PrivacyPolicy._();

  static const Map<String, (String ar, String en)> _perm = {
    'INTERNET': ('الإنترنت: للاتصال بالخدمات المذكورة أدناه.', 'Internet: to reach the services listed below.'),
    'CAMERA': ('الكاميرا: عند ضغطك على زر التصوير فقط.', 'Camera: only when you tap a capture button.'),
    'RECORD_AUDIO': ('الميكروفون: عند استخدام ميزة التسجيل الصوتي فقط.', 'Microphone: only when you use audio recording.'),
    'ACCESS_FINE_LOCATION': ('الموقع الدقيق: عند استخدام ميزة تحتاج موقعك.', 'Precise location: when you use a feature that needs it.'),
    'ACCESS_COARSE_LOCATION': ('الموقع التقريبي: عند استخدام ميزة تحتاج موقعك.', 'Approximate location: when you use a feature that needs it.'),
    'READ_EXTERNAL_STORAGE': ('التخزين (قراءة، إصدارات أندرويد القديمة): لفتح الملفات التي تختارها.', 'Storage read (older Android): to open files you choose.'),
    'WRITE_EXTERNAL_STORAGE': ('التخزين (كتابة، إصدارات أندرويد القديمة): لحفظ ما تنتجه.', 'Storage write (older Android): to save what you create.'),
    'READ_MEDIA_IMAGES': ('الصور: لقراءة الصور التي تختارها.', 'Photos: to read images you choose.'),
    'READ_MEDIA_VIDEO': ('الفيديو: لقراءة الفيديوهات التي تختارها.', 'Videos: to read videos you choose.'),
    'POST_NOTIFICATIONS': ('الإشعارات: لتنبيهك بما طلبته.', 'Notifications: to alert you about what you asked for.'),
    'USE_BIOMETRIC': ('البصمة: لقفل التطبيق على هاتفك.', 'Biometrics: to lock the app on your device.'),
    'VIBRATE': ('الاهتزاز: للتنبيهات.', 'Vibration: for alerts.'),
    'RECEIVE_BOOT_COMPLETED': ('التشغيل بعد إعادة التشغيل: لإعادة جدولة التنبيهات.', 'Run at boot: to reschedule reminders.'),
    'READ_CONTACTS': ('جهات الاتصال: عند استخدام ميزة تحتاجها.', 'Contacts: when you use a feature that needs it.'),
  };

  /// نطاق ← (الاسم، رابط سياسته). ما لا يظهر هنا يُذكر باسم النطاق.
  static const Map<String, (String, String)> _hosts = {
    'generativelanguage.googleapis.com': ('Google Gemini API', 'https://policies.google.com/privacy'),
    'googleapis.com': ('Google APIs', 'https://policies.google.com/privacy'),
    'firebaseio.com': ('Firebase', 'https://firebase.google.com/support/privacy'),
    'api.openai.com': ('OpenAI API', 'https://openai.com/policies/privacy-policy'),
    'api.anthropic.com': ('Anthropic API', 'https://www.anthropic.com/legal/privacy'),
    'openrouter.ai': ('OpenRouter', 'https://openrouter.ai/privacy'),
    'api.groq.com': ('Groq', 'https://groq.com/privacy-policy'),
    'api.github.com': ('GitHub', 'https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement'),
  };

  static const Set<String> _ignoreHosts = {
    'www.w3.org', 'schemas.android.com', 'developer.android.com', 'www.apache.org', 'apache.org',
    'example.com', 'localhost', 'kotlinlang.org', 'maven.google.com', 'dl.google.com', 'plugins.gradle.org',
    'services.gradle.org', 'repo.maven.apache.org', 'jitpack.io', 'github.com', 'flutter.dev', 'pub.dev',
    'docs.gradle.org', 'fonts.googleapis.com', 'fonts.gstatic.com', 'aistudio.google.com', 'www.google.com',
    'policies.google.com', 'play.google.com', 'schemas.microsoft.com', 'www.youtube.com', 'creativecommons.org',
  };

  static final RegExp _hostRe = RegExp(r'https?://([A-Za-z0-9.-]+\.[A-Za-z]{2,})');
  static final RegExp _permRe = RegExp(r'<uses-permission[^>]*android:name="([^"]+)"');

  static bool _isCode(String p) =>
      (p.endsWith('.kt') || p.endsWith('.java') || p.endsWith('.dart')) &&
      !p.contains('/test/') && !p.startsWith('test/');

  /// ما اكتُشف في المشروع (لعرضه على المستخدم قبل التوليد).
  static PolicyFindings scan(List<ProjectFile> files) {
    final perms = <String>{};
    for (final f in files) {
      if (f.path.endsWith('AndroidManifest.xml')) {
        for (final m in _permRe.allMatches(f.text)) {
          perms.add(m.group(1)!.split('.').last);
        }
      }
    }
    // مشاريع Flutter لا تحتوي مجلد android: نستنتج الأذونات من الحزم في pubspec بنفس قواعد سكربت البناء.
    final hasManifest = files.any((f) => f.path.endsWith('AndroidManifest.xml'));
    if (!hasManifest) {
      final pub = files.where((f) => f.path == 'pubspec.yaml').map((f) => f.text).join('\n');
      bool has(List<String> names) =>
          names.any((n) => RegExp('^\\s{2}${RegExp.escape(n)}\\s*:', multiLine: true).hasMatch(pub));
      if (pub.isNotEmpty) {
        if (has(['http', 'dio', 'firebase_core', 'firebase_messaging', 'google_mobile_ads'])) perms.add('INTERNET');
        if (has(['image_picker', 'file_picker', 'photo_manager', 'wechat_assets_picker', 'image_gallery_saver', 'gal'])) {
          perms.addAll(['READ_MEDIA_IMAGES', 'READ_EXTERNAL_STORAGE']);
        }
        if (has(['file_picker'])) perms.add('READ_MEDIA_VIDEO');
        if (has(['image_picker', 'camera', 'mobile_scanner', 'qr_code_scanner'])) perms.add('CAMERA');
        if (has(['flutter_local_notifications', 'awesome_notifications', 'firebase_messaging'])) {
          perms.addAll(['POST_NOTIFICATIONS', 'RECEIVE_BOOT_COMPLETED', 'VIBRATE']);
        }
        if (has(['local_auth'])) perms.add('USE_BIOMETRIC');
        if (has(['geolocator', 'location'])) perms.addAll(['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION']);
        if (has(['record', 'speech_to_text', 'flutter_sound'])) perms.add('RECORD_AUDIO');
      }
    }
    final hosts = <String>{};
    var ads = false;
    var analytics = false;
    for (final f in files) {
      final p = f.path;
      if (_isCode(p)) {
        for (final m in _hostRe.allMatches(f.text)) {
          final h = m.group(1)!.toLowerCase();
          if (!_ignoreHosts.contains(h)) hosts.add(h);
        }
      }
      if (p.endsWith('.gradle') || p.endsWith('.kts') || p.endsWith('pubspec.yaml')) {
        final t = f.text.toLowerCase();
        if (t.contains('play-services-ads') || t.contains('google_mobile_ads') || t.contains('admob')) ads = true;
        if (t.contains('firebase-analytics') || t.contains('firebase_analytics') || t.contains('crashlytics') ||
            t.contains('firebase_crashlytics') || t.contains('mixpanel') || t.contains('amplitude')) {
          analytics = true;
        }
      }
    }
    // فئات معروفة: لا نكرّر النطاقات الفرعية لنفس الخدمة.
    final services = <String, String>{};
    for (final h in hosts) {
      String? key;
      for (final k in _hosts.keys) {
        if (h == k || h.endsWith('.$k')) {
          if (key == null || k.length > key.length) key = k;
        }
      }
      if (key != null) {
        services[_hosts[key]!.$1] = _hosts[key]!.$2;
      } else {
        services[h] = '';
      }
    }
    return PolicyFindings(perms: perms.toList()..sort(), services: services, ads: ads, analytics: analytics);
  }

  static String _esc(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

  /// يبني ملف index.html كاملاً.
  static String build(List<ProjectFile> files, {required String email, String? appNameOverride, DateTime? now}) {
    final f = scan(files);
    final info = KotlinReleaseInfo.read(files);
    final app = _esc((appNameOverride ?? info.appName ?? 'التطبيق').trim());
    final mail = _esc(email.trim());
    final d = now ?? DateTime.now();
    final date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    String permAr(String p) => _perm[p]?.$1 ?? '$p: إذن يطلبه التطبيق لتشغيل إحدى ميزاته.';
    String permEn(String p) => _perm[p]?.$2 ?? '$p: a permission requested for one of the app features.';

    String svcLi(bool ar) {
      final b = StringBuffer();
      f.services.forEach((name, url) {
        final link = url.isEmpty ? '' : ' (<a href="${_esc(url)}">${_esc(url)}</a>)';
        b.writeln('<li><b>${_esc(name)}</b>$link</li>');
      });
      return b.toString();
    }

    final hasNet = f.services.isNotEmpty || f.perms.contains('INTERNET');
    final dataAr = hasNet && f.services.isNotEmpty
        ? '<p>عند استخدامك ميزات تحتاج الاتصال، يرسل التطبيق من هاتفك إلى الخدمات التالية البيانات اللازمة لتنفيذ طلبك (مثل النص أو الصور التي تدخلها)، وتعالجها هذه الجهات وفق سياساتها:</p><ul>${svcLi(true)}</ul><p>لا يصل هذا المحتوى إلينا.</p>'
        : '<p>لا يرسل التطبيق بياناتك إلى أي جهة خارجية.</p>';
    final dataEn = hasNet && f.services.isNotEmpty
        ? '<p>When you use features that need a connection, the app sends the data needed for your request (such as text or images you enter) from your phone to the services below, which process it under their own policies:</p><ul>${svcLi(false)}</ul><p>This content does not reach us.</p>'
        : '<p>The app does not send your data to any third party.</p>';

    final adsAr = f.ads ? '<p><b>الإعلانات:</b> يعرض التطبيق إعلانات عبر Google AdMob، وقد تستخدم معرّف الإعلانات في جهازك. راجع سياسة Google.</p>' : '<p>لا يعرض التطبيق إعلانات.</p>';
    final adsEn = f.ads ? '<p><b>Ads:</b> the app shows ads via Google AdMob, which may use your device advertising ID. See Google\'s policy.</p>' : '<p>The app shows no ads.</p>';
    final anaAr = f.analytics ? '<p><b>التحليلات:</b> يستخدم التطبيق أداة تحليلات أو تقارير أعطال تجمع بيانات استخدام مجهولة.</p>' : '<p>لا يستخدم التطبيق أدوات تحليلات أو تتبّع.</p>';
    final anaEn = f.analytics ? '<p><b>Analytics:</b> the app uses an analytics or crash-reporting tool that collects anonymous usage data.</p>' : '<p>The app uses no analytics or tracking tools.</p>';

    final permsAr = f.perms.isEmpty ? '<p>لا يطلب التطبيق أي أذونات خاصة.</p>' : '<ul>${f.perms.map((p) => '<li>${_esc(permAr(p))}</li>').join()}</ul>';
    final permsEn = f.perms.isEmpty ? '<p>The app requests no special permissions.</p>' : '<ul>${f.perms.map((p) => '<li>${_esc(permEn(p))}</li>').join()}</ul>';

    return '''<!doctype html>
<html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>سياسة الخصوصية - $app | Privacy Policy</title>
<style>body{font-family:system-ui,Segoe UI,Tahoma,sans-serif;max-width:760px;margin:0 auto;padding:20px;line-height:1.8;color:#222}h1,h2{line-height:1.3}hr{margin:36px 0}.en{direction:ltr;text-align:left}</style></head><body>
<h1>سياسة الخصوصية — «$app»</h1>
<p>آخر تحديث: $date</p>
<h2>ما الذي نجمعه؟</h2>
<p><b>لا نجمع بيانات عنك ولا نملك خوادم</b> تستقبل بياناتك. لا توجد حسابات مستخدمين في التطبيق.</p>
<h2>ما الذي يُحفظ على هاتفك؟</h2>
<p>إعداداتك وما تنشئه داخل التطبيق يُحفظ على هاتفك فقط، ويُحذف بحذف التطبيق أو مسح بياناته.</p>
<h2>الخدمات الخارجية</h2>
$dataAr
<h2>الإعلانات والتحليلات</h2>
$adsAr
$anaAr
<h2>الأذونات</h2>
$permsAr
<h2>الأطفال</h2>
<p>التطبيق غير موجّه للأطفال دون 13 سنة.</p>
<h2>التغييرات</h2>
<p>إن تغيّرت هذه السياسة حدّثنا هذه الصفحة وتاريخها.</p>
<h2>التواصل</h2>
<p>$mail</p>
<hr>
<div class="en" lang="en" dir="ltr">
<h1>Privacy Policy — $app</h1>
<p>Last updated: $date</p>
<h2>Data we collect</h2>
<p><b>We do not collect data about you and operate no servers</b> that receive your data. The app has no user accounts.</p>
<h2>Data stored on your device</h2>
<p>Your settings and what you create in the app are stored on your phone only, and are removed when you uninstall the app or clear its data.</p>
<h2>Third-party services</h2>
$dataEn
<h2>Ads and analytics</h2>
$adsEn
$anaEn
<h2>Permissions</h2>
$permsEn
<h2>Children</h2>
<p>The app is not directed to children under 13.</p>
<h2>Changes</h2>
<p>If this policy changes we will update this page and its date.</p>
<h2>Contact</h2>
<p>$mail</p>
</div>
</body></html>
''';
  }
}

class PolicyFindings {
  const PolicyFindings({required this.perms, required this.services, required this.ads, required this.analytics});
  final List<String> perms;
  final Map<String, String> services;
  final bool ads;
  final bool analytics;
}
