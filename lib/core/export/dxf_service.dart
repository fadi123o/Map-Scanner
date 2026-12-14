import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../geometry/scale_and_perspective.dart';

class DxfLineEntity {
  final Point2D start;
  final Point2D end;
  final String layer;

  const DxfLineEntity({
    required this.start,
    required this.end,
    this.layer = '0',
  });
}

class DxfTextEntity {
  final Point2D position;
  final String text;
  final String layer;
  final double height;

  const DxfTextEntity({
    required this.position,
    required this.text,
    this.layer = '0',
    this.height = 1.0,
  });
}

/// خط متعدد (LWPOLYLINE) للمنحنيات والمضلعات والرسومات.
class DxfPolylineEntity {
  final List<Point2D> points;
  final bool closed;
  final String layer;

  const DxfPolylineEntity({
    required this.points,
    this.closed = false,
    this.layer = '0',
  });
}

class DxfDrawingData {
  final List<DxfLineEntity> lines;
  final List<Point2D> points;
  final List<DxfTextEntity> texts;

  const DxfDrawingData({
    required this.lines,
    required this.points,
    this.texts = const [],
  });
}

/// خدمة تصدير واستيراد ملفات أوتوكاد (ASCII DXF) الموسعة أوف لاين
/// تدعم LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC, POINT, TEXT/MTEXT
class DxfService {
  static Future<File> exportToDxf({
    required List<DxfLineEntity> lines,
    required List<Point2D> nodes,
    List<DxfPolylineEntity> polylines = const [],
    List<DxfTextEntity> texts = const [],
    String filePrefix = 'scanner_map_cad',
  }) async {
    final buf = StringBuffer();
    buf.writeln('0\nSECTION\n2\nHEADER\n0\nENDSEC');
    buf.writeln('0\nSECTION\n2\nENTITIES');

    for (final line in lines) {
      buf.writeln('0\nLINE\n8\n${line.layer}');
      buf.writeln('10\n${line.start.x.toStringAsFixed(4)}');
      buf.writeln('20\n${line.start.y.toStringAsFixed(4)}');
      buf.writeln('30\n0.0');
      buf.writeln('11\n${line.end.x.toStringAsFixed(4)}');
      buf.writeln('21\n${line.end.y.toStringAsFixed(4)}');
      buf.writeln('31\n0.0');
    }

    for (final pt in nodes) {
      buf.writeln('0\nPOINT\n8\nNODES');
      buf.writeln('10\n${pt.x.toStringAsFixed(4)}');
      buf.writeln('20\n${pt.y.toStringAsFixed(4)}');
      buf.writeln('30\n0.0');
    }

    for (final pl in polylines) {
      if (pl.points.length < 2) continue;
      buf.writeln('0\nLWPOLYLINE\n8\n${pl.layer}');
      buf.writeln('90\n${pl.points.length}');
      buf.writeln('70\n${pl.closed ? 1 : 0}');
      for (final p in pl.points) {
        buf.writeln('10\n${p.x.toStringAsFixed(4)}');
        buf.writeln('20\n${p.y.toStringAsFixed(4)}');
      }
    }

    for (final t in texts) {
      buf.writeln('0\nTEXT\n8\n${t.layer}');
      buf.writeln('10\n${t.position.x.toStringAsFixed(4)}');
      buf.writeln('20\n${t.position.y.toStringAsFixed(4)}');
      buf.writeln('30\n0.0');
      buf.writeln('40\n${t.height.toStringAsFixed(4)}');
      buf.writeln('1\n${t.text}');
    }

    buf.writeln('0\nENDSEC\n0\nEOF');

    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final file = File('${dir.path}/${filePrefix}_$stamp.dxf');
    await file.writeAsString(buf.toString());
    return file;
  }

