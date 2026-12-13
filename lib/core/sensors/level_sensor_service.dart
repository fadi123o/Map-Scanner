import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'package:sensors_plus/sensors_plus.dart';

/// رياضيات الميلان كدوال نقية (قابلة للاختبار دون أجهزة).
///
/// نظام المحاور (أندرويد، ويطابقه sensors_plus على iOS): x نحو يمين الشاشة،
/// y نحو أعلى الشاشة، z خارجاً من الشاشة. والهاتف مسطح وجهه لأعلى تكون
/// قراءة مقياس التسارع (0, 0, +g).
class TiltMath {
  /// Pitch: دوران حول x (موجب عندما يرتفع أعلى الهاتف) — يتوافق مع إشارة gyro.x.
  /// Roll: دوران حول y بقاعدة اليد اليمنى (موجب عندما ينخفض الطرف الأيمن)،
  /// ويتوافق مع إشارة gyro.y. لذلك يلزم إشارة السالب على x هنا: عند الدوران
  /// +θ حول y يصبح متجه "الأعلى" في إحداثيات الجهاز (−sinθ, 0, cosθ).
  static ({double pitchRad, double rollRad}) fromAccelerometer(
    double x,
    double y,
    double z,
  ) {
    final pitch = math.atan2(y, math.sqrt(x * x + z * z));
    final roll = math.atan2(-x, math.sqrt(y * y + z * z));
    return (pitchRad: pitch, rollRad: roll);
  }
}

/// حالة التوازن الحالية للهاتف مقارنة بمستوى المخطط الأفقي
class LevelState {
  /// زاوية الميلان الأمامي/الخلفي بالدرجات (Pitch)
  final double pitchDeg;

  /// زاوية الميلان الجانبي بالدرجات (Roll)
  final double rollDeg;

  /// هل الهاتف ضمن الحد المسموح لقفل الالتقاط؟
  final bool isLevel;

  /// هل استقرت القراءات (لا حركة ملحوظة خلال نافذة زمنية قصيرة)؟
  final bool isStable;

  /// جاهز للالتقاط: متوازن ومستقر معاً
  bool get isReady => isLevel && isStable;

  /// مقدار الانحراف الكلي بالدرجات
  double get totalTiltDeg => math.sqrt(pitchDeg * pitchDeg + rollDeg * rollDeg);

  const LevelState({
    required this.pitchDeg,
    required this.rollDeg,
    required this.isLevel,
    this.isStable = false,
  });
}

class _Sample {
  final int micros;
  final double pitchDeg;
  final double rollDeg;
  const _Sample(this.micros, this.pitchDeg, this.rollDeg);
}

/// خدمة ميزان التوازن الرقمي (المرحلة 1):
/// تدمج قراءات الجيروسكوب ومقياس التسارع عبر مرشح تكميلي (Complementary Filter)
/// لتوفير استجابة سريعة وخالية من الاهتزاز مع دعم التصفير المرجعي،
/// وتتحقق من استقرار القراءات قبل السماح بالالتقاط.
class LevelSensorService {
  static const double defaultToleranceDeg = 0.5;

  /// الثابت الزمني للمرشح التكميلي بالثواني (يستبدل alpha الثابت المرتبط بمعدل العينات)
  static const double _tauSeconds = 0.5;

  /// معامل التمليس عند غياب الجيروسكوب (مقياس التسارع فقط)
  static const double _accelOnlySmoothing = 0.1;

  /// الحد الأقصى لعمر آخر قراءة جيروسكوب لاعتباره متاحاً
  static const Duration _gyroFreshness = Duration(milliseconds: 300);

  final double toleranceDeg;

  /// مدة نافذة الاستقرار
  final Duration stabilityWindow;

  /// أقصى تغير مسموح للزاويتين داخل النافذة (بالدرجات) لاعتبار الهاتف مستقراً
  final double stabilityRangeDeg;

  final _controller = StreamController<LevelState>.broadcast();
  final _history = ListQueue<_Sample>();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  double _pitchRad = 0.0;
  double _rollRad = 0.0;
  double _zeroPitchOffsetRad = 0.0;
  double _zeroRollOffsetRad = 0.0;

  double _accelPitchRad = 0.0;
  double _accelRollRad = 0.0;
  bool _hasAccelSample = false;
  bool _initialized = false;
  DateTime? _lastGyroTime;

