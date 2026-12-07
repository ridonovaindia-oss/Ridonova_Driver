import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Thrown when a picked document/image cannot be compressed within safe upload limits.
class DocumentUploadException implements Exception {
  final String message;
  const DocumentUploadException(this.message);

  @override
  String toString() => message;
}

class CompressedDocumentResult {
  final String base64DataUri;
  final String fileName;
  final String mimeType;
  final int originalBytes;
  final int compressedBytes;
  final bool wasCompressed;

  const CompressedDocumentResult({
    required this.base64DataUri,
    required this.fileName,
    required this.mimeType,
    required this.originalBytes,
    required this.compressedBytes,
    required this.wasCompressed,
  });

  String get formattedOriginalSize => DocumentUploadHelper.formatBytes(originalBytes);
  String get formattedCompressedSize => DocumentUploadHelper.formatBytes(compressedBytes);
}

class _ImageCompressionArgs {
  final Uint8List bytes;
  final int maxDimension;
  final int minDimension;
  final int maxBytes;

  const _ImageCompressionArgs({
    required this.bytes,
    required this.maxDimension,
    required this.minDimension,
    required this.maxBytes,
  });
}

/// Centralized image & document compression helper so uploads stay well below
/// server / reverse-proxy body limits (avoiding 413 Request Entity Too Large)
/// while keeping KYC documents sharp and OCR-readable.
class DocumentUploadHelper {
  DocumentUploadHelper._();

  /// Profile photos are small avatars — <= 80 KB keeps total KYC JSON compact.
  static const int profileMaxBytes = 80 * 1024;
  static const int profileMaxDimension = 600;
  static const int profileMinDimension = 320;

  /// KYC & Vehicle documents (Aadhar, PAN, DL, RC, Insurance) — <= 150 KB each
  /// ensures 4 docs in a single Base64 JSON request stay well under 1 MB.
  static const int documentMaxBytes = 150 * 1024;
  static const int documentMaxDimension = 1280;
  static const int documentMinDimension = 640;

  /// Non-compressible PDF limit per file so multi-document JSON stays under proxy limits.
  static const int maxPdfBytes = 350 * 1024;

  /// Native ImagePicker pre-downscale bounds to prevent OOM on 12MP-50MP cameras.
  static const double pickerMaxWidth = 1600;
  static const double pickerMaxHeight = 1600;
  static const int pickerImageQuality = 85;

  /// Compresses image bytes in a background isolate and returns a JPEG Base64 data URI.
  static Future<CompressedDocumentResult> prepareImage({
    required Uint8List bytes,
    required String fileName,
    bool isProfilePhoto = false,
  }) async {
    final originalBytes = bytes.length;
    final maxBytes = isProfilePhoto ? profileMaxBytes : documentMaxBytes;
    final maxDim = isProfilePhoto ? profileMaxDimension : documentMaxDimension;
    final minDim = isProfilePhoto ? profileMinDimension : documentMinDimension;

    final compressed = await compute(
      _compressImageInIsolate,
      _ImageCompressionArgs(
        bytes: bytes,
        maxDimension: maxDim,
        minDimension: minDim,
        maxBytes: maxBytes,
      ),
    );

    if (compressed == null) {
      throw const DocumentUploadException(
        'Could not process this image format. Please capture a photo or choose a JPG/PNG image.',
      );
    }

    final safeName = _ensureJpgExtension(fileName);
    final base64Uri = 'data:image/jpeg;base64,${base64Encode(compressed)}';

    debugPrint(
      '[DocumentUploadHelper] $safeName compressed: '
      '${formatBytes(originalBytes)} -> ${formatBytes(compressed.length)} '
      '(base64: ${formatBytes(base64Uri.length)})',
    );

    return CompressedDocumentResult(
      base64DataUri: base64Uri,
      fileName: safeName,
      mimeType: 'image/jpeg',
      originalBytes: originalBytes,
      compressedBytes: compressed.length,
      wasCompressed: compressed.length < originalBytes,
    );
  }

