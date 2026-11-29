import 'package:echoscribe/config/whats_new.dart';
import 'package:echoscribe/widgets/whats_new_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester, {bool celebrate = true}) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return TextButton(
        onPressed: () => showLaunchOverlayDialog(
          context: context,
          title: "What's new",
          bullets: WhatsNewCopy.androidWhatsNewBullets,
          buttonLabel: WhatsNewCopy.androidWhatsNewButton,
          celebrateIos: celebrate,
        ),
        child: const Text('open'),
      );
    })));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Android celebration is prominent and dismissible',
      (tester) async {
    await open(tester);
    expect(find.text('Hello, iPhone!'), findsOneWidget);
    expect(find.text('EchoScribe is now on iOS.'), findsOneWidget);
    expect(find.text('Open in the App Store'), findsOneWidget);
    expect(find.textContaining('GPT-6.2 Astra Pro'), findsOneWidget);
    expect(find.textContaining('GPT Image 2.6 Sunburst'), findsOneWidget);
    expect(find.textContaining('Sharing or clearing'), findsOneWidget);
    await tester.ensureVisible(find.text('Let’s celebrate!'));
    await tester.tap(find.text('Let’s celebrate!'));
    await tester.pumpAndSettle();
    expect(find.text('Hello, iPhone!'), findsNothing);
  });

  for (final failWithException in [false, true]) {
    testWidgets(
        'store launch failure stays accessible inside celebration ($failWithException)',
        (tester) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (failWithException) {
          throw PlatformException(code: 'unavailable');
        }
        return false;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      await open(tester);
      await tester.ensureVisible(find.text('Open in the App Store'));
      await tester.tap(find.text('Open in the App Store'));
      await tester.pumpAndSettle();
      final error =
          find.text('Could not open the App Store. Please try again.');
      expect(find.descendant(of: find.byType(AlertDialog), matching: error),
          findsOneWidget);
      expect(
          find.ancestor(
              of: error,
              matching: find.byWidgetPredicate((widget) =>
                  widget is Semantics && widget.properties.liveRegion == true)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('ordinary overlays do not advertise iOS', (tester) async {
    await open(tester, celebrate: false);
    expect(find.text('Hello, iPhone!'), findsNothing);
    expect(find.text('Open in the App Store'), findsNothing);
  });

  testWidgets('celebration scrolls on small screens with large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester);
    await tester.ensureVisible(find.text('Open in the App Store'));
    expect(tester.takeException(), isNull);
    await tester
        .ensureVisible(find.text(WhatsNewCopy.androidWhatsNewBullets.last));
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Let’s celebrate!'));
    await tester.tap(find.text('Let’s celebrate!'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
