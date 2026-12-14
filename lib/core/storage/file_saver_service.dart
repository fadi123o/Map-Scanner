import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// حفظ الملفات في `Download/Scanner Map/` والصور في `Pictures/Scanner Map/`
/// عبر قناة أصلية (MediaStore) دون أي مكتبة إضافية أو إنترنت.
class FileSaverService {
  static const MethodChannel _channel = MethodChannel('com.scannermap.offline/files');
  static const String appFolderName = 'Scanner Map';

  /// ينسخ [source] إلى مجلد التنزيلات باسم [fileName]. يعيد المسار الظاهر أو null عند الفشل.
  static Future<String?> saveFileToDownloads({
    required File source,
    required String fileName,
    required String mimeType,
  }) async {
    try {
      return await _channel.invokeMethod<String>('saveToDownloads', {
        'sourcePath': source.path,
        'fileName': fileName,
        'mimeType': mimeType,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// يحفظ صورة في معرض الهاتف. يعيد المسار أو null عند الفشل.
  static Future<String?> saveImageToGallery({
    required Uint8List bytes,
    required String fileName,
    String mimeType = 'image/png',
  }) async {
    try {
      return await _channel.invokeMethod<String>('saveImageToGallery', {
        'bytes': bytes,
        'fileName': fileName,
        'mimeType': mimeType,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static String mimeForExtension(String ext) {
    switch (ext.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'pdf':
        return 'application/pdf';
      case 'csv':
        return 'text/csv';
      case 'dxf':
        return 'application/dxf';
      case 'json':
        return 'application/json';
      default:
        return 'application/octet-stream';
    }
  }

  /// يزيل المحارف غير المسموحة في أسماء الملفات.
  static String sanitizeFileName(String name) {
    final cleaned = name.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    return cleaned.isEmpty ? 'Scanner_Map' : cleaned;
  }

  static String timestampName([String prefix = 'Scanner_Map']) {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${prefix}_${n.year}${two(n.month)}${two(n.day)}_${two(n.hour)}${two(n.minute)}${two(n.second)}';
  }
}
