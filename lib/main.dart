import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/app_theme.dart';
import 'core/errors.dart';
import 'providers/factory_controller.dart';
import 'providers/manager_controller.dart';
import 'providers/projects_controller.dart';
import 'providers/settings_controller.dart';
import 'screens/home_screen.dart';
import 'services/build_vault.dart';
import 'services/lesson_store.dart';
import 'services/kotlin_activity.dart';
import 'services/quota_ledger.dart';
import 'widgets/manager_fab.dart';
import 'services/background_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  BackgroundService.init();
  final settings = SettingsController();
  await settings.load();
  // تحديث النماذج المتقاعدة في الخلفية (لا ننتظره).
  settings.refreshModelsIfDue();
  final projects = ProjectsController();
  await projects.load();
  final lessons = LessonStore();
  await lessons.load();
  final vault = BuildVault();
  await vault.load();
  await QuotaLedger.instance.load();
  await ErrorJournal.load();
  runApp(FactoryApp(settings: settings, projects: projects, lessons: lessons, vault: vault));
}

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

class FactoryApp extends StatelessWidget {
  const FactoryApp({super.key, required this.settings, required this.projects, required this.lessons, required this.vault});

  final SettingsController settings;
  final ProjectsController projects;
  final LessonStore lessons;
  final BuildVault vault;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsController>.value(value: settings),
        ChangeNotifierProvider<ProjectsController>.value(value: projects),
        ChangeNotifierProvider<LessonStore>.value(value: lessons),
        ChangeNotifierProvider<BuildVault>.value(value: vault),
        ChangeNotifierProvider<KotlinActivity>.value(value: KotlinActivity.instance),
        ChangeNotifierProvider<ManagerChat>(create: (_) => ManagerChat()),
        ChangeNotifierProvider<FactoryController>(
          create: (_) => FactoryController(settings, projects, lessons, vault),
        ),
      ],
      child: MaterialApp(
        title: 'مصنع التطبيقات',
        navigatorKey: _navKey,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: ManagerOverlay(
            navigatorKey: _navKey,
            // كل النصوص قابلة للتحديد والنسخ (ضغط مطوّل ثم سحب).
            child: SelectionArea(child: child ?? const SizedBox.shrink()),
          ),
        ),
        home: const HomeScreen(),
      ),
    );
  }
}
