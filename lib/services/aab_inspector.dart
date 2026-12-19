import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// بند واحد في تقرير فحص ملف AAB.
class AabCheck {
  const AabCheck(this.ok, this.title, this.detail, {this.warn = false});
  final bool ok;
  final bool warn;
  final String title;
  final String detail;
}

class AabReport {
  const AabReport(this.checks, {this.package, this.versionCode, this.versionName});
  final List<AabCheck> checks;
  final String? package;
  final String? versionCode;
  final String? versionName;
  bool get allOk => checks.every((c) => c.ok);
}

/// يفحص ملف AAB (هو ZIP) بدون أي أدوات خارجية: البنية، التوقيع، ومعلومات الـ manifest
/// (الحزمة، رقم النسخة، targetSdk، debuggable). لا يغني عن فحص Google Play نفسها.
class AabInspector {
  static AabReport inspect(Uint8List bytes) {
    final checks = <AabCheck>[];
    Archive arc;
    try {
      arc = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      return const AabReport([AabCheck(false, 'الملف', 'ليس ملف AAB صالحاً (تعذر فتحه كـ ZIP).')]);
    }
    final names = arc.files.map((f) => f.name).toList();
    bool has(bool Function(String) t) => names.any(t);

    final mb = (bytes.length / 1048576).toStringAsFixed(1);
    checks.add(AabCheck(bytes.length < 200 * 1048576, 'الحجم', '$mb ميجا (الحد في Play 200 ميجا للأساسي).'));
    checks.add(AabCheck(has((n) => n == 'BundleConfig.pb'), 'بنية الحزمة', 'ملف BundleConfig.pb'));
    final hasManifest = has((n) => n == 'base/manifest/AndroidManifest.xml');
    checks.add(AabCheck(hasManifest, 'الـ manifest', hasManifest ? 'موجود' : 'ملف base/manifest/AndroidManifest.xml غير موجود'));
    checks.add(AabCheck(has((n) => n.startsWith('base/dex/') && n.endsWith('.dex')), 'الكود (dex)', 'ملفات classes.dex'));
    final signed = has((n) => n.startsWith('META-INF/') && (n.endsWith('.RSA') || n.endsWith('.DSA') || n.endsWith('.EC')));
    checks.add(AabCheck(signed, 'التوقيع',
        signed ? 'موقّع (مفتاح الرفع)' : 'غير موقّع: Play ترفضه. ابنه من معمل الكمبيوتر بمفتاح الرفع.'));
    final libs = names.where((n) => n.startsWith('base/lib/')).toList();
    if (libs.isNotEmpty) {
      final has64 = libs.any((n) => n.contains('/arm64-v8a/'));
      checks.add(AabCheck(has64, 'مكتبات native', has64 ? 'تحتوي arm64-v8a' : 'لا تحتوي arm64-v8a (مطلوبة في Play).'));
    }

    String? pkg, vc, vn;
    if (hasManifest) {
      try {
        final f = arc.files.firstWhere((f) => f.name == 'base/manifest/AndroidManifest.xml');
        final root = _Proto.parse(Uint8List.fromList(f.content as List<int>));
        final el = _element(root);
        if (el != null) {
          final attrs = _attrs(el);
          pkg = attrs['package'];
          vc = attrs['versionCode'];
          vn = attrs['versionName'];
          int? target;
          bool debuggable = false;
          bool cleartext = false;
          final perms = <String>[];
          void walk(List<int> e) {
            final name = _name(e);
            final a = _attrs(e);
            if (name == 'uses-sdk') target = int.tryParse(a['targetSdkVersion'] ?? '');
            if (name == 'application') {
              debuggable = a['debuggable'] == 'true';
              cleartext = a['usesCleartextTraffic'] == 'true';
            }
            if (name == 'uses-permission' && a['name'] != null) perms.add(a['name']!);
            for (final c in _children(e)) {
              walk(c);
            }
          }

          walk(el);
          checks.add(AabCheck(pkg != null && pkg.isNotEmpty, 'اسم الحزمة', pkg ?? 'غير موجود'));
          checks.add(AabCheck(true, 'رقم النسخة (versionCode)', '${vc ?? "غير مقروء"}  ·  versionName: ${vn ?? "غير مقروء"}', warn: vc == null));
          checks.add(AabCheck(target == null || target! >= 36, 'targetSdk',
              target == null ? 'غير مقروء من الملف (راجع قائمة الجاهزية)' : '$target (المطلوب 36 أو أعلى)', warn: target == null));
          checks.add(AabCheck(!debuggable, 'وضع التطوير (debuggable)', debuggable ? 'مفعّل: Play ترفضه' : 'مغلق'));
          checks.add(AabCheck(!cleartext, 'اتصال غير مشفر (cleartext)', cleartext ? 'مسموح: غير مفضّل' : 'غير مسموح', warn: cleartext));
          checks.add(AabCheck(true, 'الصلاحيات', perms.isEmpty ? 'لا شيء' : perms.map((p) => p.split('.').last).join('، ')));
        } else {
          checks.add(const AabCheck(false, 'قراءة الـ manifest', 'تعذر تفسير محتواه.', warn: true));
        }
      } catch (e) {
        checks.add(AabCheck(false, 'قراءة الـ manifest', 'تعذر تفسيره ($e). البنية سليمة لكن لم أتحقق من الحزمة والإصدار.', warn: true));
      }
    }
    return AabReport(checks, package: pkg, versionCode: vc, versionName: vn);
  }

