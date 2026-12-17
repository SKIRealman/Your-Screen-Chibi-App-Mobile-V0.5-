import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/chibi_state.dart';
import 'expression_speech_balloon.dart';

/// Eight turnaround view angles for Melo's 3D-consistent 8-sided rig
/// (`0° / 45° / 90° / 135° / 180° / 225° / 270° / 315°`).
enum ChibiDirection {
  front0('dir_000_front', '0° Front', 0),
  frontRight45('dir_045_front_right', '45° Front-R', 45),
  right90('dir_090_right', '90° Right', 90),
  backRight135('dir_135_back_right', '135° Back-R', 135),
  back180('dir_180_back', '180° Back', 180),
  backLeft225('dir_225_back_left', '225° Back-L', 225),
  left270('dir_270_left', '270° Left', 270),
  frontLeft315('dir_315_front_left', '315° Front-L', 315);

  const ChibiDirection(this.folder, this.label, this.degrees);
  final String folder;
  final String label;
  final int degrees;

  /// True for the 4 diagonal 45°/135°/225°/315° turnaround views.
  bool get isDiagonal =>
      this == frontRight45 ||
      this == backRight135 ||
      this == backLeft225 ||
      this == frontLeft315;

  /// True when Melo is turned away from the viewer (`135° / 180° / 225°`).
  bool get isBackFacing =>
      this == backRight135 || this == back180 || this == backLeft225;

  /// True for all 5 angles where Melo's facial expressions are visible.
  bool get hasFaceExpressions => !isBackFacing;
}

/// Interactive & cutscene choreography modes powered by Melo's Spine-2D mesh rig.
enum SpineMeshPreset {
  mergedRest('Merged Rest (0°)'),
  idleLookSides('Idle (8-Side Look)'),
  humanTurnAround('Human Turn Around'),
  bouncyIdle('Squash & Stretch Idle'),
  seamlessWalk('Seamless Walk'),
  seamlessRun('Seamless Run'),
  stretchyWave('Wave Hand (Front)'),
  happyHop('Joyful Hop / Jump'),
  musicGroove('Music Jam Dance'),
  cozySit('Cozy Sit'),
  sleepyNap('Sleepy Nap'),
  dizzyWobble('Dizzy Wobble'),
  watchVideo('Watching Video'),
  cheerGame('Cheering Game'),
  angryStomp('Angry Stomp'),
  carryWoodPlatform('Carry Wood Platform'),
  pressElevatorButton('Press Elevator Button'),
  rideElevatorStand('Ride Elevator Plate'),
  groundSplat('Ground Splat (>.< / @_@)'),
  roofSplat('Roof Splat (Ceiling Bonk!)'),
  fallingSplat('Falling in Slam Pose'),
  wallSplat('Wall Splat (Side Slam!)'),
  wallSlide('Wall Slide (Slow Glass Slip)'),
  wallSlideCrumple('Wall Slide Floor Crumple'),
  flyingAir('Flying Through Air'),
  carrySitBox('Carry Sitting Box'),
  crouchCatch('Mid-Air Catch & Crouch'),
  stomachClean('Clean on Stomach'),
  stomachCarryBoth('Hold on Stomach (Both Hands)'),
  stomachWalkCarry('Walk Carrying on Stomach'),
  throwTrash('Throw Into Trash');

  const SpineMeshPreset(this.label);
  final String label;
}

/// Multi-step 8-Way 3D Turn Sequencer.
///
/// Guarantees Melo NEVER snaps past 45° in a single step (`back180 ↔ front0` or
/// `right90 ↔ left270`). Every turnaround glides smoothly through every 45°
/// intermediate angle (`180° → 135° → 90° → 45° → 0°`) with subtle horizontal
/// perspective foreshortening (`turnScaleX`).
class ChibiTurnPlanner {
  const ChibiTurnPlanner._();

  /// Returns an ordered step-by-step path from [from] to [to] where every
  /// consecutive step is exactly 45° apart around the 8-direction ring.
  static List<ChibiDirection> buildTurnPath(
    ChibiDirection from,
    ChibiDirection to, {
    bool preferRight = true,
  }) {
    if (from == to) return [from];
    const dirs = ChibiDirection.values;
    const n = 8;
    final idxFrom = from.index;
    final idxTo = to.index;
    final cwSteps = (idxTo - idxFrom + n) % n;
    final ccwSteps = (idxFrom - idxTo + n) % n;

    late final int stepDir;
    late final int count;
    if (cwSteps < ccwSteps) {
      stepDir = 1;
      count = cwSteps;
    } else if (ccwSteps < cwSteps) {
      stepDir = -1;
      count = ccwSteps;
    } else {
      // Exact 180° opposite (4 steps of 45°):
      count = 4;
      if (from == ChibiDirection.back180 && to == ChibiDirection.front0) {
        // preferRight -> pass through right90 (4->3->2->1->0), else left270 (4->5->6->7->0)
        stepDir = preferRight ? -1 : 1;
      } else if (from == ChibiDirection.front0 && to == ChibiDirection.back180) {
        // preferRight -> pass through right90 (0->1->2->3->4), else left270 (0->7->6->5->4)
        stepDir = preferRight ? 1 : -1;
      } else if (from == ChibiDirection.right90 && to == ChibiDirection.left270) {
        // Side-to-side turns naturally across front0 (2->1->0->7->6)!
        stepDir = -1;
      } else if (from == ChibiDirection.left270 && to == ChibiDirection.right90) {
        // Side-to-side turns naturally across front0 (6->7->0->1->2)!
        stepDir = 1;
      } else {
        stepDir = preferRight ? 1 : -1;
      }
    }

    return [
      for (int i = 0; i <= count; i++) dirs[(idxFrom + stepDir * i + n * 4) % n],
    ];
  }

  /// Evaluates a multi-step turn [path] at normalized progress `t ∈ [0, 1]`,
  /// returning the active discrete angle and subtle horizontal perspective squeeze.
  static ({ChibiDirection direction, double scaleX}) sampleTurn(
    List<ChibiDirection> path,
    double progress,
  ) {
    if (path.length <= 1) {
      return (direction: path.first, scaleX: 1.0);
    }
    final clamped = progress.clamp(0.0, 1.0);
    final segments = path.length - 1;
    final scaled = clamped * segments;
    final segIdx = scaled.floor().clamp(0, segments - 1);
    final localT = (scaled - segIdx).clamp(0.0, 1.0);
    // Gentle 8% width compression near each 45° handoff for buttery 3D turn feel
    final squeeze = 1.0 - 0.08 * math.sin(localT * math.pi);
    final activeDir = localT < 0.5 ? path[segIdx] : path[segIdx + 1];
    return (direction: activeDir, scaleX: squeeze);
  }
}

/// Human-Anatomical Turn-Around & Over-the-Shoulder Kinematics Solver.
///
/// Enforces realistic human joint limits at EVERY frame:
///   - Head-to-torso yaw NEVER exceeds `45°` (no unnatural 135°–180° owl-neck).
///   - Torso-to-hip yaw NEVER exceeds `45°` (shoulders & waist twist naturally
///     when glancing back on a bench, and hips/feet step-pivot when standing).
class HumanTurnKinematics {
  const HumanTurnKinematics._();

  /// Shortest unsigned angular distance in degrees (`0, 45, 90, 135, 180`)
  /// between two compass directions on the 8-direction ring.
  static int shortestAngleDiffDeg(ChibiDirection a, ChibiDirection b) {
    final raw = (a.index - b.index).abs();
    final steps = raw > 4 ? 8 - raw : raw;
    return steps * 45;
  }

  /// Evaluates a natural human over-the-shoulder glance while sitting on a bench
  /// facing `135° Back-R` (or `225° Back-L` when [mirroredLeft] is true).
  ///
  /// Stages (hips & legs ALWAYS stay seated behind the bench — ZERO knees enter
  /// the wooden platform during waist twists!):
  /// - Right bench (`mirroredLeft: false`):
  ///   `135°/135°` → `90°/90°` (45° waist twist) → `90°/45°` (+45° neck glance) → `90°/90°` → `135°/135°`
  /// - Left bench (`mirroredLeft: true`):
  ///   `225°/225°` → `270°/270°` (45° waist twist) → `270°/315°` (+45° neck glance) → `270°/270°` → `225°/225°`
  static ({
    ChibiDirection hipDir,
    ChibiDirection torsoDir,
    ChibiDirection headDir,
    double turnSqueeze,
    double shiftX,
    double torsoLeanRad,
    bool faceVisible,
  }) sampleBenchGlance(double glanceProgress, {bool mirroredLeft = false}) {
    final p = glanceProgress.clamp(0.0, 1.0);
    final sym = (1.0 - (p - 0.5).abs() * 2.0).clamp(0.0, 1.0);

    final backDir =
        mirroredLeft ? ChibiDirection.backLeft225 : ChibiDirection.backRight135;
    final sideDir =
        mirroredLeft ? ChibiDirection.left270 : ChibiDirection.right90;
    final frontDiagDir =
        mirroredLeft ? ChibiDirection.frontLeft315 : ChibiDirection.frontRight45;

    if (sym < 0.32) {
      final k = sym / 0.32;
      return (
        hipDir: backDir,
        torsoDir: backDir,
        headDir: backDir,
        turnSqueeze: 1.0 - 0.05 * k,
        shiftX: 4.0 * k,
        torsoLeanRad: 0.02 * k,
        faceVisible: false,
      );
    }
    if (sym < 0.68) {
      final k = (sym - 0.32) / 0.36;
      return (
        hipDir: backDir,
        torsoDir: sideDir,
        headDir: sideDir,
        turnSqueeze: 1.0 - 0.08 * math.sin(k * math.pi),
        shiftX: 8.0 + 4.0 * k,
        torsoLeanRad: 0.035,
        faceVisible: true,
      );
    }
    final k = (sym - 0.68) / 0.32;
    return (
      hipDir: backDir,
      torsoDir: sideDir,
      headDir: frontDiagDir,
      turnSqueeze: 1.0 - 0.04 * (1.0 - k),
      shiftX: 12.0,
      torsoLeanRad: 0.045,
      faceVisible: true,
    );
  }

  /// Evaluates Melo's 6.4-second standing **Human Turn-Around** animation:
  ///   - `0.00–0.90s`: Front idle + subtle weight-shift anticipation dip (`0°`)
  ///   - `0.90–2.50s`: Natural 2-step foot-pivot turn around (`0° → 45° → 90° → 135° → 180°`)
  ///   - `2.50–3.60s`: Natural back stance (`180° Back`)
  ///   - `3.60–5.20s`: Natural 2-step foot-pivot turn back (`180° → 225° → 270° → 315° → 0°`)
  ///   - `5.20–6.40s`: Settled front pose with follow-through sway (`0° Front`)
  ///
  /// Whole body pivots naturally on her feet in `45°` steps — NEVER twisting
  /// head or upper body `180°` past her hips!
  static ({
    ChibiDirection hipDir,
    ChibiDirection torsoDir,
    ChibiDirection headDir,
    double scaleX,
    double stepBobY,
    double stepSquashY,
    double leanRad,
    double headLeadRad,
    double armMomentumDeg,
    double hipPivotDeg,
    double clothFollowDeg,
    bool isStepping,
    bool happySettle,
  }) sampleStandingTurn(double t) {
    final c = t % 6.4;
    final breath = math.sin(t * 2.5);

    // Phase 1: Front stand + anticipation knee dip before starting the pivot!
    if (c < 0.90) {
      final prep = c > 0.62 ? math.sin(((c - 0.62) / 0.28) * math.pi) : 0.0;
      return (
        hipDir: ChibiDirection.front0,
        torsoDir: ChibiDirection.front0,
        headDir: ChibiDirection.front0,
        scaleX: 1.0,
        stepBobY: breath * 4.5 + prep * 12.0,
        stepSquashY: 1.0 - breath * 0.02 - prep * 0.055,
        leanRad: prep * 0.045,
        headLeadRad: prep * 0.09,
        armMomentumDeg: prep * 14.0,
        hipPivotDeg: -prep * 12.0,
        clothFollowDeg: prep * 8.0,
        isStepping: false,
        happySettle: false,
      );
    }

    // Phase 2: 2-Step Foot-Pivot Turn Around (0° -> 45° -> 90° -> 135° -> 180°)
    if (c < 2.50) {
      final p = (c - 0.90) / 1.60;
      const path = [
        ChibiDirection.front0,
        ChibiDirection.frontRight45,
        ChibiDirection.right90,
        ChibiDirection.backRight135,
        ChibiDirection.back180,
      ];
      final s = ChibiTurnPlanner.sampleTurn(path, p);
      // Two distinct natural foot-pivot steps during the 180° turn (0..0.5 and 0.5..1.0)
      final stepPhase = (p * 2.0) % 1.0;
      final lift = math.sin(stepPhase * math.pi);
      final stepSign = p < 0.5 ? 1.0 : -1.0;
      return (
        hipDir: s.direction,
        torsoDir: s.direction,
        headDir: s.direction,
        scaleX: s.scaleX,
        stepBobY: -lift * 16.0 + (1.0 - lift) * 6.0,
        stepSquashY: 1.0 + lift * 0.045 - (1.0 - lift) * 0.035,
        leanRad: 0.055 * lift,
        headLeadRad: 0.075 * lift,
        armMomentumDeg: stepSign * lift * 24.0,
        hipPivotDeg: stepSign * lift * 22.0,
        clothFollowDeg: -16.0 * lift,
        isStepping: true,
        happySettle: false,
      );
    }

    // Phase 3: Natural back stance settle & calm breathing (180° Back)
    if (c < 3.60) {
      final settle = c < 2.85 ? math.sin(((c - 2.50) / 0.35) * math.pi) : 0.0;
      final prep = c > 3.32 ? math.sin(((c - 3.32) / 0.28) * math.pi) : 0.0;
      return (
        hipDir: ChibiDirection.back180,
        torsoDir: ChibiDirection.back180,
        headDir: ChibiDirection.back180,
        scaleX: 1.0,
        stepBobY: breath * 4.5 + settle * 8.0 + prep * 11.0,
        stepSquashY: 1.0 - breath * 0.02 - settle * 0.04 - prep * 0.05,
        leanRad: -settle * 0.025 + prep * 0.04,
        headLeadRad: -settle * 0.04 + prep * 0.08,
        armMomentumDeg: -settle * 10.0 + prep * 12.0,
        hipPivotDeg: -prep * 10.0,
        clothFollowDeg: settle * 14.0,
        isStepping: false,
        happySettle: false,
      );
    }

    // Phase 4: 2-Step Foot-Pivot Turn Back to Front (180° -> 225° -> 270° -> 315° -> 0°)
    if (c < 5.20) {
      final p = (c - 3.60) / 1.60;
      const path = [
        ChibiDirection.back180,
        ChibiDirection.backLeft225,
        ChibiDirection.left270,
        ChibiDirection.frontLeft315,
        ChibiDirection.front0,
      ];
      final s = ChibiTurnPlanner.sampleTurn(path, p);
      final stepPhase = (p * 2.0) % 1.0;
      final lift = math.sin(stepPhase * math.pi);
      final stepSign = p < 0.5 ? 1.0 : -1.0;
      return (
        hipDir: s.direction,
        torsoDir: s.direction,
        headDir: s.direction,
        scaleX: s.scaleX,
        stepBobY: -lift * 16.0 + (1.0 - lift) * 6.0,
        stepSquashY: 1.0 + lift * 0.045 - (1.0 - lift) * 0.035,
        leanRad: -0.055 * lift,
        headLeadRad: -0.075 * lift,
        armMomentumDeg: -stepSign * lift * 24.0,
        hipPivotDeg: -stepSign * lift * 22.0,
        clothFollowDeg: 16.0 * lift,
        isStepping: true,
        happySettle: false,
      );
    }

    // Phase 5: Soft plant & cheerful front settle!
    final settle = c < 5.55 ? math.sin(((c - 5.20) / 0.35) * math.pi) : 0.0;
    return (
      hipDir: ChibiDirection.front0,
      torsoDir: ChibiDirection.front0,
      headDir: ChibiDirection.front0,
      scaleX: 1.0,
      stepBobY: breath * 4.5 + settle * 8.0,
      stepSquashY: 1.0 - breath * 0.02 - settle * 0.045,
      leanRad: settle * 0.025,
      headLeadRad: settle * 0.04,
      armMomentumDeg: settle * 10.0,
      hipPivotDeg: 0.0,
      clothFollowDeg: -settle * 14.0,
      isStepping: false,
      happySettle: c >= 5.55 && c < 6.20,
    );
  }
}

/// Pure-Dart Quadratic-Bezier 2-Bone Spine 2D Skinning solver.
///
/// Deforms a single unbroken continuous limb texture (`Shoulder→Elbow→Wrist` or
/// `Hip→Knee→Ankle`) along a $C^1$-continuous quadratic Bezier bend zone with
/// volume-preserving axial stretch (`widthScale = 1 / sqrt(stretch)`) and inner
/// bend fold protection — eliminating rigid cutout cracks and seam steps even
/// at 85°–100° joint bends.
class SpineBone2 {
  const SpineBone2({
    required this.p0,
    required this.p1,
    required this.p2,
    this.angle0Rad = 0.0,
    this.angle1Rad = 0.0,
    this.stretch0 = 1.0,
    this.stretch1 = 1.0,
    this.bendRadius = 26.0,
    this.rootOffset = Offset.zero,
  });

  final Offset p0;
  final Offset p1;
  final Offset p2;
  final double angle0Rad;
  final double angle1Rad;
  final double stretch0;
  final double stretch1;
  final double bendRadius;
  final Offset rootOffset;

  static Offset _norm(Offset v) {
    final len = v.distance;
    return len > 1e-5 ? Offset(v.dx / len, v.dy / len) : const Offset(0, 1);
  }

  static Offset _rot(Offset v, double rad) {
    final c = math.cos(rad);
    final s = math.sin(rad);
    return Offset(v.dx * c - v.dy * s, v.dx * s + v.dy * c);
  }

  static double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

  /// Transforms a bind-pose vertex (`1024×1024` master coordinates) to its live
  /// smoothly skinned world position.
  Offset evalPoint(Offset v) => prepareTransform()(v);

  /// Reuse the pose-dependent axes and Bezier endpoints across a whole mesh.
  Offset Function(Offset) prepareTransform() {
    final dir = _norm(p2 - p0);
    final nrm = Offset(-dir.dy, dir.dx);
    final d0 = _rot(dir, angle0Rad);
    final n0 = _rot(nrm, angle0Rad);
    final d1 = _rot(dir, angle0Rad + angle1Rad);
    final n1 = _rot(nrm, angle0Rad + angle1Rad);

    final p0w = p0 + rootOffset;
    final wSq0 = 1.0 / math.sqrt(stretch0.clamp(0.65, 1.8));
    final wSq1 = 1.0 / math.sqrt(stretch1.clamp(0.65, 1.8));
    final len0 = _dot(p1 - p0, dir);
    final off0 = _dot(p1 - p0, nrm);
    final p1w = p0w + d0 * (len0 * stretch0) + n0 * (off0 * wSq0);

    final a = p1w - d0 * (bendRadius * stretch0);
    final b = p1w + d1 * (bendRadius * stretch1);

    return (Offset v) {
      final rel = v - p1;
      final s = _dot(rel, dir);
      final d = _dot(rel, nrm);

      if (s <= -bendRadius) {
        return p1w + d0 * (s * stretch0) + n0 * (d * wSq0);
      }
      if (s >= bendRadius) {
        return p1w + d1 * (s * stretch1) + n1 * (d * wSq1);
      }

      final u = (s + bendRadius) / (2.0 * bendRadius);
      final om = 1.0 - u;
      final center = a * (om * om) + p1w * (2.0 * om * u) + b * (u * u);
      final tangent = _norm((p1w - a) * (2.0 * om) + (b - p1w) * (2.0 * u));
      final bendN = Offset(-tangent.dy, tangent.dx);

      var dEff = d * (wSq0 * om + wSq1 * u);
      if (angle1Rad.abs() > 0.1) {
        final innerSign = angle1Rad > 0 ? -1.0 : 1.0;
        if (dEff * innerSign > 0) {
          final belly = 4.0 * u * om;
          final compress =
              1.0 - 0.28 * belly * (angle1Rad.abs() / 1.5).clamp(0.0, 1.0);
          dEff *= compress;
        }
      }
      return center + bendN * dEff;
    };
  }

  /// Exact transformed tip position (`Wrist` or `Ankle`) & end-bone angle for
  /// attaching articulated hands (+ 4 fingers) and sneakers with zero drift.
  ({Offset position, double angleRad}) evalTip() {
    return (position: evalPoint(p2), angleRad: angle0Rad + angle1Rad);
  }
}

/// Shared process-wide cache for all 8 directional `ui.Image` asset maps so
/// multi-step 3D turns (`Back → Side → Front`) happen with zero flicker and
/// zero startup freeze:
///  - Decodes sprites at crisp `360×360` (51% less GPU VRAM & decode time vs 512×512).
///  - Deduplicates shared props (loaded ONCE instead of 8 copies).
///  - Batches image decodes (6/batch) and staggers background warming one angle
///    at a time so the main UI thread never freezes on startup.
class _Spine4DirImageStore {
  static const int _decodeSize = 360;
  static const List<String> _sharedPropFiles = <String>[
    'prop_popcorn.png',
    'prop_popcorn_side.png',
    'prop_wood_platform.png',
    'prop_elevator_plate.png',
  ];

  static final Map<String, Map<String, ui.Image>> _cache = {};
  static final Map<String, Map<ChibiDirection, Map<String, ui.Image>>> _allDirSnapshots = {};
  static final Map<String, Future<Map<String, ui.Image>>> _inflight = {};
  static final Map<String, Map<String, ui.Image>> _sharedPropsCache = {};
  static final Map<String, Future<Map<String, ui.Image>>> _sharedPropsInflight = {};
  static final Set<String> _warmingBasePaths = {};

  static Map<String, ui.Image>? peek(String basePath, ChibiDirection dir) =>
      _cache['$basePath/${dir.folder}'];

  static Map<ChibiDirection, Map<String, ui.Image>> peekAll(String basePath) =>
      _allDirSnapshots[basePath] ?? const {};

