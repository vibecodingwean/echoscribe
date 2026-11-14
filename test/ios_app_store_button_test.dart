import 'package:echoscribe/widgets/ios_app_store_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  for (final outcome in ['success', 'false', 'exception']) {
    testWidgets('App Store action handles $outcome', (tester) async {
      MethodCall? launched;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        launched = call;
        if (outcome == 'exception') {
          throw PlatformException(code: 'unavailable');
        }
        return outcome == 'success';
      });
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: Center(child: IosAppStoreButton()))));
      await tester.tap(find.text('Open in the App Store'));
      await tester.pumpAndSettle();
      expect(launched?.method, 'launch');
      expect(launched?.arguments['url'],
          'https://apps.apple.com/app/id6818715372');
      expect(launched?.arguments['useWebView'], false);
      expect(find.text('Could not open the App Store. Please try again.'),
          outcome == 'success' ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
