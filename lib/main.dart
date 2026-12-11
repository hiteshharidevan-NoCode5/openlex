import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'features/search/search_screen.dart';

final ValueNotifier<double> fontScaleNotifier = ValueNotifier<double>(1.0);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  fontScaleNotifier.value = prefs.getDouble('pref_font_scale') ?? 1.0;
  runApp(const OpenLexApp());
}

class OpenLexApp extends StatelessWidget {
  const OpenLexApp({super.key});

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
            scaffoldBackgroundColor: const Color(0xFF0F172A),
            useMaterial3: true,
          ),
          home: const SearchScreen(),
        );
      },
    );
  }
}