  static Future<ui.Image?> _decodeAsset(String path) async {
    try {
      final data = await rootBundle.load(path);
      final codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        targetWidth: _decodeSize,
        targetHeight: _decodeSize,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, ui.Image>> _loadSharedProps(String basePath) {
    final existing = _sharedPropsCache[basePath];
    if (existing != null) return Future.value(existing);
    final running = _sharedPropsInflight[basePath];
    if (running != null) return running;

    final future = () async {
      final map = <String, ui.Image>{};
      final frontDir = '$basePath/${ChibiDirection.front0.folder}';
      await Future.wait(
        _sharedPropFiles.map((name) async {
          final img = await _decodeAsset('$frontDir/$name');
          if (img != null) map[name] = img;
        }),
      );
      if (map.isNotEmpty) {
        _sharedPropsCache[basePath] = map;
      }
      _sharedPropsInflight.remove(basePath);
      return map;
    }();
    _sharedPropsInflight[basePath] = future;
    return future;
  }

  static Future<Map<String, ui.Image>> load(
    String basePath,
    ChibiDirection dir,
  ) {
    final key = '$basePath/${dir.folder}';
    final existing = _cache[key];
    if (existing != null) return Future.value(existing);
    final running = _inflight[key];
    if (running != null) return running;

    final future = _loadFiles(basePath, dir).then((map) {
      if (map.isNotEmpty) {
        _cache[key] = map;
        final snap = Map<ChibiDirection, Map<String, ui.Image>>.of(
          _allDirSnapshots[basePath] ?? const {},
        );
        snap[dir] = map;
        _allDirSnapshots[basePath] = snap;
      }
      _inflight.remove(key);
      return map;
    });
    _inflight[key] = future;
    return future;
  }

  /// Warms all remaining angles sequentially in priority order (never firing
  /// 390+ concurrent decoders on frame 1!) so startup stays buttery smooth.
  static Future<void> warmRemainingSequentially(
    String basePath,
    ChibiDirection activeDir,
    void Function() onDirReady,
  ) async {
    // Always prioritize activeDir + front0 + right90 + backRight135 (needed for
    // seated video/game & splat poses), then remaining compass angles.
    final order = <ChibiDirection>[
      activeDir,
      ChibiDirection.front0,
      ChibiDirection.right90,
      ChibiDirection.backRight135,
      ChibiDirection.left270,
      ChibiDirection.back180,
      ChibiDirection.frontRight45,
      ChibiDirection.frontLeft315,
      ChibiDirection.backLeft225,
    ];
    final seen = <ChibiDirection>{};

    // Load the active direction right away without waiting on the global lock.
    if (peek(basePath, activeDir) == null) {
      await load(basePath, activeDir);
      onDirReady();
    }
    seen.add(activeDir);

    if (!_warmingBasePaths.add(basePath)) return;
    try {
      for (final dir in order) {
        if (!seen.add(dir)) continue;
        if (peek(basePath, dir) != null) continue;
        await load(basePath, dir);
        onDirReady();
      }
    } finally {
      _warmingBasePaths.remove(basePath);
    }
  }

  static Future<Map<String, ui.Image>> _loadFiles(
    String basePath,
    ChibiDirection dir,
  ) async {
    final files = _requiredFilesFor(dir);
    final loaded = <String, ui.Image>{};
    final base = '$basePath/${dir.folder}';
    final propsFuture = _loadSharedProps(basePath);

    // Decode in small micro-batches of 6 images so UI frames are never blocked!
    const int batchSize = 6;
    for (int i = 0; i < files.length; i += batchSize) {
      final end = (i + batchSize < files.length) ? i + batchSize : files.length;
      final slice = files.sublist(i, end);
      await Future.wait(
        slice.map((name) async {
          final img = await _decodeAsset('$base/$name');
          if (img != null) loaded[name] = img;
        }),
      );
    }

    final sharedProps = await propsFuture;
    if (loaded.isNotEmpty) {
      for (final entry in sharedProps.entries) {
        loaded.putIfAbsent(entry.key, () => entry.value);
      }
    }
    return loaded;
  }

  static List<String> _requiredFilesFor(ChibiDirection dir) {
    final common = <String>[
      '01_pigtail_l.png',
      '02_pigtail_r.png',
      '03_hair_back.png',
      '04_hip_pelvis_under.png',
      'mesh_leg_l.png',
      '05c_foot_l.png',
      'mesh_leg_r.png',
      '06c_foot_r.png',
      '07_shoulder_sockets_under.png',
      'mesh_arm_l.png',
      '08c_hand_l_palm.png',
      '08d_hand_l_thumb.png',
      '08e_hand_l_finger_1.png',
      '08f_hand_l_finger_2.png',
      '08g_hand_l_finger_3.png',
      'mesh_arm_r.png',
      '09c_hand_r_palm.png',
      '09d_hand_r_thumb.png',
      '09e_hand_r_finger_1.png',
      '09f_hand_r_finger_2.png',
      '09g_hand_r_finger_3.png',
      '10a_skirt_pleat_l.png',
      '10b_skirt_center.png',
      '10c_skirt_pleat_r.png',
      '11_torso_hoodie.png',
      '12_head_face.png',
      '14_headphones.png',
      '15_ahoge.png',
    ];
    const exprFiles = <String>[
      '12b_mouth_idle.png',
      '12c_mouth_happy_open.png',
      '12d_mouth_panic_open.png',
      '12e_mouth_oh.png',
      '12f_mouth_wavy.png',
      '12g_mouth_sleepy.png',
      '12h_mouth_smug.png',
      '12i_mouth_pout.png',
      '12j_mouth_yawn.png',
      '12k_mouth_blep.png',
      '12l_mouth_grin_fang.png',
      '12m_cheek_blush_extra.png',
      '12n_mouth_shocked.png',
      '12o_mouth_angry.png',
      '13_eyes_idle.png',
      '13b_eyes_blink.png',
      '13c_eyes_happy.png',
      '13d_eyes_held.png',
      '13e_eyes_sleepy.png',
      '13f_eyes_dizzy.png',
      '13g_eyes_wide.png',
      '13h_eyes_wink.png',
      '13i_eyes_starry.png',
      '13j_eyes_smug.png',
      '13k_eyes_pout.png',
      '13l_eyes_shocked.png',
      '13m_eyes_angry.png',
      '19_eyebrows.png',
      '19b_eyebrows_held.png',
      '19c_eyebrows_smug.png',
      '19d_eyebrows_pout.png',
      '19e_eyebrows_shocked.png',
      '19f_eyebrows_angry.png',
    ];
    switch (dir) {
      case ChibiDirection.front0:
        return [
          ...common,
          'sit_pose.png',
          '11b_cloth_string_l.png',
          '11c_cloth_string_r.png',
          ...exprFiles,
          '16_hair_side_l.png',
          '17_hair_side_r.png',
          '18_hair_bangs.png',
        ];
      case ChibiDirection.frontRight45:
      case ChibiDirection.frontLeft315:
        return [
          'stand_pose.png',
          'sit_pose.png',
          '12_head_face.png',
          '18_hair_bangs.png',
          ...exprFiles,
        ];
      case ChibiDirection.right90:
        return [
          ...common,
          'sit_pose.png',
          '11b_cloth_string_l.png',
          '11d_cloth_hood_back.png',
          ...exprFiles,
          '16_hair_side_l.png',
          '18_hair_bangs.png',
        ];
      case ChibiDirection.backRight135:
      case ChibiDirection.backLeft225:
        return [
          'stand_pose.png',
          'sit_pose.png',
          'sit_pose_no_reach_arm.png',
          'sit_pose_reach_arm.png',
          'sit_pose_torso_skirt.png',
          'sit_pose_head_only.png',
        ];
      case ChibiDirection.back180:
        return [
          ...common,
          'sit_pose.png',
          '11d_cloth_hood_back.png',
        ];
      case ChibiDirection.left270:
        return [
          ...common,
          'sit_pose.png',
          '11b_cloth_string_l.png',
          '11d_cloth_hood_back.png',
          ...exprFiles,
          '17_hair_side_r.png',
          '18_hair_bangs.png',
        ];
    }
  }
}

/// GPU-Accelerated 4-Side Seamless Spine-2D Mesh Rig for Melo (`v1.0`).
///
/// Renders Melo across all 4 angles (`0° Front`, `90° Right`, `180° Back`,
/// `270° Left`) using continuous unbroken limb textures deformed via
/// `Canvas.drawVertices` + `ImageShader`, paired with multi-step 3D turning,
/// stomach-anchored prop layering, and full-body squash-and-stretch.
class SpineMeshChibiRig extends StatefulWidget {
  const SpineMeshChibiRig({
    super.key,
    required this.direction,
    required this.preset,
    required this.size,
    this.showMeshOverlay = false,
    this.rig4DirBasePath = 'assets/chibis/v1/rig_4dir',
    this.turnScaleX = 1.0,
    this.phaseOverride,
    this.stomachProp,
    this.autoSmoothTurn = false,
    this.expressionOverride = ChibiExpression.auto,
    this.mouthOverride = ChibiMouth.auto,
    this.showBuiltInWallButton = true,
  });

  final ChibiDirection direction;
  final SpineMeshPreset preset;
  final double size;
  final bool showMeshOverlay;
  final String rig4DirBasePath;

  /// Optional external 3D turn horizontal squeeze (`0.84..1.0`).
  final double turnScaleX;

  /// Optional external animation clock/progress (`0..1+` or seconds) for
  /// deterministic cutscene choreography.
  final double? phaseOverride;

  /// Optional widget (such as a caught app icon) rendered physically ON Melo's
  /// stomach — BEHIND her sweeping/front hand and IN FRONT of her torso!
  final Widget? stomachProp;

  /// When true, smoothly steps through intermediate 90° angles whenever
  /// [direction] changes (e.g., `right90 → front0 → left270`) instead of snapping!
  final bool autoSmoothTurn;
  final ChibiExpression expressionOverride;
  final ChibiMouth mouthOverride;
  final bool showBuiltInWallButton;

  /// Resolves the hand-drawn comic expression speech balloon `(expression, mouth)`
  /// to display beside Melo's head whenever she is facing away (`135° / 180° / 225°`)
  /// and performing an expression or custom mouth combo. Returns `null` when her
  /// face is visible (`0° / 45° / 90° / 270° / 315°`) or she is in neutral rest.
  static ({ChibiExpression expression, ChibiMouth mouth})?
      resolveBackExpressionBalloon({
    required ChibiDirection direction,
    required SpineMeshPreset preset,
    required ChibiExpression expressionOverride,
    required ChibiMouth mouthOverride,
    required double t,
  }) {
    if (!direction.isBackFacing) return null;

    ChibiExpression? effExpr =
        expressionOverride != ChibiExpression.auto ? expressionOverride : null;
    ChibiMouth effMouth = mouthOverride;

    if (effExpr == null) {
      switch (preset) {
        case SpineMeshPreset.dizzyWobble:
          effExpr = ChibiExpression.dizzy;
        case SpineMeshPreset.sleepyNap:
          effExpr = ChibiExpression.sleepy;
        case SpineMeshPreset.angryStomp:
          effExpr = ChibiExpression.angry;
        case SpineMeshPreset.musicGroove:
          effExpr = ((t * 1.4) % 2.0) < 1.1
              ? ChibiExpression.starryFang
              : ChibiExpression.happy;
        case SpineMeshPreset.happyHop:
        case SpineMeshPreset.stretchyWave:
          effExpr = ChibiExpression.happy;
        case SpineMeshPreset.cheerGame:
          effExpr = ((t * 1.2) % 2.0) < 1.1
              ? ChibiExpression.starryFang
              : ChibiExpression.happy;
        case SpineMeshPreset.watchVideo:
          final c = t % 10.5;
          if (c >= 2.0 && c < 3.0) {
            effExpr = ChibiExpression.starryFang;
            if (effMouth == ChibiMouth.auto) effMouth = ChibiMouth.oh;
          } else if (c >= 3.0 && c < 5.5) {
            effExpr = ChibiExpression.happy;
          } else if (c >= 7.7 && c < 9.1) {
            effExpr = ChibiExpression.shocked;
            if (effMouth == ChibiMouth.auto) effMouth = ChibiMouth.oh;
          } else if (c >= 9.1) {
            effExpr = ChibiExpression.happy;
          }
        default:
          break;
      }
    }

    if (effExpr == null && effMouth == ChibiMouth.auto) {
      return null;
    }
    return (
      expression: effExpr ?? ChibiExpression.calm,
      mouth: effMouth,
    );
  }

  /// Alias for [resolveIdle4SideAngle] reflecting the full 8-sided turnaround.
  static ({ChibiDirection direction, double scaleX, bool happySettle})
      resolveIdle8SideAngle(double t) => resolveIdle4SideAngle(t);

  /// Public pure-Dart resolver for Melo's 14.4-second 8-Side Normal Idle cycle!
  /// Visits ALL 8 directions smoothly in 45° steps (never skipping an angle):
  ///   0.0–2.4s  : 0° Front
  ///   2.4–3.6s  : Smooth turn 0° -> 45° Front-R -> 90° Right
  ///   3.6–5.2s  : 90° Right
  ///   5.2–6.4s  : Smooth turn 90° -> 135° Back-R -> 180° Back
  ///   6.4–8.0s  : 180° Back
  ///   8.0–9.2s  : Smooth turn 180° -> 225° Back-L -> 270° Left
  ///   9.2–10.8s : 270° Left
  ///  10.8–12.0s : Smooth turn 270° -> 315° Front-L -> 0° Front
  ///  12.0–14.4s : 0° Front (cheerful settle & micro-bounce before looping!)
  static ({ChibiDirection direction, double scaleX, bool happySettle})
      resolveIdle4SideAngle(double t) {
    final c = t % 14.4;
    if (c < 2.4) {
      return (direction: ChibiDirection.front0, scaleX: 1.0, happySettle: false);
    }
    if (c < 3.6) {
      final s = ChibiTurnPlanner.sampleTurn(
        const [
          ChibiDirection.front0,
          ChibiDirection.frontRight45,
          ChibiDirection.right90,
        ],
        (c - 2.4) / 1.2,
      );
      return (direction: s.direction, scaleX: s.scaleX, happySettle: false);
    }
    if (c < 5.2) {
      return (direction: ChibiDirection.right90, scaleX: 1.0, happySettle: false);
    }
    if (c < 6.4) {
      final s = ChibiTurnPlanner.sampleTurn(
        const [
          ChibiDirection.right90,
          ChibiDirection.backRight135,
          ChibiDirection.back180,
        ],
        (c - 5.2) / 1.2,
      );
      return (direction: s.direction, scaleX: s.scaleX, happySettle: false);
    }
    if (c < 8.0) {
      return (direction: ChibiDirection.back180, scaleX: 1.0, happySettle: false);
    }
    if (c < 9.2) {
      final s = ChibiTurnPlanner.sampleTurn(
        const [
          ChibiDirection.back180,
          ChibiDirection.backLeft225,
          ChibiDirection.left270,
        ],
        (c - 8.0) / 1.2,
      );
      return (direction: s.direction, scaleX: s.scaleX, happySettle: false);
    }
    if (c < 10.8) {
      return (direction: ChibiDirection.left270, scaleX: 1.0, happySettle: false);
    }
    if (c < 12.0) {
      final s = ChibiTurnPlanner.sampleTurn(
        const [
          ChibiDirection.left270,
          ChibiDirection.frontLeft315,
          ChibiDirection.front0,
        ],
        (c - 10.8) / 1.2,
      );
      return (direction: s.direction, scaleX: s.scaleX, happySettle: false);
    }
    return (
      direction: ChibiDirection.front0,
      scaleX: 1.0,
      happySettle: c >= 12.6 && c < 13.8,
    );
  }

  @override
  State<SpineMeshChibiRig> createState() => _SpineMeshChibiRigState();
}

class _SpineMeshChibiRigState extends State<SpineMeshChibiRig>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  late final ValueNotifier<double> _clockNotifier;
  late final ValueNotifier<double> _scaleXNotifier;
  Duration _lastTick = Duration.zero;
  double _elapsed = 0.0;

  // Track last built direction so 99.8% of frames repaint CustomPainter + scaleX
  // directly via ValueNotifiers with ZERO widget tree rebuilds!
  ChibiDirection _lastBuiltDir = ChibiDirection.front0;

  // Live auto-turn state when autoSmoothTurn == true
  List<ChibiDirection> _turnPath = const [ChibiDirection.front0];
  double _turnElapsed = 1.0;
  static const double _turnStepSec = 0.14;

  @override
  void initState() {
    super.initState();
    _clockNotifier = ValueNotifier<double>(0.0);
    _scaleXNotifier = ValueNotifier<double>(widget.turnScaleX);
    _turnPath = [widget.direction];
    _preloadAllDirections();
    _ticker = createTicker(_onTick);
    if (widget.phaseOverride == null &&
        widget.preset != SpineMeshPreset.mergedRest) {
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(covariant SpineMeshChibiRig oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.direction != widget.direction) {
      if (widget.autoSmoothTurn) {
        final currentShown = _resolvedAutoDirection().direction;
        _turnPath = ChibiTurnPlanner.buildTurnPath(
          currentShown,
          widget.direction,
        );
        _turnElapsed = 0.0;
      } else {
        _turnPath = [widget.direction];
        _turnElapsed = 1.0;
      }
    }
    if (oldWidget.direction != widget.direction ||
        oldWidget.rig4DirBasePath != widget.rig4DirBasePath) {
      _preloadAllDirections();
    }
    if (oldWidget.turnScaleX != widget.turnScaleX ||
        oldWidget.phaseOverride != widget.phaseOverride) {
      final liveT = widget.phaseOverride ?? _elapsed;
      final nextScaleX = _resolveDirectionAt(liveT).scaleX * widget.turnScaleX;
      if ((_scaleXNotifier.value - nextScaleX).abs() > 0.002) {
        _scaleXNotifier.value = nextScaleX;
      }
    }
    final wantsTick = widget.phaseOverride == null &&
        (widget.preset != SpineMeshPreset.mergedRest ||
            (widget.autoSmoothTurn && _turnPath.length > 1));
    if (wantsTick && !_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    } else if (!wantsTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clockNotifier.dispose();
    _scaleXNotifier.dispose();
    super.dispose();
  }

  void _preloadAllDirections() {
    final activeDir = _resolveDirectionAt(widget.phaseOverride ?? _elapsed).direction;
    _Spine4DirImageStore.warmRemainingSequentially(
      widget.rig4DirBasePath,
      activeDir,
      () {
        if (mounted) setState(() {});
      },
    );
  }

  ({ChibiDirection direction, double scaleX}) _resolveDirectionAt(double liveT) {
    final idle4 = widget.preset == SpineMeshPreset.idleLookSides
        ? SpineMeshChibiRig.resolveIdle4SideAngle(liveT)
        : null;
    final humanTurn = widget.preset == SpineMeshPreset.humanTurnAround
        ? HumanTurnKinematics.sampleStandingTurn(liveT)
        : null;
    return humanTurn != null
        ? (direction: humanTurn.torsoDir, scaleX: humanTurn.scaleX)
        : (idle4 != null
            ? (direction: idle4.direction, scaleX: idle4.scaleX)
            : _resolvedAutoDirection());
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 1.0 / 60.0
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.001, 0.05);
    _lastTick = elapsed;

    bool changed = false;
    if (widget.phaseOverride == null &&
        widget.preset != SpineMeshPreset.mergedRest) {
      _elapsed += dt;
      changed = true;
    }
    if (widget.autoSmoothTurn && _turnPath.length > 1) {
      final totalTurn = (_turnPath.length - 1) * _turnStepSec;
      if (_turnElapsed < totalTurn) {
        _turnElapsed = (_turnElapsed + dt).clamp(0.0, totalTurn);
        changed = true;
      }
    }
    if (widget.preset == SpineMeshPreset.mergedRest &&
        _turnElapsed >= (_turnPath.length - 1) * _turnStepSec) {
      _ticker.stop();
      _turnPath = [widget.direction];
    }
    if (!changed || !mounted) return;

    final liveT = widget.phaseOverride ?? _elapsed;
    final resolved = _resolveDirectionAt(liveT);
    final nextScaleX = resolved.scaleX * widget.turnScaleX;
    if ((nextScaleX - _scaleXNotifier.value).abs() > 0.002) {
      _scaleXNotifier.value = nextScaleX;
    }
    if (resolved.direction != _lastBuiltDir) {
      setState(() {});
    } else {
      // Zero widget rebuilds! Repaint CustomPaint directly on GPU via listenable!
      _clockNotifier.value = _elapsed;
    }
  }

  ({ChibiDirection direction, double scaleX}) _resolvedAutoDirection() {
    if (!widget.autoSmoothTurn || _turnPath.length <= 1) {
      return (direction: widget.direction, scaleX: 1.0);
    }
    final total = (_turnPath.length - 1) * _turnStepSec;
    final p = total > 1e-4 ? (_turnElapsed / total).clamp(0.0, 1.0) : 1.0;
    return ChibiTurnPlanner.sampleTurn(_turnPath, p);
  }

  @override
  Widget build(BuildContext context) {
    final liveT = widget.phaseOverride ?? _elapsed;
    final resolved = _resolveDirectionAt(liveT);

    final activeDir = resolved.direction;
    final totalScaleX = resolved.scaleX * widget.turnScaleX;
    _lastBuiltDir = activeDir;

    final images = _Spine4DirImageStore.peek(widget.rig4DirBasePath, activeDir);
    final allDirs = _Spine4DirImageStore.peekAll(widget.rig4DirBasePath);

    if (images == null || images.isEmpty) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }

    // Position stomach prop snugly over Melo's belly/hoodie pocket (NOT in air!)
    final bool splitForegroundArm = widget.stomachProp != null &&
        !activeDir.isBackFacing &&
        !activeDir.isDiagonal;
    final Alignment stomachAlign = switch (activeDir) {
      ChibiDirection.front0 => widget.preset == SpineMeshPreset.stomachClean
          ? const Alignment(0.05, 0.34)
          : const Alignment(0.0, 0.34),
      ChibiDirection.frontRight45 => const Alignment(0.14, 0.31),
      ChibiDirection.right90 => const Alignment(0.24, 0.28),
      ChibiDirection.backRight135 ||
      ChibiDirection.back180 ||
      ChibiDirection.backLeft225 =>
        const Alignment(0.0, 0.34),
      ChibiDirection.left270 => const Alignment(-0.24, 0.28),
      ChibiDirection.frontLeft315 => const Alignment(-0.14, 0.31),
    };

    final Widget stackChild = Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        // 1. Back + Body + Holding Arm (everything behind stomach prop!)
        CustomPaint(
          size: Size.square(widget.size),
          painter: _SpineMeshPainter(
            direction: activeDir,
            preset: widget.preset,
            fixedTime: widget.phaseOverride,
            clockNotifier: widget.phaseOverride == null ? _clockNotifier : null,
            images: images,
            allDirImages: allDirs,
            showMeshOverlay: widget.showMeshOverlay,
            expressionOverride: widget.expressionOverride,
            mouthOverride: widget.mouthOverride,
            showBuiltInWallButton: widget.showBuiltInWallButton,
            layerPass: splitForegroundArm
                ? _MeshLayerPass.backAndBody
                : _MeshLayerPass.all,
          ),
        ),

        // 2. Caught App Icon resting directly ON Melo's stomach!
        if (widget.stomachProp != null && !activeDir.isBackFacing)
          Align(
            alignment: stomachAlign,
            child: widget.stomachProp!,
          ),

        // 3. Foreground Sweeping / Near Wrapping Arm passing OVER the app on her stomach!
        if (splitForegroundArm)
          CustomPaint(
            size: Size.square(widget.size),
            painter: _SpineMeshPainter(
              direction: activeDir,
              preset: widget.preset,
              fixedTime: widget.phaseOverride,
              clockNotifier: widget.phaseOverride == null ? _clockNotifier : null,
              images: images,
              allDirImages: allDirs,
              showMeshOverlay: widget.showMeshOverlay,
              expressionOverride: widget.expressionOverride,
              mouthOverride: widget.mouthOverride,
              layerPass: _MeshLayerPass.foregroundArmOnly,
            ),
          ),
      ],
    );

    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: widget.phaseOverride != null
            ? Transform(
                alignment: Alignment.bottomCenter,
                transform: Matrix4.diagonal3Values(totalScaleX, 1.0, 1.0),
                child: stackChild,
              )
            : ValueListenableBuilder<double>(
                valueListenable: _scaleXNotifier,
                child: stackChild,
                builder: (_, liveScaleX, child) {
                  return Transform(
                    alignment: Alignment.bottomCenter,
                    transform: Matrix4.diagonal3Values(liveScaleX, 1.0, 1.0),
                    child: child,
                  );
                },
              ),
      ),
    );
  }
}

enum _MeshLayerPass { all, backAndBody, foregroundArmOnly }

class _SpineMeshPainter extends CustomPainter {
  _SpineMeshPainter({
    required this.direction,
    required this.preset,
    this.fixedTime,
    this.clockNotifier,
    required this.images,
    this.allDirImages = const {},
    required this.showMeshOverlay,
    this.expressionOverride = ChibiExpression.auto,
    this.mouthOverride = ChibiMouth.auto,
    this.showBuiltInWallButton = true,
    this.layerPass = _MeshLayerPass.all,
  }) : super(repaint: clockNotifier);

  final ChibiDirection direction;
  final SpineMeshPreset preset;
  final double? fixedTime;
  final ValueNotifier<double>? clockNotifier;
  final Map<String, ui.Image> images;
  final Map<ChibiDirection, Map<String, ui.Image>> allDirImages;
  final bool showMeshOverlay;
  final ChibiExpression expressionOverride;
  final ChibiMouth mouthOverride;
  final bool showBuiltInWallButton;
  final _MeshLayerPass layerPass;

  double get t => fixedTime ?? clockNotifier?.value ?? 0.0;

  static const double _master = 1024.0;
  static const double _deg = math.pi / 180.0;
  static const int _gx = 6;
  static const int _gy = 10;
  static final Float64List _identity4 = Float64List.fromList(const [
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
  ]);
  static final Uint16List _gridIndices = _buildGridIndices(_gx, _gy);
  static final Float32List _meshPositions = Float32List((_gx + 1) * (_gy + 1) * 2);
  // Bind rectangles are fixed per limb and direction. Keep the original
  // double precision for positions and only round UVs to GPU precision.
  static final _grids = <(Rect, int, int), (List<Offset>, Float32List)>{};

  static (List<Offset>, Float32List) _buildGrid(Rect bounds, int w, int h) {
    final points = <Offset>[];
    final uvs = Float32List((_gx + 1) * (_gy + 1) * 2);
    final sx = w / _master;
    final sy = h / _master;
    var index = 0;
    for (var j = 0; j <= _gy; j++) {
      final y = bounds.top + bounds.height * (j / _gy);
      for (var i = 0; i <= _gx; i++) {
        final x = bounds.left + bounds.width * (i / _gx);
        points.add(Offset(x, y));
        uvs[index++] = x * sx;
        uvs[index++] = y * sy;
      }
    }
    return (points, uvs);
  }

  static final Expando<ui.ImageShader> _shaderCache =
      Expando<ui.ImageShader>('spine_mesh_shader');
  static final Paint _spritePaint = Paint()..filterQuality = FilterQuality.medium;
  static final Paint _meshPaint = Paint()..filterQuality = FilterQuality.medium;

  static Uint16List _buildGridIndices(int gx, int gy) {
    final indices = Uint16List(gx * gy * 6);
    int ii = 0;
    for (int j = 0; j < gy; j++) {
      for (int i = 0; i < gx; i++) {
        final a = j * (gx + 1) + i;
        final b = a + 1;
        final c = a + (gx + 1);
        final d = c + 1;
        indices[ii++] = a;
        indices[ii++] = b;
        indices[ii++] = d;
        indices[ii++] = a;
        indices[ii++] = d;
        indices[ii++] = c;
      }
    }
    return indices;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / _master;
    canvas.save();
    canvas.scale(scale, scale);

    if (preset == SpineMeshPreset.watchVideo ||
        preset == SpineMeshPreset.cheerGame) {
      _paintSeatedPlatform135(
        canvas,
        isGame: preset == SpineMeshPreset.cheerGame,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
      );
      canvas.restore();
      return;
    }

    if (preset == SpineMeshPreset.rideElevatorStand) {
      _paintRideElevatorStand(
        canvas,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
      );
      canvas.restore();
      return;
    }

    if (preset == SpineMeshPreset.groundSplat ||
        preset == SpineMeshPreset.roofSplat ||
        preset == SpineMeshPreset.fallingSplat) {
      _paintGroundSplat(
        canvas,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
        isRoof: preset == SpineMeshPreset.roofSplat,
        isFallingAir: preset == SpineMeshPreset.fallingSplat,
      );
      canvas.restore();
      return;
    }

    if (preset == SpineMeshPreset.wallSplat ||
        preset == SpineMeshPreset.wallSlide) {
      _paintWallSplatOrSlide(
        canvas,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
        isSliding: preset == SpineMeshPreset.wallSlide,
      );
      canvas.restore();
      return;
    }

    if (preset == SpineMeshPreset.wallSlideCrumple) {
      _paintWallSlideCrumple(
        canvas,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
      );
      canvas.restore();
      return;
    }

    if (preset == SpineMeshPreset.flyingAir) {
      _paintFlyingAir(
        canvas,
        mirroredLeft: direction == ChibiDirection.left270 ||
            direction == ChibiDirection.backLeft225 ||
            direction == ChibiDirection.frontLeft315,
      );
      canvas.restore();
      return;
    }

    // Authentic 8-sided illustrated Sitting Pose (`sit_pose.png`) across ALL 8 angles!
    if (preset == SpineMeshPreset.cozySit && images.containsKey('sit_pose.png')) {
      _paintSeated8Dir(canvas);
      _paintBackBalloonIfNeeded(canvas);
      canvas.restore();
      return;
    }

    switch (direction) {
      case ChibiDirection.front0:
        _paintFront0(canvas);
      case ChibiDirection.frontRight45:
      case ChibiDirection.backRight135:
      case ChibiDirection.backLeft225:
      case ChibiDirection.frontLeft315:
        _paintDiagonal8Dir(canvas);
      case ChibiDirection.right90:
        _paintSide90Or270(canvas, isLeft270: false);
      case ChibiDirection.back180:
        _paintBack180(canvas);
      case ChibiDirection.left270:
        _paintSide90Or270(canvas, isLeft270: true);
    }

    _paintBackBalloonIfNeeded(canvas);
    canvas.restore();
  }

  /// Draws the hand-drawn comic expression speech balloon (ONLY drawn expression
  /// marks, zero skull/head/model sprites!) whenever Melo is facing away
  /// (`135° / 180° / 225°`) and displaying an active expression.
  void _paintBackBalloonIfNeeded(Canvas canvas) {
    if (layerPass == _MeshLayerPass.foregroundArmOnly) return;
    final balloon = SpineMeshChibiRig.resolveBackExpressionBalloon(
      direction: direction,
      preset: preset,
      expressionOverride: expressionOverride,
      mouthOverride: mouthOverride,
      t: t,
    );
    if (balloon == null) return;

    final bool onLeft = direction == ChibiDirection.backLeft225;
    final double yPos = preset == SpineMeshPreset.cozySit ? 212.0 : 178.0;
    ExpressionSpeechBalloonPainter.paint(
      canvas,
      center: Offset(onLeft ? 204.0 : 816.0, yPos),
      expression: balloon.expression,
      mouth: balloon.mouth,
      t: t,
      scale: 0.92,
      tailPointsLeft: !onLeft,
    );
  }