  /// Prepares any picked document (image or PDF).
  /// - Images (JPG/JPEG/PNG/WEBP) are automatically resized & compressed to JPEG.
  /// - PDFs are validated against [maxPdfBytes] so they don't trigger 413 errors.
  static Future<CompressedDocumentResult> prepareDocument({
    required Uint8List bytes,
    required String fileName,
    String? extension,
    bool isProfilePhoto = false,
  }) async {
    final ext = (extension ?? (fileName.contains('.') ? fileName.split('.').last : ''))
        .toLowerCase()
        .trim();

    if (ext == 'pdf') {
      if (bytes.length > maxPdfBytes) {
        throw DocumentUploadException(
          'Selected PDF is ${formatBytes(bytes.length)}, which exceeds the '
          '${formatBytes(maxPdfBytes)} limit per PDF. Please choose a smaller PDF '
          'or upload a clear photo instead (photos are compressed automatically).',
        );
      }
      final base64Uri = 'data:application/pdf;base64,${base64Encode(bytes)}';
      debugPrint(
        '[DocumentUploadHelper] PDF $fileName: '
        '${formatBytes(bytes.length)} (base64: ${formatBytes(base64Uri.length)})',
      );
      return CompressedDocumentResult(
        base64DataUri: base64Uri,
        fileName: fileName,
        mimeType: 'application/pdf',
        originalBytes: bytes.length,
        compressedBytes: bytes.length,
        wasCompressed: false,
      );
    }

    return prepareImage(
      bytes: bytes,
      fileName: fileName,
      isProfilePhoto: isProfilePhoto,
    );
  }

  /// Pure function safe for `compute()` isolate execution.
  /// Exposed as `compressImageBytes` for direct unit testing.
  static Uint8List? compressImageBytes({
    required Uint8List bytes,
    int maxDimension = documentMaxDimension,
    int minDimension = documentMinDimension,
    int maxBytes = documentMaxBytes,
  }) {
    return _compressImageInIsolate(
      _ImageCompressionArgs(
        bytes: bytes,
        maxDimension: maxDimension,
        minDimension: minDimension,
        maxBytes: maxBytes,
      ),
    );
  }

  static Uint8List? _compressImageInIsolate(_ImageCompressionArgs args) {
    final decoded = img.decodeImage(args.bytes);
    if (decoded == null) return null;

    // Fix EXIF rotation from phone cameras so documents aren't uploaded sideways
    img.Image working = img.bakeOrientation(decoded);

    // Step 1: Resize down to maxDimension preserving aspect ratio
    working = _resizeIfLarger(working, args.maxDimension);

    // Step 2: Step JPEG quality down until under maxBytes
    const qualitySteps = [78, 65, 52, 42, 32, 24];
    Uint8List encoded = Uint8List.fromList(img.encodeJpg(working, quality: qualitySteps.first));
    if (encoded.length <= args.maxBytes) {
      return encoded;
    }

    for (final q in qualitySteps.skip(1)) {
      encoded = Uint8List.fromList(img.encodeJpg(working, quality: q));
      if (encoded.length <= args.maxBytes) {
        return encoded;
      }
    }

    // Step 3: If still above maxBytes (e.g. dense high-detail scan), progressively
    // downscale dimensions while keeping quality readable.
    var targetDim = (working.width > working.height ? working.width : working.height);
    while (encoded.length > args.maxBytes && targetDim > args.minDimension) {
      targetDim = (targetDim * 0.78).round();
      if (targetDim < args.minDimension) targetDim = args.minDimension;
      working = _resizeIfLarger(working, targetDim);
      encoded = Uint8List.fromList(img.encodeJpg(working, quality: 38));
      if (encoded.length <= args.maxBytes) {
        return encoded;
      }
    }

    // Final best-effort compression at lowest readable quality
    if (encoded.length > args.maxBytes) {
      encoded = Uint8List.fromList(img.encodeJpg(working, quality: 25));
    }
    return encoded;
  }

  static img.Image _resizeIfLarger(img.Image image, int maxDim) {
    if (image.width <= maxDim && image.height <= maxDim) {
      return image;
    }
    if (image.width >= image.height) {
      return img.copyResize(
        image,
        width: maxDim,
        interpolation: img.Interpolation.linear,
      );
    } else {
      return img.copyResize(
        image,
        height: maxDim,
        interpolation: img.Interpolation.linear,
      );
    }
  }

  static String _ensureJpgExtension(String fileName) {
    if (fileName.isEmpty) return 'document.jpg';
    final dotIndex = fileName.lastIndexOf('.');
    if (dotIndex <= 0) return '$fileName.jpg';
    return '${fileName.substring(0, dotIndex)}.jpg';
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
