import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:ridenovo_rider_mobile_app/core/network/api_error_parser.dart';
import 'package:ridenovo_rider_mobile_app/core/utils/document_upload_helper.dart';

void main() {
  group('ApiErrorParser', () {
    test('converts Nginx 413 HTML response into user-friendly message without HTML tags', () {
      const nginxHtml = '''
<html>
<head><title>413 Request Entity Too Large</title></head>
<body>
<center><h1>413 Request Entity Too Large</h1></center>
<hr><center>nginx/1.24.0 (Ubuntu)</center>
</body>
</html>
''';

      final msg = ApiErrorParser.parseHttpError(
        statusCode: 413,
        responseData: nginxHtml,
      );

      expect(msg, isNot(contains('<html')));
      expect(msg, isNot(contains('<h1>')));
      expect(msg, isNot(contains('nginx')));
      expect(msg.toLowerCase(), contains('too large'));
      expect(msg, contains('413'));
    });

    test('converts Nginx 502 Bad Gateway HTML into clean message', () {
      const html502 = '<!DOCTYPE html><html><head><title>502 Bad Gateway</title></head><body><h1>502 Bad Gateway</h1></body></html>';
      final msg = ApiErrorParser.parseHttpError(statusCode: 502, responseData: html502);

      expect(msg, isNot(contains('<')));
      expect(msg, contains('502'));
    });

    test('extracts message from JSON map and JSON-encoded string', () {
      final fromMap = ApiErrorParser.parseHttpError(
        statusCode: 400,
        responseData: {'success': false, 'message': 'Invalid PAN number format'},
      );
      expect(fromMap, 'Invalid PAN number format');

      final fromJsonStr = ApiErrorParser.parseHttpError(
        statusCode: 422,
        responseData: '{"success":false,"message":"Driving license expired"}',
      );
      expect(fromJsonStr, 'Driving license expired');
    });

    test('handles DioException badResponse with HTML body cleanly', () {
      final err = DioException(
        requestOptions: RequestOptions(path: '/driver/kyc'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/driver/kyc'),
          statusCode: 413,
          data: '<html><title>413 Request Entity Too Large</title></html>',
        ),
      );

      final msg = ApiErrorParser.parseDioException(err);
      expect(msg, isNot(contains('<html')));
      expect(msg, contains('413'));
    });
  });

  group('DocumentUploadHelper', () {
    test('compresses large high-resolution image well under documentMaxBytes', () {
      // Generate a noisy 2400x1800 PNG (simulating a large phone camera photo)
      final large = img.Image(width: 2400, height: 1800);
      for (int y = 0; y < large.height; y += 2) {
        for (int x = 0; x < large.width; x += 2) {
          final r = (x * 7 + y * 13) % 256;
          final g = (x * 11 + y * 5) % 256;
          final b = (x * 3 + y * 17) % 256;
          large.setPixelRgb(x, y, r, g, b);
        }
      }
      final rawPng = Uint8List.fromList(img.encodePng(large));
      expect(rawPng.length, greaterThan(DocumentUploadHelper.documentMaxBytes));

      final compressed = DocumentUploadHelper.compressImageBytes(
        bytes: rawPng,
        maxDimension: DocumentUploadHelper.documentMaxDimension,
        minDimension: DocumentUploadHelper.documentMinDimension,
        maxBytes: DocumentUploadHelper.documentMaxBytes,
      );

      expect(compressed, isNotNull);
      expect(compressed!.length, lessThanOrEqualTo(DocumentUploadHelper.documentMaxBytes));
      // Verify output is a valid JPEG
      final decoded = img.decodeJpg(compressed);
      expect(decoded, isNotNull);
      expect(decoded!.width, lessThanOrEqualTo(DocumentUploadHelper.documentMaxDimension));
    });

    test('rejects oversized PDF with clear user-friendly exception', () async {
      final oversizedPdf = Uint8List(DocumentUploadHelper.maxPdfBytes + 50 * 1024);

      await expectLater(
        DocumentUploadHelper.prepareDocument(
          bytes: oversizedPdf,
          fileName: 'aadhar.pdf',
          extension: 'pdf',
        ),
        throwsA(
          isA<DocumentUploadException>().having(
            (e) => e.message,
            'message',
            allOf(contains('PDF'), contains('photo')),
          ),
        ),
      );
    });
  });
}
