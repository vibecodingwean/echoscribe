import 'package:echoscribe/config/whats_new.dart';
import 'package:echoscribe/services/launch_overlay_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:io';

void main() {
  test('share launch never shows welcome or whats new', () {
    expect(
      decideLaunchOverlay(
        welcomeSeen: false,
        lastWhatsNewVersionCode: 0,
        currentVersionCode: 94,
        hasInitialShare: true,
      ),
      LaunchOverlayKind.none,
    );
    expect(
      decideLaunchOverlay(
        welcomeSeen: true,
        lastWhatsNewVersionCode: 0,
        currentVersionCode: 94,
        hasInitialShare: true,
      ),
      LaunchOverlayKind.none,
    );
  });

  test('first normal launch shows welcome and skips whats new', () {
    expect(
      decideLaunchOverlay(
        welcomeSeen: false,
        lastWhatsNewVersionCode: 0,
        currentVersionCode: 94,
        hasInitialShare: false,
      ),
      LaunchOverlayKind.welcome,
    );
  });

  test('after welcome a newer versionCode shows whats new once', () {
    expect(
      decideLaunchOverlay(
        welcomeSeen: true,
        lastWhatsNewVersionCode: 0,
        currentVersionCode: 94,
        hasInitialShare: false,
      ),
      LaunchOverlayKind.whatsNew,
    );
    expect(
      decideLaunchOverlay(
        welcomeSeen: true,
        lastWhatsNewVersionCode: 94,
        currentVersionCode: 94,
        hasInitialShare: false,
      ),
      LaunchOverlayKind.none,
    );
  });

  test('Android What’s New follows the current release version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final versionCode = int.parse(
      RegExp(r'^version: [^\n+]*\+(\d+)$', multiLine: true)
          .firstMatch(pubspec)!
          .group(1)!,
    );
    expect(WhatsNewCopy.androidReleaseVersionCode, versionCode);
  });

  test('existing users see the current release once, never over a share', () {
    expect(WhatsNewCopy.androidReleaseVersionCode, 141);
    for (final (previousVersion, shared, expected) in [
      (115, false, LaunchOverlayKind.whatsNew),
      (117, false, LaunchOverlayKind.whatsNew),
      (117, true, LaunchOverlayKind.none),
      (118, false, LaunchOverlayKind.whatsNew),
      (119, false, LaunchOverlayKind.whatsNew),
      (120, false, LaunchOverlayKind.whatsNew),
      (121, false, LaunchOverlayKind.whatsNew),
      (122, false, LaunchOverlayKind.whatsNew),
      (134, false, LaunchOverlayKind.whatsNew),
      (134, true, LaunchOverlayKind.none),
      (135, false, LaunchOverlayKind.whatsNew),
      (137, false, LaunchOverlayKind.whatsNew),
      (137, true, LaunchOverlayKind.none),
      (138, false, LaunchOverlayKind.whatsNew),
      (138, true, LaunchOverlayKind.none),
      (139, false, LaunchOverlayKind.whatsNew),
      (139, true, LaunchOverlayKind.none),
      (140, false, LaunchOverlayKind.whatsNew),
      (140, true, LaunchOverlayKind.none),
      (141, false, LaunchOverlayKind.none),
    ]) {
      expect(
        decideLaunchOverlay(
          welcomeSeen: true,
          lastWhatsNewVersionCode: previousVersion,
          currentVersionCode: WhatsNewCopy.androidReleaseVersionCode,
          hasInitialShare: shared,
        ),
        expected,
      );
    }
  });
}
