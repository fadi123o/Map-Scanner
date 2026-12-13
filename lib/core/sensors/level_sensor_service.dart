import 'dart:async';
import 'dart:math' as math;
import 'package:sensors_plus/sensors_plus.dart';

/// حالة التوازن الحالية للهاتف مقارنة بمستوى المخطط الأفقي
class LevelState {
  /// زاوية الميلان الأمامي/الخلفي بالدرجات (Pitch)
  final double pitchDeg;

  /// زاوية الميلان الجانبي بالدرجات (Roll)
  final double rollDeg;

  /// هل الهاتف متوازن ضمن الحد المسموح لقفل الالتقاط؟
  final bool isLevel;

  /// مقدار الانحراف الكلي بالدرجات
  double get totalTiltDeg => math.sqrt(pitchDeg * pitchDeg + rollDeg * rollDeg);

  const LevelState({
    required this.pitchDeg,
    required this.rollDeg,
    required this.isLevel,
  });
}

/// خدمة ميزان التوازن الرقمي (المرحلة 1):
/// تدمج قراءات الجيروسكوب ومقياس التسارع عبر مرشح تكميلي (Complementary Filter)
/// لتوفير استجابة سريعة وخالية من الاهتزاز مع دعم التصفير المرجعي.
class LevelSensorService {
  static const double defaultToleranceDeg = 0.5;
  static const double _alpha = 0.96; // وزن الجيروسكوب في المرشح التكميلي

  final double toleranceDeg;
  final _controller = StreamController<LevelState>.broadcast();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  double _pitchRad = 0.0;
  double _rollRad = 0.0;
  double _zeroPitchOffsetRad = 0.0;
  double _zeroRollOffsetRad = 0.0;

  double _accelPitchRad = 0.0;
  double _accelRollRad = 0.0;
  DateTime? _lastGyroTime;

  LevelSensorService({this.toleranceDeg = defaultToleranceDeg});

  Stream<LevelState> get levelStream => _controller.stream;

  void start() {
    _accelSub = accelerometerEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen((event) {
      final norm = math.sqrt(
        event.x * event.x + event.y * event.y + event.z * event.z,
      );
      if (norm < 1e-3) return;

      // حساب الميلان من متجه الجاذبية
      _accelRollRad = math.atan2(event.x, math.sqrt(event.y * event.y + event.z * event.z));
      _accelPitchRad = math.atan2(event.y, math.sqrt(event.x * event.x + event.z * event.z));

      if (_lastGyroTime == null) {
        _pitchRad = _accelPitchRad;
        _rollRad = _accelRollRad;
        _emitState();
      }
    });

    _gyroSub = gyroscopeEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen((event) {
      final now = DateTime.now();
      if (_lastGyroTime == null) {
        _lastGyroTime = now;
        return;
      }

      final dt = now.difference(_lastGyroTime!).inMicroseconds / 1e6;
      _lastGyroTime = now;
      if (dt <= 0 || dt > 0.2) return;

      // تكامل السرعة الزاوية مع تصحيح الانجراف عبر مقياس التسارع
      _pitchRad = _alpha * (_pitchRad + event.x * dt) + (1.0 - _alpha) * _accelPitchRad;
      _rollRad = _alpha * (_rollRad + event.y * dt) + (1.0 - _alpha) * _accelRollRad;

      _emitState();
    });
  }

  /// تصفير الميزان على زاوية الطاولة/المخطط الحالية (في حال كانت مائلة قليلاً)
  void calibrateZero() {
    _zeroPitchOffsetRad = _pitchRad;
    _zeroRollOffsetRad = _rollRad;
    _emitState();
  }

  void resetCalibration() {
    _zeroPitchOffsetRad = 0.0;
    _zeroRollOffsetRad = 0.0;
    _emitState();
  }

  void _emitState() {
    final pitchDeg = (_pitchRad - _zeroPitchOffsetRad) * 180.0 / math.pi;
    final rollDeg = (_rollRad - _zeroRollOffsetRad) * 180.0 / math.pi;
    final isLevel =
        pitchDeg.abs() <= toleranceDeg && rollDeg.abs() <= toleranceDeg;

    if (!_controller.isClosed) {
      _controller.add(LevelState(
        pitchDeg: pitchDeg,
        rollDeg: rollDeg,
        isLevel: isLevel,
      ));
    }
  }

  void dispose() {
    _accelSub?.cancel();
    _gyroSub?.cancel();
    _controller.close();
  }
}
