import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../geometry/coordinate_mapper.dart';
import '../geometry/scale_and_perspective.dart';
import '../vision/blueprint_processor.dart';

class SavedProjectSummary {
  final String name;
  final String filePath;
  final DateTime savedAt;

  const SavedProjectSummary({
    required this.name,
    required this.filePath,
    required this.savedAt,
  });
}

class LoadedProject {
  final String name;
  final ProcessedBlueprint blueprint;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, double)> measuredSegments;
  final List<ControlPointPair> controlPoints;
  final double? metersPerPixel;
  final double scaleDenom;
  final Map<String, dynamic> annotations;

  const LoadedProject({
    required this.name,
    required this.blueprint,
    required this.references,
    required this.measuredSegments,
    required this.controlPoints,
    required this.metersPerPixel,
    required this.scaleDenom,
    this.annotations = const {},
  });
}

/// خدمة حفظ واسترجاع المشاريع ومعايرة الكاميرا محلياً (100% أوف لاين)
class ProjectStorageService {
  static Future<File> _calibrationFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/camera_calibration.json');
  }

  static Future<void> saveCalibration(CameraCalibrationData data) async {
    final file = await _calibrationFile();
    await file.writeAsString(data.toJson());
  }

  static Future<CameraCalibrationData?> loadCalibration() async {
    final file = await _calibrationFile();
    if (!await file.exists()) return null;
    return CameraCalibrationData.fromJson(await file.readAsString());
  }

  static Future<Directory> _projectsDir() async {
    final dir = await getApplicationDocumentsDirectory();
    final pDir = Directory('${dir.path}/scanner_map_projects');
    if (!await pDir.exists()) await pDir.create(recursive: true);
    return pDir;
  }

  static Future<File> saveProject({
    required String name,
    required ProcessedBlueprint blueprint,
    required List<ReferenceMeasurement> references,
    required List<(Point2D, Point2D, double)> measuredSegments,
    required List<ControlPointPair> controlPoints,
    required double? metersPerPixel,
    required double scaleDenom,
    Map<String, dynamic> annotations = const {},
  }) async {
    final dir = await _projectsDir();
    final safeName = name.replaceAll(RegExp(r'[^\w\-أ-ي]'), '_');
    final projFolder = Directory('${dir.path}/$safeName');
    if (!await projFolder.exists()) await projFolder.create(recursive: true);

    await File('${projFolder.path}/undistorted.png').writeAsBytes(blueprint.undistortedPng);
    await File('${projFolder.path}/skeleton.png').writeAsBytes(blueprint.skeletonPng);
    await File('${projFolder.path}/raw_gray.bin').writeAsBytes(blueprint.rawGrayBytes);
    await File('${projFolder.path}/raw_skel.bin').writeAsBytes(blueprint.rawSkeletonBytes);

    final meta = {
      'name': name,
      'savedAt': DateTime.now().toIso8601String(),
      'width': blueprint.width,
      'height': blueprint.height,
      'capturePitchDeg': blueprint.capturePitchDeg,
      'captureRollDeg': blueprint.captureRollDeg,
      'metersPerPixel': metersPerPixel,
      'scaleDenom': scaleDenom,
      'annotations': annotations,
      'references': references
          .map((r) => {
                'x1': r.p1Px.x,
                'y1': r.p1Px.y,
                'x2': r.p2Px.x,
                'y2': r.p2Px.y,
                'm': r.realLengthMeters,
              })
          .toList(),
      'measured': measuredSegments
          .map((m) => {
                'x1': m.$1.x,
                'y1': m.$1.y,
                'x2': m.$2.x,
                'y2': m.$2.y,
                'm': m.$3,
              })
          .toList(),
      'controlPoints': controlPoints
          .map((c) => {
                'px': c.imagePx.x,
                'py': c.imagePx.y,
                'wx': c.worldMeters.x,
                'wy': c.worldMeters.y,
              })
          .toList(),
    };

    final metaFile = File('${projFolder.path}/project.json');
    await metaFile.writeAsString(jsonEncode(meta));
    return metaFile;
  }

  static Future<List<SavedProjectSummary>> listProjects() async {
    final dir = await _projectsDir();
    final entries = await dir.list().toList();
    final list = <SavedProjectSummary>[];
    for (final e in entries) {
      if (e is Directory) {
        final f = File('${e.path}/project.json');
        if (await f.exists()) {
          final map = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
          list.add(SavedProjectSummary(
            name: map['name'] as String,
            filePath: e.path,
            savedAt: DateTime.tryParse(map['savedAt'] as String? ?? '') ?? DateTime.now(),
          ));
        }
      }
    }
    list.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return list;
  }

  static Future<LoadedProject> loadProject(String folderPath) async {
    final map = jsonDecode(await File('$folderPath/project.json').readAsString()) as Map<String, dynamic>;

    final bp = ProcessedBlueprint(
      undistortedPng: await File('$folderPath/undistorted.png').readAsBytes(),
      skeletonPng: await File('$folderPath/skeleton.png').readAsBytes(),
      rawGrayBytes: await File('$folderPath/raw_gray.bin').readAsBytes(),
      rawSkeletonBytes: await File('$folderPath/raw_skel.bin').readAsBytes(),
      width: map['width'] as int,
      height: map['height'] as int,
      capturePitchDeg: (map['capturePitchDeg'] as num?)?.toDouble() ?? 0.0,
      captureRollDeg: (map['captureRollDeg'] as num?)?.toDouble() ?? 0.0,
    );

    final refs = (map['references'] as List)
        .map((r) => ReferenceMeasurement(
              p1Px: Point2D((r['x1'] as num).toDouble(), (r['y1'] as num).toDouble()),
              p2Px: Point2D((r['x2'] as num).toDouble(), (r['y2'] as num).toDouble()),
              realLengthMeters: (r['m'] as num).toDouble(),
            ))
        .toList();

    final measured = (map['measured'] as List)
        .map((m) => (
              Point2D((m['x1'] as num).toDouble(), (m['y1'] as num).toDouble()),
              Point2D((m['x2'] as num).toDouble(), (m['y2'] as num).toDouble()),
              (m['m'] as num).toDouble(),
            ))
        .toList();

    final cps = (map['controlPoints'] as List)
        .map((c) => ControlPointPair(
              imagePx: Point2D((c['px'] as num).toDouble(), (c['py'] as num).toDouble()),
              worldMeters: Point2D((c['wx'] as num).toDouble(), (c['wy'] as num).toDouble()),
            ))
        .toList();

    return LoadedProject(
      name: map['name'] as String,
      blueprint: bp,
      references: refs,
      measuredSegments: measured,
      controlPoints: cps,
      metersPerPixel: (map['metersPerPixel'] as num?)?.toDouble(),
      scaleDenom: (map['scaleDenom'] as num?)?.toDouble() ?? 2000.0,
      annotations: Map<String, dynamic>.from((map['annotations'] as Map?) ?? const {}),
    );
  }
}
