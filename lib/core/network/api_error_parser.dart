import 'dart:convert';
import 'package:dio/dio.dart';

/// Converts raw Dio / HTTP / Nginx / proxy responses into clean, user-readable
/// error messages — never leaking raw HTML tags to the UI while preserving the
/// real underlying cause (e.g. 413 Payload Too Large, 502 Bad Gateway, etc.).
class ApiErrorParser {
  ApiErrorParser._();

  static String parseDioException(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return 'Connection timed out. Please check your internet connection and try again.';
      case DioExceptionType.cancel:
        return 'Request was cancelled.';
      case DioExceptionType.connectionError:
        return 'No internet connection available. Please check your network and try again.';
      case DioExceptionType.badCertificate:
        return 'Secure connection failed. Please check your device date/time or network.';
      case DioExceptionType.badResponse:
        return parseHttpError(
          statusCode: error.response?.statusCode,
          responseData: error.response?.data,
          statusMessage: error.response?.statusMessage,
        );
      default:
        final raw = error.message ?? '';
        if (raw.toLowerCase().contains('socketexception') ||
            raw.toLowerCase().contains('failed host lookup')) {
          return 'Unable to reach server. Please check your internet connection.';
        }
        return 'Something went wrong. Please try again.';
    }
  }

  static String parseHttpError({
    int? statusCode,
    dynamic responseData,
    String? statusMessage,
  }) {
    // 1. Try parsing JSON map directly
    if (responseData is Map) {
      final extracted = _extractFromMap(responseData);
      if (extracted != null && extracted.isNotEmpty) {
        return _cleanMessage(extracted, statusCode: statusCode);
      }
    }

    // 2. If responseData is a String, check if it's JSON or HTML or plain text
    if (responseData is String && responseData.trim().isNotEmpty) {
      final trimmed = responseData.trim();

      // Try decoding JSON string first (e.g. when server sends JSON with text/plain header)
      if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
          (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is Map) {
            final extracted = _extractFromMap(decoded);
            if (extracted != null && extracted.isNotEmpty) {
              return _cleanMessage(extracted, statusCode: statusCode);
            }
          }
        } catch (_) {
          // Not valid JSON; fall through to HTML / plain-text check
        }
      }

      // If it looks like HTML (e.g. Nginx 413 / 502 / 504 page), NEVER show raw HTML
      if (looksLikeHtml(trimmed)) {
        return _friendlyMessageForStatusCode(
          statusCode,
          htmlTitle: _extractHtmlHeading(trimmed),
        );
      }

      return _cleanMessage(trimmed, statusCode: statusCode);
    }

    // 3. Fallback to status-code specific message (or statusMessage)
    return _friendlyMessageForStatusCode(
      statusCode,
      htmlTitle: statusMessage,
    );
  }

  /// Detects HTML payloads such as Nginx / Cloudflare / proxy error pages.
  static bool looksLikeHtml(String text) {
    final lower = text.toLowerCase();
    return lower.contains('<!doctype html') ||
        lower.contains('<html') ||
        lower.contains('<head>') ||
        lower.contains('<body>') ||
        RegExp(r'<\s*(html|head|body|title|h1|center|div|p|hr)\b', caseSensitive: false)
            .hasMatch(text);
  }

  static String? _extractFromMap(Map data) {
    // Check common message fields
    for (final key in ['message', 'error', 'detail', 'msg']) {
      final val = data[key];
      if (val is String && val.trim().isNotEmpty) {
        return val.trim();
      }
      if (val is Map) {
        final nested = _extractFromMap(val);
        if (nested != null && nested.isNotEmpty) return nested;
      }
    }

    // Check structured validation errors (List or Map)
    final errors = data['errors'];
    if (errors is List && errors.isNotEmpty) {
      final parts = <String>[];
      for (final item in errors) {
        if (item is String && item.trim().isNotEmpty) {
          parts.add(item.trim());
        } else if (item is Map) {
          final msg = item['message'] ?? item['msg'] ?? item['error'];
          if (msg != null && msg.toString().trim().isNotEmpty) {
            parts.add(msg.toString().trim());
          }
        }
      }
      if (parts.isNotEmpty) return parts.take(3).join('. ');
    } else if (errors is Map && errors.isNotEmpty) {
      final parts = <String>[];
      errors.forEach((key, value) {
        if (value is List && value.isNotEmpty) {
          parts.add('${value.first}');
        } else if (value != null && value.toString().trim().isNotEmpty) {
          parts.add(value.toString().trim());
        }
      });
      if (parts.isNotEmpty) return parts.take(3).join('. ');
    }

    return null;
  }

  static String? _extractHtmlHeading(String html) {
    final titleMatch = RegExp(
      r'<title[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    final h1Match = RegExp(
      r'<h1[^>]*>(.*?)</h1>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);

    final raw = h1Match?.group(1) ?? titleMatch?.group(1);
    if (raw == null) return null;

    final stripped = _stripHtmlTags(raw).trim();
    return stripped.isEmpty ? null : stripped;
  }

  static String _stripHtmlTags(String input) {
    return input
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _cleanMessage(String raw, {int? statusCode}) {
    if (looksLikeHtml(raw)) {
      return _friendlyMessageForStatusCode(
        statusCode,
        htmlTitle: _extractHtmlHeading(raw),
      );
    }

    // Even for JSON responses with 413, make the cause crystal-clear
    if (statusCode == 413 &&
        (raw.toLowerCase().contains('entity too large') ||
            raw.toLowerCase().contains('payload too large'))) {
      return _friendlyMessageForStatusCode(413);
    }

    final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) {
      return _friendlyMessageForStatusCode(statusCode);
    }
    if (collapsed.length > 220) {
      return '${collapsed.substring(0, 217)}...';
    }
    return collapsed;
  }

  static String _friendlyMessageForStatusCode(int? statusCode, {String? htmlTitle}) {
    switch (statusCode) {
      case 400:
        return 'Invalid request details (Error 400). Please check all fields and try again.';
      case 401:
        return 'Your session has expired. Please log in again.';
      case 403:
        return 'Access denied (Error 403). You do not have permission for this action.';
      case 404:
        return 'Requested service was not found on the server (Error 404).';
      case 408:
        return 'Request timed out on the server (Error 408). Please try again.';
      case 413:
        return 'Uploaded documents/images are too large for the server (Error 413). Please re-upload photos or use smaller files and try again.';
      case 415:
        return 'Unsupported file format (Error 415). Please upload JPG, PNG, or PDF files.';
      case 422:
        return 'Some submitted fields are invalid (Error 422). Please verify your details and try again.';
      case 429:
        return 'Too many attempts. Please wait a moment and try again.';
      case 500:
        return 'Server encountered an internal error (Error 500). Please try again in a moment.';
      case 502:
        return 'Server is temporarily unreachable (Error 502 Bad Gateway). Please try again shortly.';
      case 503:
        return 'Service is temporarily unavailable (Error 503). Please try again shortly.';
      case 504:
        return 'Server took too long to respond (Error 504 Gateway Timeout). Please try again.';
      default:
        final cleanTitle = htmlTitle != null ? _stripHtmlTags(htmlTitle) : '';
        if (statusCode != null && cleanTitle.isNotEmpty) {
          return 'Server error ($statusCode: $cleanTitle). Please try again.';
        }
        if (statusCode != null) {
          return 'Server returned an unexpected error (Error $statusCode). Please try again.';
        }
        return 'Something went wrong while communicating with the server. Please try again.';
    }
  }
}
