import 'dart:typed_data';
import 'package:anchor/core/services/document_ai_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DocumentAiService', () {
    test('fails clearly instead of inventing details when no API key is set', () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      await expectLater(
        DocumentAiService.instance.analyzeDocument(imageBytes: bytes),
        throwsA(isA<DocumentAiException>()),
      );
    });

    test('fails clearly when the file cannot be read', () async {
      await expectLater(
        DocumentAiService.instance.analyzeDocument(imagePath: '/no/such/file.jpg'),
        throwsA(isA<DocumentAiException>()),
      );
    });
  });

  group('parseDocumentDate', () {
    test('reads the formats Gemini and users produce', () {
      final expected = DateTime(2026, 11, 20);
      for (final text in ['20 Nov 2026', '20 November 2026', '2026-11-20', '20/11/2026', ' 20-11-2026 ']) {
        expect(parseDocumentDate(text), expected, reason: text);
      }
    });

    test('returns null for text that is not a date', () {
      expect(parseDocumentDate('soon'), isNull);
    });
  });
}