  // ===========================================================================
  // LIVE POSE EVALUATOR FOR ALL 11 CHOREOGRAPHY PRESETS!
  // ===========================================================================
  ({
    double bobY,
    double squashY,
    double leanRad,
    double headTiltRad,
    double shNearDeg,
    double elNearDeg,
    double strNear,
    double shFarDeg,
    double elFarDeg,
    double strFar,
    double hipNearDeg,
    double kneeNearDeg,
    double ankNearDeg,
    double hipFarDeg,
    double kneeFarDeg,
    double ankFarDeg,
    double clothSwingDeg,
    double hoodLiftY,
    bool happyFace,
    bool blink,
    bool drawFrontArmsOverTorso,
  }) _evalAnim() {
    if (preset == SpineMeshPreset.mergedRest) {
      return (
        bobY: 0,
        squashY: 1,
        leanRad: 0,
        headTiltRad: 0,
        shNearDeg: 0,
        elNearDeg: 0,
        strNear: 1,
        shFarDeg: 0,
        elFarDeg: 0,
        strFar: 1,
        hipNearDeg: 0,
        kneeNearDeg: 0,
        ankNearDeg: 0,
        hipFarDeg: 0,
        kneeFarDeg: 0,
        ankFarDeg: 0,
        clothSwingDeg: 0,
        hoodLiftY: 0,
        happyFace: false,
        blink: false,
        drawFrontArmsOverTorso: false,
      );
    }

    final blinkPhase = t % 4.2;
    final blink = blinkPhase > 4.04 && blinkPhase < 4.16;

    switch (preset) {
      case SpineMeshPreset.humanTurnAround:
        final ht = HumanTurnKinematics.sampleStandingTurn(t);
        return (
          bobY: ht.stepBobY,
          squashY: ht.stepSquashY,
          leanRad: ht.leanRad,
          headTiltRad: ht.headLeadRad,
          shNearDeg: 6.0 + ht.armMomentumDeg,
          elNearDeg: -14.0 - ht.armMomentumDeg.abs() * 0.45,
          strNear: 1.0 + (ht.isStepping ? 0.025 : 0.0),
          shFarDeg: -6.0 - ht.armMomentumDeg,
          elFarDeg: -14.0 - ht.armMomentumDeg.abs() * 0.45,
          strFar: 1.0 + (ht.isStepping ? 0.025 : 0.0),
          hipNearDeg: ht.hipPivotDeg,
          kneeNearDeg: ht.isStepping ? 18.0 + ht.hipPivotDeg.abs() * 0.9 : 6.0,
          ankNearDeg: ht.isStepping ? -ht.hipPivotDeg * 0.55 : -2.0,
          hipFarDeg: -ht.hipPivotDeg * 0.7,
          kneeFarDeg: ht.isStepping ? 12.0 + ht.hipPivotDeg.abs() * 0.5 : 6.0,
          ankFarDeg: ht.isStepping ? ht.hipPivotDeg * 0.4 : -2.0,
          clothSwingDeg: ht.clothFollowDeg,
          hoodLiftY: ht.stepBobY * 0.4,
          happyFace: ht.happySettle,
          blink: !ht.happySettle && !ht.isStepping && blink,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.idleLookSides:
      case SpineMeshPreset.bouncyIdle:
        // Tuned with crisp, readable silhouettes even at small ~112dp phone-buddy size!
        // During 8-side idle turns, add subtle human foot-pivot weight shift so turns feel organic!
        final breath = math.sin(t * 2.5);
        final sway = math.sin(t * 1.35);
        final idle4Info = preset == SpineMeshPreset.idleLookSides
            ? SpineMeshChibiRig.resolveIdle4SideAngle(t)
            : null;
        final cIdle = t % 14.4;
        final bool idleTurning = preset == SpineMeshPreset.idleLookSides &&
            ((cIdle >= 2.4 && cIdle < 3.6) ||
                (cIdle >= 5.2 && cIdle < 6.4) ||
                (cIdle >= 8.0 && cIdle < 9.2) ||
                (cIdle >= 10.8 && cIdle < 12.0));
        final double turnStepArc = idleTurning
            ? math.sin(((cIdle % 1.2) / 1.2) * math.pi * 2.0).abs()
            : 0.0;
        final happyHop = (idle4Info?.happySettle ?? false)
            ? -math.sin(((t % 14.4) - 12.6) / 1.2 * math.pi * 2.0).abs() * 18.0
            : 0.0;
        final isHappySettle = idle4Info?.happySettle ?? false;
        return (
          bobY: breath * 7.5 + happyHop - turnStepArc * 11.0,
          squashY: 1.0 - breath * 0.038 + turnStepArc * 0.03 + (isHappySettle ? 0.032 : 0.0),
          leanRad: sway * 0.038 + (idleTurning ? 0.035 * turnStepArc : 0.0),
          headTiltRad: math.sin(t * 1.5 - 0.5) * 0.095 + (idleTurning ? 0.05 * turnStepArc : 0.0),
          shNearDeg: 6.0 + sway * 11.0 + turnStepArc * 14.0 + (isHappySettle ? -22.0 : 0.0),
          elNearDeg: -14.0 - breath * 10.0 + (isHappySettle ? -18.0 : 0.0),
          strNear: 1.0 + breath * 0.028,
          shFarDeg: -6.0 - sway * 11.0 - turnStepArc * 14.0,
          elFarDeg: -14.0 + breath * 10.0,
          strFar: 1.0 + breath * 0.028,
          hipNearDeg: -2.5 * breath + turnStepArc * 14.0,
          kneeNearDeg: 6.0 * (breath + 1.0) + turnStepArc * 18.0,
          ankNearDeg: -3.0 * (breath + 1.0) - turnStepArc * 8.0,
          hipFarDeg: 2.5 * breath - turnStepArc * 10.0,
          kneeFarDeg: 5.0 * (1.0 - breath) + turnStepArc * 12.0,
          ankFarDeg: -2.0 * (1.0 - breath),
          clothSwingDeg: sway * 10.5 + (idleTurning ? -12.0 * turnStepArc : 0.0) + (isHappySettle ? 8.0 : 0.0),
          hoodLiftY: breath * 4.5 + happyHop * 0.5 - turnStepArc * 4.0,
          happyFace: isHappySettle,
          blink: !isHappySettle && blink,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.happyHop:
        // Expressive squash crouch -> stretched mid-air jump (arms raised high!) -> soft landing!
        final cyc = t % 1.4;
        if (cyc < 0.25) {
          final k = math.sin((cyc / 0.25) * math.pi);
          return (
            bobY: 24.0 * k,
            squashY: 1.0 - 0.14 * k,
            leanRad: 0.04 * k,
            headTiltRad: 0.06 * k,
            shNearDeg: 24.0 * k,
            elNearDeg: -32.0 * k,
            strNear: 0.96,
            shFarDeg: 24.0 * k,
            elFarDeg: -32.0 * k,
            strFar: 0.96,
            hipNearDeg: -22.0 * k,
            kneeNearDeg: 48.0 * k,
            ankNearDeg: -22.0 * k,
            hipFarDeg: -22.0 * k,
            kneeFarDeg: 48.0 * k,
            ankFarDeg: -22.0 * k,
            clothSwingDeg: 10.0 * k,
            hoodLiftY: 4.0 * k,
            happyFace: false,
            blink: false,
            drawFrontArmsOverTorso: false,
          );
        } else if (cyc < 1.05) {
          final air = math.sin(((cyc - 0.25) / 0.80) * math.pi);
          return (
            bobY: -86.0 * air,
            squashY: 1.0 + 0.10 * air,
            leanRad: -0.04 * air,
            headTiltRad: -0.09 * air,
            shNearDeg: -136.0 * air,
            elNearDeg: -24.0 * air,
            strNear: 1.0 + 0.14 * air,
            shFarDeg: -132.0 * air,
            elFarDeg: -24.0 * air,
            strFar: 1.0 + 0.12 * air,
            hipNearDeg: 24.0 * air,
            kneeNearDeg: 44.0 * air,
            ankNearDeg: 20.0 * air,
            hipFarDeg: -16.0 * air,
            kneeFarDeg: 38.0 * air,
            ankFarDeg: 18.0 * air,
            clothSwingDeg: 20.0 * air,
            hoodLiftY: -18.0 * air,
            happyFace: true,
            blink: false,
            drawFrontArmsOverTorso: true,
          );
        } else {
          final land = math.sin(((cyc - 1.05) / 0.35) * math.pi);
          return (
            bobY: 18.0 * land,
            squashY: 1.0 - 0.10 * land,
            leanRad: 0.0,
            headTiltRad: 0.05 * land,
            shNearDeg: 14.0 * land,
            elNearDeg: -16.0 * land,
            strNear: 1.0,
            shFarDeg: 14.0 * land,
            elFarDeg: -16.0 * land,
            strFar: 1.0,
            hipNearDeg: -14.0 * land,
            kneeNearDeg: 32.0 * land,
            ankNearDeg: -14.0 * land,
            hipFarDeg: -14.0 * land,
            kneeFarDeg: 32.0 * land,
            ankFarDeg: -14.0 * land,
            clothSwingDeg: 12.0 * land,
            hoodLiftY: 6.0 * land,
            happyFace: true,
            blink: false,
            drawFrontArmsOverTorso: false,
          );
        }

      case SpineMeshPreset.musicGroove:
        // Rhythmic upbeat dance groove with head bobs, alternating curved arm pumps & knee bounces!
        final beat = t * 5.6;
        final s = math.sin(beat);
        final bounce = -math.sin(beat * 2.0).abs() * 16.0;
        return (
          bobY: bounce,
          squashY: 1.0 + math.sin(beat * 2.0) * 0.055,
          leanRad: s * 0.095,
          headTiltRad: -s * 0.14,
          shNearDeg: -68.0 + s * 46.0,
          elNearDeg: -56.0 - s * 24.0,
          strNear: 1.06,
          shFarDeg: -68.0 - s * 46.0,
          elFarDeg: -56.0 + s * 24.0,
          strFar: 1.06,
          hipNearDeg: s * 16.0,
          kneeNearDeg: 18.0 + s.abs() * 24.0,
          ankNearDeg: -10.0 * s,
          hipFarDeg: -s * 16.0,
          kneeFarDeg: 18.0 + s.abs() * 24.0,
          ankFarDeg: 10.0 * s,
          clothSwingDeg: s * 18.0,
          hoodLiftY: bounce * 0.6,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.cozySit:
        // Grounded cozy sit with bent curved mesh legs & gently swinging feet!
        final sway = math.sin(t * 1.8);
        return (
          bobY: 44.0 + math.sin(t * 2.4) * 3.5,
          squashY: 0.94 - math.sin(t * 2.4) * 0.02,
          leanRad: sway * 0.04,
          headTiltRad: sway * 0.08,
          shNearDeg: 16.0 + sway * 8.0,
          elNearDeg: -38.0,
          strNear: 1.0,
          shFarDeg: 12.0 - sway * 8.0,
          elFarDeg: -34.0,
          strFar: 1.0,
          hipNearDeg: -64.0,
          kneeNearDeg: 58.0 + math.sin(t * 3.2) * 14.0,
          ankNearDeg: 14.0,
          hipFarDeg: -60.0,
          kneeFarDeg: 54.0 - math.sin(t * 3.2) * 14.0,
          ankFarDeg: 14.0,
          clothSwingDeg: sway * 6.0,
          hoodLiftY: 2.0,
          happyFace: true,
          blink: blink,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.sleepyNap:
        // Slow dreamy drowsy sway & nodding head with closed eyes!
        final slow = math.sin(t * 1.3);
        return (
          bobY: 16.0 + slow * 6.0,
          squashY: 0.96 - slow * 0.028,
          leanRad: slow * 0.06,
          headTiltRad: 0.14 + slow * 0.12,
          shNearDeg: 10.0,
          elNearDeg: -16.0,
          strNear: 1.0,
          shFarDeg: 10.0,
          elFarDeg: -16.0,
          strFar: 1.0,
          hipNearDeg: -8.0,
          kneeNearDeg: 18.0,
          ankNearDeg: -6.0,
          hipFarDeg: -8.0,
          kneeFarDeg: 18.0,
          ankFarDeg: -6.0,
          clothSwingDeg: slow * 5.0,
          hoodLiftY: slow * 3.0,
          happyFace: false,
          blink: true,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.dizzyWobble:
        // Comedic post-shake wobble with swaying flail arms & wobbly torso!
        final w = t * 5.8;
        final s = math.sin(w);
        return (
          bobY: math.cos(w * 2.0) * 8.0,
          squashY: 1.0 + s * 0.035,
          leanRad: s * 0.16,
          headTiltRad: -s * 0.22,
          shNearDeg: -48.0 + s * 38.0,
          elNearDeg: -26.0 + math.cos(w) * 32.0,
          strNear: 1.05,
          shFarDeg: -48.0 - s * 38.0,
          elFarDeg: -26.0 - math.cos(w) * 32.0,
          strFar: 1.05,
          hipNearDeg: s * 14.0,
          kneeNearDeg: 22.0,
          ankNearDeg: -8.0,
          hipFarDeg: -s * 14.0,
          kneeFarDeg: 22.0,
          ankFarDeg: 8.0,
          clothSwingDeg: s * 22.0,
          hoodLiftY: -6.0,
          happyFace: false,
          blink: true,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.seamlessWalk:
        final w = t * 4.4;
        final s = math.sin(w);
        final c = math.cos(w);
        final bounce = -math.sin(w * 2.0).abs() * 8.0;
        return (
          bobY: bounce,
          squashY: 1.0 + math.sin(w * 2.0) * 0.022,
          leanRad: 0.025,
          headTiltRad: s * 0.025,
          shNearDeg: s * 22.0,
          elNearDeg: -14.0 - (s * 0.5 + 0.5) * 14.0,
          strNear: 1.01,
          shFarDeg: -s * 22.0,
          elFarDeg: -14.0 - (-s * 0.5 + 0.5) * 14.0,
          strFar: 1.01,
          hipNearDeg: -s * 22.0,
          kneeNearDeg: 14.0 + (c * 0.5 + 0.5) * 24.0,
          ankNearDeg: -10.0 * s,
          hipFarDeg: s * 22.0,
          kneeFarDeg: 14.0 + (-c * 0.5 + 0.5) * 24.0,
          ankFarDeg: 10.0 * s,
          clothSwingDeg: 6.0 + s * 5.0,
          hoodLiftY: bounce * 0.45,
          happyFace: false,
          blink: blink,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.seamlessRun:
        final w = t * 7.2;
        final s = math.sin(w);
        final c = math.cos(w);
        final bounce = -math.sin(w * 2.0).abs() * 18.0;
        return (
          bobY: bounce,
          squashY: 1.0 + math.sin(w * 2.0) * 0.045,
          leanRad: 0.075,
          headTiltRad: -0.04 + s * 0.035,
          shNearDeg: s * 44.0,
          elNearDeg: -42.0 - (s * 0.5 + 0.5) * 38.0,
          strNear: 1.04 + s.abs() * 0.04,
          shFarDeg: -s * 44.0,
          elFarDeg: -42.0 - (-s * 0.5 + 0.5) * 38.0,
          strFar: 1.04 + s.abs() * 0.04,
          hipNearDeg: -s * 36.0,
          kneeNearDeg: 34.0 + (c * 0.5 + 0.5) * 46.0,
          ankNearDeg: -18.0 * s,
          hipFarDeg: s * 36.0,
          kneeFarDeg: 34.0 + (-c * 0.5 + 0.5) * 46.0,
          ankFarDeg: 18.0 * s,
          clothSwingDeg: 15.0 + s * 9.0,
          hoodLiftY: bounce * 0.65,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.pressElevatorButton:
        // Reaching forward in side profile to push the glowing side-wall elevator call button!
        final k = (t % 1.0).clamp(0.0, 1.0);
        final press = k < 0.35
            ? Curves.easeOutCubic.transform(k / 0.35)
            : (k < 0.72
                ? 1.0
                : 1.0 - Curves.easeInCubic.transform((k - 0.72) / 0.28));
        final pushPulse = (k >= 0.35 && k < 0.65)
            ? math.sin(((k - 0.35) / 0.30) * math.pi)
            : 0.0;
        return (
          bobY: 4.0 * press - 5.0 * pushPulse,
          squashY: 1.0 - 0.025 * press + 0.02 * pushPulse,
          leanRad: 0.075 * press + 0.03 * pushPulse,
          headTiltRad: -0.05 * press,
          // Near arm reaches straight forward to push the glowing elevator wall button!
          shNearDeg: -10.0 - 76.0 * press - 6.0 * pushPulse,
          elNearDeg: -16.0 + 12.0 * press,
          strNear: 1.02 + 0.14 * press + 0.05 * pushPulse,
          shFarDeg: 14.0 * press,
          elFarDeg: -22.0,
          strFar: 1.0,
          hipNearDeg: -6.0 * press,
          kneeNearDeg: 10.0 * press,
          ankNearDeg: -4.0 * press,
          hipFarDeg: 8.0 * press,
          kneeFarDeg: 8.0 * press,
          ankFarDeg: 4.0 * press,
          clothSwingDeg: -10.0 * press,
          hoodLiftY: -4.0 * pushPulse,
          happyFace: k >= 0.38,
          blink: false,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.rideElevatorStand:
      case SpineMeshPreset.groundSplat:
      case SpineMeshPreset.roofSplat:
      case SpineMeshPreset.fallingSplat:
      case SpineMeshPreset.wallSplat:
      case SpineMeshPreset.wallSlide:
      case SpineMeshPreset.wallSlideCrumple:
      case SpineMeshPreset.flyingAir:
        final breath = math.sin(t * 3.0);
        final liftHum = math.sin(t * 14.0) * 1.4;
        return (
          bobY: breath * 4.0 + liftHum,
          squashY: 1.0 - breath * 0.022,
          leanRad: math.sin(t * 2.2) * 0.024,
          headTiltRad: -0.05 + math.sin(t * 2.0) * 0.04,
          shNearDeg: 8.0 + breath * 8.0,
          elNearDeg: -18.0 - breath * 6.0,
          strNear: 1.02,
          shFarDeg: -8.0 - breath * 8.0,
          elFarDeg: -18.0 - breath * 6.0,
          strFar: 1.02,
          hipNearDeg: -3.0,
          kneeNearDeg: 8.0,
          ankNearDeg: -3.0,
          hipFarDeg: 3.0,
          kneeFarDeg: 8.0,
          ankFarDeg: 3.0,
          clothSwingDeg: 10.0 + math.sin(t * 5.2) * 7.0,
          hoodLiftY: 3.0 + math.sin(t * 6.0) * 2.0,
          happyFace: true,
          blink: blink,
          drawFrontArmsOverTorso: false,
        );

      case SpineMeshPreset.crouchCatch:
        // t ∈ [0..1]:
        //   0.00–0.44: BOTH arms rotate HIGH UPWARD & FORWARD (-136°) reaching into mid-air as falling app gets close!
        //   0.44–1.00: Heavy full-size app catch impact -> deeper weight-absorbing crouch pulling straight down to stomach!
        final k = t.clamp(0.0, 1.0);
        final reachHigh = k < 0.44
            ? Curves.easeOutCubic.transform(k / 0.44)
            : (1.0 - Curves.easeInOutCubic.transform((k - 0.44) / 0.56));
        final crouchDip = math.sin(
          ((k - 0.32) / 0.68).clamp(0.0, 1.0) * math.pi,
        );
        return (
          bobY: 38.0 * crouchDip - 14.0 * reachHigh,
          squashY: 1.0 - 0.17 * crouchDip + 0.06 * reachHigh,
          leanRad: 0.07 * crouchDip - 0.05 * reachHigh,
          headTiltRad: -0.22 * reachHigh + 0.09 * crouchDip,
          // Arms rotate HIGH UPWARD & FORWARD (-136° in side view) catching mid-air, then pull straight down (-24°) to stomach!
          shNearDeg: -24.0 - 112.0 * reachHigh,
          elNearDeg: -72.0 + 48.0 * reachHigh,
          strNear: 1.04 + 0.18 * reachHigh,
          shFarDeg: -26.0 - 110.0 * reachHigh,
          elFarDeg: -68.0 + 44.0 * reachHigh,
          strFar: 1.04 + 0.16 * reachHigh,
          hipNearDeg: -34.0 * crouchDip,
          kneeNearDeg: 68.0 * crouchDip,
          ankNearDeg: -28.0 * crouchDip,
          hipFarDeg: -30.0 * crouchDip,
          kneeFarDeg: 62.0 * crouchDip,
          ankFarDeg: -24.0 * crouchDip,
          clothSwingDeg: 16.0 * crouchDip + 12.0 * reachHigh,
          hoodLiftY: -14.0 * crouchDip,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.stomachClean:
        // Hold app snugly against her stomach with right hand; sweep briskly across
        // her stomach with left hand (3 clean dusting strokes)!
        final sweep = math.sin(t * math.pi * 6.0);
        return (
          bobY: sweep.abs() * 4.0,
          squashY: 1.0 - sweep.abs() * 0.018,
          leanRad: sweep * 0.025,
          headTiltRad: 0.05 + sweep * 0.04,
          // Used on Front: Left arm sweeps over stomach; Right arm cradles app on stomach!
          shNearDeg: -34.0 + sweep * 14.0,
          elNearDeg: -68.0 + sweep * 26.0,
          strNear: 1.04,
          shFarDeg: 28.0,
          elFarDeg: 64.0,
          strFar: 1.02,
          hipNearDeg: 0.0,
          kneeNearDeg: 6.0,
          ankNearDeg: 0.0,
          hipFarDeg: 0.0,
          kneeFarDeg: 6.0,
          ankFarDeg: 0.0,
          clothSwingDeg: sweep * 5.0,
          hoodLiftY: 0.0,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.stomachCarryBoth:
        // Cradling the chunky full-size app firmly against her stomach — slight counterbalance
        // lean back & bent knees so it feels visibly a little heavy!
        final breath = math.sin(t * 2.8);
        return (
          bobY: 9.0 + breath * 5.0,
          squashY: 0.96 - breath * 0.025,
          leanRad: -0.055 + breath * 0.012,
          headTiltRad: 0.05 + 0.03 * breath,
          shNearDeg: -22.0,
          elNearDeg: -74.0,
          strNear: 1.03,
          shFarDeg: -26.0,
          elFarDeg: -70.0,
          strFar: 1.03,
          hipNearDeg: -8.0,
          kneeNearDeg: 18.0 + breath * 3.0,
          ankNearDeg: -6.0,
          hipFarDeg: -8.0,
          kneeFarDeg: 18.0 + breath * 3.0,
          ankFarDeg: -6.0,
          clothSwingDeg: 4.5 * breath,
          hoodLiftY: 2.0,
          happyFace: false,
          blink: blink,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.stomachWalkCarry:
        // Slower, heavier plodding walk carrying the full-size app on her stomach:
        // counterbalance lean back, deeper bent knees, and weighty thud on each step!
        final w = t * 4.1;
        final s = math.sin(w);
        final c = math.cos(w);
        final thud = math.sin(w * 2.0).abs();
        return (
          bobY: 10.0 + thud * 9.0,
          squashY: 0.95 - thud * 0.048,
          leanRad: -0.068 + s * 0.042,
          headTiltRad: 0.06 + s * 0.045,
          shNearDeg: -20.0 + s * 5.0,
          elNearDeg: -74.0 + thud * 5.0,
          strNear: 1.04,
          shFarDeg: -24.0 - s * 5.0,
          elFarDeg: -70.0 + thud * 5.0,
          strFar: 1.04,
          hipNearDeg: -6.0 - s * 22.0,
          kneeNearDeg: 26.0 + (c * 0.5 + 0.5) * 30.0,
          ankNearDeg: -14.0 * s,
          hipFarDeg: -6.0 + s * 22.0,
          kneeFarDeg: 26.0 + (-c * 0.5 + 0.5) * 30.0,
          ankFarDeg: 14.0 * s,
          clothSwingDeg: 10.0 + s * 8.0,
          hoodLiftY: thud * 5.0,
          happyFace: false,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.throwTrash:
        // Heavy wind-up crouch dip ("Hup~!") -> big two-handed heave launching the full-size app!
        final k = t.clamp(0.0, 1.0);
        if (k < 0.28) {
          final dip = math.sin((k / 0.28) * math.pi * 0.5);
          return (
            bobY: 12.0 + 18.0 * dip,
            squashY: 0.95 - 0.09 * dip,
            leanRad: -0.07 - 0.05 * dip,
            headTiltRad: 0.08 * dip,
            shNearDeg: -16.0 + 12.0 * dip,
            elNearDeg: -68.0 - 10.0 * dip,
            strNear: 1.02,
            shFarDeg: -20.0 + 12.0 * dip,
            elFarDeg: -64.0 - 10.0 * dip,
            strFar: 1.02,
            hipNearDeg: -24.0 * dip,
            kneeNearDeg: 22.0 + 34.0 * dip,
            ankNearDeg: -18.0 * dip,
            hipFarDeg: -22.0 * dip,
            kneeFarDeg: 22.0 + 30.0 * dip,
            ankFarDeg: -16.0 * dip,
            clothSwingDeg: -8.0 * dip,
            hoodLiftY: 6.0 * dip,
            happyFace: false,
            blink: false,
            drawFrontArmsOverTorso: true,
          );
        }
        final hk = (k - 0.28) / 0.72;
        final toss = Curves.easeOutBack.transform(hk);
        final hop = math.sin(hk * math.pi);
        return (
          bobY: 10.0 * (1.0 - hk) - 18.0 * hop,
          squashY: 1.0 + 0.09 * hop,
          leanRad: -0.05 + 0.16 * toss,
          headTiltRad: -0.09 * toss,
          shNearDeg: -18.0 - 66.0 * toss,
          elNearDeg: -72.0 + 54.0 * toss,
          strNear: 1.06 + 0.18 * hop,
          shFarDeg: -22.0 - 62.0 * toss,
          elFarDeg: -68.0 + 50.0 * toss,
          strFar: 1.06 + 0.16 * hop,
          hipNearDeg: -10.0 * hop,
          kneeNearDeg: 18.0 * (1.0 - hop * 0.6),
          ankNearDeg: -10.0 * hop,
          hipFarDeg: 12.0 * hop,
          kneeFarDeg: 20.0 * (1.0 - hop * 0.5),
          ankFarDeg: 10.0 * hop,
          clothSwingDeg: 18.0 * hop,
          hoodLiftY: -14.0 * hop,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.stretchyWave:
        final wave = math.sin(t * 7.5);
        final bounce = math.sin(t * 3.75);
        return (
          bobY: -bounce.abs() * 14.0,
          squashY: 1.04 + bounce * 0.045,
          leanRad: -0.04 + wave * 0.02,
          headTiltRad: -0.09 + wave * 0.04,
          shNearDeg: -66.0 + wave * 12.0,
          elNearDeg: -42.0 + wave * 24.0,
          strNear: 1.18 + bounce.abs() * 0.06,
          shFarDeg: 16.0 - wave * 8.0,
          elFarDeg: -28.0 - wave * 10.0,
          strFar: 1.04,
          hipNearDeg: 10.0 * bounce,
          kneeNearDeg: 16.0 + bounce.abs() * 24.0,
          ankNearDeg: -10.0 * bounce.abs(),
          hipFarDeg: -8.0 * bounce,
          kneeFarDeg: 10.0,
          ankFarDeg: 6.0,
          clothSwingDeg: 10.0 + wave * 6.0,
          hoodLiftY: -bounce.abs() * 10.0,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.watchVideo:
        // Multi-beat 9.6s cozy video-watching loop with pastel popcorn bucket & munching!
        final c = t % 9.6;
        final nod = math.sin(t * 2.1);
        final breath = math.sin(t * 2.6);
        final laughBounce = (c >= 3.2 && c < 5.2) ? -math.sin((c - 3.2) * 9.0).abs() * 8.0 : 0.0;
        final gaspLift = (c >= 5.6 && c < 7.0) ? -math.sin(((c - 5.6) / 1.4) * math.pi) * 10.0 : 0.0;
        return (
          bobY: 22.0 + breath * 3.0 + laughBounce + gaspLift,
          squashY: 0.96 - breath * 0.018 + (laughBounce != 0 ? 0.02 : 0.0),
          leanRad: 0.03 + nod * 0.018,
          headTiltRad: -0.05 + nod * 0.065 + (gaspLift != 0 ? -0.06 : 0.0),
          shNearDeg: -14.0 + nod * 4.0,
          elNearDeg: -48.0 + nod * 6.0,
          strNear: 1.0,
          shFarDeg: -12.0,
          elFarDeg: -44.0,
          strFar: 1.0,
          hipNearDeg: -44.0,
          kneeNearDeg: 58.0,
          ankNearDeg: 10.0,
          hipFarDeg: -40.0,
          kneeFarDeg: 54.0,
          ankFarDeg: 10.0,
          clothSwingDeg: nod * 5.0,
          hoodLiftY: 2.0,
          happyFace: c >= 3.2 && c < 5.2,
          blink: blink,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.cheerGame:
        // Multi-beat 6.4s gaming morale-support idol cheer with dual glowing star lightsticks!
        final c = t % 6.4;
        final beat = t * 7.8;
        final pump = math.sin(beat);
        final victoryJump = (c >= 2.4 && c < 4.0)
            ? math.sin(((c - 2.4) / 1.6) * math.pi)
            : 0.0;
        final hop = math.sin(beat * 0.5).abs();
        return (
          bobY: -hop * 16.0 - victoryJump * 36.0,
          squashY: 1.0 + math.sin(beat) * 0.045 + victoryJump * 0.06,
          leanRad: pump * 0.055 * (1.0 - victoryJump * 0.5),
          headTiltRad: -pump * 0.085,
          // Keep raised cheering arms cleanly OUTSIDE her face & pigtails (+96°..+116° / -96°..-116°)!
          shNearDeg: 102.0 + pump * 12.0 + victoryJump * 10.0,
          elNearDeg: -8.0 + pump * 10.0,
          strNear: 1.06 + victoryJump * 0.08,
          shFarDeg: -102.0 + pump * 12.0 - victoryJump * 10.0,
          elFarDeg: 8.0 + pump * 10.0,
          strFar: 1.06 + victoryJump * 0.08,
          hipNearDeg: -12.0 * (hop + victoryJump) + pump * 10.0,
          kneeNearDeg: 14.0 + (hop + victoryJump) * 24.0,
          ankNearDeg: -10.0 * (hop + victoryJump),
          hipFarDeg: -12.0 * (hop + victoryJump) - pump * 10.0,
          kneeFarDeg: 14.0 + (hop + victoryJump) * 24.0,
          ankFarDeg: -10.0 * (hop + victoryJump),
          clothSwingDeg: pump * 18.0,
          hoodLiftY: -hop * 10.0 - victoryJump * 14.0,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.angryStomp:
        // Fierce cute angry hands-on-hips SINGLE-FOOT stomp (left leg planted, right foot stomps!)
        final cycle = (t * 2.8) % 1.0;
        // Sharp foot lift (0.0..0.42) then brisk stomp slap down onto ground (0.42..0.62) + impact hold!
        final footLift = cycle < 0.42
            ? math.sin((cycle / 0.42) * math.pi * 0.5)
            : (cycle < 0.62 ? (1.0 - (cycle - 0.42) / 0.20) : 0.0);
        final impact = (cycle >= 0.58 && cycle < 0.78)
            ? math.sin(((cycle - 0.58) / 0.20) * math.pi)
            : 0.0;
        final shake = math.sin(t * 22.0);
        return (
          bobY: impact * 6.0,
          squashY: 1.0 - impact * 0.045,
          leanRad: -0.025 + impact * 0.035,
          headTiltRad: shake * 0.055 + impact * 0.04,
          shNearDeg: 24.0 + impact * 8.0,
          elNearDeg: -66.0 - impact * 10.0,
          strNear: 1.0,
          shFarDeg: -24.0 - impact * 8.0,
          elFarDeg: 66.0 + impact * 10.0,
          strFar: 1.0,
          // Left leg stays solidly planted (0°); Right leg only taps/stomps the FOOT & ankle!
          hipNearDeg: 0.0,
          kneeNearDeg: 0.0,
          ankNearDeg: 0.0,
          hipFarDeg: -4.0 * footLift,
          kneeFarDeg: 10.0 * footLift,
          ankFarDeg: -34.0 * footLift,
          clothSwingDeg: impact * 16.0 + shake * 6.0,
          hoodLiftY: impact * 5.0,
          happyFace: false,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.carryWoodPlatform:
      case SpineMeshPreset.carrySitBox:
        // Carrying/pushing the wooden platform in from or back to the screen edge!
        final w = t * 5.4;
        final s = math.sin(w);
        final c = math.cos(w);
        final thud = math.sin(w * 2.0).abs();
        return (
          bobY: 6.0 + thud * 7.0,
          squashY: 0.96 - thud * 0.035,
          leanRad: 0.08 + s * 0.03,
          headTiltRad: 0.04 + s * 0.03,
          shNearDeg: -36.0 + s * 6.0,
          elNearDeg: -48.0,
          strNear: 1.04,
          shFarDeg: -32.0 - s * 6.0,
          elFarDeg: -44.0,
          strFar: 1.04,
          hipNearDeg: -s * 24.0,
          kneeNearDeg: 20.0 + (c * 0.5 + 0.5) * 28.0,
          ankNearDeg: -12.0 * s,
          hipFarDeg: s * 24.0,
          kneeFarDeg: 20.0 + (-c * 0.5 + 0.5) * 28.0,
          ankFarDeg: 12.0 * s,
          clothSwingDeg: 10.0 + s * 8.0,
          hoodLiftY: thud * 4.0,
          happyFace: true,
          blink: false,
          drawFrontArmsOverTorso: true,
        );

      case SpineMeshPreset.mergedRest:
        throw StateError('Handled above');
    }
  }

  /// Resolves the exact eyes, mouth, eyebrows, and cheek blush sprite filenames
  /// consistently across 0° Front, 90° Right, and 270° Left so expressions persist
  /// seamlessly whenever Melo turns sideways!
  ({String eyes, String mouth, String brows, bool extraBlush})
      _resolveExpressionSprites(bool happyFace, bool blink) {
    final ChibiExpression effExpr = expressionOverride != ChibiExpression.auto
        ? expressionOverride
        : switch (preset) {
            SpineMeshPreset.dizzyWobble => ChibiExpression.dizzy,
            SpineMeshPreset.sleepyNap => ChibiExpression.sleepy,
            SpineMeshPreset.angryStomp => ChibiExpression.angry,
            SpineMeshPreset.cheerGame => ((t * 1.2) % 2.0) < 1.1
                ? ChibiExpression.starryFang
                : ChibiExpression.happy,
            SpineMeshPreset.watchVideo => () {
                final c = t % 9.6;
                if (c >= 3.2 && c < 5.2) return ChibiExpression.happy;
                if (c >= 5.6 && c < 7.0) return ChibiExpression.shocked;
                if (c >= 7.2 && c < 8.6) return ChibiExpression.starryFang;
                return ChibiExpression.calm;
              }(),
            SpineMeshPreset.musicGroove => ((t * 1.4) % 2.0) < 1.1
                ? ChibiExpression.starryFang
                : ChibiExpression.happy,
            _ => ChibiExpression.auto,
          };

    final bool extraBlush = effExpr == ChibiExpression.winkBlep ||
        effExpr == ChibiExpression.starryFang ||
        effExpr == ChibiExpression.pout ||
        effExpr == ChibiExpression.angry ||
        effExpr == ChibiExpression.panic ||
        mouthOverride == ChibiMouth.blep ||
        mouthOverride == ChibiMouth.pout;

    final String mouthKey = switch (mouthOverride) {
      ChibiMouth.catSmile => '12b_mouth_idle.png',
      ChibiMouth.happyOpen => '12c_mouth_happy_open.png',
      ChibiMouth.blep => '12k_mouth_blep.png',
      ChibiMouth.fangGrin => '12l_mouth_grin_fang.png',
      ChibiMouth.smug => '12h_mouth_smug.png',
      ChibiMouth.pout => '12i_mouth_pout.png',
      ChibiMouth.oh => '12e_mouth_oh.png',
      ChibiMouth.yawn => '12j_mouth_yawn.png',
      ChibiMouth.sleepy => '12g_mouth_sleepy.png',
      ChibiMouth.wavy => '12f_mouth_wavy.png',
      ChibiMouth.panicOpen => math.sin(t * 17.0) > -0.35
          ? '12d_mouth_panic_open.png'
          : '12e_mouth_oh.png',
      ChibiMouth.shocked => '12n_mouth_shocked.png',
      ChibiMouth.angry => '12o_mouth_angry.png',
      ChibiMouth.auto => switch (effExpr) {
          ChibiExpression.calm || ChibiExpression.chill => '12b_mouth_idle.png',
          ChibiExpression.happy => '12c_mouth_happy_open.png',
          ChibiExpression.winkBlep => '12k_mouth_blep.png',
          ChibiExpression.starryFang => '12l_mouth_grin_fang.png',
          ChibiExpression.smug => '12h_mouth_smug.png',
          ChibiExpression.pout => '12i_mouth_pout.png',
          ChibiExpression.yawn => '12j_mouth_yawn.png',
          ChibiExpression.panic => math.sin(t * 17.0) > -0.35
              ? '12d_mouth_panic_open.png'
              : '12e_mouth_oh.png',
          ChibiExpression.shocked => '12n_mouth_shocked.png',
          ChibiExpression.angry => '12o_mouth_angry.png',
          ChibiExpression.dizzy => '12f_mouth_wavy.png',
          ChibiExpression.sleepy => '12g_mouth_sleepy.png',
          ChibiExpression.auto =>
            happyFace ? '12c_mouth_happy_open.png' : '12b_mouth_idle.png',
        },
    };
    final String eyesKey = switch (effExpr) {
      ChibiExpression.calm => blink ? '13b_eyes_blink.png' : '13_eyes_idle.png',
      ChibiExpression.happy => '13c_eyes_happy.png',
      ChibiExpression.winkBlep => '13h_eyes_wink.png',
      ChibiExpression.starryFang => '13i_eyes_starry.png',
      ChibiExpression.smug || ChibiExpression.chill => '13j_eyes_smug.png',
      ChibiExpression.pout => '13k_eyes_pout.png',
      ChibiExpression.yawn || ChibiExpression.sleepy => '13e_eyes_sleepy.png',
      ChibiExpression.panic => '13d_eyes_held.png',
      ChibiExpression.shocked => '13l_eyes_shocked.png',
      ChibiExpression.angry => '13m_eyes_angry.png',
      ChibiExpression.dizzy => '13f_eyes_dizzy.png',
      ChibiExpression.auto => blink
          ? '13b_eyes_blink.png'
          : (happyFace ? '13c_eyes_happy.png' : '13_eyes_idle.png'),
    };
    final String browsKey = switch (effExpr) {
      ChibiExpression.smug => '19c_eyebrows_smug.png',
      ChibiExpression.pout => '19d_eyebrows_pout.png',
      ChibiExpression.panic || ChibiExpression.dizzy => '19b_eyebrows_held.png',
      ChibiExpression.shocked => '19e_eyebrows_shocked.png',
      ChibiExpression.angry => '19f_eyebrows_angry.png',
      _ => '19_eyebrows.png',
    };

    return (
      eyes: images.containsKey(eyesKey) ? eyesKey : '13_eyes_idle.png',
      mouth: images.containsKey(mouthKey) ? mouthKey : '12b_mouth_idle.png',
      brows: images.containsKey(browsKey) ? browsKey : '19_eyebrows.png',
      extraBlush: extraBlush,
    );
  }

  // ===========================================================================
  // 0° FRONT PAINTER
  // ===========================================================================
  void _paintFront0(Canvas canvas) {
    final a = _evalAnim();
    final squashX = 1.0 / math.sqrt(a.squashY);

    canvas.save();
    canvas.translate(500, 920 + a.bobY);
    canvas.scale(squashX, a.squashY);
    canvas.rotate(a.leanRad);
    canvas.translate(-500, -920);

    // Compute exact arm bone transforms for 0° Front!
    double shLDeg, elLDeg, shRDeg, elRDeg;
    if (preset == SpineMeshPreset.stomachClean) {
      final sw = math.sin(t * math.pi * 6.0);
      // Left arm angles cleanly OUTWARD from her visible left shoulder around the outer edge
      // of the app, then bends its forearm INWARD across the front surface to dust/sweep it!
      shLDeg = 42.0 + sw * 10.0;
      elLDeg = -104.0 + sw * 26.0;
      // Right arm cradles the RIGHT SIDE of the full-size app cleanly (never merging in middle!)
      shRDeg = -18.0;
      elRDeg = 44.0;
    } else if (preset == SpineMeshPreset.stomachCarryBoth ||
        preset == SpineMeshPreset.stomachWalkCarry) {
      // Hold chunky full-size app cleanly from BOTH SIDES (left hand on left side, right hand on right side!)
      shLDeg = 20.0;
      elLDeg = -46.0;
      shRDeg = -20.0;
      elRDeg = 46.0;
    } else if (preset == SpineMeshPreset.crouchCatch) {
      // Rotate BOTH arms out-and-up (+124° / -124°) cleanly visible outside her silhouette to catch mid-air, then pull to stomach!
      final k = t.clamp(0.0, 1.0);
      final reach = k < 0.44
          ? Curves.easeOutCubic.transform(k / 0.44)
          : (1.0 - Curves.easeInOutCubic.transform((k - 0.44) / 0.56));
      shLDeg = -34.0 + 158.0 * reach;
      elLDeg = -54.0 + 80.0 * reach;
      shRDeg = 34.0 - 158.0 * reach;
      elRDeg = 54.0 - 80.0 * reach;
    } else if (preset == SpineMeshPreset.stretchyWave) {
      shLDeg = 124.0 + math.sin(t * 8.2) * 18.0;
      elLDeg = 28.0 + math.sin(t * 8.2 - 0.5) * 26.0;
      shRDeg = -18.0;
      elRDeg = -20.0;
    } else if (preset == SpineMeshPreset.watchVideo) {
      // Left arm hugs the left side of the popcorn bucket; Right arm scoops popcorn up to munch!
      final munchWave = math.max(0.0, math.sin((t % 3.2) / 3.2 * math.pi * 2.0));
      final scoop = Curves.easeInOutCubic.transform(munchWave);
      shLDeg = 10.0;
      elLDeg = -44.0;
      shRDeg = -10.0 - 26.0 * scoop;
      elRDeg = 44.0 + 58.0 * scoop;
    } else if (preset == SpineMeshPreset.cheerGame) {
      // BOTH arms raised sky-high waving glowing pastel star-lightsticks!
      shLDeg = a.shNearDeg;
      elLDeg = a.elNearDeg;
      shRDeg = a.shFarDeg;
      elRDeg = a.elFarDeg;
    } else if (preset == SpineMeshPreset.angryStomp) {
      // Fierce hands-on-hips / shaking fists while stomping feet!
      shLDeg = a.shNearDeg;
      elLDeg = a.elNearDeg;
      shRDeg = a.shFarDeg;
      elRDeg = a.elFarDeg;
    } else if (preset == SpineMeshPreset.happyHop) {
      shLDeg = -a.shNearDeg;
      elLDeg = -a.elNearDeg * 0.6;
      shRDeg = a.shFarDeg;
      elRDeg = a.elFarDeg * 0.6;
    } else {
      shLDeg = -a.shNearDeg * 0.65;
      elLDeg = -a.elNearDeg * 0.45;
      shRDeg = a.shFarDeg * 0.65;
      elRDeg = a.elFarDeg * 0.45;
    }

    final armL = SpineBone2(
      p0: const Offset(438, 566),
      p1: const Offset(414, 606),
      p2: const Offset(371, 684),
      angle0Rad: shLDeg * _deg,
      angle1Rad: elLDeg * _deg,
      stretch0: 1.0 + (a.strNear - 1.0) * 0.45,
      stretch1: a.strNear,
      bendRadius: 24.0,
    );
    final armR = SpineBone2(
      p0: const Offset(576, 566),
      p1: const Offset(600, 606),
      p2: const Offset(646, 684),
      angle0Rad: shRDeg * _deg,
      angle1Rad: elRDeg * _deg,
      stretch0: 1.0 + (a.strFar - 1.0) * 0.4,
      stretch1: a.strFar,
      bendRadius: 24.0,
    );

    if (layerPass == _MeshLayerPass.foregroundArmOnly) {
      // Pass 2 ONLY: Left sweeping / foreground cradling arm over the stomach prop!
      final tipWL = armL.evalTip();
      _drawAttachedHand(canvas, '08', 'l', armL.p2, tipWL.position, tipWL.angleRad);
      _drawMesh(canvas, 'mesh_arm_l.png', armL, const Rect.fromLTRB(334, 520, 466, 706));
      if (preset == SpineMeshPreset.stomachCarryBoth ||
          preset == SpineMeshPreset.stomachWalkCarry) {
        final tipWR = armR.evalTip();
        _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
        _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(550, 520, 684, 706));
      }
      canvas.restore();
      return;
    }

    // Rear head hair & pigtails share the EXACT SAME neck-pivot headTiltRad transform
    // as the front face/bangs so back hair NEVER separates from main hair during tilts!
    canvas.save();
    canvas.translate(500, 502);
    canvas.rotate(a.headTiltRad);
    canvas.translate(-500, -502);
    _drawRot(canvas, '01_pigtail_l.png', const Offset(368, 480), a.clothSwingDeg * _deg);
    _drawRot(canvas, '02_pigtail_r.png', const Offset(664, 472), -a.clothSwingDeg * _deg);
    _drawSprite(canvas, '03_hair_back.png');
    canvas.restore();
    _drawSprite(canvas, '04_hip_pelvis_under.png');

    // Continuous Mesh Legs (0° Front)
    final legL = SpineBone2(
      p0: const Offset(456, 738),
      p1: const Offset(463, 796),
      p2: const Offset(466, 886),
      angle0Rad: (a.hipNearDeg * 0.45) * _deg,
      angle1Rad: (-a.kneeNearDeg * 0.42) * _deg,
      stretch1: 1.0 + (a.strNear - 1.0) * 0.2,
      bendRadius: 26.0,
    );
    _drawMesh(canvas, 'mesh_leg_l.png', legL, const Rect.fromLTRB(400, 710, 512, 910));
    final tipAL = legL.evalTip();
    _drawAttached(canvas, '05c_foot_l.png', legL.p2, tipAL.position, tipAL.angleRad + a.ankNearDeg * 0.4 * _deg);

    final legR = SpineBone2(
      p0: const Offset(544, 738),
      p1: const Offset(561, 796),
      p2: const Offset(588, 886),
      angle0Rad: (-a.hipFarDeg * 0.45) * _deg,
      angle1Rad: (a.kneeFarDeg * 0.42) * _deg,
      stretch1: 1.0 + (a.strFar - 1.0) * 0.2,
      bendRadius: 26.0,
    );
    _drawMesh(canvas, 'mesh_leg_r.png', legR, const Rect.fromLTRB(508, 710, 628, 910));
    final tipAR = legR.evalTip();
    final double footStompLift = preset == SpineMeshPreset.angryStomp
        ? (a.ankFarDeg.abs() / 34.0) * 14.0
        : 0.0;
    _drawAttached(
      canvas,
      '06c_foot_r.png',
      legR.p2,
      Offset(tipAR.position.dx, tipAR.position.dy - footStompLift),
      tipAR.angleRad +
          (preset == SpineMeshPreset.angryStomp
              ? a.ankFarDeg * 0.85 * _deg
              : -a.ankFarDeg * 0.4 * _deg),
    );

    _drawSprite(canvas, '07_shoulder_sockets_under.png');

    // Behind-torso arms: normal idle/walk/run OR resting right arm during front wave!
    final bool waveLeftOnlyFront = preset == SpineMeshPreset.stretchyWave;
    if (!a.drawFrontArmsOverTorso) {
      final tipWL = armL.evalTip();
      _drawAttachedHand(canvas, '08', 'l', armL.p2, tipWL.position, tipWL.angleRad);
      _drawMesh(canvas, 'mesh_arm_l.png', armL, const Rect.fromLTRB(334, 520, 466, 706));

      final tipWR = armR.evalTip();
      _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
      _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(550, 520, 684, 706));
    } else if (waveLeftOnlyFront) {
      // During Front Wave, keep resting right arm neatly behind torso while waving left arm renders IN FRONT!
      final tipWR = armR.evalTip();
      _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
      _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(550, 520, 684, 706));
    }

    // Skirt + Torso + Cloth Strings
    _drawSprite(canvas, '10b_skirt_center.png');
    _drawRot(canvas, '10a_skirt_pleat_l.png', const Offset(454, 704), a.clothSwingDeg * 0.7 * _deg);
    _drawRot(canvas, '10c_skirt_pleat_r.png', const Offset(546, 704), -a.clothSwingDeg * 0.7 * _deg);
    _drawSprite(canvas, '11_torso_hoodie.png');
    _drawRot(canvas, '11b_cloth_string_l.png', const Offset(464, 534), a.clothSwingDeg * 1.1 * _deg);
    _drawRot(canvas, '11c_cloth_string_r.png', const Offset(502, 534), a.clothSwingDeg * 0.9 * _deg);

    // Head group
    canvas.save();
    canvas.translate(500, 502);
    canvas.rotate(a.headTiltRad);
    canvas.translate(-500, -502);
    _drawSprite(canvas, '12_head_face.png');
    final expr = _resolveExpressionSprites(a.happyFace, a.blink);
    if (expr.extraBlush) {
      _drawSprite(canvas, '12m_cheek_blush_extra.png');
    }
    _drawSprite(canvas, expr.mouth);
    _drawSprite(canvas, expr.eyes);
    _drawSprite(canvas, '14_headphones.png');
    _drawRot(canvas, '15_ahoge.png', const Offset(500, 174), a.clothSwingDeg * 0.9 * _deg);
    _drawSprite(canvas, '16_hair_side_l.png');
    _drawSprite(canvas, '17_hair_side_r.png');
    _drawSprite(canvas, '18_hair_bangs.png');
    _drawSprite(canvas, expr.brows);
    canvas.restore();

    // Foreground arms (waving hand, jumping arms, popcorn munch, cheer lightsticks, angry stomp!)
    if (preset == SpineMeshPreset.watchVideo && layerPass == _MeshLayerPass.all) {
      // Draw illustrated pastel Popcorn Bucket nestled snugly on her lap right BEHIND her munching hands!
      final bucketBob = math.sin(t * 2.6) * 2.5;
      canvas.save();
      canvas.translate(0, bucketBob);
      _drawSprite(canvas, 'prop_popcorn.png');
      canvas.restore();
    }

    if (a.drawFrontArmsOverTorso) {
      if (layerPass == _MeshLayerPass.all) {
        if (!waveLeftOnlyFront) {
          final tipWR = armR.evalTip();
          if (preset == SpineMeshPreset.cheerGame) {
            _drawAttached(canvas, 'prop_cheer_r.png', armR.p2, tipWR.position, tipWR.angleRad);
          }
          _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
          _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(550, 520, 684, 706));
        }

        final tipWL = armL.evalTip();
        if (preset == SpineMeshPreset.cheerGame) {
          _drawAttached(canvas, 'prop_cheer_l.png', armL.p2, tipWL.position, tipWL.angleRad);
        }
        _drawAttachedHand(canvas, '08', 'l', armL.p2, tipWL.position, tipWL.angleRad);
        _drawMesh(canvas, 'mesh_arm_l.png', armL, const Rect.fromLTRB(334, 520, 466, 706));
      } else if (preset == SpineMeshPreset.stomachClean) {
        // In split pass for stomachClean, Right arm cradles the right side of the app!
        final tipWR = armR.evalTip();
        _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
        _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(550, 520, 684, 706));
      }
    }

    canvas.restore();
  }

  // ===========================================================================
  // 90° RIGHT SIDE & 270° LEFT SIDE PAINTER (Symmetric mirror math!)
  // ===========================================================================
  void _paintSide90Or270(Canvas canvas, {required bool isLeft270}) {
    final a = _evalAnim();
    final squashX = 1.0 / math.sqrt(a.squashY);
    final sgn = isLeft270 ? -1.0 : 1.0;
    Offset pt(double x, double y) => Offset(isLeft270 ? (1000.0 - x) : x, y);
    Rect box(double l, double top, double r, double b) => isLeft270
        ? Rect.fromLTRB(1000.0 - r, top, 1000.0 - l, b)
        : Rect.fromLTRB(l, top, r, b);

    final farArmPf = isLeft270 ? '09' : '08';
    final farArmSd = isLeft270 ? 'r' : 'l';
    final nearArmPf = isLeft270 ? '08' : '09';
    final nearArmSd = isLeft270 ? 'l' : 'r';

    final farLegMesh = isLeft270 ? 'mesh_leg_r.png' : 'mesh_leg_l.png';
    final farFoot = isLeft270 ? '06c_foot_r.png' : '05c_foot_l.png';
    final nearLegMesh = isLeft270 ? 'mesh_leg_l.png' : 'mesh_leg_r.png';
    final nearFoot = isLeft270 ? '05c_foot_l.png' : '06c_foot_r.png';

    canvas.save();
    canvas.translate(500, 920 + a.bobY);
    canvas.scale(squashX, a.squashY);
    canvas.rotate(sgn * a.leanRad);
    canvas.translate(-500, -920);

    final nearArm = SpineBone2(
      p0: pt(512, 574),
      p1: pt(510, 608),
      p2: pt(508, 696),
      angle0Rad: sgn * a.shNearDeg * _deg,
      angle1Rad: sgn * a.elNearDeg * _deg,
      stretch0: 1.0 + (a.strNear - 1.0) * 0.45,
      stretch1: a.strNear,
      bendRadius: 26.0,
    );

    if (layerPass == _MeshLayerPass.foregroundArmOnly) {
      // Pass 2 ONLY: Near foreground arm hugging OVER the app carried on her stomach!
      final tipNW = nearArm.evalTip();
      _drawAttachedHand(canvas, nearArmPf, nearArmSd, nearArm.p2, tipNW.position, tipNW.angleRad);
      _drawMesh(canvas, 'mesh_arm_$nearArmSd.png', nearArm, box(460, 540, 562, 712));
      canvas.restore();
      return;
    }

    // Rear head hair & pigtails rotate WITH the exact same neck pivot & headTiltRad
    // as the front head so side-view back hair NEVER detaches when her head nods/tilts!
    final neckSide = pt(530, 502);
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(sgn * a.headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    _drawSprite(canvas, isLeft270 ? '02_pigtail_r.png' : '01_pigtail_l.png');
    _drawRot(
      canvas,
      isLeft270 ? '01_pigtail_l.png' : '02_pigtail_r.png',
      pt(416, 472),
      sgn * a.clothSwingDeg * 0.9 * _deg,
    );
    _drawSprite(canvas, '03_hair_back.png');
    canvas.restore();

    // Far Arm Mesh behind torso
    final farArm = SpineBone2(
      p0: pt(530, 572),
      p1: pt(528, 606),
      p2: pt(526, 694),
      angle0Rad: sgn * a.shFarDeg * _deg,
      angle1Rad: sgn * a.elFarDeg * _deg,
      stretch0: 1.0 + (a.strFar - 1.0) * 0.4,
      stretch1: a.strFar,
      bendRadius: 26.0,
    );
    final tipFW = farArm.evalTip();
    _drawAttachedHand(canvas, farArmPf, farArmSd, farArm.p2, tipFW.position, tipFW.angleRad);
    _drawMesh(canvas, 'mesh_arm_$farArmSd.png', farArm, box(476, 540, 580, 712));

    _drawSprite(canvas, '04_hip_pelvis_under.png');

    // Far & Near Continuous Mesh Legs
    final farLeg = SpineBone2(
      p0: pt(537, 731),
      p1: pt(533, 797),
      p2: pt(531, 885),
      angle0Rad: sgn * a.hipFarDeg * _deg,
      angle1Rad: sgn * a.kneeFarDeg * _deg,
      bendRadius: 28.0,
    );
    _drawMesh(canvas, farLegMesh, farLeg, box(490, 704, 574, 914));
    final tipFA = farLeg.evalTip();
    _drawAttached(canvas, farFoot, farLeg.p2, tipFA.position, tipFA.angleRad + sgn * a.ankFarDeg * _deg);

    final nearLeg = SpineBone2(
      p0: pt(518, 738),
      p1: pt(514, 804),
      p2: pt(512, 892),
      angle0Rad: sgn * a.hipNearDeg * _deg,
      angle1Rad: sgn * a.kneeNearDeg * _deg,
      bendRadius: 28.0,
    );
    _drawMesh(canvas, nearLegMesh, nearLeg, box(470, 708, 556, 918));
    final tipNA = nearLeg.evalTip();
    _drawAttached(canvas, nearFoot, nearLeg.p2, tipNA.position, tipNA.angleRad + sgn * a.ankNearDeg * _deg);

    // 3-panel Skirt + Repaired Torso + Hood + Drawstring
    _drawSprite(canvas, '10b_skirt_center.png');
    _drawRot(
      canvas,
      isLeft270 ? '10c_skirt_pleat_r.png' : '10a_skirt_pleat_l.png',
      pt(484, 704),
      sgn * a.clothSwingDeg * 0.7 * _deg,
    );
    _drawRot(
      canvas,
      isLeft270 ? '10a_skirt_pleat_l.png' : '10c_skirt_pleat_r.png',
      pt(560, 704),
      -sgn * a.clothSwingDeg * 0.7 * _deg,
    );
    _drawSprite(canvas, '07_shoulder_sockets_under.png');
    _drawSprite(canvas, '11_torso_hoodie.png');
    _drawRot(canvas, '11d_cloth_hood_back.png', pt(504, 534), sgn * a.clothSwingDeg * _deg);
    _drawRot(canvas, '11b_cloth_string_l.png', pt(564, 552), -sgn * a.clothSwingDeg * 1.2 * _deg);

    // Head Group
    canvas.save();
    final neck = pt(530, 502);
    canvas.translate(neck.dx, neck.dy);
    canvas.rotate(sgn * a.headTiltRad);
    canvas.translate(-neck.dx, -neck.dy);
    _drawSprite(canvas, '12_head_face.png');
    final sideExpr = _resolveExpressionSprites(a.happyFace, a.blink);
    if (sideExpr.extraBlush) {
      _drawSprite(canvas, '12m_cheek_blush_extra.png');
    }
    _drawSprite(canvas, sideExpr.mouth);
    _drawSprite(canvas, sideExpr.eyes);
    _drawRot(canvas, '15_ahoge.png', pt(600, 188), sgn * a.clothSwingDeg * 0.7 * _deg);
    _drawSprite(canvas, '14_headphones.png');
    _drawSprite(canvas, isLeft270 ? '17_hair_side_r.png' : '16_hair_side_l.png');
    _drawSprite(canvas, '18_hair_bangs.png');
    _drawSprite(canvas, sideExpr.brows);
    canvas.restore();

    if (layerPass == _MeshLayerPass.all) {
      if (preset == SpineMeshPreset.carryWoodPlatform) {
        // Draw the wooden platform right beside/in front of Melo as she carries it in or back off-screen!
        canvas.save();
        canvas.translate(isLeft270 ? -155.0 : 155.0, -28.0 + a.bobY * 0.4);
        canvas.scale(0.64, 0.64);
        canvas.translate(280.0, 220.0);
        _drawSprite(canvas, 'prop_wood_platform.png');
        canvas.restore();
      }
      if (preset == SpineMeshPreset.carrySitBox) {
        // Cozy wooden sitting box hugged cleanly in front of her chest as she brings it from/to the screen edge!
        final double bx = isLeft270 ? 344.0 : 680.0;
        final double by = 652.0 + a.bobY * 0.45;
        _paintWoodenSitBox(
          canvas,
          Rect.fromCenter(center: Offset(bx, by), width: 204.0, height: 176.0),
          showShadow: false,
        );
      }
      if (preset == SpineMeshPreset.pressElevatorButton && showBuiltInWallButton) {
        // Wall-mounted Genshin-chibi elevator call button right in front of her reaching hand!
        final k = (t % 1.0).clamp(0.0, 1.0);
        final pressed = k >= 0.34 && k < 0.78;
        final pulse = (k >= 0.34 && k < 0.68)
            ? ((k - 0.34) / 0.34).clamp(0.0, 1.0)
            : 0.0;
        _paintWallElevatorButton(
          canvas,
          onLeftWall: isLeft270,
          pressed: pressed,
          pulse: pulse,
        );
      }
      final tipNW = nearArm.evalTip();
      _drawAttachedHand(canvas, nearArmPf, nearArmSd, nearArm.p2, tipNW.position, tipNW.angleRad);
      _drawMesh(canvas, 'mesh_arm_$nearArmSd.png', nearArm, box(460, 540, 562, 712));
    }

    canvas.restore();
  }

  /// Draws the cute wall-mounted Genshin-chibi elevator call button panel at the
  /// screen edge directly in front of Melo's reaching hand.
  void _paintWallElevatorButton(
    Canvas canvas, {
    required bool onLeftWall,
    required bool pressed,
    required double pulse,
  }) {
    final double panelX = onLeftWall ? 226.0 : 756.0;
    final double btnX = onLeftWall ? (panelX + 38.0) : (panelX + 4.0);
    final double btnY = 602.0;

    final outline = Paint()
      ..color = const Color(0xFF483452)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.0
      ..strokeJoin = StrokeJoin.round;

    // Wall plate housing
    final housingRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(panelX, 532, 42, 138),
      const Radius.circular(14),
    );
    canvas.drawRRect(
      housingRect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(panelX, 532),
          Offset(panelX + 42, 670),
          const [Color(0xFFF4EEFF), Color(0xFFC8C2E6)],
        ),
    );
    canvas.drawRRect(housingRect, outline);

    // Up-arrow indicator light above the push button
    final arrowPaint = Paint()
      ..color = pressed ? const Color(0xFF38D9FF) : const Color(0xFF9A92C2)
      ..style = PaintingStyle.fill;
    final ax = panelX + 21.0;
    final arrowPath = Path()
      ..moveTo(ax, 548)
      ..lineTo(ax + 11, 568)
      ..lineTo(ax - 11, 568)
      ..close();
    canvas.drawPath(arrowPath, arrowPaint);

    // Physical protruding push button cap (depresses inward toward wall when pressed!)
    final double protrude = pressed ? 4.0 : 16.0;
    final double capLeft = onLeftWall ? (panelX + 36.0) : (panelX - protrude + 6.0);
    final capRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(capLeft, btnY - 22, protrude + 10, 44),
      const Radius.circular(11),
    );
    canvas.drawRRect(
      capRect,
      Paint()
        ..color = pressed ? const Color(0xFF5CEBFF) : const Color(0xFFFF88B8),
    );
    canvas.drawRRect(capRect, outline);

    // Expanding glowing cyan "Beep!" press ring when Melo pushes the button
    if (pulse > 0.01) {
      final ringR = 18.0 + pulse * 52.0;
      final alpha = ((1.0 - pulse) * 220).round().clamp(0, 255);
      canvas.drawCircle(
        Offset(btnX + (onLeftWall ? 10 : -10), btnY),
        ringR,
        Paint()
          ..color = Color.fromARGB(alpha, 92, 236, 255)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7.0 * (1.0 - pulse * 0.5),
      );
    }
  }

  /// Renders Melo standing firmly ON TOP of her rising/lowering side-rail
  /// elevator plate (zero floating, subtle cyan lift glow underneath!).
  void _paintRideElevatorStand(
    Canvas canvas, {
    required bool mirroredLeft,
  }) {
    final frontImgs = allDirImages[ChibiDirection.front0] ?? images;
    final plateImg = frontImgs['prop_elevator_plate.png'] ??
        images['prop_elevator_plate.png'] ??
        frontImgs['prop_wood_platform.png'];

    // 1. Subtle glowing cyan elevator lift beam beneath the plate
    final glowPulse = 0.65 + 0.35 * math.sin(t * 10.0);
    canvas.save();
    if (mirroredLeft) {
      canvas.translate(500, 0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-500, 0);
    }
    canvas.drawOval(
      const Rect.fromLTWH(230, 916, 560, 48),
      Paint()
        ..color = Color.fromARGB((glowPulse * 95).round(), 92, 236, 255)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );

    // 2. Solid elevator plate positioned right under Melo's standing sneakers (`dy = +82`)
    if (plateImg != null) {
      canvas.save();
      canvas.translate(0.0, 82.0);
      canvas.drawImageRect(
        plateImg,
        Rect.fromLTWH(0, 0, plateImg.width.toDouble(), plateImg.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
      canvas.restore();
    }
    canvas.restore();

    // 3. Melo standing solidly on top of the plate deck (`y = 852`)!
    canvas.save();
    canvas.translate(0.0, -68.0);
    if (direction == ChibiDirection.right90) {
      _paintSide90Or270(canvas, isLeft270: false);
    } else if (direction == ChibiDirection.left270) {
      _paintSide90Or270(canvas, isLeft270: true);
    } else if (direction == ChibiDirection.frontRight45 ||
        direction == ChibiDirection.frontLeft315) {
      _paintDiagonal8Dir(canvas);
    } else {
      _paintFront0(canvas);
    }
    canvas.restore();
  }

  // ===========================================================================
  // REALISTIC GRAVITY IMPACT: 100% INTACT LAID-DOWN GROUND SPLAT POSE (`@_@` OR `>.<`!)
  //   Unified single-skeleton clockwise tummy-down splat using `dir_090_right`:
  //   - Head laid cleanly down on the floor locked at her exact neck pivot (530, 502) — ZERO separation!
  //   - Tummy rests flat on the floor with cream hood & back facing up!
  //   - Knees bend naturally UPWARD behind her (+42°..+54°) with sneakers oriented anatomically right!
  //   - Arms sprawl limp forward on the ground beside her laid-down head!
  // ===========================================================================
  void _paintGroundSplat(
    Canvas canvas, {
    required bool mirroredLeft,
    bool isRoof = false,
    bool isFallingAir = false,
  }) {
    final sideImgs = allDirImages[ChibiDirection.right90] ?? images;

    void drawFrom(Map<String, ui.Image> map, String key) {
      final img = map[key] ?? images[key];
      if (img == null) return;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
    }

    void drawRotFrom(Map<String, ui.Image> map, String key, Offset pivot, double rad) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(rad);
      canvas.translate(-pivot.dx, -pivot.dy);
      drawFrom(map, key);
      canvas.restore();
    }

    void drawHandFrom(
      Map<String, ui.Image> map,
      String pf,
      String sd,
      Offset bindWrist,
      Offset worldWrist,
      double angleRad,
    ) {
      canvas.save();
      canvas.translate(worldWrist.dx, worldWrist.dy);
      canvas.rotate(angleRad);
      canvas.translate(-bindWrist.dx, -bindWrist.dy);
      drawFrom(map, '${pf}c_hand_${sd}_palm.png');
      drawFrom(map, '${pf}g_hand_${sd}_finger_3.png');
      drawFrom(map, '${pf}f_hand_${sd}_finger_2.png');
      drawFrom(map, '${pf}e_hand_${sd}_finger_1.png');
      drawFrom(map, '${pf}d_hand_${sd}_thumb.png');
      canvas.restore();
    }

    final bool isDizzyFace = !isRoof && !isFallingAir && expressionOverride == ChibiExpression.dizzy;
    final double impact = !isFallingAir && t < 0.45
        ? math.exp(-t * 7.5) * math.cos(t * 22.0)
        : 0.0;
    final double groanBreath = math.sin(t * 3.8);
    final double airFlutter = isFallingAir ? math.sin(t * 22.0) * 9.0 : 0.0;
    final double twitchL = math.sin(t * 9.2) * 8.0 + airFlutter;
    final double twitchR = math.cos(t * 8.1) * 7.0 - airFlutter;
    final double squashY = 1.0 - impact.abs() * 0.16 - groanBreath * 0.018;
    final double squashX = 1.0 + impact.abs() * 0.12 + groanBreath * 0.012;
    final double headTiltRad = (-14.0 + math.sin(t * 4.4) * 3.0) * _deg;

    canvas.save();
    if (mirroredLeft) {
      canvas.translate(500, 0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-500, 0);
    }

    // Vertical falling anime speedlines streaking upward as she falls in slam pose!
    if (isFallingAir) {
      final streakPaint = Paint()
        ..color = const Color(0x997DD3FC)
        ..strokeWidth = 6.5
        ..strokeCap = StrokeCap.round;
      final phase = (t * 4.5) % 1.0;
      for (final (double sx, double offset, double len) in const [
        (170.0, 0.1, 160.0),
        (290.0, 0.5, 190.0),
        (710.0, 0.25, 175.0),
        (840.0, 0.72, 155.0),
      ]) {
        final sy = ((offset - phase + 1.0) % 1.0) * 820.0 + 40.0;
        canvas.drawLine(Offset(sx, sy), Offset(sx, sy + len), streakPaint);
      }
    }

    // Roof Splat flips the intact laid-down pose cleanly upside-down against the top roof (`y = 108`)!
    if (isRoof) {
      canvas.translate(0.0, 1024.0);
      canvas.scale(1.0, -1.0);
    } else if (isFallingAir) {
      canvas.translate(0.0, -230.0);
    }

    // 1. Wide grounded contact shadow beneath her full laid-down body & head (omitted in mid-air fall!)
    if (!isFallingAir) {
      canvas.drawOval(
        const Rect.fromLTWH(165, 892, 680, 44),
        Paint()..color = isRoof ? const Color(0x28000000) : const Color(0x36000000),
      );
    }

    // 2. Comic dust impact puffs on floor or roof bonk (`t < 0.60s`)
    if (!isFallingAir && t < 0.60) {
      final dp = (t / 0.60).clamp(0.0, 1.0);
      final ease = Curves.easeOutCubic.transform(dp);
      final alpha = ((1.0 - dp) * 215).round().clamp(0, 255);
      final puffFill = Paint()..color = Color.fromARGB(alpha, 250, 246, 255);
      final puffRim = Paint()
        ..color = Color.fromARGB((alpha * 0.65).round(), 120, 104, 148)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.0;
      for (final (double bx, double dir, double r) in const [
        (220.0, -1.0, 32.0),
        (260.0, -0.7, 22.0),
        (785.0, 1.0, 34.0),
        (745.0, 0.7, 24.0),
      ]) {
        final cx = bx + dir * ease * 92.0;
        final cy = 895.0 - ease * 36.0;
        final rad = r * (0.65 + ease * 0.55);
        canvas.drawCircle(Offset(cx, cy), rad, puffFill);
        canvas.drawCircle(Offset(cx, cy), rad, puffRim);
      }
    }

    // Apply impact squash anchored directly at the ground floor (`y = 916`)
    canvas.save();
    canvas.translate(500.0, 916.0);
    canvas.scale(squashX, squashY);
    canvas.translate(-500.0, -916.0);

    // 3. SINGLE UNIFIED INTACT LAID-DOWN BODY + HEAD (CLOCKWISE +80° ON TUMMY!)
    //    - Head & face laid down to the right, neck 100% locked inside collar!
    //    - Cream hood & back facing up, tummy resting on floor!
    //    - Legs trailing left behind her with natural +40°..+52° upward knee bend!
    canvas.save();
    canvas.translate(442.0, 818.0);
    canvas.rotate(80.0 * _deg);
    canvas.scale(0.86, 0.86);
    canvas.translate(-520.0, -660.0);

    // 3A. Rear head hair & pigtails (exact same neck pivot (530, 502) as front head!)
    const neckSide = Offset(530, 502);
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '01_pigtail_l.png');
    drawRotFrom(sideImgs, '02_pigtail_r.png', const Offset(416, 472), (16.0 + groanBreath * 4.0) * _deg);
    drawFrom(sideImgs, '03_hair_back.png');
    canvas.restore();

    // 3B. Far limp arm stretched forward along the floor beside her face
    final farArm = SpineBone2(
      p0: const Offset(530, 572),
      p1: const Offset(528, 606),
      p2: const Offset(526, 694),
      angle0Rad: (-156.0 + groanBreath * 3.0) * _deg,
      angle1Rad: (22.0) * _deg,
      bendRadius: 24.0,
    );
    final farTip = farArm.evalTip();
    drawHandFrom(sideImgs, '08', 'l', farArm.p2, farTip.position, farTip.angleRad);
    final farArmImg = sideImgs['mesh_arm_l.png'];
    if (farArmImg != null) {
      _drawMeshImage(canvas, farArmImg, farArm, const Rect.fromLTRB(476, 540, 580, 712));
    }

    drawFrom(sideImgs, '04_hip_pelvis_under.png');

    // 3C. Far & Near legs trailing cleanly behind her with NATURAL anatomical knee bend!
    //     In dir_090_right rotated +80° CW, POSITIVE knee angle folds calves UPWARD behind her
    //     so toes & sneakers point naturally downward/back — NEVER backward/opposite!
    final farLeg = SpineBone2(
      p0: const Offset(537, 731),
      p1: const Offset(533, 797),
      p2: const Offset(531, 885),
      angle0Rad: (-10.0 + twitchR * 0.35) * _deg,
      angle1Rad: (38.0 + twitchR) * _deg,
      bendRadius: 28.0,
    );
    final farLegImg = sideImgs['mesh_leg_l.png'];
    if (farLegImg != null) {
      _drawMeshImage(canvas, farLegImg, farLeg, const Rect.fromLTRB(490, 704, 574, 914));
    }
    final farFootTip = farLeg.evalTip();
    canvas.save();
    canvas.translate(farFootTip.position.dx, farFootTip.position.dy);
    canvas.rotate(farFootTip.angleRad + (16.0 * _deg));
    canvas.translate(-farLeg.p2.dx, -farLeg.p2.dy);
    drawFrom(sideImgs, '05c_foot_l.png');
    canvas.restore();

    final nearLeg = SpineBone2(
      p0: const Offset(518, 738),
      p1: const Offset(514, 804),
      p2: const Offset(512, 892),
      angle0Rad: (-6.0 - twitchL * 0.35) * _deg,
      angle1Rad: (50.0 - twitchL) * _deg,
      bendRadius: 28.0,
    );
    final nearLegImg = sideImgs['mesh_leg_r.png'];
    if (nearLegImg != null) {
      _drawMeshImage(canvas, nearLegImg, nearLeg, const Rect.fromLTRB(470, 708, 556, 918));
    }
    final nearFootTip = nearLeg.evalTip();
    canvas.save();
    canvas.translate(nearFootTip.position.dx, nearFootTip.position.dy);
    canvas.rotate(nearFootTip.angleRad + (18.0 * _deg));
    canvas.translate(-nearLeg.p2.dx, -nearLeg.p2.dy);
    drawFrom(sideImgs, '06c_foot_r.png');
    canvas.restore();

    // 3D. 3-panel Skirt + Intact Hoodie Torso + Cream Hood resting flat on tummy
    drawFrom(sideImgs, '10b_skirt_center.png');
    drawRotFrom(sideImgs, '10a_skirt_pleat_l.png', const Offset(484, 704), (10.0 + groanBreath * 3.0) * _deg);
    drawRotFrom(sideImgs, '10c_skirt_pleat_r.png', const Offset(560, 704), (-8.0 - groanBreath * 2.0) * _deg);
    drawFrom(sideImgs, '07_shoulder_sockets_under.png');
    drawFrom(sideImgs, '11_torso_hoodie.png');
    drawRotFrom(sideImgs, '11d_cloth_hood_back.png', const Offset(504, 534), (14.0 + groanBreath * 2.0) * _deg);
    drawFrom(sideImgs, '11b_cloth_string_l.png');

    // 3E. Intact Laid-Down Head anchored 100% seamlessly at neck (530, 502) — ZERO gap!
    // While falling down/up or splatting, Melo strictly uses ONLY `>.<` (held/panic) or `@_@` (dizzy)!
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '12_head_face.png');
    drawFrom(sideImgs, '12m_cheek_blush_extra.png');
    drawFrom(
      sideImgs,
      isDizzyFace
          ? '12f_mouth_wavy.png'
          : (isFallingAir && mouthOverride == ChibiMouth.panicOpen
              ? '12d_mouth_panic_open.png'
              : '12f_mouth_wavy.png'),
    );
    drawFrom(sideImgs, isDizzyFace ? '13f_eyes_dizzy.png' : '13d_eyes_held.png');
    drawRotFrom(sideImgs, '15_ahoge.png', const Offset(600, 188), (12.0 + math.sin(t * 6.5) * 7.0) * _deg);
    drawFrom(sideImgs, '14_headphones.png');
    drawFrom(sideImgs, '16_hair_side_l.png');
    drawFrom(sideImgs, '18_hair_bangs.png');
    drawFrom(sideImgs, '19b_eyebrows_held.png');
    canvas.restore();

    // 3F. Near limp arm splayed forward along the floor beside her cheek
    final nearArm = SpineBone2(
      p0: const Offset(512, 574),
      p1: const Offset(510, 608),
      p2: const Offset(508, 696),
      angle0Rad: (-134.0 - groanBreath * 4.0) * _deg,
      angle1Rad: (26.0) * _deg,
      bendRadius: 24.0,
    );
    final nearTip = nearArm.evalTip();
    drawHandFrom(sideImgs, '09', 'r', nearArm.p2, nearTip.position, nearTip.angleRad);
    final nearArmImg = sideImgs['mesh_arm_r.png'];
    if (nearArmImg != null) {
      _drawMeshImage(canvas, nearArmImg, nearArm, const Rect.fromLTRB(460, 540, 562, 712));
    }

    canvas.restore(); // end unified laid-down body + head transform!

    // 4. Orbiting golden dizzy stars (`@_@`) OR pulsing cartoon impact sparks (`>.<`) cleanly ABOVE her laid-down head!
    if (isDizzyFace) {
      const orbitCenter = Offset(694.0, 566.0);
      canvas.drawOval(
        Rect.fromCenter(center: orbitCenter, width: 224.0, height: 50.0),
        Paint()
          ..color = const Color(0x88FFD24C)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.5,
      );
      final starFill = Paint()..color = const Color(0xFFFFD84D);
      final starOutline = Paint()
        ..color = const Color(0xFF5D3A1A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.8
        ..strokeJoin = StrokeJoin.round;
      for (int i = 0; i < 3; i++) {
        final a = t * 4.2 + i * (2.0 * math.pi / 3.0);
        final sx = orbitCenter.dx + math.cos(a) * 112.0;
        final sy = orbitCenter.dy + math.sin(a) * 25.0;
        final sr = 18.0 + math.sin(a) * 4.0;
        final star = Path()
          ..moveTo(sx, sy - sr)
          ..lineTo(sx + sr * 0.34, sy - sr * 0.34)
          ..lineTo(sx + sr, sy)
          ..lineTo(sx + sr * 0.34, sy + sr * 0.34)
          ..lineTo(sx, sy + sr)
          ..lineTo(sx - sr * 0.34, sy + sr * 0.34)
          ..lineTo(sx - sr, sy)
          ..lineTo(sx - sr * 0.34, sy - sr * 0.34)
          ..close();
        canvas.drawPath(star, starFill);
        canvas.drawPath(star, starOutline);
      }
    } else {
      // Cute `>.<` comic impact sparkles & sweat drop cleanly ABOVE her laid-down head!
      final pulse = 1.0 + math.sin(t * 9.0) * 0.14;
      final markPaint = Paint()
        ..color = const Color(0xFFFF6B9D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.0
        ..strokeCap = StrokeCap.round;
      canvas.save();
      canvas.translate(692.0, 566.0);
      canvas.scale(pulse, pulse);
      for (int i = 0; i < 4; i++) {
        final a = (i * 45.0 - 135.0) * _deg;
        canvas.drawLine(
          Offset(math.cos(a) * 16, math.sin(a) * 16),
          Offset(math.cos(a) * 34, math.sin(a) * 34),
          markPaint,
        );
      }
      canvas.restore();
      final dropY = 636.0 + math.sin(t * 6.0) * 8.0;
      final drop = Path()
        ..moveTo(848.0, dropY - 22.0)
        ..quadraticBezierTo(868.0, dropY + 8.0, 848.0, dropY + 18.0)
        ..quadraticBezierTo(828.0, dropY + 8.0, 848.0, dropY - 22.0)
        ..close();
      canvas.drawPath(drop, Paint()..color = const Color(0xFF8BE5FF));
      canvas.drawPath(
        drop,
        Paint()
          ..color = const Color(0xFF473452)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.2,
      );
    }

    canvas.restore(); // end squash
    canvas.restore(); // end mirror
  }

  // ===========================================================================
  // SIDE-WALL SLAM IMPACT (`wallSplat`) & SLOW GLASS SLIP (`wallSlide`) PAINTER
  //   - `mirroredLeft == false` (90° Right): squished against RIGHT wall!
  //   - `mirroredLeft == true`  (270° Left): squished against LEFT wall!
  //   - 100% unified intact `dir_090_right` skeleton with neck locked at (530, 502).
  // ===========================================================================
  void _paintWallSplatOrSlide(
    Canvas canvas, {
    required bool mirroredLeft,
    required bool isSliding,
  }) {
    final sideImgs = allDirImages[ChibiDirection.right90] ?? images;

    void drawFrom(Map<String, ui.Image> map, String key) {
      final img = map[key];
      if (img == null) return;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
    }

    void drawRotFrom(
        Map<String, ui.Image> map, String key, Offset pivot, double rad) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(rad);
      canvas.translate(-pivot.dx, -pivot.dy);
      drawFrom(map, key);
      canvas.restore();
    }

    void drawHandFrom(
      Map<String, ui.Image> map,
      String pf,
      String sd,
      Offset bindWrist,
      Offset worldWrist,
      double angleRad,
    ) {
      canvas.save();
      canvas.translate(worldWrist.dx, worldWrist.dy);
      canvas.rotate(angleRad);
      canvas.translate(-bindWrist.dx, -bindWrist.dy);
      drawFrom(map, '${pf}c_hand_${sd}_palm.png');
      drawFrom(map, '${pf}g_hand_${sd}_finger_3.png');
      drawFrom(map, '${pf}f_hand_${sd}_finger_2.png');
      drawFrom(map, '${pf}e_hand_${sd}_finger_1.png');
      drawFrom(map, '${pf}d_hand_${sd}_thumb.png');
      canvas.restore();
    }

    final impactDecay = (1.0 - (t / 0.40)).clamp(0.0, 1.0);
    final squeak = math.sin(t * 10.5);
    final jitterX = isSliding ? 0.0 : math.sin(t * 48.0) * 6.5 * impactDecay;
    final slipY = isSliding ? squeak * 6.5 : 0.0;

    final double squashX = isSliding
        ? (0.88 - squeak * 0.022)
        : (0.81 + 0.09 * (1.0 - impactDecay) + math.sin(t * 28.0) * 0.03 * impactDecay);
    final double squashY = isSliding
        ? (1.07 + squeak * 0.025)
        : (1.10 - 0.05 * (1.0 - impactDecay));

    final bool isDizzyFace = expressionOverride == ChibiExpression.dizzy;
    final double headTiltRad = isSliding
        ? (-14.0 + squeak * 3.0) * _deg
        : (-10.0 + math.sin(t * 22.0) * 3.0 * impactDecay) * _deg;

    canvas.save();
    if (mirroredLeft) {
      canvas.translate(512.0, 0.0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-512.0, 0.0);
    }

    // 1. Subtle vertical glass contact glow & speed/friction streaks along the right wall edge!
    const double wallX = 988.0;
    if (isSliding) {
      final slidePaint = Paint()
        ..color = const Color(0x997BDFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..strokeCap = StrokeCap.round;
      for (int i = 0; i < 4; i++) {
        final double sx = 960.0 + (i % 2) * 24.0;
        final double baseY = 140.0 + i * 175.0;
        final double scrollY = ((t * 260.0 + i * 95.0) % 210.0);
        final double yTop = (baseY - scrollY).clamp(80.0, 860.0);
        canvas.drawLine(
          Offset(sx, yTop),
          Offset(sx, (yTop + 88.0).clamp(110.0, 920.0)),
          slidePaint,
        );
      }
      // Subtle wavy rubber-squeak squiggles right beside the glass!
      final squeakPaint = Paint()
        ..color = const Color(0xBBFF7AA8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round;
      final wavePath = Path()
        ..moveTo(996.0, 315.0 + squeak * 8.0)
        ..quadraticBezierTo(1014.0, 350.0, 996.0, 385.0)
        ..quadraticBezierTo(978.0, 420.0, 996.0, 455.0);
      canvas.drawPath(wavePath, squeakPaint);
    } else {
      // Impact wall flash + expanding dust puffs bursting away from wall!
      canvas.drawLine(
        const Offset(wallX + 6.0, 210.0),
        const Offset(wallX + 6.0, 775.0),
        Paint()
          ..color = const Color(0xAAFFF09A)
          ..strokeWidth = 10.0
          ..strokeCap = StrokeCap.round,
      );
      if (t < 0.75) {
        final dp = (t / 0.75).clamp(0.0, 1.0);
        final ease = Curves.easeOutCubic.transform(dp);
        final alpha = ((1.0 - dp) * 210).round().clamp(0, 255);
        final puffFill = Paint()..color = Color.fromARGB(alpha, 250, 246, 255);
        final puffRim = Paint()
          ..color = Color.fromARGB((alpha * 0.65).round(), 120, 104, 148)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.0;
        for (final (double by, double dy, double r) in const [
          (265.0, -1.0, 30.0),
          (330.0, -0.5, 22.0),
          (695.0, 1.0, 32.0),
          (635.0, 0.5, 22.0),
        ]) {
          final cx = 930.0 - ease * 135.0;
          final cy = by + dy * ease * 58.0;
          final rad = r * (0.65 + ease * 0.55);
          canvas.drawCircle(Offset(cx, cy), rad, puffFill);
          canvas.drawCircle(Offset(cx, cy), rad, puffRim);
        }
      }
    }

    // 2. Anchor horizontal wall squish directly at the glass wall edge (`x = 988`)!
    canvas.save();
    canvas.translate(wallX + jitterX, 530.0 + slipY);
    canvas.scale(squashX, squashY);
    canvas.translate(-wallX, -530.0);

    // 3. Unified intact side-profile body pressed flush against the right wall!
    canvas.save();
    canvas.translate(824.0, 535.0);
    canvas.rotate((isSliding ? 3.0 : 6.0) * _deg);
    canvas.scale(0.82, 0.82);
    canvas.translate(-520.0, -600.0);

    // 3A. Rear head hair & pigtails (swept UPWARD when slowly slipping down the wall!)
    const neckSide = Offset(530, 502);
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '01_pigtail_l.png');
    drawRotFrom(
      sideImgs,
      '02_pigtail_r.png',
      const Offset(416, 472),
      (isSliding ? (34.0 + squeak * 6.0) : (18.0 + impactDecay * 10.0)) * _deg,
    );
    drawFrom(sideImgs, '03_hair_back.png');
    canvas.restore();

    // 3B. Far arm pressed high up against the glass wall (dragged forward-up during slow slip!)
    final farArm = SpineBone2(
      p0: const Offset(530, 572),
      p1: const Offset(528, 606),
      p2: const Offset(526, 694),
      angle0Rad: (isSliding ? (-138.0 + squeak * 4.0) : -136.0) * _deg,
      angle1Rad: (isSliding ? -22.0 : -18.0) * _deg,
      stretch1: isSliding ? 1.22 : 1.08,
      bendRadius: 24.0,
    );
    final farTip = farArm.evalTip();
    drawHandFrom(sideImgs, '08', 'l', farArm.p2, farTip.position, farTip.angleRad);
    final farArmImg = sideImgs['mesh_arm_l.png'];
    if (farArmImg != null) {
      _drawMeshImage(
        canvas,
        farArmImg,
        farArm,
        const Rect.fromLTRB(476, 540, 580, 712),
      );
    }

    drawFrom(sideImgs, '04_hip_pelvis_under.png');

    // 3C. Legs (buckled on wall impact vs dangling loosely during slow glass slip!)
    final farLeg = SpineBone2(
      p0: const Offset(537, 731),
      p1: const Offset(533, 797),
      p2: const Offset(531, 885),
      angle0Rad: (isSliding ? 6.0 : -14.0) * _deg,
      angle1Rad: (isSliding ? (20.0 + squeak * 4.0) : 46.0) * _deg,
      bendRadius: 28.0,
    );
    final farLegImg = sideImgs['mesh_leg_l.png'];
    if (farLegImg != null) {
      _drawMeshImage(
        canvas,
        farLegImg,
        farLeg,
        const Rect.fromLTRB(490, 704, 574, 914),
      );
    }
    final farFootTip = farLeg.evalTip();
    canvas.save();
    canvas.translate(farFootTip.position.dx, farFootTip.position.dy);
    canvas.rotate(farFootTip.angleRad + 14.0 * _deg);
    canvas.translate(-farLeg.p2.dx, -farLeg.p2.dy);
    drawFrom(sideImgs, '05c_foot_l.png');
    canvas.restore();

    final nearLeg = SpineBone2(
      p0: const Offset(518, 738),
      p1: const Offset(514, 804),
      p2: const Offset(512, 892),
      angle0Rad: (isSliding ? -4.0 : 14.0) * _deg,
      angle1Rad: (isSliding ? (28.0 - squeak * 4.0) : 54.0) * _deg,
      bendRadius: 28.0,
    );
    final nearLegImg = sideImgs['mesh_leg_r.png'];
    if (nearLegImg != null) {
      _drawMeshImage(
        canvas,
        nearLegImg,
        nearLeg,
        const Rect.fromLTRB(470, 708, 556, 918),
      );
    }
    final nearFootTip = nearLeg.evalTip();
    canvas.save();
    canvas.translate(nearFootTip.position.dx, nearFootTip.position.dy);
    canvas.rotate(nearFootTip.angleRad + 16.0 * _deg);
    canvas.translate(-nearLeg.p2.dx, -nearLeg.p2.dy);
    drawFrom(sideImgs, '06c_foot_r.png');
    canvas.restore();

    // 3D. Skirt + Hoodie + Cream Hood (hood lifts slightly upward when slipping down!)
    drawFrom(sideImgs, '10b_skirt_center.png');
    drawRotFrom(
      sideImgs,
      '10a_skirt_pleat_l.png',
      const Offset(484, 704),
      (isSliding ? 14.0 : 8.0) * _deg,
    );
    drawRotFrom(
      sideImgs,
      '10c_skirt_pleat_r.png',
      const Offset(560, 704),
      (isSliding ? -10.0 : -6.0) * _deg,
    );
    drawFrom(sideImgs, '07_shoulder_sockets_under.png');
    drawFrom(sideImgs, '11_torso_hoodie.png');
    drawRotFrom(
      sideImgs,
      '11d_cloth_hood_back.png',
      const Offset(504, 534),
      (isSliding ? (22.0 + squeak * 3.0) : 10.0) * _deg,
    );
    drawFrom(sideImgs, '11b_cloth_string_l.png');

    // 3E. Intact Head squished against the side glass (100% locked at neck (530, 502)!)
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '12_head_face.png');
    drawFrom(sideImgs, '12m_cheek_blush_extra.png');
    drawFrom(sideImgs, '12f_mouth_wavy.png');
    drawFrom(sideImgs, isDizzyFace ? '13f_eyes_dizzy.png' : '13d_eyes_held.png');
    drawRotFrom(
      sideImgs,
      '15_ahoge.png',
      const Offset(600, 188),
      (isSliding ? (24.0 + squeak * 6.0) : (12.0 + math.sin(t * 14.0) * 8.0)) * _deg,
    );
    drawFrom(sideImgs, '14_headphones.png');
    drawFrom(sideImgs, '16_hair_side_l.png');
    drawFrom(sideImgs, '18_hair_bangs.png');
    drawFrom(sideImgs, '19b_eyebrows_held.png');
    canvas.restore();

    // 3F. Near arm (splayed against glass on impact, dragged forward-up against glass during slow slip!)
    final nearArm = SpineBone2(
      p0: const Offset(512, 574),
      p1: const Offset(510, 608),
      p2: const Offset(508, 696),
      angle0Rad: (isSliding ? (-118.0 - squeak * 4.0) : -46.0) * _deg,
      angle1Rad: (isSliding ? -32.0 : -38.0) * _deg,
      stretch1: isSliding ? 1.18 : 1.06,
      bendRadius: 24.0,
    );
    final nearTip = nearArm.evalTip();
    drawHandFrom(sideImgs, '09', 'r', nearArm.p2, nearTip.position, nearTip.angleRad);
    final nearArmImg = sideImgs['mesh_arm_r.png'];
    if (nearArmImg != null) {
      _drawMeshImage(
        canvas,
        nearArmImg,
        nearArm,
        const Rect.fromLTRB(460, 540, 562, 712),
      );
    }

    canvas.restore(); // end unified body transform
    canvas.restore(); // end wall squish

    // 4. Comic Wall Impact Sparks (`wallSplat`) cleanly ABOVE forehead & below palms (never blocking face!)
    if (!isSliding) {
      final pulse = 1.0 + math.sin(t * 14.0) * 0.14;
      final sparkPaint = Paint()
        ..color = const Color(0xFFFF6B9D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.5
        ..strokeCap = StrokeCap.round;
      for (final Offset center in const [
        Offset(946.0, 278.0),
        Offset(956.0, 610.0),
      ]) {
        canvas.save();
        canvas.translate(center.dx, center.dy);
        canvas.scale(pulse, pulse);
        for (int i = 0; i < 4; i++) {
          final a = (115.0 + i * 42.0) * _deg;
          canvas.drawLine(
            Offset(math.cos(a) * 18.0, math.sin(a) * 18.0),
            Offset(math.cos(a) * 44.0, math.sin(a) * 44.0),
            sparkPaint,
          );
        }
        canvas.restore();
      }
    }
    final double dropY = (isSliding ? 340.0 : 320.0) + math.sin(t * 6.5) * 9.0;
    final drop = Path()
      ..moveTo(646.0, dropY - 22.0)
      ..quadraticBezierTo(666.0, dropY + 8.0, 646.0, dropY + 18.0)
      ..quadraticBezierTo(626.0, dropY + 8.0, 646.0, dropY - 22.0)
      ..close();
    canvas.drawPath(drop, Paint()..color = const Color(0xFF8BE5FF));
    canvas.drawPath(
      drop,
      Paint()
        ..color = const Color(0xFF473452)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.2,
    );

    canvas.restore(); // end mirror
  }

  // ===========================================================================
  // BRAND NEW WALL-SLIDE FLOOR CRUMPLE POSE (`wallSlideCrumple`)
  //   - Distinct from flat face-down `groundSplat`!
  //   - After slamming a side wall and slowly sliding down to the bottom corner,
  //     Melo slumps into an exhausted back-against-wall heap on the floor with
  //     outstretched sneakers splayed into the screen, drooping head, limp arms,
  //     and a cute floating cartoon white soul-sigh puff curling upward!
  //   - `mirroredLeft == false`: back leans on LEFT wall, legs splayed RIGHT.
  //   - `mirroredLeft == true` : back leans on RIGHT wall, legs splayed LEFT.
  // ===========================================================================
  void _paintWallSlideCrumple(
    Canvas canvas, {
    required bool mirroredLeft,
  }) {
    final sideImgs = allDirImages[ChibiDirection.right90] ?? images;

    void drawFrom(Map<String, ui.Image> map, String key) {
      final img = map[key];
      if (img == null) return;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
    }

    void drawRotFrom(
        Map<String, ui.Image> map, String key, Offset pivot, double rad) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(rad);
      canvas.translate(-pivot.dx, -pivot.dy);
      drawFrom(map, key);
      canvas.restore();
    }

    void drawHandFrom(
      Map<String, ui.Image> map,
      String pf,
      String sd,
      Offset bindWrist,
      Offset worldWrist,
      double angleRad,
    ) {
      canvas.save();
      canvas.translate(worldWrist.dx, worldWrist.dy);
      canvas.rotate(angleRad);
      canvas.translate(-bindWrist.dx, -bindWrist.dy);
      drawFrom(map, '${pf}c_hand_${sd}_palm.png');
      drawFrom(map, '${pf}g_hand_${sd}_finger_3.png');
      drawFrom(map, '${pf}f_hand_${sd}_finger_2.png');
      drawFrom(map, '${pf}e_hand_${sd}_finger_1.png');
      drawFrom(map, '${pf}d_hand_${sd}_thumb.png');
      canvas.restore();
    }

    final settle = (1.0 - (t / 0.38)).clamp(0.0, 1.0);
    final sigh = math.sin(t * 2.5);
    final toeTwitch = math.sin(t * 5.2) * 3.5;

    final double squashX = 1.05 + settle * 0.11 - sigh * 0.014;
    final double squashY = 0.94 - settle * 0.10 + sigh * 0.018;
    final bool isDizzyFace = expressionOverride == ChibiExpression.dizzy;
    final double headDroopRad = (28.0 + sigh * 4.0) * _deg;

    canvas.save();
    if (mirroredLeft) {
      canvas.translate(512.0, 0.0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-512.0, 0.0);
    }

    // 1. Subtle fading vertical skid marks on the left wall edge behind her slumped back!
    final skidPaint = Paint()
      ..color = const Color(0x558BC4E6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(42.0, 290.0), const Offset(42.0, 710.0), skidPaint);
    canvas.drawLine(const Offset(64.0, 340.0), const Offset(64.0, 680.0), skidPaint);

    // 2. Soft floor contact shadow directly under her slumped bottom & outstretched sneakers!
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(348.0, 934.0), width: 560.0, height: 50.0),
      Paint()..color = const Color(0x302A1E44),
    );

    // 3. Floor crumple impact squash anchored right at ground floor (`y = 934`)
    canvas.save();
    canvas.translate(300.0, 934.0);
    canvas.scale(squashX, squashY);
    canvas.translate(-300.0, -934.0);

    // 4. Unified intact body slumped back against the LEFT wall with legs splayed forward RIGHT!
    canvas.save();
    canvas.translate(274.0, 824.0);
    canvas.rotate(-18.0 * _deg); // leans tiredly back against the left edge!
    canvas.scale(0.84, 0.84);
    canvas.translate(-520.0, -700.0);

    // 4A. Rear head hair & drooping pigtails locked at exact neck pivot (530, 502)
    const neckSide = Offset(530, 502);
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headDroopRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '01_pigtail_l.png');
    drawRotFrom(
      sideImgs,
      '02_pigtail_r.png',
      const Offset(416, 472),
      (-18.0 - sigh * 3.0) * _deg,
    );
    drawFrom(sideImgs, '03_hair_back.png');
    canvas.restore();

    // 4B. Far limp arm draped forward toward her lap/floor
    final farArm = SpineBone2(
      p0: const Offset(530, 572),
      p1: const Offset(528, 606),
      p2: const Offset(526, 694),
      angle0Rad: (-32.0 + sigh * 3.0) * _deg,
      angle1Rad: 14.0 * _deg,
      bendRadius: 24.0,
    );
    final farTip = farArm.evalTip();
    drawHandFrom(sideImgs, '08', 'l', farArm.p2, farTip.position, farTip.angleRad);
    final farArmImg = sideImgs['mesh_arm_l.png'];
    if (farArmImg != null) {
      _drawMeshImage(
        canvas,
        farArmImg,
        farArm,
        const Rect.fromLTRB(476, 540, 580, 712),
      );
    }

    drawFrom(sideImgs, '04_hip_pelvis_under.png');

    // 4C. Both legs clumsily splayed straight out forward onto the floor!
    final farLeg = SpineBone2(
      p0: const Offset(537, 731),
      p1: const Offset(533, 797),
      p2: const Offset(531, 885),
      angle0Rad: (-64.0 + toeTwitch * 0.25) * _deg,
      angle1Rad: (10.0 + toeTwitch * 0.4) * _deg,
      bendRadius: 28.0,
    );
    final farLegImg = sideImgs['mesh_leg_l.png'];
    if (farLegImg != null) {
      _drawMeshImage(
        canvas,
        farLegImg,
        farLeg,
        const Rect.fromLTRB(490, 704, 574, 914),
      );
    }
    final farFootTip = farLeg.evalTip();
    canvas.save();
    canvas.translate(farFootTip.position.dx, farFootTip.position.dy);
    canvas.rotate(farFootTip.angleRad + (10.0 + toeTwitch) * _deg);
    canvas.translate(-farLeg.p2.dx, -farLeg.p2.dy);
    drawFrom(sideImgs, '05c_foot_l.png');
    canvas.restore();

    final nearLeg = SpineBone2(
      p0: const Offset(518, 738),
      p1: const Offset(514, 804),
      p2: const Offset(512, 892),
      angle0Rad: (-52.0 - toeTwitch * 0.25) * _deg,
      angle1Rad: (18.0 - toeTwitch * 0.4) * _deg,
      bendRadius: 28.0,
    );
    final nearLegImg = sideImgs['mesh_leg_r.png'];
    if (nearLegImg != null) {
      _drawMeshImage(
        canvas,
        nearLegImg,
        nearLeg,
        const Rect.fromLTRB(470, 708, 556, 918),
      );
    }
    final nearFootTip = nearLeg.evalTip();
    canvas.save();
    canvas.translate(nearFootTip.position.dx, nearFootTip.position.dy);
    canvas.rotate(nearFootTip.angleRad + (14.0 - toeTwitch) * _deg);
    canvas.translate(-nearLeg.p2.dx, -nearLeg.p2.dy);
    drawFrom(sideImgs, '06c_foot_r.png');
    canvas.restore();

    // 4D. Pleated skirt + slumped hoodie torso + hood pressed softly against the wall
    drawFrom(sideImgs, '10b_skirt_center.png');
    drawRotFrom(
      sideImgs,
      '10a_skirt_pleat_l.png',
      const Offset(484, 704),
      14.0 * _deg,
    );
    drawRotFrom(
      sideImgs,
      '10c_skirt_pleat_r.png',
      const Offset(560, 704),
      -12.0 * _deg,
    );
    drawFrom(sideImgs, '07_shoulder_sockets_under.png');
    drawFrom(sideImgs, '11_torso_hoodie.png');
    drawRotFrom(
      sideImgs,
      '11d_cloth_hood_back.png',
      const Offset(504, 534),
      (8.0 + sigh * 2.0) * _deg,
    );
    drawFrom(sideImgs, '11b_cloth_string_l.png');

    // 4E. Exhausted drooping head locked seamlessly at neck (530, 502) — ZERO gap!
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headDroopRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '12_head_face.png');
    drawFrom(sideImgs, '12m_cheek_blush_extra.png');
    drawFrom(sideImgs, '12f_mouth_wavy.png');
    drawFrom(sideImgs, isDizzyFace ? '13f_eyes_dizzy.png' : '13d_eyes_held.png');
    drawRotFrom(
      sideImgs,
      '15_ahoge.png',
      const Offset(600, 188),
      (-16.0 - sigh * 5.0) * _deg,
    );
    drawFrom(sideImgs, '14_headphones.png');
    drawFrom(sideImgs, '16_hair_side_l.png');
    drawFrom(sideImgs, '18_hair_bangs.png');
    drawFrom(sideImgs, '19b_eyebrows_held.png');
    canvas.restore();

    // 4F. Near limp arm flopped loosely onto the floor beside her skirt!
    final nearArm = SpineBone2(
      p0: const Offset(512, 574),
      p1: const Offset(510, 608),
      p2: const Offset(508, 696),
      angle0Rad: (18.0 - sigh * 2.5) * _deg,
      angle1Rad: -14.0 * _deg,
      bendRadius: 24.0,
    );
    final nearTip = nearArm.evalTip();
    drawHandFrom(sideImgs, '09', 'r', nearArm.p2, nearTip.position, nearTip.angleRad);
    final nearArmImg = sideImgs['mesh_arm_r.png'];
    if (nearArmImg != null) {
      _drawMeshImage(
        canvas,
        nearArmImg,
        nearArm,
        const Rect.fromLTRB(460, 540, 562, 712),
      );
    }

    canvas.restore(); // end unified slumped body transform
    canvas.restore(); // end floor squash

    // 5. Adorable anime translucent rising "soul-sigh" wisp & tiny dizzy spiral above her drooping head!
    final double wispCycle = (t * 0.55) % 1.0;
    final double wispAlpha = (math.sin(wispCycle * math.pi) * 215).round().clamp(0, 215).toDouble();
    final double wispRise = wispCycle * 115.0;
    final double wispSway = math.sin(t * 4.5) * 14.0;
    final Offset wispPos = Offset(462.0 + wispSway, 468.0 - wispRise);
    final wispPath = Path()
      ..moveTo(wispPos.dx - 16.0, wispPos.dy + 42.0)
      ..quadraticBezierTo(wispPos.dx - 38.0, wispPos.dy + 6.0, wispPos.dx - 12.0, wispPos.dy - 26.0)
      ..quadraticBezierTo(wispPos.dx + 12.0, wispPos.dy - 48.0, wispPos.dx + 32.0, wispPos.dy - 14.0)
      ..quadraticBezierTo(wispPos.dx + 44.0, wispPos.dy + 16.0, wispPos.dx + 6.0, wispPos.dy + 34.0)
      ..quadraticBezierTo(wispPos.dx - 6.0, wispPos.dy + 54.0, wispPos.dx - 16.0, wispPos.dy + 42.0)
      ..close();
    canvas.drawPath(
      wispPath,
      Paint()..color = Color.fromARGB(wispAlpha.round(), 238, 246, 255),
    );
    canvas.drawPath(
      wispPath,
      Paint()
        ..color = Color.fromARGB((wispAlpha * 0.85).round(), 126, 114, 166)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.2
        ..strokeJoin = StrokeJoin.round,
    );

    // Cute tiny sweatdrop beside her drooping cheek
    final double dropY = 502.0 + math.sin(t * 5.0) * 6.0;
    final drop = Path()
      ..moveTo(410.0, dropY - 18.0)
      ..quadraticBezierTo(426.0, dropY + 7.0, 410.0, dropY + 15.0)
      ..quadraticBezierTo(394.0, dropY + 7.0, 410.0, dropY - 18.0)
      ..close();
    canvas.drawPath(drop, Paint()..color = const Color(0xFF8BE5FF));
    canvas.drawPath(
      drop,
      Paint()
        ..color = const Color(0xFF473452)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.8,
    );

    canvas.restore(); // end mirror
  }

  // ===========================================================================
  // DEDICATED SOARING FLYING ANIMATION (`flyingAir`)
  //   - Used whenever Melo rockets upward (keyboard pop-up), gets tossed/flung
  //     across the screen (random shake / wall-to-wall fling / user toss), or
  //     flips startled during screen rotation!
  //   - Intact unified `dir_090_right` body tilted aerodynamically with flailing
  //     arms, bicycle-kicking legs, billowing pigtails/hood, diagonal wind lines,
  //     and full preservation of locked airborne facial expressions (SPEC 2.3!).
  // ===========================================================================
  void _paintFlyingAir(
    Canvas canvas, {
    required bool mirroredLeft,
  }) {
    final sideImgs = allDirImages[ChibiDirection.right90] ?? images;

    void drawFrom(Map<String, ui.Image> map, String key) {
      final img = map[key];
      if (img == null) return;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
    }

    void drawRotFrom(
        Map<String, ui.Image> map, String key, Offset pivot, double rad) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(rad);
      canvas.translate(-pivot.dx, -pivot.dy);
      drawFrom(map, key);
      canvas.restore();
    }

    void drawHandFrom(
      Map<String, ui.Image> map,
      String pf,
      String sd,
      Offset bindWrist,
      Offset worldWrist,
      double angleRad,
    ) {
      canvas.save();
      canvas.translate(worldWrist.dx, worldWrist.dy);
      canvas.rotate(angleRad);
      canvas.translate(-bindWrist.dx, -bindWrist.dy);
      drawFrom(map, '${pf}c_hand_${sd}_palm.png');
      drawFrom(map, '${pf}g_hand_${sd}_finger_3.png');
      drawFrom(map, '${pf}f_hand_${sd}_finger_2.png');
      drawFrom(map, '${pf}e_hand_${sd}_finger_1.png');
      drawFrom(map, '${pf}d_hand_${sd}_thumb.png');
      canvas.restore();
    }

    final flail = math.sin(t * 16.0);
    final kick = math.sin(t * 18.0);
    final soarBob = math.sin(t * 8.5) * 14.0;
    final bodyPitchDeg = 22.0 + math.sin(t * 7.0) * 6.0;
    final headTiltRad = (-24.0 + math.sin(t * 11.0) * 4.5) * _deg;

    canvas.save();
    if (mirroredLeft) {
      canvas.translate(512.0, 0.0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-512.0, 0.0);
    }

    // 1. Dynamic diagonal wind / whoosh speedlines trailing behind her flight!
    final windPaint = Paint()
      ..color = const Color(0x998BE6FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5
      ..strokeCap = StrokeCap.round;
    final whiteWhoosh = Paint()
      ..color = const Color(0xCCFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < 4; i++) {
      final double phase = ((t * 2.6 + i * 0.27) % 1.0);
      final double sx = 340.0 - phase * 220.0 + (i % 2) * 55.0;
      final double sy = 310.0 + i * 135.0 + phase * 110.0;
      final double len = 115.0 + (i % 2) * 35.0;
      canvas.drawLine(
        Offset(sx, sy),
        Offset(sx - len * 0.86, sy + len * 0.50),
        i.isEven ? windPaint : whiteWhoosh,
      );
    }

    // 2. Unified intact soaring body (angled dynamically forward-up through the air!)
    canvas.save();
    canvas.translate(525.0, 518.0 + soarBob);
    canvas.rotate(bodyPitchDeg * _deg);
    canvas.scale(0.84, 0.84);
    canvas.translate(-520.0, -600.0);

    // 2A. Wind-swept rear head hair & pigtails billowing behind!
    const neckSide = Offset(530, 502);
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '01_pigtail_l.png');
    drawRotFrom(
      sideImgs,
      '02_pigtail_r.png',
      const Offset(416, 472),
      (38.0 + flail * 10.0) * _deg,
    );
    drawFrom(sideImgs, '03_hair_back.png');
    canvas.restore();

    // 2B. Far arm flung forward & upward reaching wildly through the air!
    final farArm = SpineBone2(
      p0: const Offset(530, 572),
      p1: const Offset(528, 606),
      p2: const Offset(526, 694),
      angle0Rad: (-128.0 + flail * 18.0) * _deg,
      angle1Rad: (-18.0 - flail * 10.0) * _deg,
      stretch1: 1.12,
      bendRadius: 24.0,
    );
    final farTip = farArm.evalTip();
    drawHandFrom(sideImgs, '08', 'l', farArm.p2, farTip.position, farTip.angleRad);
    final farArmImg = sideImgs['mesh_arm_l.png'];
    if (farArmImg != null) {
      _drawMeshImage(
        canvas,
        farArmImg,
        farArm,
        const Rect.fromLTRB(476, 540, 580, 712),
      );
    }

    drawFrom(sideImgs, '04_hip_pelvis_under.png');

    // 2C. Lively alternating mid-air kick legs trailing behind her flight!
    final farLeg = SpineBone2(
      p0: const Offset(537, 731),
      p1: const Offset(533, 797),
      p2: const Offset(531, 885),
      angle0Rad: (20.0 + kick * 18.0) * _deg,
      angle1Rad: (44.0 - kick * 14.0) * _deg,
      bendRadius: 28.0,
    );
    final farLegImg = sideImgs['mesh_leg_l.png'];
    if (farLegImg != null) {
      _drawMeshImage(
        canvas,
        farLegImg,
        farLeg,
        const Rect.fromLTRB(490, 704, 574, 914),
      );
    }
    final farFootTip = farLeg.evalTip();
    canvas.save();
    canvas.translate(farFootTip.position.dx, farFootTip.position.dy);
    canvas.rotate(farFootTip.angleRad + 16.0 * _deg);
    canvas.translate(-farLeg.p2.dx, -farLeg.p2.dy);
    drawFrom(sideImgs, '05c_foot_l.png');
    canvas.restore();

    final nearLeg = SpineBone2(
      p0: const Offset(518, 738),
      p1: const Offset(514, 804),
      p2: const Offset(512, 892),
      angle0Rad: (8.0 - kick * 18.0) * _deg,
      angle1Rad: (36.0 + kick * 16.0) * _deg,
      bendRadius: 28.0,
    );
    final nearLegImg = sideImgs['mesh_leg_r.png'];
    if (nearLegImg != null) {
      _drawMeshImage(
        canvas,
        nearLegImg,
        nearLeg,
        const Rect.fromLTRB(470, 708, 556, 918),
      );
    }
    final nearFootTip = nearLeg.evalTip();
    canvas.save();
    canvas.translate(nearFootTip.position.dx, nearFootTip.position.dy);
    canvas.rotate(nearFootTip.angleRad + 18.0 * _deg);
    canvas.translate(-nearLeg.p2.dx, -nearLeg.p2.dy);
    drawFrom(sideImgs, '06c_foot_r.png');
    canvas.restore();

    // 2D. Wind-fluttering skirt + hoodie + cream hood billowing back!
    drawFrom(sideImgs, '10b_skirt_center.png');
    drawRotFrom(
      sideImgs,
      '10a_skirt_pleat_l.png',
      const Offset(484, 704),
      (20.0 + flail * 6.0) * _deg,
    );
    drawRotFrom(
      sideImgs,
      '10c_skirt_pleat_r.png',
      const Offset(560, 704),
      (-14.0 - flail * 5.0) * _deg,
    );
    drawFrom(sideImgs, '07_shoulder_sockets_under.png');
    drawFrom(sideImgs, '11_torso_hoodie.png');
    drawRotFrom(
      sideImgs,
      '11d_cloth_hood_back.png',
      const Offset(504, 534),
      (26.0 + flail * 6.0) * _deg,
    );
    drawFrom(sideImgs, '11b_cloth_string_l.png');

    // 2E. Intact Head while flying up or down: strictly ONLY `>.<` (panic) or `@_@` (dizzy)!
    final bool isDizzyFly = expressionOverride == ChibiExpression.dizzy;
    canvas.save();
    canvas.translate(neckSide.dx, neckSide.dy);
    canvas.rotate(headTiltRad);
    canvas.translate(-neckSide.dx, -neckSide.dy);
    drawFrom(sideImgs, '12_head_face.png');
    drawFrom(sideImgs, '12m_cheek_blush_extra.png');
    drawFrom(
      sideImgs,
      isDizzyFly
          ? '12f_mouth_wavy.png'
          : (mouthOverride == ChibiMouth.wavy
              ? '12f_mouth_wavy.png'
              : '12d_mouth_panic_open.png'),
    );
    drawFrom(sideImgs, isDizzyFly ? '13f_eyes_dizzy.png' : '13d_eyes_held.png');
    drawRotFrom(
      sideImgs,
      '15_ahoge.png',
      const Offset(600, 188),
      (26.0 + flail * 10.0) * _deg,
    );
    drawFrom(sideImgs, '14_headphones.png');
    drawFrom(sideImgs, '16_hair_side_l.png');
    drawFrom(sideImgs, '18_hair_bangs.png');
    drawFrom(sideImgs, '19b_eyebrows_held.png');
    canvas.restore();

    // 2F. Near arm flailing forward-outward as she zooms through mid-air!
    final nearArm = SpineBone2(
      p0: const Offset(512, 574),
      p1: const Offset(510, 608),
      p2: const Offset(508, 696),
      angle0Rad: (-96.0 - flail * 22.0) * _deg,
      angle1Rad: (-26.0 + flail * 12.0) * _deg,
      stretch1: 1.10,
      bendRadius: 24.0,
    );
    final nearTip = nearArm.evalTip();
    drawHandFrom(sideImgs, '09', 'r', nearArm.p2, nearTip.position, nearTip.angleRad);
    final nearArmImg = sideImgs['mesh_arm_r.png'];
    if (nearArmImg != null) {
      _drawMeshImage(
        canvas,
        nearArmImg,
        nearArm,
        const Rect.fromLTRB(460, 540, 562, 712),
      );
    }

    canvas.restore(); // end soaring body
    canvas.restore(); // end mirror
  }

  /// Paints Melo's cute cel-shaded Genshin-chibi wooden crate/box so she ALWAYS
  /// sits on a real grounded physical box (NEVER sitting on air!) and carries the
  /// exact same box in from & back off the screen edge!
  void _paintWoodenSitBox(
    Canvas canvas,
    Rect rect, {
    bool showShadow = true,
  }) {
    if (showShadow) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(rect.center.dx, rect.bottom + 4.0),
          width: rect.width * 1.16,
          height: 36.0,
        ),
        Paint()..color = const Color(0x332A1E44),
      );
    }

    final outline = Paint()
      ..color = const Color(0xFF4A344E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5
      ..strokeJoin = StrokeJoin.round;

    // Main crate body (warm honey oak matching Melo's wooden video bench!)
    final bodyRRect = RRect.fromRectAndRadius(rect, const Radius.circular(18.0));
    canvas.drawRRect(bodyRRect, Paint()..color = const Color(0xFFD59254));

    // Recessed inner wooden plank face
    final inner = rect.deflate(18.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(inner, const Radius.circular(8.0)),
      Paint()..color = const Color(0xFFE7B278),
    );

    // Subtle horizontal wood plank seams & diagonal crate cross-plank
    final plankLine = Paint()
      ..color = const Color(0xAA8E5629)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.2
      ..strokeCap = StrokeCap.round;
    final double midY = inner.center.dy;
    canvas.drawLine(
      Offset(inner.left + 4.0, midY),
      Offset(inner.right - 4.0, midY),
      plankLine,
    );
    // Warm top lid lip highlight
    final lidRect = Rect.fromLTWH(rect.left - 8.0, rect.top - 6.0, rect.width + 16.0, 32.0);
    final lidRRect = RRect.fromRectAndRadius(lidRect, const Radius.circular(12.0));
    canvas.drawRRect(lidRRect, Paint()..color = const Color(0xFFF3C892));
    canvas.drawRRect(lidRRect, outline);

    // Cute pastel lavender star badge centered on the front of the box!
    final Offset sc = inner.center;
    final double sr = (inner.height * 0.24).clamp(14.0, 24.0);
    final star = Path()
      ..moveTo(sc.dx, sc.dy - sr)
      ..lineTo(sc.dx + sr * 0.34, sc.dy - sr * 0.34)
      ..lineTo(sc.dx + sr, sc.dy)
      ..lineTo(sc.dx + sr * 0.34, sc.dy + sr * 0.34)
      ..lineTo(sc.dx, sc.dy + sr)
      ..lineTo(sc.dx - sr * 0.34, sc.dy + sr * 0.34)
      ..lineTo(sc.dx - sr, sc.dy)
      ..lineTo(sc.dx - sr * 0.34, sc.dy - sr * 0.34)
      ..close();
    canvas.drawPath(star, Paint()..color = const Color(0xFFCBB6FF));
    canvas.drawPath(
      star,
      Paint()
        ..color = const Color(0xFF4A344E)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.8
        ..strokeJoin = StrokeJoin.round,
    );

    // Outer crate outline + tiny brass corner nail dots
    canvas.drawRRect(bodyRRect, outline);
    final nailPaint = Paint()..color = const Color(0xFF6B4122);
    for (final Offset nail in [
      Offset(rect.left + 12.0, rect.top + 38.0),
      Offset(rect.right - 12.0, rect.top + 38.0),
      Offset(rect.left + 12.0, rect.bottom - 14.0),
      Offset(rect.right - 12.0, rect.bottom - 14.0),
    ]) {
      canvas.drawCircle(nail, 4.5, nailPaint);
    }
  }

  // ===========================================================================
  // 135° / 225° SEATED ELEVATOR-PLATE WATCH VIDEO & GAME CHEER PAINTER!
  //   - Melo sits solidly on `prop_elevator_plate.png` (side-rail elevator plate!)
  //     turned 135°/225° into the video/game with her lower legs BEHIND the plate.
  //   - Popcorn bucket ALWAYS stays stationary on the elevator plate beside her;
  //     her near/left hand reaches smoothly into the bucket, grabs golden kernels,
  //     lifts them to her mouth to munch, and lowers back to rest (zero jumping bucket!).
  //   - Zero floating glow sticks on gaming!
  //   - Periodically performs a natural waist-then-head glance over her shoulder
  //     toward US (`*o*`, Laugh, Smug) and hand-drawn comic speech balloons!
  // ===========================================================================
  void _paintSeatedPlatform135(
    Canvas canvas, {
    required bool isGame,
    required bool mirroredLeft,
  }) {
    final frontImgs = allDirImages[ChibiDirection.front0] ?? images;
    final sideImgs = allDirImages[ChibiDirection.right90] ?? images;
    final backImgs = allDirImages[ChibiDirection.back180] ?? images;

    void drawFrom(Map<String, ui.Image> map, String key) {
      final img = map[key] ?? images[key];
      if (img == null) return;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        const Rect.fromLTWH(0, 0, _master, _master),
        _spritePaint,
      );
    }

    void drawRotFrom(Map<String, ui.Image> map, String key, Offset pivot, double rad) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(rad);
      canvas.translate(-pivot.dx, -pivot.dy);
      drawFrom(map, key);
      canvas.restore();
    }

    void drawPopcornKernels(Offset tip) {
      final outline = Paint()
        ..color = const Color(0xFF4A344E)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.6;
      final fillLight = Paint()..color = const Color(0xFFFFF5B8);
      final fillWarm = Paint()..color = const Color(0xFFF6CF68);
      for (final (Offset d, double r, bool warm) in const [
        (Offset(-8, -6), 11.0, false),
        (Offset(7, -10), 10.5, true),
        (Offset(2, 2), 9.5, false),
      ]) {
        final c = tip + d;
        canvas.drawCircle(c, r, warm ? fillWarm : fillLight);
        canvas.drawCircle(c, r, outline);
      }
    }

    // 10.5s living choreography alternating cleanly across 2 signature popcorn modes
    // on BOTH Watching Video AND Playing Game:
    //   - EVEN cycles (Side-Bucket Reach):
    //       0.00–2.40s : Cozy watching/gaming (`135°`/`225°`, bucket rests beside her!)
    //       2.40–5.20s : Left/bucket-side hand reaches into stationary bucket -> scoops golden kernels -> nibbles!
    //       5.60–8.00s : Natural human over-the-shoulder waist + head glance (`*o*`, Laugh, Smug)!
    //       8.00–10.5s : Resumes watching/gaming with back-view comic expression speech balloons!
    //   - ODD cycles (Hold Popcorn On Her Front!):
    //       0.00–1.20s : Cozy watching/gaming with popcorn beside her
    //       1.20–2.40s : Hand reaches out, grabs bucket & carries it smoothly onto her front lap/chest!
    //       2.40–7.40s : Holds popcorn snugly on her front while watching/gaming, nibbling kernels (3.2–4.8s)
    //                    AND glancing over her shoulder at us while hugging the bucket (5.4–7.4s)!
    //       7.60–8.80s : Hand physically carries bucket back down onto the elevator plate beside her!
    //       8.80–10.5s : Resumes watching/gaming with popcorn resting beside her!
    final c = t % 10.5;
    final cycleIdx = (t / 10.5).floor();
    final bool frontHoldCycle = cycleIdx.isOdd;
    final breath = math.sin(t * 2.4);
    final nod = math.sin(t * 2.1);

    // Smooth articulated popcorn hand-reach & front-bucket cradle kinematics
    double reachShDeg = 0.0;
    double reachElDeg = 0.0;
    double reachStr0 = 1.0;
    double reachStr1 = 1.0;
    double reachLeanExtra = 0.0;
    double munchHeadBob = 0.0;
    double bucketSquish = 0.0;
    double frontHoldProgress = 0.0; // 0.0 = resting on side plate, 1.0 = cradled snugly on her front!
    bool holdingPopcornKernels = false;
    bool isReachingPopcorn = false;

    if (!frontHoldCycle) {
      // === EVEN CYCLE: Stationary Side Bucket + Left-Hand Reach & Nibble ===
      if (c >= 2.4 && c < 5.2) {
        isReachingPopcorn = true;
        final mk = ((c - 2.4) / 2.8).clamp(0.0, 1.0);
        if (mk < 0.28) {
          final u = Curves.easeInOutCubic.transform(mk / 0.28);
          reachShDeg = -55.0 * u;
          reachElDeg = -14.0 * u;
          reachStr0 = 1.0 + 0.06 * u;
          reachStr1 = 1.0 + 0.12 * u;
          reachLeanExtra = 0.055 * u;
        } else if (mk < 0.44) {
          final u = (mk - 0.28) / 0.16;
          final dip = math.sin(u * math.pi);
          reachShDeg = -55.0 + 7.0 * dip;
          reachElDeg = -14.0 + 8.0 * dip;
          reachStr0 = 1.06;
          reachStr1 = 1.12;
          reachLeanExtra = 0.055 + 0.015 * dip;
          bucketSquish = dip * 0.055;
          holdingPopcornKernels = u >= 0.45;
        } else if (mk < 0.64) {
          final u = Curves.easeInOutCubic.transform((mk - 0.44) / 0.20);
          reachShDeg = -55.0 + (-92.0 - (-55.0)) * u;
          reachElDeg = -14.0 + (-66.0 - (-14.0)) * u;
          reachStr0 = 1.06 - 0.04 * u;
          reachStr1 = 1.12 - 0.08 * u;
          reachLeanExtra = 0.055 - 0.075 * u;
          holdingPopcornKernels = true;
        } else if (mk < 0.80) {
          final u = (mk - 0.64) / 0.16;
          final chew = math.sin(u * math.pi * 3.0);
          reachShDeg = -92.0 + chew * 4.5;
          reachElDeg = -66.0 - chew * 6.5;
          reachStr0 = 1.02;
          reachStr1 = 1.04;
          reachLeanExtra = -0.02;
          munchHeadBob = chew.abs() * 5.5;
          holdingPopcornKernels = u < 0.45;
        } else {
          final u = Curves.easeInOutCubic.transform((mk - 0.80) / 0.20);
          reachShDeg = -92.0 * (1.0 - u);
          reachElDeg = -66.0 * (1.0 - u);
          reachStr0 = 1.0 + 0.02 * (1.0 - u);
          reachStr1 = 1.0 + 0.04 * (1.0 - u);
          reachLeanExtra = -0.02 * (1.0 - u);
        }
      }
    } else {
      // === ODD CYCLE: Physically Pick Up & Hold Popcorn Bucket On Her Front While Watching! ===
      if (c >= 1.20 && c < 1.75) {
        // 1. Hand reaches over to grab the side of the bucket
        final u = Curves.easeInOutCubic.transform((c - 1.20) / 0.55);
        isReachingPopcorn = true;
        reachShDeg = -50.0 * u;
        reachElDeg = -12.0 * u;
        reachStr0 = 1.0 + 0.05 * u;
        reachStr1 = 1.0 + 0.10 * u;
        reachLeanExtra = 0.045 * u;
      } else if (c >= 1.75 && c < 2.40) {
        // 2. Hand lifts & carries the popcorn bucket together smoothly onto her front lap/chest!
        final u = Curves.easeInOutCubic.transform((c - 1.75) / 0.65);
        isReachingPopcorn = true;
        frontHoldProgress = u;
        reachShDeg = -50.0 + (-28.0 - (-50.0)) * u;
        reachElDeg = -12.0 + (22.0 - (-12.0)) * u;
        reachStr0 = 1.05 - 0.05 * u;
        reachStr1 = 1.10 - 0.10 * u;
        reachLeanExtra = 0.045 * (1.0 - u);
      } else if (c >= 2.40 && c < 7.60) {
        // 3. Holds popcorn snugly on her front while watching/gaming (+ nibbles at 3.1..4.7s!)
        frontHoldProgress = 1.0;
        isReachingPopcorn = true;
        reachShDeg = -28.0;
        reachElDeg = 22.0;
        reachStr1 = 1.0;
        if (c >= 3.10 && c < 4.70) {
          final nk = ((c - 3.10) / 1.60).clamp(0.0, 1.0);
          if (nk < 0.35) {
            final u = Curves.easeInOutCubic.transform(nk / 0.35);
            reachShDeg = -28.0 + (-88.0 - (-28.0)) * u;
            reachElDeg = 22.0 + (-62.0 - 22.0) * u;
            holdingPopcornKernels = true;
          } else if (nk < 0.72) {
            final u = (nk - 0.35) / 0.37;
            final chew = math.sin(u * math.pi * 3.0);
            reachShDeg = -88.0 + chew * 4.0;
            reachElDeg = -62.0 - chew * 6.0;
            munchHeadBob = chew.abs() * 5.0;
            holdingPopcornKernels = u < 0.45;
          } else {
            final u = Curves.easeInOutCubic.transform((nk - 0.72) / 0.28);
            reachShDeg = -88.0 + (-28.0 - (-88.0)) * u;
            reachElDeg = -62.0 + (22.0 - (-62.0)) * u;
          }
        }
      } else if (c >= 7.60 && c < 8.30) {
        // 4. Hand physically carries the bucket back down onto the elevator plate beside her!
        final u = Curves.easeInOutCubic.transform((c - 7.60) / 0.70);
        isReachingPopcorn = true;
        frontHoldProgress = 1.0 - u;
        reachShDeg = -28.0 + (-50.0 - (-28.0)) * u;
        reachElDeg = 22.0 + (-12.0 - 22.0) * u;
        reachStr0 = 1.0 + 0.05 * u;
        reachStr1 = 1.02 + 0.08 * u;
        reachLeanExtra = 0.045 * u;
      } else if (c >= 8.30 && c < 8.85) {
        // 5. Hand glides back down cleanly to rest on the elevator plate
        final u = Curves.easeInOutCubic.transform((c - 8.30) / 0.55);
        isReachingPopcorn = true;
        reachShDeg = -50.0 * (1.0 - u);
        reachElDeg = -12.0 * (1.0 - u);
        reachStr0 = 1.0 + 0.05 * (1.0 - u);
        reachStr1 = 1.0 + 0.10 * (1.0 - u);
        reachLeanExtra = 0.045 * (1.0 - u);
      }
    }

    // Smooth over-the-shoulder HUMAN bench glance (`5.4..7.4s` on front-hold cycle, `5.6..8.0s` on reach cycle!)
    final double glanceStart = frontHoldCycle ? 5.2 : 5.6;
    final double glanceDur = frontHoldCycle ? 2.2 : 2.4;
    final double glanceProgress =
        (c >= glanceStart && c < glanceStart + glanceDur)
            ? ((c - glanceStart) / glanceDur).clamp(0.0, 1.0)
            : 0.0;
    final benchTurn = HumanTurnKinematics.sampleBenchGlance(glanceProgress);

    // Rotate between 3 signature glance-back expressions (*o* starry+oh, Laugh, Smug)!
    final int glanceKind = cycleIdx % 3; // 0 = *o*, 1 = Laugh, 2 = Smug
    final double gameBeat = isGame ? math.sin(t * 7.4) : 0.0;
    final double gameBounce = isGame && !isReachingPopcorn
        ? math.sin(t * 3.7).abs() * 11.0
        : 0.0;
    final double laughBounce = (benchTurn.faceVisible && glanceKind == 1)
        ? math.sin(t * 11.0).abs() * 8.0
        : 0.0;

    canvas.save();
    if (mirroredLeft) {
      canvas.translate(500, 0);
      canvas.scale(-1.0, 1.0);
      canvas.translate(-500, 0);
    }

    // TRUE 3D ELEVATOR PLATE OCCLUSION + ARTICULATED POPCORN REACH + KNEE-FREE WAIST TURN:
    //   1. PASS 1 (BEHIND PLATE): Lower body / legs stay seated BEHIND `prop_elevator_plate.png`.
    //   2. PASS 2 (MIDDLE): Sleek side-rail elevator plate (`prop_elevator_plate.png`).
    //   3. PASS 3 (ON TOP OF PLATE):
    //      - Stationary popcorn bucket (`prop_popcorn_side.png`) resting solidly beside her.
    //      - Seated body (`sit_pose_no_reach_arm.png`) + articulated bucket-side arm (`sit_pose_reach_arm.png`)
    //        reaching directly into the popcorn mound (her LEFT hand on the right edge `225°`!).
    //      - During waist glance (`5.6..8.0s`), native 90° skirt+torso waist twist + cute round glance head.
    final sit135Imgs = allDirImages[ChibiDirection.backRight135];
    final bool hasReal135Sit = sit135Imgs != null && sit135Imgs.containsKey('sit_pose.png');
    final bool hasSplitReachArm = sit135Imgs != null &&
        sit135Imgs.containsKey('sit_pose_no_reach_arm.png') &&
        sit135Imgs.containsKey('sit_pose_reach_arm.png');
    final bool hasDepthSplitHeadTorso = sit135Imgs != null &&
        sit135Imgs.containsKey('sit_pose_torso_skirt.png') &&
        sit135Imgs.containsKey('sit_pose_head_only.png');

    final bool showingGlanceToUs = benchTurn.faceVisible;
    final double bodyBob = breath * 2.5 - gameBounce * 0.55 - laughBounce * 0.6 - munchHeadBob;
    final double leanRad =
        (0.03 + nod * 0.015 + gameBeat * 0.024) * (showingGlanceToUs ? 0.55 : 1.0) +
            benchTurn.torsoLeanRad +
            reachLeanExtra;

    // Watching Video keeps her cozy wooden platform; Playing Game uses the side-rail elevator plate!
    final String plateKey = (isGame && frontImgs.containsKey('prop_elevator_plate.png'))
        ? 'prop_elevator_plate.png'
        : 'prop_wood_platform.png';

    if (hasReal135Sit) {
      void applySeatTransform({double extraX = 0.0, double scaleX = 1.0}) {
        // Seated flush on top of the elevator plate (`dy = -6.0`) so her skirt rests
        // cleanly on the deck and her lower legs stay 100% BEHIND the plate (ZERO knees in front!).
        canvas.translate(-54.0 + extraX, -6.0 + bodyBob);
        canvas.translate(500, 764);
        canvas.scale(scaleX, 1.0 - breath * 0.014);
        canvas.rotate(leanRad);
        canvas.translate(-500, -764);
      }

      void drawSide90WaistTwist({required bool useFrontGlanceHead}) {
        // Exact original-artist 90° pleated skirt (10a/10b/10c — ZERO knees, ZERO clip seams!)
        // + 90° hoodie + cream hood + relaxed side arm sitting flush on top of the elevator plate
        // directly above her behind-plate 135° legs!
        canvas.save();
        canvas.translate(-4.0, -4.0);

        // 1. Far arm behind torso
        drawFrom(sideImgs, '08c_hand_l_palm.png');
        drawFrom(sideImgs, 'mesh_arm_l.png');

        // 2. Original artist's 90° pleated navy skirt (connects pixel-perfectly to 90° hoodie waist, ZERO knees!)
        drawFrom(sideImgs, '10b_skirt_center.png');
        drawFrom(sideImgs, '10a_skirt_pleat_l.png');
        drawFrom(sideImgs, '10c_skirt_pleat_r.png');

        // 3. Torso hoodie + cream hood behind neck + drawstring
        drawFrom(sideImgs, '07_shoulder_sockets_under.png');
        drawFrom(sideImgs, '11_torso_hoodie.png');
        drawFrom(sideImgs, '11d_cloth_hood_back.png');
        drawFrom(sideImgs, '11b_cloth_string_l.png');

        // 4. Head (tucked cleanly into collar — either 90° Side waist-twist OR cute round glance head!)
        if (useFrontGlanceHead) {
          canvas.save();
          canvas.translate(2.0, 2.0);
          canvas.translate(500.0, 502.0);
          canvas.rotate(0.04 + math.sin(t * 5.0) * 0.03);
          canvas.scale(-0.96, 0.98);
          canvas.translate(-500.0, -502.0);
          final (String gEyes, String gMouth, String gBrows, bool gBlush) = switch (glanceKind) {
            0 => ('13i_eyes_starry.png', '12e_mouth_oh.png', '19_eyebrows.png', true), // *o*
            1 => ('13c_eyes_happy.png', '12c_mouth_happy_open.png', '19_eyebrows.png', true), // Laugh
            _ => ('13j_eyes_smug.png', '12h_mouth_smug.png', '19c_eyebrows_smug.png', true), // Smug
          };
          drawRotFrom(frontImgs, '01_pigtail_l.png', const Offset(368, 480), nod * 5.0 * _deg);
          drawRotFrom(frontImgs, '02_pigtail_r.png', const Offset(664, 472), -nod * 5.0 * _deg);
          drawFrom(frontImgs, '03_hair_back.png');
          drawFrom(frontImgs, '12_head_face.png');
          if (gBlush) drawFrom(frontImgs, '12m_cheek_blush_extra.png');
          drawFrom(frontImgs, gMouth);
          drawFrom(frontImgs, gEyes);
          drawFrom(frontImgs, '14_headphones.png');
          drawRotFrom(frontImgs, '15_ahoge.png', const Offset(500, 174), nod * 6.0 * _deg);
          drawFrom(frontImgs, '16_hair_side_l.png');
          drawFrom(frontImgs, '17_hair_side_r.png');
          drawFrom(frontImgs, '18_hair_bangs.png');
          drawFrom(frontImgs, gBrows);
          canvas.restore();
        } else {
          drawFrom(sideImgs, '01_pigtail_l.png');
          drawFrom(sideImgs, '02_pigtail_r.png');
          drawFrom(sideImgs, '03_hair_back.png');
          canvas.save();
          canvas.clipRect(const Rect.fromLTRB(0, 0, 1024, 520));
          drawFrom(sideImgs, '12_head_face.png');
          canvas.restore();
          final (String sEyes, String sMouth, String sBrows, bool sBlush) = switch (glanceKind) {
            0 => ('13i_eyes_starry.png', '12e_mouth_oh.png', '19_eyebrows.png', true),
            1 => ('13c_eyes_happy.png', '12c_mouth_happy_open.png', '19_eyebrows.png', true),
            _ => ('13j_eyes_smug.png', '12h_mouth_smug.png', '19c_eyebrows_smug.png', true),
          };
          if (sBlush) drawFrom(sideImgs, '12m_cheek_blush_extra.png');
          drawFrom(sideImgs, sMouth);
          drawFrom(sideImgs, sEyes);
          drawFrom(sideImgs, '15_ahoge.png');
          drawFrom(sideImgs, '14_headphones.png');
          drawFrom(sideImgs, '16_hair_side_l.png');
          drawFrom(sideImgs, '18_hair_bangs.png');
          drawFrom(sideImgs, sBrows);
        }

        // 5. Near arm hanging naturally down over skirt onto the elevator plate!
        drawFrom(sideImgs, '09c_hand_r_palm.png');
        drawFrom(sideImgs, '09g_hand_r_finger_3.png');
        drawFrom(sideImgs, '09f_hand_r_finger_2.png');
        drawFrom(sideImgs, '09e_hand_r_finger_1.png');
        drawFrom(sideImgs, '09d_hand_r_thumb.png');
        drawFrom(sideImgs, 'mesh_arm_r.png');

        canvas.restore();
      }

      // PASS 1 (BEHIND THE ELEVATOR PLATE): Lower body / legs / dangling shoes ALWAYS stay BEHIND plate!
      canvas.save();
      canvas.clipRect(const Rect.fromLTRB(0, 734, 1024, 1024));
      applySeatTransform();
      drawFrom(sit135Imgs, hasSplitReachArm ? 'sit_pose_no_reach_arm.png' : 'sit_pose.png');
      canvas.restore();

      // PASS 2 (MIDDLE): SOLID SLEEK ELEVATOR PLATE (passes IN FRONT of her dangling lower legs!)
      drawFrom(frontImgs, plateKey);

      // Helper to paint the popcorn bucket either resting on the side plate (`frontHoldProgress == 0`)
      // OR physically carried & held snugly on Melo's front (`frontHoldProgress -> 1.0`)!
      void drawPopcornBucket({required bool inFrontOfWaistGlance}) {
        final double arcLift = math.sin(frontHoldProgress * math.pi) * 26.0;
        final double targetDx = inFrontOfWaistGlance ? -118.0 : -134.0;
        final double targetDy = (inFrontOfWaistGlance ? -22.0 : -26.0) + bodyBob * 0.85;
        final double dx = targetDx * frontHoldProgress;
        final double dy = targetDy * frontHoldProgress - arcLift;
        final double tilt = frontHoldProgress * (inFrontOfWaistGlance ? -0.05 : -0.09);
        final double bucketScale = 1.0 - 0.06 * frontHoldProgress;

        canvas.save();
        canvas.translate(701.0 + dx, 758.0 + dy);
        canvas.rotate(tilt);
        canvas.scale(
          bucketScale * (1.0 + bucketSquish),
          bucketScale * (1.0 - bucketSquish * 0.85),
        );
        canvas.translate(-701.0, -758.0);
        drawFrom(frontImgs, 'prop_popcorn_side.png');
        canvas.restore();
      }

      // PASS 3A: When facing 135°/225° (away from us) OR bucket is resting on the side plate,
      // draw the popcorn bucket cleanly BEFORE her back torso so a front-held bucket sits
      // genuinely IN FRONT OF HER CHEST/LAP (3D occluded by her back/shoulder, never over her back)!
      final bool bucketInFrontOfBody =
          benchTurn.torsoDir == ChibiDirection.right90 && frontHoldProgress > 0.5;
      if (!bucketInFrontOfBody) {
        drawPopcornBucket(inFrontOfWaistGlance: false);
      }

      // PASS 3B (ON TOP OF THE ELEVATOR PLATE):
      //   1. Leg-free Torso & Skirt (`sit_pose_torso_skirt.png`) -> ZERO knees can EVER appear over plate!
      //   2. Articulated Popcorn Reach Arm + Golden Kernels -> lifts BEHIND her head/hair to her mouth!
      //   3. Head & Hair (`sit_pose_head_only.png`) -> cleanly IN FRONT of the eating hand & popcorn!
      canvas.save();
      canvas.clipRect(const Rect.fromLTRB(0, 0, 1024, 764));

      if (benchTurn.torsoDir == ChibiDirection.right90) {
        canvas.save();
        applySeatTransform(scaleX: benchTurn.turnSqueeze);
        drawSide90WaistTwist(
          useFrontGlanceHead: benchTurn.headDir == ChibiDirection.frontRight45,
        );
        canvas.restore();
      } else {
        canvas.save();
        applySeatTransform(extraX: benchTurn.shiftX * 0.3, scaleX: benchTurn.turnSqueeze);
        if (hasSplitReachArm && hasDepthSplitHeadTorso) {
          // 1. Torso & pleated skirt ONLY (zero thigh/knee pixels!)
          drawFrom(sit135Imgs, 'sit_pose_torso_skirt.png');
          // 2. Reaching arm & popcorn kernels (passes cleanly BEHIND her hair & pink earcup to her mouth!)
          final reachImg = sit135Imgs['sit_pose_reach_arm.png'];
          if (reachImg != null) {
            final reachBone = SpineBone2(
              p0: const Offset(572, 588),
              p1: const Offset(604, 656),
              p2: const Offset(654, 728),
              angle0Rad: reachShDeg * _deg,
              angle1Rad: reachElDeg * _deg,
              stretch0: reachStr0,
              stretch1: reachStr1,
              bendRadius: 24.0,
            );
            _drawMeshImage(
              canvas,
              reachImg,
              reachBone,
              const Rect.fromLTRB(542, 560, 704, 760),
            );
            if (holdingPopcornKernels) {
              final tip = reachBone.evalPoint(const Offset(670, 738));
              drawPopcornKernels(tip);
            }
          }
          // 3. Head & back lavender hair IN FRONT of the eating hand/popcorn (+ tiny happy munch nod!)
          if (munchHeadBob > 0.1) {
            drawRotFrom(
              sit135Imgs,
              'sit_pose_head_only.png',
              const Offset(500, 520),
              (munchHeadBob * 0.008),
            );
          } else {
            drawFrom(sit135Imgs, 'sit_pose_head_only.png');
          }
        } else if (hasSplitReachArm) {
          drawFrom(sit135Imgs, 'sit_pose_no_reach_arm.png');
          final reachImg = sit135Imgs['sit_pose_reach_arm.png'];
          if (reachImg != null) {
            final reachBone = SpineBone2(
              p0: const Offset(572, 588),
              p1: const Offset(604, 656),
              p2: const Offset(654, 728),
              angle0Rad: reachShDeg * _deg,
              angle1Rad: reachElDeg * _deg,
              stretch0: reachStr0,
              stretch1: reachStr1,
              bendRadius: 24.0,
            );
            _drawMeshImage(
              canvas,
              reachImg,
              reachBone,
              const Rect.fromLTRB(542, 560, 704, 760),
            );
            if (holdingPopcornKernels) {
              final tip = reachBone.evalPoint(const Offset(670, 738));
              drawPopcornKernels(tip);
            }
          }
        } else {
          drawFrom(sit135Imgs, 'sit_pose.png');
        }
        canvas.restore();
      }

      canvas.restore();

      // PASS 3C: During waist-twist glance (`90°` / cute glance) while holding popcorn on her front,
      // draw the bucket right in front of her chest/lap so she hugs it as she smiles back at us!
      if (bucketInFrontOfBody) {
        drawPopcornBucket(inFrontOfWaistGlance: true);
      }
    } else {
      // Fallback composite with lower legs BEHIND elevator plate if diagonal assets are still warming
      final double legKick = isGame ? math.sin(t * 6.5) * 11.0 : math.sin(t * 2.1) * 5.5;
      canvas.save();
      canvas.translate(-48.0, 14.0 + bodyBob);
      canvas.translate(500, 738);
      canvas.scale(0.92, 0.64);
      canvas.translate(-500, -738);
      drawRotFrom(backImgs, 'mesh_leg_l.png', const Offset(456, 742), (6.0 + legKick) * _deg);
      drawRotFrom(backImgs, '05c_foot_l.png', const Offset(456, 742), (6.0 + legKick) * _deg);
      drawRotFrom(backImgs, 'mesh_leg_r.png', const Offset(544, 742), (-6.0 - legKick) * _deg);
      drawRotFrom(backImgs, '06c_foot_r.png', const Offset(544, 742), (-6.0 - legKick) * _deg);
      canvas.restore();

      drawFrom(frontImgs, plateKey);
      drawFrom(frontImgs, 'prop_popcorn_side.png');

      canvas.save();
      canvas.translate(-48.0, 14.0 + bodyBob);
      canvas.translate(500, 740);
      canvas.scale(0.95, 1.0 - breath * 0.014);
      canvas.rotate(leanRad);
      canvas.translate(-500, -740);
      drawFrom(backImgs, '10b_skirt_center.png');
      drawFrom(backImgs, '11_torso_hoodie.png');
      drawFrom(backImgs, '11d_cloth_hood_back.png');
      drawFrom(sideImgs, '12_head_face.png');
      drawFrom(sideImgs, '14_headphones.png');
      drawFrom(sideImgs, '18_hair_bangs.png');
      canvas.restore();
    }

    canvas.restore(); // end mirror

    // 4. HAND-DRAWN EXPRESSION SPEECH BALLOON while sitting turned 135° looking into the video/game!
    // Drawn OUTSIDE the mirror transform so hand-drawn marks (`Z`, `!`, `💢`, `:P`) never flip backwards!
    if (!showingGlanceToUs) {
      final balloon = SpineMeshChibiRig.resolveBackExpressionBalloon(
        direction: mirroredLeft
            ? ChibiDirection.backLeft225
            : ChibiDirection.backRight135,
        preset: isGame ? SpineMeshPreset.cheerGame : SpineMeshPreset.watchVideo,
        expressionOverride: expressionOverride,
        mouthOverride: mouthOverride,
        t: t,
      );
      if (balloon != null) {
        ExpressionSpeechBalloonPainter.paint(
          canvas,
          center: Offset(mirroredLeft ? 228.0 : 788.0, 212.0),
          expression: balloon.expression,
          mouth: balloon.mouth,
          t: t,
          scale: 0.90,
          tailPointsLeft: !mirroredLeft,
        );
      }
    }
  }

  // ===========================================================================
  // 8-SIDED AUTHENTIC ILLUSTRATED SITTING POSE PAINTER (ON REAL WOODEN BOX!)
  // ===========================================================================
  void _paintSeated8Dir(Canvas canvas) {
    final breath = math.sin(t * 2.4);
    final sway = math.sin(t * 1.6);
    final blinkPhase = t % 4.2;
    final blink = blinkPhase > 4.04 && blinkPhase < 4.16;

    // 1. REAL PHYSICAL GROUNDED WOODEN CRATE/BOX directly under Melo's hips (NEVER sitting on air!)
    final double boxCenterX = switch (direction) {
      ChibiDirection.right90 => 468.0,
      ChibiDirection.left270 => 556.0,
      ChibiDirection.frontRight45 || ChibiDirection.backRight135 => 488.0,
      ChibiDirection.frontLeft315 || ChibiDirection.backLeft225 => 536.0,
      _ => 512.0,
    };
    _paintWoodenSitBox(
      canvas,
      Rect.fromLTRB(boxCenterX - 134.0, 748.0, boxCenterX + 134.0, 932.0),
      showShadow: true,
    );

    canvas.save();
    // Anchor squash/sway cleanly at her seated hips (500, 740) so she sits flush ON the box lid!
    canvas.translate(500, 760 + breath * 3.0);
    canvas.scale(1.0 + breath * 0.014, 1.0 - breath * 0.018);
    canvas.rotate(sway * 0.026);
    canvas.translate(-500, -760);

    _drawSprite(canvas, 'sit_pose.png');

    // Render live randomized eye+mouth expression overrides cleanly on 45° & 315° sitting!
    if (direction == ChibiDirection.frontRight45 ||
        direction == ChibiDirection.frontLeft315) {
      final bool hasCustomExpr = expressionOverride != ChibiExpression.auto ||
          mouthOverride != ChibiMouth.auto ||
          blink;
      if (hasCustomExpr) {
        final expr = _resolveExpressionSprites(false, blink);
        final double dx = direction == ChibiDirection.frontLeft315 ? -4.0 : 4.0;
        canvas.save();
        canvas.translate(dx, 32.0);
        _drawSprite(canvas, '12_head_face.png');
        if (expr.extraBlush) _drawSprite(canvas, '12m_cheek_blush_extra.png');
        _drawSprite(canvas, expr.mouth);
        _drawSprite(canvas, expr.eyes);
        _drawSprite(canvas, '18_hair_bangs.png');
        _drawSprite(canvas, expr.brows);
        canvas.restore();
      }
    }

    canvas.restore();
  }

  // ===========================================================================
  // 45° / 135° / 225° / 315° DIAGONAL 8-SIDED STANDING & LIVE EXPRESSION PAINTER
  // ===========================================================================
  void _paintDiagonal8Dir(Canvas canvas) {
    final a = _evalAnim();
    final squashX = 1.0 / math.sqrt(a.squashY);
    final bool isLeftFacing =
        direction == ChibiDirection.backLeft225 ||
        direction == ChibiDirection.frontLeft315;
    final double sgn = isLeftFacing ? -1.0 : 1.0;

    canvas.save();
    canvas.translate(500, 920 + a.bobY);
    canvas.scale(squashX, a.squashY);
    canvas.rotate(sgn * a.leanRad);
    canvas.translate(-500, -920);

    _drawSprite(canvas, 'stand_pose.png');

    // On 45° Front-R & 315° Front-L, preserve ALL live expressions, blinks & mouth combos!
    if (direction == ChibiDirection.frontRight45 ||
        direction == ChibiDirection.frontLeft315) {
      final bool hasCustomExpr = expressionOverride != ChibiExpression.auto ||
          mouthOverride != ChibiMouth.auto ||
          a.happyFace ||
          a.blink ||
          preset == SpineMeshPreset.dizzyWobble ||
          preset == SpineMeshPreset.sleepyNap ||
          preset == SpineMeshPreset.angryStomp ||
          preset == SpineMeshPreset.musicGroove;
      if (hasCustomExpr) {
        final expr = _resolveExpressionSprites(a.happyFace, a.blink);
        _drawSprite(canvas, '12_head_face.png');
        if (expr.extraBlush) _drawSprite(canvas, '12m_cheek_blush_extra.png');
        _drawSprite(canvas, expr.mouth);
        _drawSprite(canvas, expr.eyes);
        _drawSprite(canvas, '18_hair_bangs.png');
        _drawSprite(canvas, expr.brows);
      }
    }

    canvas.restore();
  }

  // ===========================================================================
  // 180° BACK VIEW PAINTER
  // ===========================================================================
  void _paintBack180(Canvas canvas) {
    final a = _evalAnim();
    final squashX = 1.0 / math.sqrt(a.squashY);

    canvas.save();
    canvas.translate(500, 920 + a.bobY);
    canvas.scale(squashX, a.squashY);
    canvas.rotate(a.leanRad);
    canvas.translate(-500, -920);

    _drawSprite(canvas, '04_hip_pelvis_under.png');

    final legL = SpineBone2(
      p0: const Offset(456, 742),
      p1: const Offset(456, 804),
      p2: const Offset(456, 892),
      angle0Rad: (a.hipNearDeg * 0.4) * _deg,
      angle1Rad: (-a.kneeNearDeg * 0.35) * _deg,
      bendRadius: 26.0,
    );
    _drawMesh(canvas, 'mesh_leg_l.png', legL, const Rect.fromLTRB(412, 710, 498, 914));
    final tipAL = legL.evalTip();
    _drawAttached(canvas, '05c_foot_l.png', legL.p2, tipAL.position, tipAL.angleRad);

    final legR = SpineBone2(
      p0: const Offset(544, 742),
      p1: const Offset(544, 804),
      p2: const Offset(544, 892),
      angle0Rad: (-a.hipFarDeg * 0.4) * _deg,
      angle1Rad: (a.kneeFarDeg * 0.35) * _deg,
      bendRadius: 26.0,
    );
    _drawMesh(canvas, 'mesh_leg_r.png', legR, const Rect.fromLTRB(502, 710, 588, 914));
    final tipAR = legR.evalTip();
    _drawAttached(canvas, '06c_foot_r.png', legR.p2, tipAR.position, tipAR.angleRad);

    _drawSprite(canvas, '10b_skirt_center.png');
    _drawRot(canvas, '10a_skirt_pleat_l.png', const Offset(456, 700), a.clothSwingDeg * 0.6 * _deg);
    _drawRot(canvas, '10c_skirt_pleat_r.png', const Offset(544, 700), -a.clothSwingDeg * 0.6 * _deg);
    _drawSprite(canvas, '07_shoulder_sockets_under.png');

    final bool crouchBack = preset == SpineMeshPreset.crouchCatch;
    final bool frontTuckBack = preset == SpineMeshPreset.stomachCarryBoth ||
        preset == SpineMeshPreset.stomachWalkCarry ||
        preset == SpineMeshPreset.stomachClean;
    double backReach = 0.0;
    if (crouchBack) {
      final k = t.clamp(0.0, 1.0);
      backReach = k < 0.44
          ? Curves.easeOutCubic.transform(k / 0.44)
          : (1.0 - Curves.easeInOutCubic.transform((k - 0.44) / 0.56));
    }
    // On 180° Back:
    // - While holding/pulling app down on her front (`frontTuckBack` or end of `crouchCatch`),
    //   BOTH arms tuck DOWN & INWARD behind her torso (-26°/-34° left, +26°/+34° right)
    //   so her hands & app rest cleanly on her front (occluded from behind, NEVER splaying out to her sides!).
    // - At top of mid-air catch (`backReach = 1.0`), both arms rotate cleanly upward (+122° / -122°).
    final double shL = crouchBack
        ? (-26.0 + 148.0 * backReach)
        : (frontTuckBack ? -26.0 : (-a.shFarDeg * 0.6));
    final double elL = crouchBack
        ? (-34.0 + 62.0 * backReach)
        : (frontTuckBack ? -34.0 : (-a.elFarDeg * 0.45));
    final armL = SpineBone2(
      p0: const Offset(416, 574),
      p1: const Offset(393, 602),
      p2: const Offset(356, 684),
      angle0Rad: shL * _deg,
      angle1Rad: elL * _deg,
      stretch0: 1.0 + (a.strFar - 1.0) * 0.4,
      stretch1: a.strFar + (crouchBack ? 0.12 * backReach : 0.0),
      bendRadius: 24.0,
    );
    final tipWL = armL.evalTip();
    _drawAttachedHand(canvas, '08', 'l', armL.p2, tipWL.position, tipWL.angleRad);
    _drawMesh(canvas, 'mesh_arm_l.png', armL, const Rect.fromLTRB(332, 532, 444, 704));

    final double shR = preset == SpineMeshPreset.stretchyWave
        ? (-122.0 + math.sin(t * 7.5) * 18.0)
        : (crouchBack
            ? (26.0 - 148.0 * backReach)
            : (frontTuckBack ? 26.0 : (a.shNearDeg * 0.6)));
    final double elR = preset == SpineMeshPreset.stretchyWave
        ? (-28.0 + math.sin(t * 7.5 - 0.5) * 20.0)
        : (crouchBack
            ? (34.0 - 62.0 * backReach)
            : (frontTuckBack ? 34.0 : (a.elNearDeg * 0.45)));
    final armR = SpineBone2(
      p0: const Offset(584, 574),
      p1: const Offset(607, 602),
      p2: const Offset(644, 684),
      angle0Rad: shR * _deg,
      angle1Rad: elR * _deg,
      stretch0: 1.0 + (a.strNear - 1.0) * 0.45,
      stretch1: a.strNear + (crouchBack ? 0.12 * backReach : 0.0),
      bendRadius: 24.0,
    );
    final tipWR = armR.evalTip();
    _drawAttachedHand(canvas, '09', 'r', armR.p2, tipWR.position, tipWR.angleRad);
    _drawMesh(canvas, 'mesh_arm_r.png', armR, const Rect.fromLTRB(556, 532, 668, 704));

    // TRUE 3D Z-ORDER: Neck plug sits cleanly BEHIND torso & lifted cream hood!
    _drawSprite(canvas, '12_head_face.png');
    _drawSprite(canvas, '11_torso_hoodie.png');

    canvas.save();
    canvas.translate(0, a.hoodLiftY);
    _drawSprite(canvas, '11d_cloth_hood_back.png');
    canvas.restore();

    canvas.save();
    canvas.translate(500, 504);
    canvas.rotate(a.headTiltRad);
    canvas.translate(-500, -504);
    _drawSprite(canvas, '14_headphones.png');
    _drawRot(canvas, '01_pigtail_l.png', const Offset(350, 488), a.clothSwingDeg * 0.9 * _deg);
    _drawRot(canvas, '02_pigtail_r.png', const Offset(652, 490), a.clothSwingDeg * 0.9 * _deg);
    _drawSprite(canvas, '03_hair_back.png');
    _drawRot(canvas, '15_ahoge.png', const Offset(516, 158), a.clothSwingDeg * 1.1 * _deg);
    canvas.restore();

    canvas.restore();
  }

  // ===========================================================================
  // GPU TRIANGULATED MESH RENDERER (Canvas.drawVertices + ImageShader!)
  // ===========================================================================
  void _drawMesh(Canvas canvas, String key, SpineBone2 bone, Rect bindBounds) {
    final img = images[key];
    if (img == null) return;
    _drawMeshImage(canvas, img, bone, bindBounds);
  }

  void _drawMeshImage(Canvas canvas, ui.Image img, SpineBone2 bone, Rect bindBounds) {
    const int gx = _gx;
    const int gy = _gy;
    final positions = _meshPositions;
    final key = (bindBounds, img.width, img.height);
    final (points, uvs) = _grids[key] ??=
        _buildGrid(bindBounds, key.$2, key.$3);
    final transform = bone.prepareTransform();
    var index = 0;
    for (final point in points) {
      final wp = transform(point);
      positions[index++] = wp.dx;
      positions[index++] = wp.dy;
    }

    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      textureCoordinates: uvs,
      indices: _gridIndices,
    );
    var shader = _shaderCache[img];
    if (shader == null) {
      shader = ui.ImageShader(img, TileMode.clamp, TileMode.clamp, _identity4);
      _shaderCache[img] = shader;
    }
    _meshPaint.shader = shader;
    try {
      canvas.drawVertices(vertices, ui.BlendMode.srcOver, _meshPaint);
    } finally {
      vertices.dispose();
    }

    if (showMeshOverlay) {
      final wirePaint = Paint()
        ..color = const Color(0x9900D2EB)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      for (int j = 0; j < gy; j++) {
        for (int i = 0; i < gx; i++) {
          final a = j * (gx + 1) + i;
          final b = a + 1;
          final c = a + (gx + 1);
          final d = c + 1;
          final pa = Offset(positions[a * 2], positions[a * 2 + 1]);
          final pb = Offset(positions[b * 2], positions[b * 2 + 1]);
          final pc = Offset(positions[c * 2], positions[c * 2 + 1]);
          final pd = Offset(positions[d * 2], positions[d * 2 + 1]);
          canvas.drawLine(pa, pb, wirePaint);
          canvas.drawLine(pb, pd, wirePaint);
          canvas.drawLine(pa, pd, wirePaint);
          canvas.drawLine(pa, pc, wirePaint);
        }
      }
      final bonePaint = Paint()
        ..color = const Color(0xFFF5C81E)
        ..strokeWidth = 4.2
        ..strokeCap = StrokeCap.round;
      final p0w = transform(bone.p0);
      final p1w = transform(bone.p1);
      final p2w = transform(bone.p2);
      canvas.drawLine(p0w, p1w, bonePaint);
      canvas.drawLine(p1w, p2w, bonePaint);
      final jointFill = Paint()..color = const Color(0xFFFF5A78);
      final jointRim = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      for (final j in [p0w, p1w, p2w]) {
        canvas.drawCircle(j, 7.0, jointFill);
        canvas.drawCircle(j, 7.0, jointRim);
      }
    }
  }

  void _drawSprite(Canvas canvas, String key) {
    final img = images[key];
    if (img == null) return;
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      const Rect.fromLTWH(0, 0, _master, _master),
      _spritePaint,
    );
  }

