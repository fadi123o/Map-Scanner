import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/sensors/level_sensor_service.dart';

void main() {
  const g = 9.80665;
  double rad(double deg) => deg * math.pi / 180.0;

  group('TiltMath.fromAccelerometer (محاور أندرويد، الهاتف مسطح = (0,0,+g))', () {
    test('الهاتف المسطح يعطي صفراً', () {
      final r = TiltMath.fromAccelerometer(0, 0, g);
      expect(r.pitchRad, closeTo(0, 1e-12));
      expect(r.rollRad, closeTo(0, 1e-12));
    });

    test('دوران +θ حول x: متجه الأعلى (0, sinθ, cosθ) يعطي pitch = +θ', () {
      for (final deg in [0.5, 3.0, 10.0, -7.0]) {
        final t = rad(deg);
        final r = TiltMath.fromAccelerometer(0, g * math.sin(t), g * math.cos(t));
        expect(r.pitchRad, closeTo(t, 1e-9));
        expect(r.rollRad, closeTo(0, 1e-9));
      }
    });

    test('دوران +θ حول y: متجه الأعلى (−sinθ, 0, cosθ) يعطي roll = +θ (يطابق gyro.y)', () {
      for (final deg in [0.5, 3.0, 10.0, -7.0]) {
        final t = rad(deg);
        final r = TiltMath.fromAccelerometer(-g * math.sin(t), 0, g * math.cos(t));
        expect(r.rollRad, closeTo(t, 1e-9));
        expect(r.pitchRad, closeTo(0, 1e-9));
      }
    });

    test('النتيجة لا تعتمد على مقدار الجاذبية (قراءات معيارية أو m/s²)', () {
      final a = TiltMath.fromAccelerometer(-0.1, 0.05, 0.99);
      final b = TiltMath.fromAccelerometer(-0.1 * g, 0.05 * g, 0.99 * g);
      expect(a.pitchRad, closeTo(b.pitchRad, 1e-12));
      expect(a.rollRad, closeTo(b.rollRad, 1e-12));
    });
  });

  group('LevelState', () {
    test('isReady يتطلب التوازن والاستقرار معاً', () {
      const levelOnly = LevelState(pitchDeg: 0.1, rollDeg: 0.1, isLevel: true, isStable: false);
      const stableOnly = LevelState(pitchDeg: 2.0, rollDeg: 0.0, isLevel: false, isStable: true);
      const both = LevelState(pitchDeg: 0.1, rollDeg: -0.2, isLevel: true, isStable: true);
      expect(levelOnly.isReady, isFalse);
      expect(stableOnly.isReady, isFalse);
      expect(both.isReady, isTrue);
    });

    test('totalTiltDeg هو الجذر التربيعي لمجموع المربعين', () {
      const s = LevelState(pitchDeg: 3.0, rollDeg: 4.0, isLevel: false);
      expect(s.totalTiltDeg, closeTo(5.0, 1e-12));
    });
  });
}
