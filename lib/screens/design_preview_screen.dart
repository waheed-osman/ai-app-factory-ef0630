import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../providers/factory_controller.dart';
import '../services/design_brief.dart';
import '../widgets/design_preview.dart';

/// شاشة معاينة الشكل قبل البناء: عرض ثابت لثلاث شاشات تقريبية بالألوان والتنسيق المقترحين،
/// مع تغيير الألوان ونمط الزوايا. «اعتمد» يرجع الهوية للمسار فيبني عليها.
class DesignPreviewScreen extends StatefulWidget {
  const DesignPreviewScreen({super.key, required this.idea});

  final String idea;

  @override
  State<DesignPreviewScreen> createState() => _DesignPreviewScreenState();
}

class _DesignPreviewScreenState extends State<DesignPreviewScreen> {
  DesignBrief? _brief;
  String? _error;
  bool _loading = true;
  bool _dark = false;

  static const List<String> _presets = [
    '#0F766E', '#2563EB', '#7C3AED', '#DB2777', '#E11D48', '#EA580C',
    '#CA8A04', '#059669', '#0891B2', '#1E3A8A', '#4D7C0F', '#B45309',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final b = await context.read<FactoryController>().proposeDesign(widget.idea);
      if (!mounted) return;
      setState(() {
        _brief = b;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  Widget _colorRow(String label, String hex, void Function(String) onPick) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(color: Color(DesignBrief.argb(hex)), shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in _presets)
                InkWell(
                  borderRadius: BorderRadius.circular(99),
                  onTap: () => onPick(p),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: Color(DesignBrief.argb(p)),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black26),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = _brief;
    return Scaffold(
      appBar: AppBar(title: const Text('معاينة الشكل')),
      body: _loading
          ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text('بصمّم الشكل المقترح…'),
                ],
              ),
            )
          : _error != null || b == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error ?? 'تعذّر اقتراح الشكل.', textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _load, child: const Text('حاول تاني')),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text(
                      'ده شكل تقريبي للألوان والتنسيق (مش الشاشات الفعلية، دي بتتولّد بعد ما تعتمد). اسحب يمين وشمال لتشوف 3 شاشات.',
                    ),
                    const SizedBox(height: 8),
                    Center(
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('فاتح'), icon: Icon(Icons.light_mode_outlined)),
                          ButtonSegment(value: true, label: Text('غامق'), icon: Icon(Icons.dark_mode_outlined)),
                        ],
                        selected: {_dark},
                        onSelectionChanged: (s) => setState(() => _dark = s.first),
                      ),
                    ),
                    DesignPreview(brief: b, dark: _dark),
                    const SizedBox(height: 8),
                    _colorRow('اللون الأساسي', b.seed, (h) => setState(() => _brief = b.copyWith(seed: h))),
                    _colorRow('اللون الثاني', b.secondary, (h) => setState(() => _brief = b.copyWith(secondary: h))),
                    _colorRow('لون التمييز', b.tertiary, (h) => setState(() => _brief = b.copyWith(tertiary: h))),
                    const Text('شكل الزوايا', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'soft', label: Text('ناعم')),
                        ButtonSegment(value: 'balanced', label: Text('متوازن')),
                        ButtonSegment(value: 'sharp', label: Text('حاد')),
                      ],
                      selected: {b.style},
                      onSelectionChanged: (s) => setState(() => _brief = b.copyWith(style: s.first)),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: () => Navigator.of(context).pop(b),
                      icon: const Icon(Icons.check),
                      label: const Text('اعتمد الشكل وابدأ التصنيع'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('اقتراح جديد'),
                    ),
                  ],
                ),
    );
  }
}
