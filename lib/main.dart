import 'package:flutter/material.dart';
import 'core/theme/app_theme.dart';
import 'ui/screens/splash_welcome_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ScannerMapApp());
}

class ScannerMapApp extends StatelessWidget {
  const ScannerMapApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Scanner Map',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const SplashWelcomeScreen(),
    );
  }
}
