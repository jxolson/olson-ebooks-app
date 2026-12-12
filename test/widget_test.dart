import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/main.dart';

void main() {
  testWidgets(
    'fresh install opens server setup with the Olson library address',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(const OlsonApp());
      await tester.pumpAndSettle();
      expect(find.text('Your library, anywhere'), findsOneWidget);
      await tester.tap(find.text('Connect to server'));
      await tester.pumpAndSettle();
      expect(find.text('Connect your library'), findsOneWidget);
      expect(find.text('http://192.168.6.150:8083'), findsOneWidget);
      expect(
        tester.widgetList<TextField>(find.byType(TextField)).last.obscureText,
        isTrue,
      );
    },
  );
}
