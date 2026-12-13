import 'package:flutter/material.dart';
import '../../core/import/blueprint_import_service.dart';
import '../../core/theme/app_theme.dart';
import 'capture_level_screen.dart';
import 'measurement_workspace_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _importService = BlueprintImportService();
  int _selectedScaleDenom = 2000;
  bool _isImporting = false;

  Future<void> _handleImport() async {
    setState(() => _isImporting = true);
    try {
      final blueprint = await _importService.pickAndProcessFromDevice();
      if (blueprint == null || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MeasurementWorkspaceScreen(
            blueprint: blueprint,
            initialScaleDenom: _selectedScaleDenom.toDouble(),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر استيراد الملف: $e')),
      );
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // شريط الحالة العلوي
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'PlanMeter Offline',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textPrimary,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        'مساحة هندسية دقيقة للمخططات والعقارات',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppTheme.accentEmerald.withAlpha(30),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.accentEmerald.withAlpha(120)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.offline_bolt, size: 16, color: AppTheme.accentEmerald),
                        SizedBox(width: 6),
                        Text(
                          '100% أوف لاين',
                          style: TextStyle(
                            color: AppTheme.accentEmerald,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // بطاقة اختيار مقياس الرسم المستهدف
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.straighten, color: AppTheme.accentCyan, size: 20),
                          SizedBox(width: 8),
                          Text(
                            'مقياس المخطط المستهدف',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [100, 500, 1000, 2000, 5000].map((denom) {
                          final selected = _selectedScaleDenom == denom;
                          return ChoiceChip(
                            label: Text('1:$denom'),
                            selected: selected,
                            selectedColor: AppTheme.accentCyan.withAlpha(50),
                            labelStyle: TextStyle(
                              color: selected ? AppTheme.accentCyan : AppTheme.textSecondary,
                              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                            ),
                            onSelected: (_) => setState(() => _selectedScaleDenom = denom),
                          );
                        }).toList(),
                      ),
                      if (_selectedScaleDenom >= 2000) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppTheme.accentAmber.withAlpha(22),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppTheme.accentAmber.withAlpha(90)),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.tips_and_updates, color: AppTheme.accentAmber, size: 18),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'لمقاييس 1:2000 و 1:5000: صوّر مربعاً شبكياً قريباً أو استورد PDF عالي الدقة لتحقيق هامش خطأ 2–5 سم.',
                                  style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),

              // بطاقة الإجراء الأول: التصوير بالكاميرا وميزان التوازن
              _ActionHeroCard(
                title: 'التقاط مخطط بالكاميرا',
                subtitle: 'ميزان توازن رقمي (±0.5°) + تنحيف الخطوط تلقائياً',
                icon: Icons.camera_enhance_rounded,
                accentColor: AppTheme.accentCyan,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => CaptureLevelScreen(
                        initialScaleDenom: _selectedScaleDenom.toDouble(),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),

              // بطاقة الإجراء الثاني: استيراد صورة أو ملف PDF
              _ActionHeroCard(
                title: 'استيراد صورة أو ملف PDF',
                subtitle: 'معالجة الصور المحفوظة أو المخططات الهندسية الرقمية محلياً',
                icon: Icons.picture_as_pdf_rounded,
                accentColor: AppTheme.accentEmerald,
                isLoading: _isImporting,
                onTap: _isImporting ? null : _handleImport,
              ),
              const SizedBox(height: 22),

              // ملخص المراحل الهندسية المدمجة
              const Text(
                'محرك المعالجة المدمج',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              const Row(
                children: [
                  Expanded(
                    child: _FeatureMiniTile(
                      icon: Icons.auto_fix_high,
                      label: 'Zhang-Suen\n+ Sub-Pixel',
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: _FeatureMiniTile(
                      icon: Icons.transform,
                      label: 'تصحيح ميلان\nالورقة آلياً',
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: _FeatureMiniTile(
                      icon: Icons.branding_watermark,
                      label: 'تصدير بعلامة\nمائية PDF/PNG',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionHeroCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final VoidCallback? onTap;
  final bool isLoading;

  const _ActionHeroCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    required this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              accentColor.withAlpha(35),
              AppTheme.bgSurface,
            ],
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accentColor.withAlpha(110), width: 1.2),
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: accentColor.withAlpha(40),
                borderRadius: BorderRadius.circular(16),
              ),
              child: isLoading
                  ? Padding(
                      padding: const EdgeInsets.all(14),
                      child: CircularProgressIndicator(color: accentColor, strokeWidth: 2.5),
                    )
                  : Icon(icon, color: accentColor, size: 30),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded, size: 16, color: accentColor),
          ],
        ),
      ),
    );
  }
}

class _FeatureMiniTile extends StatelessWidget {
  final IconData icon;
  final String label;

  const _FeatureMiniTile({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: AppTheme.bgSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderSubtle),
      ),
      child: Column(
        children: [
          Icon(icon, color: AppTheme.accentCyan, size: 22),
          const SizedBox(height: 8),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary, height: 1.3),
          ),
        ],
      ),
    );
  }
}