  static Future<DxfDrawingData?> pickAndParseDxf() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['dxf'],
      withData: false,
    );
    if (result == null || result.files.isEmpty) return null;
    final path = result.files.single.path;
    if (path == null) return null;

    final content = await File(path).readAsString();
    return parseDxfContent(content);
  }

  static DxfDrawingData parseDxfContent(String content) {
    final rawLines = content.split(RegExp(r'\r?\n'));
    final lines = <DxfLineEntity>[];
    final points = <Point2D>[];
    final texts = <DxfTextEntity>[];

    int i = 0;
    while (i + 1 < rawLines.length) {
      final code = rawLines[i].trim();
      final val = rawLines[i + 1].trim();

      if (code == '0' && val == 'LINE') {
        i += 2;
        double? x1, y1, x2, y2;
        String layer = 'CAD_IMPORT';
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0') break;
          if (c == '8') layer = v;
          if (c == '10') x1 = double.tryParse(v);
          if (c == '20') y1 = double.tryParse(v);
          if (c == '11') x2 = double.tryParse(v);
          if (c == '21') y2 = double.tryParse(v);
          i += 2;
        }
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          lines.add(DxfLineEntity(start: Point2D(x1, y1), end: Point2D(x2, y2), layer: layer));
        }
        continue;
      }

      if (code == '0' && val == 'POINT') {
        i += 2;
        double? x, y;
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0') break;
          if (c == '10') x = double.tryParse(v);
          if (c == '20') y = double.tryParse(v);
          i += 2;
        }
        if (x != null && y != null) points.add(Point2D(x, y));
        continue;
      }

      if (code == '0' && val == 'LWPOLYLINE') {
        i += 2;
        String layer = 'CAD_IMPORT';
        final xs = <double>[];
        final ys = <double>[];
        bool closed = false;
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0') break;
          if (c == '8') layer = v;
          if (c == '70' && ((int.tryParse(v) ?? 0) & 1) == 1) closed = true;
          if (c == '10') {
            final px = double.tryParse(v);
            if (px != null) xs.add(px);
          }
          if (c == '20') {
            final py = double.tryParse(v);
            if (py != null) ys.add(py);
          }
          i += 2;
        }
        final count = math.min(xs.length, ys.length);
        for (int k = 0; k + 1 < count; k++) {
          lines.add(DxfLineEntity(
            start: Point2D(xs[k], ys[k]),
            end: Point2D(xs[k + 1], ys[k + 1]),
            layer: layer,
          ));
        }
        if (closed && count >= 3) {
          lines.add(DxfLineEntity(
            start: Point2D(xs[count - 1], ys[count - 1]),
            end: Point2D(xs[0], ys[0]),
            layer: layer,
          ));
        }
        continue;
      }

      if (code == '0' && val == 'POLYLINE') {
        i += 2;
        String layer = 'CAD_IMPORT';
        bool closed = false;
        final verts = <Point2D>[];
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0' && v == 'SEQEND') {
            i += 2;
            break;
          }
          if (c == '0' && v == 'VERTEX') {
            i += 2;
            double? vx, vy;
            while (i + 1 < rawLines.length) {
              final vc = rawLines[i].trim();
              final vv = rawLines[i + 1].trim();
              if (vc == '0') break;
              if (vc == '10') vx = double.tryParse(vv);
              if (vc == '20') vy = double.tryParse(vv);
              i += 2;
            }
            if (vx != null && vy != null) verts.add(Point2D(vx, vy));
            continue;
          }
          if (c == '8') layer = v;
          if (c == '70' && ((int.tryParse(v) ?? 0) & 1) == 1) closed = true;
          i += 2;
        }
        for (int k = 0; k + 1 < verts.length; k++) {
          lines.add(DxfLineEntity(start: verts[k], end: verts[k + 1], layer: layer));
        }
        if (closed && verts.length >= 3) {
          lines.add(DxfLineEntity(start: verts.last, end: verts.first, layer: layer));
        }
        continue;
      }

      if (code == '0' && (val == 'CIRCLE' || val == 'ARC')) {
        final isArc = val == 'ARC';
        i += 2;
        String layer = 'CAD_IMPORT';
        double? cx, cy, r;
        double startDeg = 0.0;
        double endDeg = 360.0;
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0') break;
          if (c == '8') layer = v;
          if (c == '10') cx = double.tryParse(v);
          if (c == '20') cy = double.tryParse(v);
          if (c == '40') r = double.tryParse(v);
          if (c == '50') startDeg = double.tryParse(v) ?? 0.0;
          if (c == '51') endDeg = double.tryParse(v) ?? 360.0;
          i += 2;
        }
        if (cx != null && cy != null && r != null && r > 0) {
          if (isArc && endDeg <= startDeg) endDeg += 360.0;
          const segments = 24;
          final sweep = endDeg - startDeg;
          Point2D? prev;
          for (int s = 0; s <= segments; s++) {
            final ang = (startDeg + (sweep * s / segments)) * math.pi / 180.0;
            final pt = Point2D(cx + r * math.cos(ang), cy + r * math.sin(ang));
            if (prev != null) {
              lines.add(DxfLineEntity(start: prev, end: pt, layer: layer));
            }
            prev = pt;
          }
        }
        continue;
      }

      if (code == '0' && (val == 'TEXT' || val == 'MTEXT')) {
        i += 2;
        String layer = 'CAD_TEXT';
        double? tx, ty;
        String textVal = '';
        while (i + 1 < rawLines.length) {
          final c = rawLines[i].trim();
          final v = rawLines[i + 1].trim();
          if (c == '0') break;
          if (c == '8') layer = v;
          if (c == '10') tx = double.tryParse(v);
          if (c == '20') ty = double.tryParse(v);
          if (c == '1') textVal = v;
          i += 2;
        }
        if (tx != null && ty != null && textVal.isNotEmpty) {
          texts.add(DxfTextEntity(position: Point2D(tx, ty), text: textVal, layer: layer));
        }
        continue;
      }

      i += 2;
    }

    return DxfDrawingData(lines: lines, points: points, texts: texts);
  }
}
