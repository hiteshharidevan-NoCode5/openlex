import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'features/search/search_screen.dart';

final ValueNotifier<double> fontScaleNotifier = ValueNotifier<double>(1.0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  fontScaleNotifier.value = prefs.getDouble('pref_font_scale') ?? 1.0;

  bool isPeek = false;
  if (!kIsWeb) {
    try {
      isPeek = await const MethodChannel('openlex/process_text').invokeMethod<bool>('isPeekMode') ?? false;
    } catch (_) {}
  }

  runApp(OpenLexApp(isPeekOverlay: isPeek));
}

class OpenLexApp extends StatelessWidget {
  final bool isPeekOverlay;
  const OpenLexApp({super.key, this.isPeekOverlay = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: fontScaleNotifier,
      builder: (context, scale, _) {
        return MaterialApp(
          title: 'OpenLex',
          debugShowCheckedModeBanner: false,
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            );
          },
          theme: ThemeData(
            brightness: Brightness.dark,
            scaffoldBackgroundColor: isPeekOverlay ? Colors.transparent : const Color(0xFF0F172A),
            useMaterial3: true,
          ),
          home: SearchScreen(isPeekOverlay: isPeekOverlay),
        );
      },
    );
  }
}
