import 'package:flutter/material.dart';
import 'ios_app_store_button.dart';

const String kLaunchOverlayRouteName = 'launchOverlay';

Future<bool> showLaunchOverlayDialog({
  required BuildContext context,
  required String title,
  required List<String> bullets,
  required String buttonLabel,
  bool celebrateIos = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    routeSettings: const RouteSettings(name: kLaunchOverlayRouteName),
    builder: (dialogContext) {
      return AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (celebrateIos) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Theme.of(dialogContext).colorScheme.primaryContainer,
                      Theme.of(dialogContext).colorScheme.tertiaryContainer,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  children: [
                    const Text('🎉 ✨ 🎊', style: TextStyle(fontSize: 36)),
                    const SizedBox(height: 12),
                    Text('Hello, iPhone!',
                        textAlign: TextAlign.center,
                        style: Theme.of(dialogContext)
                            .textTheme
                            .headlineMedium
                            ?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: Theme.of(dialogContext)
                                    .colorScheme
                                    .onPrimaryContainer)),
                    const SizedBox(height: 12),
                    Text('EchoScribe is now on iOS.',
                        textAlign: TextAlign.center,
                        style: Theme.of(dialogContext)
                            .textTheme
                            .titleLarge
                            ?.copyWith(
                                color: Theme.of(dialogContext)
                                    .colorScheme
                                    .onPrimaryContainer)),
                    const SizedBox(height: 8),
                    Text(
                        'A new chapter. The same idea: your API key, your data.\nCelebrate with us — discover EchoScribe for iPhone!',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Theme.of(dialogContext)
                                .colorScheme
                                .onPrimaryContainer)),
                    const SizedBox(height: 20),
                    const IosAppStoreButton(),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],
            for (final bullet in bullets)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('•  '),
                    Expanded(child: Text(bullet)),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(buttonLabel),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