  // ---- مساعدات XmlNode (بروتوكول aapt2): element=1 ← {name=3, attribute=4, child=5}، attribute ← {name=2, value=3}

  static List<int>? _element(_Proto root) => root.bytesOf(1);
  static String _name(List<int> el) => utf8.decode(_Proto.parse(Uint8List.fromList(el)).bytesOf(3) ?? const [], allowMalformed: true);
  static List<List<int>> _children(List<int> el) {
    final out = <List<int>>[];
    for (final c in _Proto.parse(Uint8List.fromList(el)).allBytes(5)) {
      final e = _Proto.parse(Uint8List.fromList(c)).bytesOf(1);
      if (e != null) out.add(e);
    }
    return out;
  }

  static Map<String, String> _attrs(List<int> el) {
    final m = <String, String>{};
    for (final a in _Proto.parse(Uint8List.fromList(el)).allBytes(4)) {
      final p = _Proto.parse(Uint8List.fromList(a));
      final n = p.bytesOf(2);
      final v = p.bytesOf(3);
      if (n != null) m[utf8.decode(n, allowMalformed: true)] = v == null ? '' : utf8.decode(v, allowMalformed: true);
    }
    return m;
  }
}

/// قارئ protobuf بسيط: يحفظ الحقول ذات الطول المتغير كبايتات.
class _Proto {
  _Proto(this._fields);
  final List<(int, List<int>)> _fields;

  static _Proto parse(Uint8List b) {
    final out = <(int, List<int>)>[];
    var i = 0;
    int varint() {
      var r = 0, shift = 0;
      while (i < b.length) {
        final x = b[i++];
        r |= (x & 0x7f) << shift;
        if (x & 0x80 == 0) break;
        shift += 7;
        if (shift > 63) break;
      }
      return r;
    }

    while (i < b.length) {
      final tag = varint();
      final field = tag >> 3;
      switch (tag & 7) {
        case 0:
          varint();
          break;
        case 1:
          i += 8;
          break;
        case 2:
          final len = varint();
          if (len < 0 || i + len > b.length) return _Proto(out);
          out.add((field, b.sublist(i, i + len)));
          i += len;
          break;
        case 5:
          i += 4;
          break;
        default:
          return _Proto(out);
      }
    }
    return _Proto(out);
  }

  List<int>? bytesOf(int field) {
    for (final f in _fields) {
      if (f.$1 == field) return f.$2;
    }
    return null;
  }

  List<List<int>> allBytes(int field) => [for (final f in _fields) if (f.$1 == field) f.$2];
}
