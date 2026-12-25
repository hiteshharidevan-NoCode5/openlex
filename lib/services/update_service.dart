import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class UpdateService {
  static const String _repo = 'hiteshharidevan-NoCode5/openlex';
  static const String _apiUrl = 'https://api.github.com/repos/$_repo/releases/latest';

  static Future<void> checkForUpdate(BuildContext context) async {
    try {
      final info = await PackageInfo.fromPlatform();
      final currentVersion = info.version.trim();

      final res = await http.get(
        Uri.parse(_apiUrl),
        headers: {'Accept': 'application/vnd.github+json'},
      );

      if (res.statusCode != 200) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not check for updates.')),
          );
        }
        return;
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final tagName = (data['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^v'), '').trim();
      final assets = (data['assets'] as List<dynamic>? ?? []);

      if (tagName.isEmpty || tagName == currentVersion) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('You are on the latest version (v$currentVersion).')),
          );
        }
        return;
      }

      Map<String, dynamic>? apkAsset;
      for (final a in assets) {
        final name = (a['name'] as String? ?? '').toLowerCase();
        if (name.endsWith('.apk')) {
          apkAsset = a as Map<String, dynamic>;
          break;
        }
      }

      if (apkAsset == null || !context.mounted) return;
      final downloadUrl = apkAsset['browser_download_url'] as String;

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Update Available: v$tagName'),
          content: Text('Current version: v$currentVersion\nA newer version is ready to download and install.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Later')),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                _downloadAndInstall(context, downloadUrl, tagName);
              },
              child: const Text('Update Now'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Update check failed. Check your internet connection.')),
        );
      }
    }
  }

  static Future<void> _downloadAndInstall(BuildContext context, String url, String version) async {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Downloading OpenLex v$version...')),
    );

    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/OpenLex-$version.apk');
      final res = await http.get(Uri.parse(url));
      await file.writeAsBytes(res.bodyBytes);
      await OpenFilex.open(file.path);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to download or launch the installer.')),
        );
      }
    }
  }
}
