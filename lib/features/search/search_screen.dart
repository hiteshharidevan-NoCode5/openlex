import 'package:url_launcher/url_launcher.dart';
import '../../services/update_service.dart';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import '../../main.dart';
import 'package:flutter/gestures.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/database/database_helper.dart';
import '../../core/tts/tts_service.dart';
import '../../core/stt/stt_service.dart';
import '../../models/word_entry.dart';

class SearchScreen extends StatefulWidget {
  final bool isPeekOverlay;
  const SearchScreen({super.key, this.isPeekOverlay = false});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  Timer? _searchDebounce;
  final TextEditingController _searchController = TextEditingController();
  late final FocusNode _searchFocusNode;
  int _selectedIndex = -1;
  List<Map<String, dynamic>> _suggestions = [];
  final GlobalKey _cardCaptureKey = GlobalKey();
  WordEntry? _selectedWord;

  Future<void> _captureAndShareCard(String word) async {
    try {
      await Future.delayed(const Duration(milliseconds: 60));
      final boundary = _cardCaptureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Could not capture card"), duration: Duration(seconds: 1)),
          );
        }
        return;
      }
      final image = await boundary.toImage(pixelRatio: 3.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final pngBytes = byteData.buffer.asUint8List();
      final safeName = word.trim().toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), "_");
      await Share.shareXFiles(
        [XFile.fromData(pngBytes, name: "${safeName}_openlex.png", mimeType: "image/png")],
        text: "OpenLex — $word",
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Capture failed: $e"), duration: const Duration(seconds: 2)),
        );
      }
    }
  }
  final List<WordEntry> _wordHistory = [];
  bool _allowExternalLookups = false;

  static const Set<String> _commonLongWords = {
    'because', 'through', 'between', 'against', 'without', 'another',
    'someone', 'something', 'nothing', 'anything', 'everyone', 'everything',
    'person', 'people', 'animals', 'country', 'whether', 'however',
    'already', 'usually', 'general', 'special', 'certain', 'various',
    'several', 'similar', 'different', 'important', 'possible', 'together',
    'including', 'following', 'according', 'relating', 'consisting',
    'pertaining', 'character', 'condition', 'particular', 'especially'
  };

  String _formatEntryText(WordEntry entry) {
    final buf = StringBuffer(entry.word);
    if (entry.ipa != null && entry.ipa!.isNotEmpty) buf.write(' (${entry.ipa})');
    buf.writeln();
    final grouped = <String, List<dynamic>>{};
    for (final s in entry.senses) {
      final pos = s.partOfSpeech.toUpperCase();
      grouped.putIfAbsent(pos, () => []).add(s);
    }
    for (final posEntry in grouped.entries) {
      buf.writeln('\n[${posEntry.key}]');
      for (final s in posEntry.value) {
        buf.writeln(s.definition);
        if (s.example != null && s.example!.isNotEmpty) buf.writeln('“${s.example}”');
        buf.writeln();
      }
    }
    if (entry.synonyms.isNotEmpty) buf.writeln('\nSynonyms: ${entry.synonyms.join(', ')}');
    if (entry.antonyms.isNotEmpty) buf.writeln('Antonyms: ${entry.antonyms.join(', ')}');
    return buf.toString().trim();
  }

  static const MethodChannel _processTextChannel = MethodChannel('openlex/process_text');

  Future<void> _initCrossAppLookup() async {
    if (kIsWeb) return;
    _processTextChannel.setMethodCallHandler((call) async {
      if (call.method == 'processTextLookup' && call.arguments is String) {
        await _handleExternalLookup(call.arguments as String);
      } else if (call.method == 'openFullWord' && call.arguments is String) {
        final w = (call.arguments as String).trim();
        _searchController.text = w;
        final res = await DatabaseHelper.instance.searchPrefix(w);
        if (res.isNotEmpty && mounted) {
          _selectWord(res.first['id'] as int, isAdvanced: res.first['isAdvanced'] ?? false);
        }
      }
    });
    try {
      final initialWord = await _processTextChannel.invokeMethod<String>('getInitialLookupWord');
      if (initialWord != null && initialWord.isNotEmpty) {
        if (widget.isPeekOverlay) {
          await _handleExternalLookup(initialWord);
        } else {
          final w = initialWord.trim();
          _searchController.text = w;
          final res = await DatabaseHelper.instance.searchPrefix(w);
          if (res.isNotEmpty && mounted) {
            _selectWord(res.first['id'] as int, isAdvanced: res.first['isAdvanced'] ?? false);
          } else {
            await _handleExternalLookup(w);
          }
        }
      }
    } catch (e) {
      debugPrint('[OpenLex] Cross-app lookup init skipped: $e');
    }
  }

  Future<void> _handleExternalLookup(String rawWord) async {
    final clean = rawWord.trim().toLowerCase();
    if (clean.length < 2) return;
    final results = await DatabaseHelper.instance.searchPrefix(clean, limit: 50);
    if (!mounted) return;
    if (results.isEmpty) {
      if (widget.isPeekOverlay) {
        await _processTextChannel.invokeMethod('closePeek');
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No OpenLex entry found for "$clean"'), duration: const Duration(seconds: 2)),
      );
      return;
    }
    final exact = results.where((item) => (item['word'] ?? '').toString().toLowerCase() == clean).toList();
    if (exact.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No exact entry found for "$clean"'), duration: const Duration(seconds: 1)),
      );
      return;
    }
    final match = exact.first;
    final details = await DatabaseHelper.instance.getWordDetails(
      match['id'] as int,
      isAdvanced: match['isAdvanced'] ?? false,
    );
    if (!mounted || details == null) return;
    _showPeekSheet(details, match['isAdvanced'] ?? false);
  }

  Future<void> _lookupTappedWord(String rawWord) async {
    final clean = rawWord.replaceAll(RegExp(r"[^a-zA-Z\s'-]"), '').replaceAll(RegExp(r"\s+"), ' ').trim().toLowerCase();
    if (clean.isEmpty) return;
    final results = await DatabaseHelper.instance.searchPrefix(clean);
    if (!mounted) return;
    if (results.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No entry found for "$clean"'), duration: const Duration(seconds: 1)),
      );
      return;
    }
    final exact = results.where((item) => (item['word'] ?? '').toString().toLowerCase() == clean).toList();
    if (exact.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No exact entry found for "$clean"'), duration: const Duration(seconds: 1)),
      );
      return;
    }
    final match = exact.first;
    final details = await DatabaseHelper.instance.getWordDetails(match['id'] as int, isAdvanced: match['isAdvanced'] ?? false);
    if (!mounted || details == null) return;
    _showPeekSheet(details, match['isAdvanced'] ?? false);
  }
  WordEntry? _wotd;
  int _wotdOff = 0;
  bool _isAdvanced = false;
  bool _isIncognito = true;
  bool _isPlainMode = true;
  bool _showWordRoots = true;
  final Set<int> _expandedScholarSenses = {};
  bool _isListening = false;
  String _themeMode = 'amber'; // 'amber', 'teal', or 'wireframe'

  bool get _isWireframe => _themeMode == 'wireframe';

  Color get currentAccent {
    if (_themeMode == 'wireframe') return const Color(0xFFFFFFFF);
    if (_themeMode == 'teal') return const Color(0xFF14B8A6);
    return const Color(0xFFF59E0B);
  }

  Future<void> _loadThemePref() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _themeMode = prefs.getString('pref_theme_mode') ??
          (prefs.getBool('pref_teal_theme') == true ? 'teal' : 'amber');
    });
  }

  Future<void> _loadWotd({int o = 0}) async { final e = await DatabaseHelper.instance.getWordOfTheDay(offset: o); if (mounted) setState(() { _wotdOff = o; _wotd = e; }); }

  Future<void> _loadOnboardingPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getBool('has_seen_onboarding') ?? false;
    final allowExt = prefs.getBool('allow_external_lookups') ?? false;
    if (mounted) {
      setState(() => _allowExternalLookups = allowExt);
    }
    if (!seen && !widget.isPeekOverlay && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showWelcomeDialog(prefs);
      });
    }
  }

  Future<void> _showWelcomeDialog(SharedPreferences prefs) async {
    bool allowExt = _allowExternalLookups;
    final takeTour = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF121826),
          title: const Text(
            'Welcome to OpenLex',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'An offline-first dictionary with fast local lookups and an optional Scholar pack.',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFF2DD4BF),
                title: const Text(
                  'Allow external lookups',
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
                subtitle: const Text(
                  'Offer Wiktionary & Urban Dictionary links in your browser when a word is missing offline. External sites contain user-generated content.',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                value: allowExt,
                onChanged: (val) => setDialogState(() => allowExt = val),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Skip', style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Take a Tour', style: TextStyle(color: Color(0xFF2DD4BF))),
            ),
          ],
        ),
      ),
    );
    await prefs.setBool('has_seen_onboarding', true);
    await prefs.setBool('allow_external_lookups', allowExt);
    if (mounted) {
      setState(() => _allowExternalLookups = allowExt);
    }
    if (takeTour == true && mounted) {
      await _showQuickTourDialog();
    }
  }

  Future<void> _showQuickTourDialog() async {
    int step = 0;
    final steps = [
      (
        'Instant Offline Search',
        'Type any word for live suggestions, or press Go on your keyboard to jump straight to the entry or fuzzy matches.',
      ),
      (
        'Scholar Mode',
        'Switch to the Scholar dictionary pack for expanded definitions, historical entries, slang, and neologisms—all stored offline.',
      ),
      (
        'Optional Online Fallback',
        'If external lookups are enabled, missing words will offer one-tap links to Wiktionary or Urban Dictionary in your browser.',
      ),
    ];
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setTourState) {
          final current = steps[step];
          final isLast = step == steps.length - 1;
          return AlertDialog(
            backgroundColor: const Color(0xFF121826),
            title: Text(
              current.$1,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  current.$2,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 16),
                Text(
                  'Step ${step + 1} of ${steps.length}',
                  style: const TextStyle(color: Color(0xFF2DD4BF), fontSize: 12),
                ),
              ],
            ),
            actions: [
              if (step > 0)
                TextButton(
                  onPressed: () => setTourState(() => step--),
                  child: const Text('Back', style: TextStyle(color: Colors.white54)),
                ),
              TextButton(
                onPressed: () {
                  if (isLast) {
                    Navigator.pop(ctx);
                  } else {
                    setTourState(() => step++);
                  }
                },
                child: Text(
                  isLast ? 'Done' : 'Next',
                  style: const TextStyle(color: Color(0xFF2DD4BF)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadThemePref();
    _loadWotd();
    _initCrossAppLookup();
    _loadOnboardingPrefs();
    _searchFocusNode = FocusNode(onKeyEvent: (node, event) {
      if (_suggestions.isEmpty) return KeyEventResult.ignored;
      if (event is KeyDownEvent) {
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(() {
            if (_selectedIndex < _suggestions.length - 1) {
              _selectedIndex++;
            }
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(() {
            if (_selectedIndex > 0) {
              _selectedIndex--;
            } else {
              _selectedIndex = -1;
            }
          });
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.enter ||
                   event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          if (_selectedIndex >= 0 && _selectedIndex < _suggestions.length) {
            _selectWord(_suggestions[_selectedIndex]['id'], isAdvanced: _suggestions[_selectedIndex]['isAdvanced'] ?? false);
            return KeyEventResult.handled;
          }
        }
      }
      return KeyEventResult.ignored;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkDeepLink();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  
  void _checkDeepLink() async {
    final uri = Uri.base;
    final query = uri.queryParameters['q'];
    if (query == null || query.trim().isEmpty) return;

    final trimmed = query.trim();
    _searchController.text = trimmed;

    final results = await DatabaseHelper.instance.searchPrefix(
      trimmed,
      
    );

    if (results.isNotEmpty && mounted) {
      final exactMatch = results.firstWhere(
        (item) => (item['word'] ?? "").toString().toLowerCase() == trimmed.toLowerCase(),
        orElse: () => results.first,
      );

      if (exactMatch.containsKey('id')) {
        _selectWord(exactMatch['id'] as int, isAdvanced: exactMatch['isAdvanced'] ?? false);
      }
    }
  }

  void _onSearchChanged(String query) {
    setState(() => _selectedIndex = -1);
    _searchDebounce?.cancel();

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _suggestions = [];
        _selectedWord = null;
      });
      return;
    }

    _searchDebounce = Timer(const Duration(milliseconds: 200), () async {
      var results = await DatabaseHelper.instance.searchPrefix(trimmed);
      if (results.isEmpty && trimmed.length >= 3) {
        results = await DatabaseHelper.instance.suggestSimilarWords(trimmed);
      }
      if (mounted && _searchController.text.trim() == trimmed) {
        setState(() {
          _suggestions = results;
        });
      }
    });
  }

  void _selectWord(int id, {bool isAdvanced = false}) async {
    final entry = await DatabaseHelper.instance.getWordDetails(
      id,
      isAdvanced: isAdvanced,
    );
    setState(() {
      _selectedWord = entry;
      _suggestions = [];
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkDeepLink();
    });
  }

  void _setMode(bool isAdvanced) async {
    if (_isAdvanced == isAdvanced) return;

    if (isAdvanced) {
      final downloaded = await DatabaseHelper.instance.isAdvancedDownloaded();
      final needsUpdate = downloaded && await DatabaseHelper.instance.checkScholarUpdateAvailable();

      if (!downloaded || needsUpdate) {
        if (!mounted) return;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            title: Text(
              needsUpdate ? "Update Scholar Lexicon?" : "Download Scholar Lexicon?",
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
            content: Text(
              needsUpdate
                  ? "A new version of the 700k Scholar Lexicon is available. Would you like to update now (~70 MB)?"
                  : "Scholar mode provides 700k+ literary, medical, and comprehensive definitions (~70 MB). Stored locally for offline access.",
              style: const TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(needsUpdate ? "Later" : "Cancel", style: const TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: currentAccent),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(needsUpdate ? "Update" : "Download", style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );

        if (confirm != true) {
          if (needsUpdate) {
            // Allow using the currently installed lexicon if user selects Later
          } else {
            return;
          }
        } else {
          if (needsUpdate) {
            await DatabaseHelper.instance.deleteAdvancedDatabase();
          }
        if (!mounted) return;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E293B),
            title: const Text('Download Scholar Lexicon?', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            content: const Text(
              'Scholar mode provides 700k+ literary, medical, and comprehensive definitions (~70 MB). Stored locally for offline access.',
              style: TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: currentAccent),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Download (70 MB)', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );

        if (confirm != true) return;

        double progress = 0.0;
        StreamSubscription<double>? sub;
        if (!mounted) return;

        final success = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => StatefulBuilder(
            builder: (context, setDialogState) {
              sub ??= DatabaseHelper.instance.downloadAdvancedDatabase().listen(
                (p) {
                  setDialogState(() => progress = p);
                },
                onDone: () {
                  if (ctx.mounted) Navigator.pop(ctx, true);
                },
                onError: (err) {
                  if (ctx.mounted) {
                    if (ctx.mounted) Navigator.pop(ctx, false);
                  }
                  if (mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      SnackBar(content: Text('Download failed: $err')),
                    );
                  }
                },
              );

              return AlertDialog(
                backgroundColor: const Color(0xFF1E293B),
                title: const Text('Downloading Scholar Lexicon', style: TextStyle(color: Colors.white)),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: progress > 0 ? progress : null,
                      backgroundColor: Colors.white12,
                      valueColor: AlwaysStoppedAnimation<Color>(currentAccent),
                    ),
                    const SizedBox(height: 16),
                    Text('${(progress * 100).toStringAsFixed(1)}%', style: const TextStyle(color: Colors.white70)),
                  ],
                ),
              );
            },
          ),
        );

        await sub?.cancel();
        if (success != true) return;
        }
      }
    }

    setState(() {
      _isAdvanced = isAdvanced;
      _selectedWord = null;
    });
    if (_searchController.text.trim().isNotEmpty) {
      _onSearchChanged(_searchController.text);
    }
  }

  void _toggleVoiceSearch() async {
    if (_isListening) {
      await SttService.instance.stop();
      setState(() => _isListening = false);
    } else {
      setState(() => _isListening = true);
      await SttService.instance.listen(
        onResult: (words) {
          setState(() {
            _searchController.text = words;
            _isListening = false;
          });
          _onSearchChanged(words);
        },
        onDone: () {
          setState(() => _isListening = false);
        },
      );
    }
  }


  Future<void> _setThemeMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('pref_theme_mode', mode);
    if (mounted) setState(() => _themeMode = mode);
  }

  Future<void> _setFontScale(double scale) async {
    fontScaleNotifier.value = scale;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('pref_font_scale', scale);
  }

  String _fontScaleLabel(double scale) {
    if (scale <= 0.88) return "Small";
    if (scale <= 1.05) return "Normal";
    if (scale <= 1.20) return "Large";
    return "Extra Large";
  }

  void _showAppearanceSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final scale = fontScaleNotifier.value;
            final pct = (scale * 100).round();
            final accent = currentAccent;
            final isWire = _isWireframe;
            final themes = [
              ('amber', 'Amber', const Color(0xFFF59E0B)),
              ('teal', 'Teal', const Color(0xFF14B8A6)),
              ('wireframe', 'Wireframe', Colors.white),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          "Appearance & Text Size",
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white54, size: 20),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      "THEME",
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: Colors.white54),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: themes.map((t) {
                        final selected = _themeMode == t.$1;
                        return Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: ChoiceChip(
                            avatar: CircleAvatar(
                              radius: 7,
                              backgroundColor: t.$1 == 'wireframe' ? Colors.transparent : t.$3,
                              child: t.$1 == 'wireframe'
                                  ? Container(decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1.5)))
                                  : null,
                            ),
                            label: Text(t.$2, style: TextStyle(color: selected ? Colors.black : Colors.white, fontWeight: FontWeight.w600)),
                            selected: selected,
                            selectedColor: t.$3,
                            backgroundColor: const Color(0xFF0F172A),
                            onSelected: (_) async {
                              await _setThemeMode(t.$1);
                              setSheetState(() {});
                            },
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          "TEXT SIZE",
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: Colors.white54),
                        ),
                        Text(
                          "${_fontScaleLabel(scale)} ($pct%)",
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Text("A", style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.white70)),
                        Expanded(
                          child: Slider(
                            value: scale.clamp(0.85, 1.45),
                            min: 0.85,
                            max: 1.45,
                            divisions: 4,
                            activeColor: accent,
                            inactiveColor: Colors.white24,
                            onChanged: (v) async {
                              final snapped = double.parse(v.toStringAsFixed(2));
                              await _setFontScale(snapped);
                              setSheetState(() {});
                            },
                          ),
                        ),
                        const Text("A+", style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Colors.white)),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text("S", style: TextStyle(fontSize: 11, color: Colors.white54)),
                          Text("M", style: TextStyle(fontSize: 11, color: Colors.white54)),
                          Text("L", style: TextStyle(fontSize: 11, color: Colors.white54)),
                          Text("XL", style: TextStyle(fontSize: 11, color: Colors.white54)),
                          Text("XXL", style: TextStyle(fontSize: 11, color: Colors.white54)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: isWire ? const Color(0xFF0A0A0A) : const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: isWire ? const Color(0xFF4B5563) : accent.withOpacity(0.45)),
                      ),
                      child: MediaQuery(
                        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text("Preview ($pct%)", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: accent)),
                            const SizedBox(height: 4),
                            const Text("serendipity", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
                            const SizedBox(height: 2),
                            const Text(
                              "noun • finding valuable or agreeable things not sought for",
                              style: TextStyle(fontSize: 13, color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showPeekSettingsSheet() async {
    final prefs = await SharedPreferences.getInstance();
    bool peekEnabled = prefs.getBool("peek_enabled") ?? false;
    final rawAllowed = prefs.getString("peek_allowed_apps") ?? "";
    final allowed = rawAllowed.split(",").map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    var apps = <Map<String, String>>[];
    try {
      const ch = MethodChannel("openlex/process_text");
      final res = await ch.invokeMethod<List<dynamic>>("getInstalledApps");
      if (res != null) {
        apps = res.map((e) => Map<String, String>.from(e as Map)).toList();
      }
    } catch (_) {}
    if (!mounted) return;

    Future<void> openAllowedApps(StateSetter parentSetState) async {
      String filter = "";
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (navCtx) => StatefulBuilder(
            builder: (navCtx, setPicker) {
              final sorted = List<Map<String, String>>.from(apps)
                ..sort((a, b) {
                  final ac = allowed.contains(a["pkg"] ?? "") ? 0 : 1;
                  final bc = allowed.contains(b["pkg"] ?? "") ? 0 : 1;
                  if (ac != bc) return ac.compareTo(bc);
                  return (a["name"] ?? "").toLowerCase().compareTo((b["name"] ?? "").toLowerCase());
                });
              final filtered = sorted.where((a) {
                final q = filter.toLowerCase();
                return (a["name"] ?? "").toLowerCase().contains(q) || (a["pkg"] ?? "").toLowerCase().contains(q);
              }).toList();

              return Scaffold(
                backgroundColor: const Color(0xFF0F172A),
                appBar: AppBar(
                  backgroundColor: const Color(0xFF0F172A),
                  foregroundColor: Colors.white,
                  title: Text("Allowed apps (${allowed.length})"),
                  actions: [
                    if (allowed.isNotEmpty)
                      TextButton(
                        onPressed: () async {
                          allowed.clear();
                          await prefs.setString("peek_allowed_apps", "");
                         setPicker(() {});
                          parentSetState(() {});
                       },
                        child: const Text("Clear all", style: TextStyle(color: Color(0xFF2DD4BF))),
                      ),
                  ],
                ),
                body: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: TextField(
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          hintText: "Search installed apps...",
                          hintStyle: const TextStyle(color: Colors.white54),
                          prefixIcon: const Icon(Icons.search, color: Colors.white54),
                          filled: true,
                          fillColor: const Color(0xFF1E293B),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                        ),
                        onChanged: (q) => setPicker(() => filter = q),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final app = filtered[i];
                         final pkg = app["pkg"] ?? "";
                          final checked = allowed.contains(pkg);
                          return CheckboxListTile(
                            activeColor: const Color(0xFF2DD4BF),
                            checkColor: const Color(0xFF0F172A),
                            title: Text(app["name"] ?? pkg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
                            subtitle: Text(pkg, style: const TextStyle(color: Colors.white54, fontSize: 11)),
                           value: checked,
                            onChanged: (val) async {
                            if (val == true) {
                                allowed.add(pkg);
                            } else {
                                allowed.remove(pkg);
                            }
                              await prefs.setString("peek_allowed_apps", allowed.join(","));
                              setPicker(() {});
                             parentSetState(() {});
                            },
                         );
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
    }

    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text("Instant Word Peek", style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              const Text(
                "Note: Banking/UPI apps like BHIM require Android Accessibility to be OFF. Highlighting a word and tapping Define or Share -> Define in OpenLex works even with Accessibility OFF.",
                style: TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFF2DD4BF),
                title: const Text("Use Instant Peek", style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                subtitle: Text("Allowed apps: ${allowed.length}", style: const TextStyle(color: Colors.white70, fontSize: 13)),
                value: peekEnabled,
                onChanged: (v) async {
                  await prefs.setBool("peek_enabled", v);
                  setModal(() => peekEnabled = v);
                },
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF0F172A),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                ),
                icon: const Icon(Icons.apps),
                label: Text("Manage allowed apps (${allowed.length})", style: const TextStyle(fontWeight: FontWeight.bold)),
                onPressed: () => openAllowedApps(setModal),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white24),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                ),
                icon: const Icon(Icons.accessibility_new, size: 18),
                label: const Text("Open Android Accessibility Settings"),
                onPressed: () async {
                  const ch = MethodChannel("com.example.openlex/accessibility");
                  await ch.invokeMethod("openAccessibilitySettings");
                },
              ),
            ],
          ),
        ),
      ),
    );
  }


  // ignore: unused_element
  void _showUnifiedSettingsSheet() { showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: const Color(0xFF0F172A), shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))), builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => SafeArea(child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 24), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [const Row(children: [Icon(Icons.settings_outlined, color: Color(0xFFC0C7D1)), SizedBox(width: 8), Text("Settings", style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Colors.white))]), const Divider(color: Colors.white24, height: 24), ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.palette_outlined, color: Color(0xFF2DD4BF)), title: const Text("Appearance & Theme", style: TextStyle(color: Colors.white)), subtitle: Text("Current: ${_themeMode.toUpperCase()}", style: const TextStyle(color: Colors.white60, fontSize: 12)), onTap: () { Navigator.pop(ctx); _showAppearanceSheet(); }), ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.library_books_outlined, color: Color(0xFF2DD4BF)), title: const Text("Lexicon Packs", style: TextStyle(color: Colors.white)), subtitle: const Text("Thesaurus & Scholar dictionaries", style: TextStyle(color: Colors.white60, fontSize: 12)), onTap: () { Navigator.pop(ctx); _showLexiconPacksSheet(); }), if (!kIsWeb) ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.auto_awesome_outlined, color: Color(0xFF2DD4BF)), title: const Text("Instant Word Peek & Allowed Apps", style: TextStyle(color: Colors.white)), subtitle: const Text("Manage cross-app popup settings", style: TextStyle(color: Colors.white60, fontSize: 12)), onTap: () { Navigator.pop(ctx); _showPeekSettingsSheet(); }), SwitchListTile(contentPadding: EdgeInsets.zero, secondary: Icon(_isIncognito ? Icons.visibility_off : Icons.history, color: _isIncognito ? Colors.amberAccent : Colors.white70), title: const Text("Incognito Mode", style: TextStyle(color: Colors.white)), subtitle: const Text("When off, search history stays locally on your device", style: TextStyle(color: Colors.white60, fontSize: 12)), value: _isIncognito, activeColor: const Color(0xFF2DD4BF), onChanged: (v) { setState(() => _isIncognito = v); setS(() {}); }), const Divider(color: Colors.white24, height: 24), const Text("About OpenLex", style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Color(0xFFC0C7D1))), const SizedBox(height: 6), const Text("OpenLex is an open-source, offline dictionary. Your search history stays locally on your phone with zero cloud tracking.", style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4)), const SizedBox(height: 12), OutlinedButton.icon(style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF2DD4BF)), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))), icon: const Icon(Icons.bug_report_outlined, color: Color(0xFF2DD4BF), size: 18), label: const Text("Suggestions & Issues (GitHub)"), onPressed: () { Clipboard.setData(const ClipboardData(text: "https://github.com/hiteshharidevan-NoCode5/openlex/issues")); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Copied GitHub Issues link to clipboard"), duration: Duration(seconds: 2))); Navigator.pop(ctx); }), const SizedBox(height: 10), OutlinedButton.icon(style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF2DD4BF)), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))), icon: const Icon(Icons.system_update, color: Color(0xFF2DD4BF), size: 18), label: const Text("Check for Updates"), onPressed: () { Navigator.pop(ctx); UpdateService.checkForUpdate(context); })]))))); }

  void _openSettingsScreen() { Navigator.of(context).push(MaterialPageRoute(builder: (ctx) => StatefulBuilder(builder: (ctx, setS) => Scaffold(backgroundColor: const Color(0xFF0A0F1C), appBar: AppBar(backgroundColor: const Color(0xFF0A0F1C), elevation: 0, title: const Text("SETTINGS", style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.4, color: Color(0xFFC0C7D1)))), body: ListView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 32), children: [const Text("OpenLex is an open-source, offline dictionary. Your search history stays locally on your device with zero cloud tracking.", style: TextStyle(color: Colors.white70, fontSize: 14, height: 1.45)), const Divider(color: Colors.white24, height: 28), ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.palette_outlined, color: Color(0xFF2DD4BF)), title: const Text("Appearance & Theme", style: TextStyle(color: Colors.white)), subtitle: Text("Current: ${_themeMode.toUpperCase()}", style: const TextStyle(color: Colors.white60, fontSize: 12)), onTap: _showAppearanceSheet), ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.library_books_outlined, color: Color(0xFF2DD4BF)), title: const Text("Lexicon Packs", style: TextStyle(color: Colors.white)), subtitle: const Text("Thesaurus & Scholar dictionaries", style: TextStyle(color: Colors.white60, fontSize: 12)), onTap: _showLexiconPacksSheet), if (!kIsWeb) ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.auto_awesome_outlined, color: Color(0xFF2DD4BF)), title: const Text("Instant Word Peek & Allowed Apps", style: TextStyle(color: Colors.white)), subtitle: const Text("Manage cross-app popup settings", style: TextStyle(color: Colors.white60, fontSize: 12)), onTap: _showPeekSettingsSheet), SwitchListTile(contentPadding: EdgeInsets.zero, secondary: Icon(_isIncognito ? Icons.visibility_off : Icons.history, color: _isIncognito ? Colors.amberAccent : Colors.white70), title: const Text("Incognito Mode", style: TextStyle(color: Colors.white)), subtitle: const Text("When off, search history stays locally on your device", style: TextStyle(color: Colors.white60, fontSize: 12)), value: _isIncognito, activeColor: const Color(0xFF2DD4BF), onChanged: (v) { setState(() => _isIncognito = v); setS(() {}); }), const Divider(color: Colors.white24, height: 28), const Text("ABOUT", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1.2, color: Color(0xFFC0C7D1))), const SizedBox(height: 10), OutlinedButton.icon(style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF2DD4BF)), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))), icon: const Icon(Icons.bug_report_outlined, color: Color(0xFF2DD4BF), size: 18), label: const Text("Suggestions & Issues (GitHub)"), onPressed: () { Clipboard.setData(const ClipboardData(text: "https://github.com/hiteshharidevan-NoCode5/openlex/issues")); ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text("Copied GitHub Issues link to clipboard"), duration: Duration(seconds: 2))); }), const SizedBox(height: 10), OutlinedButton.icon(style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF2DD4BF)), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))), icon: const Icon(Icons.system_update, color: Color(0xFF2DD4BF), size: 18), label: const Text("Check for Updates"), onPressed: () => UpdateService.checkForUpdate(ctx))]))))); }

  void _showLexiconPacksSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        double? thesaurusProgress;
        return StatefulBuilder(
          builder: (ctx, setSheetState) => Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.library_books_outlined, color: currentAccent),
                  const SizedBox(width: 10),
                  const Text("Lexicon Packs", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
                ]),
                const SizedBox(height: 6),
                const Text("Optional offline add-ons. Toggle or remove anytime.", style: TextStyle(fontSize: 13, color: Colors.white60)),
                const SizedBox(height: 16),
                FutureBuilder<bool>(
                  future: DatabaseHelper.instance.isThesaurusDownloaded(),
                  builder: (context, snap) {
                    final installed = snap.data ?? false;
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: const Color(0xFF0F172A), borderRadius: BorderRadius.circular(14)),
                      child: Row(children: [
                        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text("Synonyms & Antonyms", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 15)),
                          SizedBox(height: 2),
                          Text("WordNet Thesaurus (~3 MB offline)", style: TextStyle(color: Colors.white54, fontSize: 12)),
                        ])),
                        if (thesaurusProgress != null)
                          SizedBox(width: 24, height: 24, child: CircularProgressIndicator(value: thesaurusProgress, strokeWidth: 2.5, color: currentAccent))
                        else if (installed)
                          TextButton.icon(
                            onPressed: () async {
                              await DatabaseHelper.instance.deleteThesaurusDatabase();
                              setSheetState(() {});
                              if (_selectedWord != null) _selectWord(_selectedWord!.id, isAdvanced: _isAdvanced);
                            },
                            icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                            label: const Text("Remove", style: TextStyle(color: Colors.redAccent)),
                          )
                        else
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: currentAccent),
                            onPressed: () async {
                              setSheetState(() => thesaurusProgress = 0.05);
                              try {
                                await for (final prog in DatabaseHelper.instance.downloadThesaurusDatabase()) {
                                  setSheetState(() => thesaurusProgress = prog);
                                }
                                setSheetState(() => thesaurusProgress = null);
                                if (_selectedWord != null) _selectWord(_selectedWord!.id, isAdvanced: _isAdvanced);
                              } catch (e) {
                                setSheetState(() => thesaurusProgress = null);
                                if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Download failed: $e")));
                              }
                            },
                            child: const Text("Install", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                          ),
                      ]),
                    );
                  },
                ),
                const SizedBox(height: 12),
                FutureBuilder<bool>(
                  future: DatabaseHelper.instance.isAdvancedDownloaded(),
                  builder: (context, snap) {
                    final installed = snap.data ?? false;
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: const Color(0xFF0F172A), borderRadius: BorderRadius.circular(14)),
                      child: Row(children: [
                        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text("Scholar Lexicon (+700k)", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 15)),
                          SizedBox(height: 2),
                          Text("Literary, medical & rare words (~70 MB)", style: TextStyle(color: Colors.white54, fontSize: 12)),
                        ])),
                        if (installed)
                          TextButton.icon(
                            onPressed: () async {
                              await DatabaseHelper.instance.deleteAdvancedDatabase();
                              setState(() => _isAdvanced = false);
                              setSheetState(() {});
                            },
                            icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                            label: const Text("Remove", style: TextStyle(color: Colors.redAccent)),
                          )
                        else
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: currentAccent),
                            onPressed: () { Navigator.pop(ctx); _setMode(true); },
                            child: const Text("Install", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                          ),
                      ]),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isPeekOverlay) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: SizedBox.expand(),
      );
    }
    final primaryBg = _isWireframe ? const Color(0xFF000000) : const Color(0xFF0F172A);
    final cardBg = _isWireframe ? const Color(0xFF0A0A0A) : const Color(0xFF1E293B);
    final accentAmber = currentAccent;

    final canPopApp = _selectedWord == null && _wordHistory.isEmpty && _searchController.text.trim().isEmpty;
    return PopScope(
      canPop: canPopApp,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_wordHistory.isNotEmpty) {
          final prev = _wordHistory.removeLast();
          setState(() {
            _selectedWord = prev;
            _searchController.text = prev.word;
            _suggestions = [];
          });
        } else {
          FocusScope.of(context).unfocus();
          setState(() {
            _selectedWord = null;
            _searchController.clear();
            _suggestions = [];
          });
        }
      },
      child: Scaffold(
      backgroundColor: primaryBg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: InkWell(
          onTap: _openSettingsScreen,
          borderRadius: BorderRadius.circular(8),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Text(
              "OpenLex",
              style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8, color: Color(0xFFC0C7D1)),
            ),
          ),
        ),
        actions: [
          if (_selectedWord != null)
            IconButton(
              tooltip: "Search",
              icon: Icon(Icons.search, color: currentAccent),
              onPressed: () {
                setState(() {
                  _selectedWord = null;
                  _wordHistory.clear();
                  _suggestions = [];
                  _searchController.clear();
                });
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  _searchFocusNode.requestFocus();
                });
              },
            ),
          if (!kIsWeb)
            IconButton(
              tooltip: "Accessibility Settings",
              icon: Icon(Icons.accessibility_new, color: currentAccent),
              onPressed: () async {
                const ch = MethodChannel("com.example.openlex/accessibility");
                await ch.invokeMethod("openAccessibilitySettings");
              },
            ),

        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: _selectedWord != null
              ? _buildWordDetailCard(_selectedWord!, accentAmber, cardBg)
              : Column(
                  mainAxisAlignment: _suggestions.isEmpty ? MainAxisAlignment.center : MainAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Tooltip(
                          message: "Word of the Day",
                          child: Material(
                            color: const Color(0xFF1E293B),
                            shape: const CircleBorder(
                              side: BorderSide(color: Color(0xFF2DD4BF), width: 1.5),
                            ),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () async {
                                final wod = await DatabaseHelper.instance.getWordOfTheDay();
                                if (wod != null && context.mounted) {
                                  FocusScope.of(context).unfocus();
                                  _selectWord(wod.id, isAdvanced: false);
                                }
                              },
                              child: const SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Text(
                                    "W",
                                    style: TextStyle(
                                      color: Color(0xFF2DD4BF),
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            autofocus: true,
                            focusNode: _searchFocusNode,
                            controller: _searchController,
                            style: const TextStyle(color: Colors.white),
                            onChanged: _onSearchChanged,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (value) async {
                              final query = value.trim().toLowerCase();
                              if (query.isEmpty) {
                                FocusScope.of(context).unfocus();
                                setState(() {
                                  _selectedWord = null;
                                  _wordHistory.clear();
                                  _suggestions = [];
                                });
                                return;
                              }
                              FocusScope.of(context).unfocus();
                              var candidates = _suggestions;
                              if (candidates.isEmpty) {
                                candidates = await DatabaseHelper.instance.searchPrefix(query);
                              }
                              final exact = candidates.where(
                                (item) => (item['word'] as String).toLowerCase() == query,
                              ).toList();
                              if (exact.isNotEmpty) {
                                final match = exact.first;
                                _selectWord(match['id'], isAdvanced: match['isAdvanced'] ?? false);
                              } else {
                                final enc = Uri.encodeComponent(value.trim());
                                if (context.mounted && _allowExternalLookups) {
                                  showDialog(
                                    context: context,
                                    builder: (ctx) => AlertDialog(
                                      backgroundColor: const Color(0xFF121826),
                                      title: Text(value.trim(), style: const TextStyle(color: Colors.white)),
                                      content: const Text(
                                        "Not found in offline dictionaries. Look it up online?",
                                        style: TextStyle(color: Colors.white70, fontSize: 13),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(ctx),
                                          child: const Text("Close", style: TextStyle(color: Colors.white54)),
                                        ),
                                        TextButton(
                                          onPressed: () {
                                            Navigator.pop(ctx);
                                            launchUrl(
                                              Uri.parse("https://en.wiktionary.org/wiki/$enc"),
                                              mode: LaunchMode.externalApplication,
                                            );
                                          },
                                          child: const Text("Wiktionary", style: TextStyle(color: Color(0xFF2DD4BF))),
                                        ),
                                        TextButton(
                                          onPressed: () {
                                            Navigator.pop(ctx);
                                            launchUrl(
                                              Uri.parse("https://www.urbandictionary.com/define.php?term=$enc"),
                                              mode: LaunchMode.externalApplication,
                                            );
                                          },
                                          child: const Text("Urban Dict", style: TextStyle(color: Color(0xFF2DD4BF))),
                                        ),
                                      ],
                                    ),
                                  );
                                }
                                final fuzzy = await DatabaseHelper.instance.suggestSimilarWords(query);
                                if (mounted && fuzzy.isNotEmpty) {
                                  setState(() => _suggestions = fuzzy);
                                }
                              }
                            },
                            decoration: InputDecoration(
                              hintText: "Search words, definitions...",
                              hintStyle: const TextStyle(color: Colors.white54),
                              prefixIcon: const Icon(Icons.search, color: Colors.white70),
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _isListening ? Icons.mic_off : Icons.mic,
                                  color: _isListening ? Colors.redAccent : accentAmber,
                                ),
                                onPressed: _toggleVoiceSearch,
                              ),
                              filled: true,
                              fillColor: cardBg,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: BorderSide(
                                  color: _isWireframe ? const Color(0xFF4B5563) : Colors.transparent,
                                  width: _isWireframe ? 1.5 : 0.0,
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: BorderSide(
                                  color: _isWireframe ? const Color(0xFF4B5563) : Colors.transparent,
                                  width: _isWireframe ? 1.5 : 0.0,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(24),
                                borderSide: BorderSide(color: currentAccent, width: 1.5),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: currentAccent,
                            foregroundColor: Colors.black,
                            shape: const CircleBorder(),
                            padding: const EdgeInsets.all(15),
                            elevation: 0,
                          ),
                          onPressed: () async {
                            final query = _searchController.text.trim().toLowerCase();
                            if (query.isEmpty) return;
                            FocusScope.of(context).unfocus();
                            var candidates = _suggestions;
                            if (candidates.isEmpty) {
                              candidates = await DatabaseHelper.instance.searchPrefix(query);
                            }
                            if (candidates.isNotEmpty) {
                              final match = candidates.firstWhere(
                                (item) => (item['word'] as String).toLowerCase() == query,
                                orElse: () => candidates.first,
                              );
                              _selectWord(match['id'], isAdvanced: match['isAdvanced'] ?? false);
                            }
                          },
                          child: const Text("Go", style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    if (_suggestions.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Expanded(
                        child: ListView.builder(
                          itemCount: _suggestions.length,
                          itemBuilder: (context, index) {
                            final item = _suggestions[index];
                            final isSelected = index == _selectedIndex;
                            return Card(
                              color: isSelected ? const Color(0xFF334155) : cardBg,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: BorderSide(
                                  color: isSelected ? accentAmber : (_isWireframe ? const Color(0xFF334155) : Colors.transparent),
                                  width: 1.5,
                                ),
                              ),
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              child: ListTile(
                                title: Text(
                                  item['word'],
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                                ),
                                subtitle: item['ipa'] != null
                                    ? Text(item['ipa'], style: TextStyle(color: accentAmber))
                                    : null,
                                onTap: () => _selectWord(item['id']),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
      ),
    );
  }

  Widget _buildInteractiveDefinition(String text, Color accent) {
    final tokens = RegExp(r"([a-zA-Z'-]+|[^a-zA-Z'-]+)").allMatches(text);
    final spans = <InlineSpan>[];
    for (final m in tokens) {
      final tok = m.group(0)!;
      final lower = tok.toLowerCase();
      final isHard = RegExp(r"^[a-zA-Z]{1,}$").hasMatch(tok) && !_commonLongWords.contains(lower);
      if (isHard) {
        spans.add(
          TextSpan(
            text: tok,
            style: TextStyle(
              color: Colors.white,
              decoration: TextDecoration.underline,
              decorationStyle: TextDecorationStyle.dotted,
              decorationColor: accent,
              decorationThickness: 1.8,
            ),
            recognizer: TapGestureRecognizer()..onTap = () => _lookupTappedWord(tok),
          ),
        );
      } else {
        spans.add(TextSpan(text: tok));
      }
    }
    return Text.rich(
      TextSpan(
        style: const TextStyle(fontSize: 16, color: Colors.white, height: 1.35),
        children: spans,
      ),
    );
  }

  void _showPeekSheet(WordEntry details, bool isAdv) {
    final accent = currentAccent;
    final sense = details.senses.isNotEmpty ? details.senses.first : null;
    final defText = sense == null ? "" : (_isPlainMode ? (sense.simpleDefinition ?? sense.definition) : sense.definition);
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xF00F172A),
      barrierColor: Colors.black38,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentText = sense == null
              ? ""
              : (_isPlainMode ? (sense.simpleDefinition ?? sense.definition) : sense.definition);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        details.word,
                        style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.volume_up_rounded, color: accent),
                      onPressed: () => TtsService.instance.speak(details.word),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                Row(
                  children: [
                    if (sense != null)
                      Text(
                        sense.partOfSpeech.toUpperCase(),
                        style: TextStyle(color: accent, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    const Spacer(),
                    ChoiceChip(
                      label: const Text("Plain English", style: TextStyle(fontSize: 11)),
                      selected: _isPlainMode,
                      onSelected: (v) {
                        setState(() => _isPlainMode = true);
                        setSheetState(() {});
                      },
                    ),
                    const SizedBox(width: 6),
                    ChoiceChip(
                      label: const Text("Scholar", style: TextStyle(fontSize: 11)),
                      selected: !_isPlainMode,
                      onSelected: (v) {
                        setState(() => _isPlainMode = false);
                        setSheetState(() {});
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(currentText.isEmpty ? defText : currentText, style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.4)),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (widget.isPeekOverlay)
                      TextButton.icon(
                        onPressed: () => _processTextChannel.invokeMethod('openAccessibilitySettings'),
                        icon: Icon(Icons.auto_awesome, size: 16, color: accent),
                        label: Text("Instant Highlight Settings", style: TextStyle(color: accent, fontSize: 12)),
                      )
                    else
                      const SizedBox.shrink(),
                    TextButton(
                      onPressed: () {
                        if (widget.isPeekOverlay) {
                          _processTextChannel.invokeMethod('openFullEntry', details.word);
                          return;
                        }
                        Navigator.pop(ctx);
                        if (_selectedWord != null) _wordHistory.add(_selectedWord!);
                        _searchController.text = details.word;
                        _selectWord(details.id, isAdvanced: isAdv);
                      },
                      child: Text("View Full Entry →", style: TextStyle(color: accent, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      if (widget.isPeekOverlay && mounted) {
        _processTextChannel.invokeMethod('closePeek');
      }
    });
  }

  Widget _buildWordBreakdown(String word, Color accent) {
    if (!_showWordRoots) return const SizedBox.shrink();
    const roots = {
      "enter": "enter- (intestines)", "neur": "neur- (nerve)", "itis": "-itis (inflammation)",
      "rota": "rota- (wheel-shaped)", "virus": "virus (poison/germ)", "bio": "bio- (life)",
      "logy": "-logy (study of)", "path": "path- (disease)", "derm": "derm- (skin)",
      "gastr": "gastr- (stomach)", "card": "card- (heart)", "psych": "psych- (mind)",
      "auto": "auto- (self)", "phil": "phil- (loving)", "phob": "phob- (fear of)",
      "tele": "tele- (far/distant)", "scope": "-scope (instrument for viewing)",
    };
    final w = word.toLowerCase();
    final hits = roots.entries.where((e) => w.contains(e.key)).map((e) => e.value).toList();
    if (hits.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text("WORD BREAKDOWN", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: accent)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: hits.map((h) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(8), border: Border.all(color: accent.withOpacity(0.4))),
          child: Text(h, style: const TextStyle(fontSize: 12, color: Colors.white)),
        )).toList()),
      ]),
    );
  }

  Widget _buildWordDetailCard(WordEntry entry, Color accent, Color cardBg) {
    return Card(
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: _isWireframe ? const Color(0xFF4B5563) : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: SelectionArea(
          child: SingleChildScrollView(
            child: RepaintBoundary(
              key: _cardCaptureKey,
              child: Container(
                color: cardBg,
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
              if (_wordHistory.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10.0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ActionChip(
                      avatar: Icon(Icons.arrow_back_rounded, size: 16, color: accent),
                      label: Text(
                        "Back to ${_wordHistory.last.word}",
                        style: TextStyle(fontSize: 12, color: accent, fontWeight: FontWeight.w600),
                      ),
                      backgroundColor: Colors.transparent,
                      side: BorderSide(color: accent.withOpacity(0.5)),
                      onPressed: () {
                        final prev = _wordHistory.removeLast();
                        setState(() {
                          _selectedWord = prev;
                          _searchController.text = prev.word;
                        });
                      },
                    ),
                  ),
                ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _showHeadwordActionsSheet(entry, accent),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        entry.word,
                        softWrap: true,
                        style: TextStyle(
                          fontSize: entry.word.split(" ").fold<int>(0, (m, w) => w.length > m ? w.length : m) > 13 ? 22.0 : (entry.word.split(" ").fold<int>(0, (m, w) => w.length > m ? w.length : m) > 10 ? 25.0 : 28.0),
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          height: 1.2,
                          decoration: TextDecoration.underline,
                          decorationStyle: TextDecorationStyle.dotted,
                          decorationColor: accent.withOpacity(0.75),
                          decorationThickness: 1.5,
                        ),
                      ),
                    ),
                  ),
                  if (entry.ipa != null && entry.ipa!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(entry.ipa!, style: TextStyle(fontSize: 15, color: accent, fontStyle: FontStyle.italic)),
                  ],
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: accent.withOpacity(0.4)),
                      backgroundColor: Colors.white.withOpacity(0.05),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    icon: Icon(Icons.volume_up_rounded, color: accent, size: 18),
                    label: const Text("Pronounce", style: TextStyle(fontSize: 13)),
                    onPressed: () => TtsService.instance.speak(entry.word),
                  ),
                ],
              ),
              const Divider(color: Colors.white24, height: 24),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                ChoiceChip(
                  label: const Text("Plain English", style: TextStyle(fontSize: 12)),
                  selected: _isPlainMode,
                  selectedColor: accent.withOpacity(0.25),
                  onSelected: (_) => setState(() => _isPlainMode = true),
                ),
                ChoiceChip(
                  label: const Text("Scholar", style: TextStyle(fontSize: 12)),
                  selected: !_isPlainMode,
                  selectedColor: accent.withOpacity(0.25),
                  onSelected: (_) => setState(() => _isPlainMode = false),
                ),
                FilterChip(
                  label: const Text("Roots", style: TextStyle(fontSize: 11)),
                  selected: _showWordRoots,
                  selectedColor: accent.withOpacity(0.25),
                  onSelected: (v) => setState(() => _showWordRoots = v),
                ),
              ]),
              const SizedBox(height: 12),
              ...entry.senses.asMap().entries.map((e) {
                final idx = e.key;
                final sense = e.value;
                final hasPlain = _isDistinctPlain(sense.simpleDefinition, sense.definition);
                final primaryText = (_isPlainMode && hasPlain) ? sense.simpleDefinition! : sense.definition;
                final showAlt = _isPlainMode && hasPlain && _expandedScholarSenses.contains(idx);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: _isWireframe ? Colors.transparent : Colors.white12,
                          borderRadius: BorderRadius.circular(_isWireframe ? 20 : 6),
                          border: Border.all(
                            color: _isWireframe ? const Color(0xFF6B7280) : Colors.transparent,
                            width: 1.0,
                          ),
                        ),
                        child: Text(
                          sense.partOfSpeech.toUpperCase(),
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white70),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildInteractiveDefinition(primaryText, accent),
                      if (_isPlainMode && hasPlain)
                        TextButton(
                          style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 28)),
                          onPressed: () => setState(() => showAlt ? _expandedScholarSenses.remove(idx) : _expandedScholarSenses.add(idx)),
                          child: Text(showAlt ? "Hide Scholar Definition" : "Show Scholar Definition", style: TextStyle(fontSize: 12, color: accent)),
                        ),
                      if (showAlt)
                        Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 4),
                          child: _buildInteractiveDefinition(sense.definition, accent),
                        ),
                      if (sense.example != null && sense.example!.isNotEmpty && entry.word.toLowerCase().split(RegExp(r"\s+")).where((w) => w.length > 3).every((w) => sense.example!.toLowerCase().contains(w.substring(0, w.length > 4 ? 4 : w.length)))) ...[
                        const SizedBox(height: 6),
                        Text(
                          "“${sense.example}”",
                          style: const TextStyle(fontSize: 14, color: Colors.white60, fontStyle: FontStyle.italic),
                        ),
                      ]
                    ],
                  ),
                );
              }),
              _buildWordBreakdown(entry.word, accent),
              if (entry.synonyms.isNotEmpty) ...[
                const Divider(color: Colors.white24, height: 24),
                Text("SYNONYMS", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: accent)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: entry.synonyms.map((s) => ActionChip(
                    label: Text(s, style: const TextStyle(fontSize: 13, color: Colors.white)),
                    backgroundColor: _isWireframe ? Colors.transparent : Colors.white10,
                    side: BorderSide(color: accent.withOpacity(0.45)),
                    onPressed: () => _lookupTappedWord(s),
                  )).toList(),
                ),
              ],
              if (entry.antonyms.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text("ANTONYMS", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1, color: Colors.white70)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: entry.antonyms.map((a) => ActionChip(
                    label: Text(a, style: const TextStyle(fontSize: 13, color: Colors.white)),
                    backgroundColor: _isWireframe ? Colors.transparent : Colors.white10,
                    side: const BorderSide(color: Colors.white24),
                    onPressed: () => _lookupTappedWord(a),
                  )).toList(),
                ),
              ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _buildIdleView(Color ac, Color bg) {
    final w = _wotd;
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      if (w != null) InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _selectedWord = w),
        child: Container(width: double.infinity, padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _isWireframe ? const Color(0xFF4B5563) : ac.withOpacity(0.35), width: 1.5)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(_wotdOff == 0 ? 'WORD OF THE DAY' : 'RANDOM WORD', style: TextStyle(color: ac, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
              InkWell(onTap: () => _loadWotd(o: _wotdOff + 1), child: Icon(Icons.shuffle_rounded, size: 18, color: ac)),
            ]),
            const SizedBox(height: 6),
            Text(w.word, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
            if (w.ipa != null && w.ipa!.isNotEmpty) Text(w.ipa!, style: TextStyle(color: ac, fontSize: 13)),
            if (w.senses.isNotEmpty) ...[const SizedBox(height: 8), Text('${w.senses.first.partOfSpeech} • ${w.senses.first.definition}', maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 14))],
          ]))),
      const SizedBox(height: 20),
      Text(_isAdvanced ? "Scholar mode: literary & advanced lexicons." : "Offline, fast & zero tracking.", style: const TextStyle(color: Colors.white38, fontSize: 13)),
    ]);
  }

  bool _isDistinctPlain(String? plain, String scholar) {
    if (plain == null || plain.trim().isEmpty) return false;
    final pClean = plain.trim().toLowerCase().replaceAll(RegExp(r"[^a-z0-9\s]"), "");
    final sClean = scholar.trim().toLowerCase().replaceAll(RegExp(r"[^a-z0-9\s]"), "");
    if (pClean.isEmpty || pClean == sClean) return false;
    final pw = pClean.split(RegExp(r"\s+")).where((w) => w.isNotEmpty).toSet();
    final sw = sClean.split(RegExp(r"\s+")).where((w) => w.isNotEmpty).toSet();
    if (pw.isEmpty || sw.isEmpty) return true;
    final overlap = pw.intersection(sw).length;
    final maxLen = pw.length > sw.length ? pw.length : sw.length;
    return (overlap / maxLen) < 0.80;
  }

  int _laymanScore(String title, String extract, bool hasImg) {
    final t = '$title $extract'.toLowerCase();
    int score = hasImg ? 20 : 0;
    for (final k in ['snake','reptile','constrictor','pythonidae','boidae','animal','mammal','bird','fish','insect','amphibian','species','genus','plant','tree','flower','fruit','shrub','herb','native to','ski','skiing','alpine','sport','technique','idiom','phrase','expression','figure of speech','etymology','origin']) {
      if (t.contains(k)) score += 15;
    }
    for (final k in ['programming language','software','computer','fashion accessory','clothing accessory','scarf','feathers','rock band','musical group','band','album','song','studio album','girl group','is a town','municipality','district of','city in','village in']) {
      if (t.contains(k)) score -= 25;
    }
    for (final k in ['singer','songwriter','actress','actor','anthropologist','comedy troupe','politician','surname','given name','born ','was a ','was an ']) {
      if (t.contains(k)) score -= 35;
    }
    return score;
  }

  void _showHeadwordActionsSheet(WordEntry entry, Color accent) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.word, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Colors.white)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: BorderSide(color: accent.withOpacity(0.5)), backgroundColor: Colors.white.withOpacity(0.06), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                    icon: Icon(Icons.photo_outlined, color: accent, size: 18),
                    label: const Text("Photo"),
                    onPressed: () {
                      Navigator.pop(ctx);
                      String rawDef = '';
                      if (entry.senses.isNotEmpty) {
                        final goodSense = entry.senses.firstWhere(
                          (s) {
                            final d = s.definition.toLowerCase();
                            return !d.contains('surname') && !d.contains('given name') && !d.contains('plural of');
                          },
                          orElse: () => entry.senses.first,
                        );
                        final low = goodSense.definition.toLowerCase();
                        if (!low.contains('surname') && !low.contains('given name') && !low.contains('plural of')) {
                          rawDef = goodSense.definition.replaceAll(RegExp(r'[^a-zA-Z0-9 ]'), ' ').trim();
                        }
                      }
                      final hint = rawDef.split(RegExp(r'\s+')).where((w) => w.length > 3).take(3).join(' ');
                      _showPhotoPopup(entry.word, accent, hint: hint);
                    },
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: BorderSide(color: accent.withOpacity(0.5)), backgroundColor: Colors.white.withOpacity(0.06), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                    icon: Icon(Icons.copy_rounded, color: accent, size: 18),
                    label: const Text("Copy"),
                    onPressed: () {
                      Navigator.pop(ctx);
                      Clipboard.setData(ClipboardData(text: _formatEntryText(entry)));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Copied to clipboard"), duration: Duration(seconds: 1)));
                    },
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: BorderSide(color: accent.withOpacity(0.5)), backgroundColor: Colors.white.withOpacity(0.06), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                    icon: Icon(Icons.share_rounded, color: accent, size: 18),
                    label: const Text("Share"),
                    onPressed: () {
                      Navigator.pop(ctx);
                      Share.share(_formatEntryText(entry));
                    },
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: BorderSide(color: accent.withOpacity(0.5)), backgroundColor: Colors.white.withOpacity(0.06), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                    icon: Icon(Icons.crop_free_rounded, color: accent, size: 18),
                    label: const Text("Capture"),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _captureAndShareCard(entry.word);
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<List<Map<String, String?>>> _fetchPhotoCandidates(String word, {String hint = ''}) async {
    final encoded = Uri.encodeComponent(word.trim());
    final list = <Map<String, dynamic>>[];
    final seen = <String>{};
    void addC(String title, String? img, String? txt, String label) {
      final k = title.trim().toLowerCase();
      if (k.isEmpty || seen.contains(k)) return;
      seen.add(k);
      list.add({'img': img, 'txt': txt, 'label': label, 'score': _laymanScore(title, txt ?? '', img != null)});
    }
    try {
      final r = await http.get(Uri.parse("https://en.wikipedia.org/api/rest_v1/page/summary/$encoded")).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        final d = jsonDecode(r.body) as Map<String, dynamic>;
        final type = (d["type"] as String?) ?? "";
        final title = (d["title"] as String?)?.trim() ?? word;
        final ext = (d["extract"] as String?)?.trim() ?? "";
        final img = (d["thumbnail"] as Map<String, dynamic>?)?["source"] as String?;
        final eMain = ext.toLowerCase();
        final isPopMedia = eMain.contains("is a song by") || eMain.contains("is a single by") || eMain.contains("studio album") || eMain.contains("is an album by") || eMain.contains("is a film") || eMain.contains("television series") || eMain.contains("girl group") || eMain.contains("boy band") || eMain.contains("rock band") || eMain.contains("pop band");
        if (type != "disambiguation" && !eMain.contains("may refer to:") && !isPopMedia && (img != null || ext.isNotEmpty)) {
          addC(title, img, ext.isNotEmpty ? ext : null, "Wikipedia ($title)");
        }
      }
      final q = hint.isNotEmpty ? '$word $hint' : word;
      final sr = await http.get(Uri.parse("https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch=${Uri.encodeComponent(q)}&srlimit=6&format=json")).timeout(const Duration(seconds: 8));
      if (sr.statusCode == 200) {
        final hits = ((jsonDecode(sr.body) as Map<String, dynamic>)["query"] as Map<String, dynamic>?)?["search"] as List<dynamic>? ?? [];
        for (final hit in hits) {
          final title = (hit["title"] as String?)?.trim() ?? "";
          final tLow = title.toLowerCase();
          final wClean = word.trim().toLowerCase();
          final wSing = wClean.endsWith('s') && wClean.length > 3 ? wClean.substring(0, wClean.length - 1) : wClean;
          if (title.isEmpty || tLow.contains("disambiguation") || tLow.startsWith("killing of ") || tLow.startsWith("murder of ") || tLow.startsWith("shooting of ") || tLow.startsWith("assassination of ") || (!tLow.contains(wClean) && !tLow.contains(wSing))) continue;
          final r2 = await http.get(Uri.parse("https://en.wikipedia.org/api/rest_v1/page/summary/${Uri.encodeComponent(title)}")).timeout(const Duration(seconds: 8));
          if (r2.statusCode == 200) {
            final d2 = jsonDecode(r2.body) as Map<String, dynamic>;
            final e2 = (d2["extract"] as String?)?.trim() ?? "";
            final i2 = (d2["thumbnail"] as Map<String, dynamic>?)?["source"] as String?;
            final eLow = e2.toLowerCase();
            if (eLow.contains("fatally shot") || eLow.contains("shot and killed") || eLow.contains("was murdered") || eLow.contains("is a song by") || eLow.contains("is a single by") || eLow.contains("studio album") || eLow.contains("is an album by") || eLow.contains("is a film") || eLow.contains("television series") || eLow.contains("girl group") || eLow.contains("boy band") || eLow.contains("rock band") || eLow.contains("pop band")) continue;
            if ((d2["type"] as String?) != "disambiguation" && (i2 != null || e2.isNotEmpty)) {
              addC(title, i2, e2.isNotEmpty ? e2 : null, "Wikipedia ($title)");
            }
          }
        }
      }
    } catch (_) {}
    if (list.isNotEmpty) {
      list.sort((a, b) => (b['score'] as int).compareTo(a['score'] as int));
      return list.map((c) => {"img": c['img'] as String?, "txt": c['txt'] as String?, "label": c['label'] as String?}).toList();
    }
    return [];
  }

  Future<void> _showPhotoPopup(String word, Color accent, {String hint = ''}) async {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF121826),
        title: Text(word, style: const TextStyle(color: Colors.white)),
        content: FutureBuilder<List<Map<String, String?>>>(
          future: _fetchPhotoCandidates(word, hint: hint),
          builder: (c, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
            }
            if (snap.hasError || !snap.hasData || snap.data!.isEmpty) {
              return Text(hint.isNotEmpty ? "Definition: $hint\n\nNo relevant photo available for \"$word\"." : "No relevant photo available for \"$word\" right now.", style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4));
            }
            final items = snap.data!;
            int idx = 0;
            return StatefulBuilder(
              builder: (ctx2, setDlgState) {
                final cur = items[idx];
                final img = cur["img"];
                final txt = cur["txt"];
                final label = cur["label"];
                return SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (img != null) ...[ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(img)), const SizedBox(height: 8)],
                      if (label != null && label.isNotEmpty) ...[Text(label, style: TextStyle(color: accent, fontSize: 11, fontWeight: FontWeight.bold)), const SizedBox(height: 4)],
                      if (txt != null && txt.isNotEmpty) Text(txt, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                      if (items.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text("${idx + 1} / ${items.length}", style: const TextStyle(color: Colors.white54, fontSize: 12)),
                            TextButton.icon(onPressed: () => setDlgState(() => idx = (idx + 1) % items.length), icon: Icon(Icons.arrow_forward_rounded, size: 16, color: accent), label: Text("Next", style: TextStyle(color: accent, fontWeight: FontWeight.w600))),
                          ],
                        ),
                      ],
                    ],
                  ),
                );
              },
            );
          },
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text("Close", style: TextStyle(color: accent)))],
      ),
    );
  }


}
