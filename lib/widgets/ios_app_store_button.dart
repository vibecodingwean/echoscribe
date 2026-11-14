import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

final Uri iosAppStoreUrl = Uri.parse('https://apps.apple.com/app/id6818715372');

class IosAppStoreButton extends StatefulWidget {
  const IosAppStoreButton({super.key});

  @override
  State<IosAppStoreButton> createState() => _IosAppStoreButtonState();
}

class _IosAppStoreButtonState extends State<IosAppStoreButton> {
  bool _opening = false;
  bool _failed = false;

  Future<void> _open() async {
    setState(() {
      _opening = true;
      _failed = false;
    });
    var opened = false;
    try {
      opened =
          await launchUrl(iosAppStoreUrl, mode: LaunchMode.externalApplication);
    } catch (_) {
      // External apps and browsers may be unavailable on the device.
    }
    if (!mounted) return;
    setState(() {
      _opening = false;
      _failed = !opened;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.icon(
            onPressed: _opening ? null : _open,
            icon: const Icon(Icons.apple),
            label: const Text('Open in the App Store',
                textAlign: TextAlign.center),
          ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'Could not open the App Store. Please try again.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
        ],
      );
}