  void _drawRot(Canvas canvas, String key, Offset pivot, double rad) {
    canvas.save();
    canvas.translate(pivot.dx, pivot.dy);
    canvas.rotate(rad);
    canvas.translate(-pivot.dx, -pivot.dy);
    _drawSprite(canvas, key);
    canvas.restore();
  }

  void _drawAttached(Canvas canvas, String key, Offset bindTip, Offset worldTip, double angleRad) {
    canvas.save();
    canvas.translate(worldTip.dx, worldTip.dy);
    canvas.rotate(angleRad);
    canvas.translate(-bindTip.dx, -bindTip.dy);
    _drawSprite(canvas, key);
    canvas.restore();
  }

  void _drawAttachedHand(
    Canvas canvas,
    String pf,
    String sd,
    Offset bindWrist,
    Offset worldWrist,
    double angleRad,
  ) {
    canvas.save();
    canvas.translate(worldWrist.dx, worldWrist.dy);
    canvas.rotate(angleRad);
    canvas.translate(-bindWrist.dx, -bindWrist.dy);
    _drawSprite(canvas, '${pf}c_hand_${sd}_palm.png');
    _drawSprite(canvas, '${pf}g_hand_${sd}_finger_3.png');
    _drawSprite(canvas, '${pf}f_hand_${sd}_finger_2.png');
    _drawSprite(canvas, '${pf}e_hand_${sd}_finger_1.png');
    _drawSprite(canvas, '${pf}d_hand_${sd}_thumb.png');
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SpineMeshPainter oldDelegate) {
    return oldDelegate.fixedTime != fixedTime ||
        oldDelegate.clockNotifier != clockNotifier ||
        oldDelegate.direction != direction ||
        oldDelegate.preset != preset ||
        oldDelegate.showMeshOverlay != showMeshOverlay ||
        oldDelegate.expressionOverride != expressionOverride ||
        oldDelegate.mouthOverride != mouthOverride ||
        oldDelegate.showBuiltInWallButton != showBuiltInWallButton ||
        oldDelegate.layerPass != layerPass ||
        oldDelegate.images != images ||
        oldDelegate.allDirImages.length != allDirImages.length;
  }
}
