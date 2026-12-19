#!/usr/bin/env python3
"""يولّد مشروع «المهندس» المستقل من كود المصنع. الاستخدام: python3 tool/make_engineer_app.py OUT_DIR CI_KIT_DIR"""
import os, re, shutil, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out, kit = sys.argv[1], sys.argv[2]
if os.path.exists(out):
    shutil.rmtree(out)
os.makedirs(out + "/lib")

main_src = os.path.join(ROOT, "tool/engineer_app/main.dart.txt")
seen = {}
def imports(text):
    return re.findall(r"^(?:import|export)\s+'([^']+)'", text, re.M)
def go(src_abs, dst_rel):
    if dst_rel in seen:
        return
    text = open(src_abs, encoding="utf-8").read()
    seen[dst_rel] = text
    for imp in imports(text):
        if imp.startswith(("package:", "dart:")):
            continue
        tgt_rel = os.path.normpath(os.path.join(os.path.dirname(dst_rel), imp))
        go(os.path.join(ROOT, tgt_rel), tgt_rel)

go(main_src, "lib/main.dart")
# main.dart.txt لا يوجد بنفس المسار في المصنع، لذا نحلّ استيراداته من lib/
for rel in list(seen):
    pass
for dst, text in seen.items():
    p = os.path.join(out, dst)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w", encoding="utf-8").write(text)

pk = set()
for text in seen.values():
    pk.update(re.findall(r"package:([a-z_0-9]+)/", text))
pk.discard("flutter")
pk.discard("ai_app_factory")
pk.discard("pdf")
pk.discard("printing")
fp = open(os.path.join(ROOT, "pubspec.yaml"), encoding="utf-8").read()
deps = ["  flutter:\n    sdk: flutter"]
for name in sorted(pk):
    m = re.search(r"^  %s: (.+)$" % re.escape(name), fp, re.M)
    if not m:
        sys.exit("dependency not found in factory pubspec: " + name)
    deps.append("  %s: %s" % (name, m.group(1)))
open(out + "/pubspec.yaml", "w", encoding="utf-8").write(
    "name: ai_engineer\ndescription: المهندس - مساعد ذكي يفحص مشاريع Flutter ويقترح تعديلات بموافقتك.\n"
    'publish_to: "none"\nversion: 1.5.2+12\n\nenvironment:\n  sdk: ">=3.8.0 <4.0.0"\n\n'
    "dependencies:\n" + "\n".join(deps) + "\n\ndev_dependencies:\n  flutter_test:\n    sdk: flutter\n\n"
    "flutter:\n  uses-material-design: true\n"
)
open(out + "/analysis_options.yaml", "w").write("include: package:flutter_lints/flutter.yaml\n")
os.makedirs(out + "/tool")
shutil.copy(os.path.join(ROOT, "tool/factory.keystore"), out + "/tool/factory.keystore")
open(out + "/tool/app_label.txt", "w", encoding="utf-8").write("المهندس")
shutil.copytree(os.path.join(kit, "ci"), out + "/ci")
shutil.copy(os.path.join(kit, "circleci_config.yml"), out + "/circleci_config.yml")
print("files:", len(seen), "packages:", sorted(pk))