  LevelSensorService({
    this.toleranceDeg = defaultToleranceDeg,
    this.stabilityWindow = const Duration(milliseconds: 600),
    this.stabilityRangeDeg = 0.2,
  });

  Stream<LevelState> get levelStream => _controller.stream;

  bool get _gyroIsFresh {
    final t = _lastGyroTime;
    return t != null && DateTime.now().difference(t) < _gyroFreshness;
  }

  void start() {
    if (_accelSub != null) return;

    _accelSub = accelerometerEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen(
      (event) {
        final norm = math.sqrt(
          event.x * event.x + event.y * event.y + event.z * event.z,
        );
        if (norm < 1e-3) return;

        final angles = TiltMath.fromAccelerometer(event.x, event.y, event.z);
        _accelPitchRad = angles.pitchRad;
        _accelRollRad = angles.rollRad;
        _hasAccelSample = true;

        if (!_initialized) {
          _pitchRad = _accelPitchRad;
          _rollRad = _accelRollRad;
          _initialized = true;
          _emitState();
          return;
        }

        // بدون جيروسكوب (أو توقف قراءاته): تمليس مقياس التسارع فقط
        if (!_gyroIsFresh) {
          _pitchRad += _accelOnlySmoothing * (_accelPitchRad - _pitchRad);
          _rollRad += _accelOnlySmoothing * (_accelRollRad - _rollRad);
          _emitState();
        }
      },
      onError: (Object _) {},
    );

    _gyroSub = gyroscopeEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen(
      (event) {
        final now = DateTime.now();
        final last = _lastGyroTime;
        _lastGyroTime = now;
        if (last == null || !_hasAccelSample || !_initialized) return;

        final dt = now.difference(last).inMicroseconds / 1e6;
        if (dt <= 0 || dt > 0.2) return;

        // معامل المرشح من الثابت الزمني: alpha = τ / (τ + dt)
        final alpha = _tauSeconds / (_tauSeconds + dt);

        // تكامل السرعة الزاوية مع تصحيح الانجراف عبر مقياس التسارع
        _pitchRad = alpha * (_pitchRad + event.x * dt) + (1.0 - alpha) * _accelPitchRad;
        _rollRad = alpha * (_rollRad + event.y * dt) + (1.0 - alpha) * _accelRollRad;

        _emitState();
      },
      onError: (Object _) {
        _lastGyroTime = null;
      },
    );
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

  bool _computeStable() {
    if (_history.length < 5) return false;
    final spanMicros = _history.last.micros - _history.first.micros;
    // يجب أن تغطي العينات معظم النافذة، لا لحظة قصيرة فقط
    if (spanMicros < stabilityWindow.inMicroseconds * 0.8) return false;

    double minP = double.infinity, maxP = -double.infinity;
    double minR = double.infinity, maxR = -double.infinity;
    for (final s in _history) {
      minP = math.min(minP, s.pitchDeg);
      maxP = math.max(maxP, s.pitchDeg);
      minR = math.min(minR, s.rollDeg);
      maxR = math.max(maxR, s.rollDeg);
    }
    return (maxP - minP) <= stabilityRangeDeg && (maxR - minR) <= stabilityRangeDeg;
  }

  void _emitState() {
    // الاستقرار يُقاس على الزوايا الخام (لا يتأثر بالتصفير المرجعي)
    final rawPitchDeg = _pitchRad * 180.0 / math.pi;
    final rawRollDeg = _rollRad * 180.0 / math.pi;
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    _history.addLast(_Sample(nowMicros, rawPitchDeg, rawRollDeg));
    final cutoff = nowMicros - stabilityWindow.inMicroseconds;
    while (_history.length > 1 && _history.first.micros < cutoff) {
      _history.removeFirst();
    }

    final pitchDeg = (_pitchRad - _zeroPitchOffsetRad) * 180.0 / math.pi;
    final rollDeg = (_rollRad - _zeroRollOffsetRad) * 180.0 / math.pi;
    final isLevel =
        pitchDeg.abs() <= toleranceDeg && rollDeg.abs() <= toleranceDeg;

    if (!_controller.isClosed) {
      _controller.add(LevelState(
        pitchDeg: pitchDeg,
        rollDeg: rollDeg,
        isLevel: isLevel,
        isStable: _computeStable(),
      ));
    }
  }

  void dispose() {
    _accelSub?.cancel();
    _gyroSub?.cancel();
    _accelSub = null;
    _gyroSub = null;
    _controller.close();
  }
}
