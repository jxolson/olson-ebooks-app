import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olson_ebooks/reader.dart';
import 'package:olson_ebooks/storage.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  setUpAll(() async {
    final manifest = File(
      'build/native_assets/${Platform.operatingSystem}/native_assets.json',
    );
    final assets =
        (jsonDecode(await manifest.readAsString()) as Map)['native-assets']
            as Map;
    Pdfrx.pdfiumModulePath =
        ((assets.values.single as Map)['package:pdfium_dart/libpdfium'] as List)
                .last
            as String;
    await pdfrxInitialize();
  });

  for (final scenario in [
    'navigate',
    'resume',
    'mid-page resize',
    'resize at scroll limit',
  ]) {
    final resume = scenario == 'resume';
    testWidgets('PDF navigation and resizing from a wide viewer ($scenario)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(2560, 1795));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final folder = Directory.systemTemp.createTempSync('olson-pdf-test-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final atScrollLimit = scenario == 'resize at scroll limit';
      final book = atScrollLimit
          ? _ProgressRecordingBook(folder)
          : LocalBook(folder, 'Test', '', 'PDF', 'application/pdf');
      book.file.writeAsStringSync(_twoPagePdf());
      if (resume) {
        await tester.runAsync(() => book.writeProgress({'page': 2}));
      }
      await tester.pumpWidget(MaterialApp(home: BookReader(book: book)));
      final viewer = find.byType(PdfViewer);
      final next = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Next section',
      );
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (viewer.evaluate().isNotEmpty &&
            tester.widget<PdfViewer>(viewer).controller!.isReady &&
            (resume || tester.widget<IconButton>(next).onPressed != null)) {
          break;
        }
      }
      final controller = tester.widget<PdfViewer>(viewer).controller!;
      expect(controller.isReady, isTrue);
      if (scenario == 'mid-page resize' || atScrollLimit) {
        final firstPage = controller.layout.pageLayouts.first;
        await controller.goToPosition(
          documentOffset: Offset(0, firstPage.bottom - 260),
        );
        await tester.pumpAndSettle();
        expect(controller.pageNumber, 1);
        await tester.binding.setSurfaceSize(
          Size(420, atScrollLimit ? 850 : 760),
        );
        await tester.pumpAndSettle();
        expect(controller.pageNumber, 2);
        expect(find.text('1 / 2'), findsOneWidget);
        final resizedTop = controller.visibleRect.top;
        await tester.tap(next);
        await tester.pumpAndSettle();
        if (atScrollLimit) {
          expect(controller.visibleRect.top, closeTo(resizedTop, 0.01));
        }
        expect(find.text('2 / 2'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
        if (book is _ProgressRecordingBook) {
          expect(book.savedProgress, {'page': 2});
        }
        return;
      }
      if (!resume) {
        await tester.tap(next);
        await tester.pumpAndSettle();
      }
      expect(controller.pageNumber, 2);
      final page = controller.layout.pageLayouts[1];
      final top =
          (page.top - controller.visibleRect.top) * controller.currentZoom;
      expect(
        top,
        closeTo(controller.params.margin * controller.currentZoom, 1),
      );
      await tester.binding.setSurfaceSize(const Size(420, 760));
      await tester.pumpAndSettle();
      expect(controller.pageNumber, 2);
      expect(controller.visibleRect.left, lessThanOrEqualTo(page.left + 1));
      expect(
        controller.visibleRect.right,
        greaterThanOrEqualTo(page.right - 1),
      );
      if (resume) {
        await tester.binding.setSurfaceSize(const Size(2560, 1795));
        await tester.pumpAndSettle();
        await controller.setZoom(page.center, 2, duration: Duration.zero);
        await tester.pumpAndSettle();
        expect(controller.currentZoom, closeTo(2, 0.01));
        await tester.binding.setSurfaceSize(const Size(420, 760));
        await tester.pumpAndSettle();
        expect(controller.currentZoom, closeTo(2, 0.01));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  }
}

class _ProgressRecordingBook extends LocalBook {
  _ProgressRecordingBook(Directory folder)
    : super(folder, 'Test', '', 'PDF', 'application/pdf');

  Map<String, Object>? savedProgress;

  @override
  Future<void> writeProgress(Map<String, Object> value) async {
    savedProgress = value;
  }
}

String _twoPagePdf() {
  const marks = '0 0 0 rg 50 700 200 30 re f';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    for (var i = 0; i < 2; i++)
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 5 0 R >>',
    '<< /Length ${marks.length} >>\nstream\n$marks\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.writeln('${index + 1} 0 obj\n$object\nendobj');
  }
  final xref = pdf.length;
  pdf.writeln('xref\n0 ${offsets.length + 1}\n0000000000 65535 f ');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.writeln(
    'trailer\n<< /Root 1 0 R /Size ${offsets.length + 1} >>\nstartxref\n$xref\n%%EOF',
  );
  return pdf.toString();
}
