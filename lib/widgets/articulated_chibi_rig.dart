import 'dart:math' as math;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import '../models/chibi_state.dart';

/// High-FPS (60–120 FPS) Multi-Joint Hierarchical 2D Skeletal Rig for Melo (`v1.0`).
///
/// Renders all finalized zero-scar transparent Genshin-style body, hair, mouth,
/// eye, and **20 articulated multi-segment sub-limbs**:
/// - **Arms**: Upper Arm ("back arm") → Forearm ("front arm") → Wrist/Palm →
///   Articulated Thumb + 3 Individual Fingers per hand (zero-gap rounded sockets!)
/// - **Legs**: Upper Leg (thigh + circular knee cap) → Bottom Leg (shin + white
///   sock + ankle plug) → Articulated Foot / Sneaker per leg!
/// - **Live Animated Mouths**: 6 Genshin-style mouth layers (`:3`, `:D`, panic
///   shout, `'o'`, dizzy `~~~`, sleepy puff) with squash/stretch life
/// - **6-Zone Cartoon Hold Physics + Motion-Blur Smear Limbs**: holding by
///   left/right hand or leg keeps the grabbed multi-joint limb crisp & pinned
///   while EVERY loose flailing limb swaps to pure blurry multi-limb smears!
class ArticulatedChibiRig extends StatefulWidget {
  const ArticulatedChibiRig({
    super.key,
    required this.mood,
    this.holdZone = HoldZone.none,
    this.expressionOverride = ChibiExpression.auto,
    this.mouthOverride = ChibiMouth.auto,
    this.dragTilt = 0.0,
    required this.size,
    this.rigBasePath = 'assets/chibis/v1/rig',
    this.heldBetweenHandsProp,
  });

  final ChibiMood mood;
  final HoldZone holdZone;
  final ChibiExpression expressionOverride;
  final ChibiMouth mouthOverride;
  final double dragTilt;
  final double size;
  final String rigBasePath;

  /// Optional prop rendered directly BETWEEN Melo's holding right hand and her
  /// foreground sweeping left hand (so her sweeping hand physically brushes OVER
  /// the front surface of the caught app icon!).
  final Widget? heldBetweenHandsProp;

  /// Returns the exact local `(x, y)` anchor point inside `ChibiAvatar`'s
  /// bounding box (`boxW = 1.24 * size`, `boxH = 1.32 * size`) where the
  /// pinned/held limb sits during [ChibiMood.held] so grabbing a leg or hand
  /// locks THAT exact held limb directly beneath the user's finger!
  static Offset heldAnchorLocalOffset(
    HoldZone zone,
    double size, {
    required bool facingRight,
  }) {
    final (double rx, double ry) = switch (zone) {
      // Exact world-space ankle/foot after 180° flip + 1.00x scale (matches SpineMeshChibiRig 1:1!)
      HoldZone.leftLeg => (0.480, 0.138),
      HoldZone.rightLeg => (0.445, 0.127),
      // Exact world-space raised pinned hand after 35° tilt + 1.00x scale!
      HoldZone.leftHand => (0.456, 0.412),
      HoldZone.rightHand => (0.544, 0.412),
      HoldZone.head => (0.500, 0.268),
      HoldZone.torso || HoldZone.none => (0.500, 0.554),
    };
    final double mirroredRx = facingRight ? rx : (1.0 - rx);
    final double rigLeft = size * 0.12;
    final double rigTop = size * 0.32 - 4.0;
    return Offset(rigLeft + mirroredRx * size, rigTop + ry * size);
  }

  @override
  State<ArticulatedChibiRig> createState() => _ArticulatedChibiRigState();
}

class _ArticulatedChibiRigState extends State<ArticulatedChibiRig>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  double _elapsed = 0.0;
  double _moodElapsed = 0.0;

  // Smoothly blended live bone pose
  _ChibiPose _pose = _ChibiPose.rest();
  double _prevHeadAngle = 0.0;
  double _prevBodyBob = 0.0;

  // Secondary spring-damper states for hair & real cloth physics (skirt pleats + hoodie strings!)
  final _Spring1D _pigtailSpring = _Spring1D(stiffness: 115, damping: 11.5);
  final _Spring1D _sideHairSpring = _Spring1D(stiffness: 145, damping: 13.0);
  final _Spring1D _ahogeSpring = _Spring1D(stiffness: 170, damping: 10.5);
  final _Spring1D _bangsSpring = _Spring1D(stiffness: 190, damping: 15.0);
  final _Spring1D _skirtSpring = _Spring1D(stiffness: 160, damping: 13.5);
  final _Spring1D _skirtPleatLSpring = _Spring1D(stiffness: 135, damping: 10.5);
  final _Spring1D _skirtPleatRSpring = _Spring1D(stiffness: 135, damping: 10.5);
  final _Spring1D _stringLSpring = _Spring1D(stiffness: 94, damping: 8.2);
  final _Spring1D _stringRSpring = _Spring1D(stiffness: 104, damping: 8.6);

  // Exact normalized anatomical pivots inside the shared 1024x1024 master canvas
  static Alignment _pivot(double x, double y) =>
      Alignment((x / 512.0) - 1.0, (y / 512.0) - 1.0);

  static final Alignment _groundPivot = _pivot(500, 916);
  static final Alignment _centerPivot = _pivot(500, 518);
  static final Alignment _torsoPivot = _pivot(500, 640);
  static final Alignment _skirtPivot = _pivot(500, 696);
  static final Alignment _skirtPleatLPivot = _pivot(468, 706);
  static final Alignment _skirtPleatRPivot = _pivot(548, 706);
  static final Alignment _stringLPivot = _pivot(476, 545);
  static final Alignment _stringRPivot = _pivot(516, 545);
  static final Alignment _leftHipPivot = _pivot(456, 722);
  static final Alignment _leftKneePivot = _pivot(463, 788);
  static final Alignment _leftAnklePivot = _pivot(466, 886);
  static final Alignment _rightHipPivot = _pivot(544, 722);
  static final Alignment _rightKneePivot = _pivot(561, 788);
  static final Alignment _rightAnklePivot = _pivot(588, 886);

  static final Alignment _leftShoulderPivot = _pivot(440, 566);
  static final Alignment _leftElbowPivot = _pivot(418, 602);
  static final Alignment _leftWristPivot = _pivot(371, 684);
  static final Alignment _leftThumbPivot = _pivot(373, 700);
  static final Alignment _leftF1Pivot = _pivot(352, 688);
  static final Alignment _leftF2Pivot = _pivot(357, 694);
  static final Alignment _leftF3Pivot = _pivot(362, 700);

  static final Alignment _rightShoulderPivot = _pivot(578, 566);
  static final Alignment _rightElbowPivot = _pivot(600, 602);
  static final Alignment _rightWristPivot = _pivot(646, 684);
  static final Alignment _rightThumbPivot = _pivot(644, 700);
  static final Alignment _rightF1Pivot = _pivot(665, 688);
  static final Alignment _rightF2Pivot = _pivot(660, 694);
  static final Alignment _rightF3Pivot = _pivot(655, 700);
  static final Alignment _neckPivot = _pivot(498, 502);
  static final Alignment _pigtailLPivot = _pivot(368, 480);
  static final Alignment _pigtailRPivot = _pivot(664, 472);
  static final Alignment _ahogePivot = _pivot(494, 196);
  static final Alignment _sideHairLPivot = _pivot(352, 300);
  static final Alignment _sideHairRPivot = _pivot(636, 300);
  static final Alignment _bangsPivot = _pivot(498, 224);
  static final Alignment _mouthPivot = _pivot(497, 470);

  @override
  void initState() {
    super.initState();
    _pose = _computeTargetPose(0.0, 0.0);
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didUpdateWidget(covariant ArticulatedChibiRig oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mood != widget.mood || oldWidget.holdZone != widget.holdZone) {
      _moodElapsed = 0.0;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final dtRaw = _lastTick == Duration.zero
        ? 1.0 / 60.0
        : (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    final dt = dtRaw.clamp(0.001, 0.05);

    _elapsed += dt;
    _moodElapsed += dt;

    final target = _computeTargetPose(_elapsed, _moodElapsed);

    // Faster snap into cartoon panic / wave anticipation, silky-smooth settle into idle
    final blendRate = widget.mood == ChibiMood.held ? 14.0 : 10.5;
    final alpha = 1.0 - math.exp(-dt * blendRate);
    _pose = _ChibiPose.lerp(_pose, target, alpha);

    // Compute instantaneous head & body motion to drive real hair & skirt follow-through
    final headVel = (_pose.headAngle - _prevHeadAngle) / dt;
    final bobVel = (_pose.bodyBob - _prevBodyBob) / dt;
    _prevHeadAngle = _pose.headAngle;
    _prevBodyBob = _pose.bodyBob;

    final totalHeadAngle = _pose.bodyAngle + _pose.headAngle;
    final gravitySide = math.sin(totalHeadAngle);
    final invertedFactor =
        ((1.0 - math.cos(totalHeadAngle)) * 0.5).clamp(0.0, 1.0);
    final panicShake = widget.mood == ChibiMood.held
        ? math.sin(_elapsed * 22.0) * 0.09
        : 0.0;

    _pigtailSpring.step(
      dt,
      target:
          (-headVel * 0.065 - bobVel * 0.003 + gravitySide * 0.24 + panicShake)
              .clamp(-0.55, 0.55),
    );
    _sideHairSpring.step(
      dt,
      target: (-headVel * 0.045 + gravitySide * 0.16 + panicShake * 0.65)
          .clamp(-0.38, 0.38),
    );
    _ahogeSpring.step(
      dt,
      target:
          (-headVel * 0.09 - bobVel * 0.006 + gravitySide * 0.26 + panicShake * 1.1)
              .clamp(-0.62, 0.62),
    );
    _bangsSpring.step(
      dt,
      target: (-headVel * 0.025 + gravitySide * 0.07 + invertedFactor * 0.06)
          .clamp(-0.18, 0.18),
    );
    _skirtSpring.step(
      dt,
      target: (-_pose.bodyAngle * 0.12 +
              (_pose.legLAngle - _pose.legRAngle) * 0.12)
          .clamp(-0.24, 0.24),
    );

    // Real Cloth Physics!
    // 1. 3-panel pleated skirt wings react to leg kicks, upward air billow, & travelling wind wave!
    final windL = math.sin(_elapsed * 2.15) * 0.048 + math.sin(_elapsed * 3.7) * 0.018;
    final windR = math.sin(_elapsed * 2.15 - 0.85) * 0.048 + math.sin(_elapsed * 3.7 - 0.6) * 0.018;
    final airFlare = (-bobVel * 0.0022).clamp(0.0, 0.22) + invertedFactor * 0.19;
    final legPushL = math.max(0.0, _pose.legLAngle) * 0.36;
    final legPushR = math.max(0.0, -_pose.legRAngle) * 0.36;
    _skirtPleatLSpring.step(
      dt,
      target: (airFlare + legPushL + windL + panicShake * 0.9).clamp(-0.18, 0.34),
    );
    _skirtPleatRSpring.step(
      dt,
      target: (-airFlare - legPushR + windR - panicShake * 0.9).clamp(-0.34, 0.18),
    );

    // 2. Independent left & right hoodie drawstrings swing under true gravity + inertia + breeze!
    //    When held upside down by a leg, strings flop naturally toward her head (~±2.45 rad)!
    final rawStringGravity = -_pose.bodyAngle;
    final stringGravityL = invertedFactor > 0.65
        ? (_pose.bodyAngle >= 0 ? 2.42 : -2.42)
        : rawStringGravity.clamp(-0.82, 0.82);
    final stringGravityR = invertedFactor > 0.65
        ? (_pose.bodyAngle >= 0 ? -2.42 : 2.42)
        : rawStringGravity.clamp(-0.82, 0.82);
    final stringInertia = (-headVel * 0.08 - bobVel * 0.004).clamp(-0.36, 0.36);
    _stringLSpring.step(
      dt,
      target: (stringGravityL + stringInertia + windL * 2.1 + panicShake * 2.2)
          .clamp(-2.65, 2.65),
    );
    _stringRSpring.step(
      dt,
      target: (stringGravityR + stringInertia * 0.92 + windR * 2.3 - panicShake * 1.9)
          .clamp(-2.65, 2.65),
    );

    if (mounted) {
      setState(() {});
    }
  }

  /// Long, multi-beat living choreography for every mood & all 6 hold zones.
  _ChibiPose _computeTargetPose(double t, double mt) {
    final s = widget.size;
    final mood = widget.mood;
    final zone = widget.holdZone == HoldZone.none ? HoldZone.torso : widget.holdZone;

    switch (mood) {
      // ================================================================
      // 1. STANDING NORMAL IDLE — Rich 8.4-second living breathing cycle
      // ================================================================
      case ChibiMood.idle:
        final cycle = t % 8.4;
        // Slow organic breathing (~3.6s period)
        final breath = math.sin(t * (2 * math.pi / 3.6));
        final breathMicro = math.sin(t * (2 * math.pi / 1.8) + 0.6) * 0.25;
        // Gentle curious head tilt + occasional subtle weight shift
        double headTilt = math.sin(t * 0.75) * 0.045;
        double bodyShiftLean = math.sin(t * 0.52) * 0.016;
        double armSwingL = math.sin(t * 1.75) * 0.032;
        double armSwingR = -math.sin(t * 1.75 + 0.25) * 0.032;
        double humBounce = 0.0;
        double ahogePlay = math.sin(t * 2.1) * 0.07;

        // Beat A (4.4s–5.9s): Tiny cheerful 2-beat hum micro-bounce!
        if (cycle >= 4.4 && cycle < 5.9) {
          final k = (cycle - 4.4) / 1.5;
          final env = math.sin(k * math.pi);
          humBounce = -math.sin(k * math.pi * 4).abs() * (s * 0.014) * env;
          headTilt += math.sin(k * math.pi * 2) * 0.065 * env;
          armSwingL += math.sin(k * math.pi * 2) * 0.055 * env;
          armSwingR -= math.sin(k * math.pi * 2) * 0.055 * env;
          ahogePlay += math.sin(k * math.pi * 4) * 0.16 * env;
        }
        // Gentle ambient hair breeze (asymmetric frequencies so it feels alive!)
        final breeze = math.sin(t * 1.35) * 0.045 + math.sin(t * 2.4) * 0.02;

        return _ChibiPose(
          bodyAngle: bodyShiftLean,
          bodyBob: breath * 1.4 + humBounce,
          torsoScaleY: 1.0 + (breath + breathMicro * 0.3) * 0.014,
          armLAngle: armSwingL,
          elbowLAngle: -0.05 + math.sin(t * 1.75 - 0.5) * 0.045,
          wristLAngle: math.sin(t * 1.75 - 0.9) * 0.06,
          fingerSpreadL: 0.08 + breath * 0.07,
          armRAngle: armSwingR,
          elbowRAngle: 0.05 - math.sin(t * 1.75 - 0.25) * 0.045,
          wristRAngle: -math.sin(t * 1.75 - 0.65) * 0.06,
          fingerSpreadR: 0.08 + breath * 0.07,
          headAngle: headTilt,
          pigtailLBase: breeze * 1.2,
          pigtailRBase: -breeze * 1.1,
          sideHairLBase: breeze * 0.55,
          sideHairRBase: -breeze * 0.55,
          ahogeBase: ahogePlay,
          bangsBase: breeze * 0.28,
          useCenterPivot: 0.0,
        );

      // ================================================================
      // 2. WAVING HAND (HAND ON FRONT!) — Smooth 4.2-second 4-wave greeting
      // ================================================================
      case ChibiMood.waving:
        final wCycle = mt % 4.2;
        double waveLift = 0.0; // 0 = relaxed idle, 1 = raised high in front
        double waveOsc = 0.0;
        double bob = 0.0;
        double lean = 0.0;
        double headTilt = 0.0;
        double rightArm = 0.0;
        double happyBlend = 0.0;

        if (wCycle < 0.50) {
          // Beat 1: Cute anticipation squash -> smooth ease-out-back raise up IN FRONT beside her cheek!
          final k = wCycle / 0.50;
          final ease = Curves.easeOutBack.transform(k).clamp(0.0, 1.12);
          waveLift = ease;
          bob = math.sin(k * math.pi) * (s * 0.022) - ease * (s * 0.015);
          lean = -0.045 * ease;
          headTilt = -0.14 * ease;
          rightArm = -0.22 * ease;
          happyBlend = k;
        } else if (wCycle < 3.15) {
          // Beat 2: 4 silky, joyful waves IN FRONT right beside her cheek (never blocking her eye!)
          final k = (wCycle - 0.50) / 2.65;
          waveLift = 1.0;
          waveOsc = math.sin(k * math.pi * 8.0) * 0.27; // +88° <-> +118° crisp open-face wave!
          bob = -math.sin(k * math.pi * 8.0).abs() * (s * 0.022) - (s * 0.010);
          lean = -0.045 + math.sin(k * math.pi * 4.0) * 0.038;
          headTilt = -0.15 + math.sin(k * math.pi * 4.0) * 0.065;
          rightArm = -0.22 - math.sin(k * math.pi * 4.0) * 0.09;
          happyBlend = 1.0;
        } else if (wCycle < 3.75) {
          // Beat 3: Graceful ease-in-out lower back to relaxed normal idle
          final k = (wCycle - 3.15) / 0.60;
          final ease = 1.0 - Curves.easeInOutCubic.transform(k);
          waveLift = ease;
          bob = -ease * (s * 0.012);
          lean = -0.045 * ease;
          headTilt = -0.14 * ease;
          rightArm = -0.22 * ease;
          happyBlend = ease;
        } else {
          // Beat 4: Short gentle breathing pause before next cheerful wave
          final k = (wCycle - 3.75) / 0.45;
          bob = math.sin(k * math.pi) * 1.4;
          headTilt = math.sin(k * math.pi) * 0.025;
        }

        // Natural multi-joint wave: upper arm lifts smoothly (+68°), bent elbow & flicked wrist
        // wave joyfully beside her cheek (+45°..+72° elbow, ±18° delayed wrist, spread open fingers!)
        final leftShoulderRad = waveLift * 1.18 + waveOsc * 0.35;
        final leftElbowRad = waveLift * 0.92 + waveOsc * 0.92;
        final leftWristRad = waveLift * 0.22 + math.sin(mt * 9.5 - 0.65) * 0.28 * waveLift;

        return _ChibiPose(
          bodyAngle: lean,
          bodyBob: bob,
          torsoScaleY: 1.0 + math.sin(t * 3.4) * 0.015,
          legLAngle: -lean * 0.55,
          kneeLAngle: (waveLift * 0.08).clamp(0.0, 0.14),
          ankleLAngle: -(waveLift * 0.08).clamp(0.0, 0.14),
          legRAngle: lean * 0.55,
          kneeRAngle: (waveLift * 0.08).clamp(0.0, 0.14),
          ankleRAngle: -(waveLift * 0.08).clamp(0.0, 0.14),
          armLAngle: leftShoulderRad,
          elbowLAngle: leftElbowRad,
          wristLAngle: leftWristRad,
          fingerSpreadL: waveLift * (0.78 + math.sin(mt * 12.0) * 0.18),
          armRAngle: rightArm,
          elbowRAngle: -0.32 * waveLift,
          wristRAngle: -0.14 * waveLift,
          fingerSpreadR: 0.22 * waveLift,
          headAngle: headTilt,
          pigtailLBase: 0.14 * waveLift + waveOsc * 0.35,
          pigtailRBase: -0.14 * waveLift + waveOsc * 0.30,
          sideHairLBase: 0.08 * waveLift + waveOsc * 0.18,
          sideHairRBase: -0.07 * waveLift + waveOsc * 0.14,
          ahogeBase: 0.22 * waveLift + waveOsc * 0.55,
          bangsBase: waveOsc * 0.12,
          armLInFront: (leftShoulderRad + leftElbowRad * 0.5) > 0.72,
          forceHappyEyes: happyBlend > 0.35,
          useCenterPivot: 0.0,
        );

      // ================================================================
      // 3. HELD BY BODY PART — 6-ZONE CARTOON PHYSICS + BLURRY SMEAR LIMBS!
      //    Grabbed/pinned limb stays CRISP & SOLID; every loose limb swaps
      //    to blurry fast multi-limb cartoon smears (no sharp loose limbs!).
      // ================================================================
      case ChibiMood.held:
        final dragSwing = widget.dragTilt.clamp(-0.48, 0.48);
        // Ultra-fast cartoon flail oscillators for blurry multi-limb motion!
        final fastLeg = math.sin(t * 23.0);
        final fastArm = math.sin(t * 21.0);
        final fastArmAlt = math.cos(t * 21.0);
        final panicWiggle = math.sin(t * 19.0) * 0.045;

        switch (zone) {
          case HoldZone.leftHand:
            // Pinned by LEFT HAND (CRISP & SOLID) stretched UP clear of her face;
            // RIGHT ARM + BOTH LEGS become blurry hyper-speed cartoon multi-limbs!
            final bodyAng = 0.62 + dragSwing * 0.65 + panicWiggle;
            return _ChibiPose(
              bodyAngle: bodyAng,
              bodyOffsetX: s * 0.06,
              bodyOffsetY: s * 0.04,
              bodyBob: math.sin(t * 14.0) * 2.2,
              skirtAngle: fastLeg * 0.14,
              // Outward-biased rapid kick sweep (blur sprite already spans ±34°, hips stay tucked!)
              legLAngle: 0.22 + fastLeg * 0.30,
              legRAngle: -0.22 - fastLeg * 0.30,
              legLLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.026),
              legRLift: math.max(0.0, -math.cos(t * 23.0)) * (s * 0.026),
              // Pinned left arm stays crisp & stretched UP beside her ear (face 100% clear!)
              armLAngle: (2.48 - bodyAng * 0.92).clamp(1.55, 2.05),
              // Loose right arm blurs wildly beside her torso!
              armRAngle: -0.78 + fastArm * 0.42,
              headAngle: -0.14 + math.sin(t * 13.0) * 0.08,
              pigtailLBase: 0.34 + fastArm * 0.18,
              pigtailRBase: -0.24 + fastArm * 0.22,
              sideHairLBase: 0.16 + fastArm * 0.09,
              sideHairRBase: -0.14 + fastArm * 0.10,
              ahogeBase: -0.28 + fastArmAlt * 0.25,
              armLInFront: true,
              blurArmL: false,
              blurArmR: true,
              blurLegL: true,
              blurLegR: true,
              useCenterPivot: 1.0,
            );

          case HoldZone.rightHand:
            // Pinned by RIGHT HAND (CRISP & SOLID) -> exact mirrored cartoon panic!
            final bodyAng = -0.62 + dragSwing * 0.65 - panicWiggle;
            return _ChibiPose(
              bodyAngle: bodyAng,
              bodyOffsetX: -s * 0.06,
              bodyOffsetY: s * 0.04,
              bodyBob: math.sin(t * 14.0) * 2.2,
              skirtAngle: -fastLeg * 0.14,
              legLAngle: 0.22 + fastLeg * 0.30,
              legRAngle: -0.22 - fastLeg * 0.30,
              legLLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.026),
              legRLift: math.max(0.0, -math.cos(t * 23.0)) * (s * 0.026),
              // Loose left arm blurs wildly!
              armLAngle: 0.78 + fastArm * 0.42,
              // Pinned right arm stays crisp & stretched UP beside her ear!
              armRAngle: (-2.48 - bodyAng * 0.92).clamp(-2.05, -1.55),
              headAngle: 0.14 + math.sin(t * 13.0) * 0.08,
              pigtailLBase: 0.24 + fastArm * 0.22,
              pigtailRBase: -0.34 + fastArm * 0.18,
              sideHairLBase: 0.14 + fastArm * 0.10,
              sideHairRBase: -0.16 + fastArm * 0.09,
              ahogeBase: 0.28 + fastArmAlt * 0.25,
              armRInFront: true,
              blurArmL: true,
              blurArmR: false,
              blurLegL: true,
              blurLegR: true,
              useCenterPivot: 1.0,
            );

          case HoldZone.leftLeg:
            // HELD BY LEFT LEG (CRISP & SOLID) -> FULL UPSIDE DOWN!
            // FREE RIGHT LEG + BOTH ARMS become fast blurry multi-limb cartoon smears!
            final bodyAng = math.pi - 0.14 + dragSwing * 0.72 + panicWiggle;
            return _ChibiPose(
              bodyAngle: bodyAng,
              bodyOffsetX: s * 0.02,
              bodyOffsetY: -s * 0.02,
              bodyBob: math.sin(t * 15.0) * 2.0,
              skirtAngle: fastLeg * 0.12,
              // Left leg pinned straight up under finger (CRISP!)
              legLAngle: -0.08 - dragSwing * 0.20,
              // Loose right leg blurs wide & fast!
              legRAngle: -0.44 + fastLeg * 0.28,
              legRLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.028),
              // Both loose arms blur wildly beside her upside-down head!
              armLAngle: 1.18 + fastArm * 0.38,
              armRAngle: -1.18 + fastArmAlt * 0.38,
              headAngle: math.sin(t * 14.0) * 0.12,
              pigtailLBase: 0.52 + fastArm * 0.20,
              pigtailRBase: -0.52 + fastArmAlt * 0.20,
              sideHairLBase: 0.28 + fastArm * 0.11,
              sideHairRBase: -0.28 + fastArmAlt * 0.11,
              bangsBase: math.sin(t * 15.0) * 0.08,
              ahogeBase: fastArm * 0.42,
              blurArmL: true,
              blurArmR: true,
              blurLegL: false,
              blurLegR: true,
              useCenterPivot: 1.0,
            );

          case HoldZone.rightLeg:
            // HELD BY RIGHT LEG (CRISP & SOLID) -> FULL UPSIDE DOWN (exact mirror)!
            final bodyAng = -math.pi + 0.14 + dragSwing * 0.72 - panicWiggle;
            return _ChibiPose(
              bodyAngle: bodyAng,
              bodyOffsetX: -s * 0.02,
              bodyOffsetY: -s * 0.02,
              bodyBob: math.sin(t * 15.0) * 2.0,
              skirtAngle: -fastLeg * 0.12,
              // Loose left leg blurs wide & fast!
              legLAngle: 0.44 + fastLeg * 0.28,
              legLLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.028),
              // Right leg pinned straight up under finger (CRISP!)
              legRAngle: 0.08 - dragSwing * 0.20,
              // Both loose arms blur wildly!
              armLAngle: 1.18 + fastArm * 0.38,
              armRAngle: -1.18 + fastArmAlt * 0.38,
              headAngle: math.sin(t * 14.0) * 0.12,
              pigtailLBase: 0.52 + fastArm * 0.20,
              pigtailRBase: -0.52 + fastArmAlt * 0.20,
              sideHairLBase: 0.28 + fastArm * 0.11,
              sideHairRBase: -0.28 + fastArmAlt * 0.11,
              bangsBase: math.sin(t * 15.0) * 0.08,
              ahogeBase: fastArm * 0.42,
              blurArmL: true,
              blurArmR: true,
              blurLegL: true,
              blurLegR: false,
              useCenterPivot: 1.0,
            );

          case HoldZone.head:
            // Held by crown/ears -> ALL 4 loose limbs become fast blurry cartoon smears!
            return _ChibiPose(
              bodyAngle: dragSwing * 0.85 + math.sin(t * 7.0) * 0.06,
              bodyBob: -s * 0.02 + math.sin(t * 13.0) * 1.8,
              torsoScaleY: 1.03,
              skirtAngle: fastLeg * 0.11,
              legLAngle: 0.16 + fastLeg * 0.30,
              legRAngle: -0.16 - fastLeg * 0.30,
              legLLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.024),
              legRLift: math.max(0.0, -math.cos(t * 23.0)) * (s * 0.024),
              armLAngle: 0.96 + fastArm * 0.38,
              armRAngle: -0.96 - fastArm * 0.38,
              headAngle: -dragSwing * 0.35,
              pigtailLBase: 0.26 + fastArm * 0.15,
              pigtailRBase: -0.26 - fastArm * 0.15,
              sideHairLBase: 0.12 + fastArm * 0.07,
              sideHairRBase: -0.12 - fastArm * 0.07,
              ahogeBase: fastArmAlt * 0.24,
              blurArmL: true,
              blurArmR: true,
              blurLegL: true,
              blurLegR: true,
              useCenterPivot: 1.0,
            );

          case HoldZone.torso:
          case HoldZone.none:
            // Held by hoodie -> ALL 4 loose limbs become fast blurry cartoon smears!
            return _ChibiPose(
              bodyAngle: dragSwing * 0.80 + panicWiggle,
              bodyBob: -s * 0.02 + math.sin(t * 14.0) * 2.0,
              skirtAngle: fastLeg * 0.12,
              legLAngle: 0.18 + fastLeg * 0.30,
              legRAngle: -0.18 - fastLeg * 0.30,
              legLLift: math.max(0.0, math.cos(t * 23.0)) * (s * 0.026),
              legRLift: math.max(0.0, -math.cos(t * 23.0)) * (s * 0.026),
              armLAngle: 0.92 + fastArm * 0.38,
              armRAngle: -0.92 + fastArmAlt * 0.38,
              headAngle: dragSwing * 0.38 + math.sin(t * 12.0) * 0.09,
              pigtailLBase: 0.22 + fastArm * 0.16,
              pigtailRBase: -0.22 + fastArmAlt * 0.16,
              sideHairLBase: 0.10 + fastArm * 0.07,
              sideHairRBase: -0.10 + fastArmAlt * 0.07,
              ahogeBase: fastArm * 0.26,
              blurArmL: true,
              blurArmR: true,
              blurLegL: true,
              blurLegR: true,
              useCenterPivot: 1.0,
            );
        }

      // ================================================================
      // 4. SMOOTH GROUNDED WALKING & RUNNING WITH REAL KNEES, ANKLES & ELBOWS!
      // ================================================================
      case ChibiMood.walking:
        final w = t * 5.6;
        final stride = math.sin(w);
        final liftL = math.max(0.0, math.cos(w));
        final liftR = math.max(0.0, -math.cos(w));
        return _ChibiPose(
          bodyAngle: 0.045 + math.sin(w) * 0.02,
          bodyBob: -math.sin(w * 2).abs() * (s * 0.030),
          skirtAngle: stride * 0.07,
          legLAngle: stride * 0.38,
          kneeLAngle: 0.08 + liftL * 0.44,
          ankleLAngle: -stride * 0.24 - liftL * 0.14,
          legRAngle: -stride * 0.38,
          kneeRAngle: 0.08 + liftR * 0.44,
          ankleRAngle: stride * 0.24 - liftR * 0.14,
          legLLift: liftL * (s * 0.026),
          legRLift: liftR * (s * 0.026),
          armLAngle: -stride * 0.34,
          elbowLAngle: -0.22 + math.sin(w - 0.55) * 0.24,
          wristLAngle: math.sin(w - 1.0) * 0.14,
          fingerSpreadL: 0.10,
          armRAngle: stride * 0.34,
          elbowRAngle: 0.22 - math.sin(w - 0.55) * 0.24,
          wristRAngle: -math.sin(w - 1.0) * 0.14,
          fingerSpreadR: 0.10,
          headAngle: math.sin(w) * 0.045,
          pigtailLBase: 0.08 + math.sin(w - 0.5) * 0.14,
          pigtailRBase: -0.08 + math.sin(w - 0.5) * 0.14,
          sideHairLBase: math.sin(w - 0.4) * 0.06,
          sideHairRBase: math.sin(w - 0.4) * 0.06,
          ahogeBase: math.sin(w * 2 - 0.6) * 0.18,
          useCenterPivot: 0.0,
        );

      case ChibiMood.running:
        final r = t * 9.2;
        final stride = math.sin(r);
        final liftL = math.max(0.0, math.cos(r));
        final liftR = math.max(0.0, -math.cos(r));
        return _ChibiPose(
          bodyAngle: 0.105 + math.sin(r) * 0.03,
          bodyBob: -math.sin(r * 2).abs() * (s * 0.052),
          skirtAngle: stride * 0.11,
          legLAngle: stride * 0.50,
          kneeLAngle: 0.16 + liftL * 0.72,
          ankleLAngle: -stride * 0.30 + liftL * 0.22,
          legRAngle: -stride * 0.50,
          kneeRAngle: 0.16 + liftR * 0.72,
          ankleRAngle: stride * 0.30 + liftR * 0.22,
          legLLift: liftL * (s * 0.044),
          legRLift: liftR * (s * 0.044),
          armLAngle: -stride * 0.46,
          elbowLAngle: 0.54 + math.sin(r - 0.5) * 0.36,
          wristLAngle: math.sin(r - 0.9) * 0.22,
          fingerSpreadL: 0.35,
          armRAngle: stride * 0.46,
          elbowRAngle: -0.54 - math.sin(r - 0.5) * 0.36,
          wristRAngle: -math.sin(r - 0.9) * 0.22,
          fingerSpreadR: 0.35,
          headAngle: 0.045 + math.sin(r) * 0.06,
          pigtailLBase: 0.22 + math.sin(r - 0.5) * 0.24,
          pigtailRBase: -0.22 + math.sin(r - 0.5) * 0.24,
          sideHairLBase: 0.10 + math.sin(r - 0.4) * 0.11,
          sideHairRBase: -0.10 + math.sin(r - 0.4) * 0.11,
          ahogeBase: -0.18 + math.sin(r * 2 - 0.6) * 0.28,
          useCenterPivot: 0.0,
        );

      // ================================================================
      // 5. COZY SITTING IDLE (9.6s) & LAYING-BACK LOUNGING IDLE (10.5s)!
      // ================================================================
      case ChibiMood.sitting:
        final sitCycle = t % 9.6;
        final kick = math.sin(t * 2.8);
        final isWinkBeat = sitCycle >= 3.2 && sitCycle < 5.2;
        final isYawnBeat = sitCycle >= 7.4 && sitCycle < 9.2;
        final yawnStretch = isYawnBeat
            ? math.sin(((sitCycle - 7.4) / 1.8) * math.pi)
            : 0.0;
        final winkKick = isWinkBeat ? math.sin(t * 7.5) * 0.14 : 0.0;

        return _ChibiPose(
          bodyAngle: math.sin(t * 1.0) * 0.035 - yawnStretch * 0.08,
          bodyBob: s * 0.072 + math.sin(t * 1.8) * 1.3 - yawnStretch * 2.4,
          torsoScaleY: 1.0 + math.sin(t * 1.8) * 0.014 + yawnStretch * 0.024,
          legLAngle: -0.22 + kick * 0.14 + winkKick,
          kneeLAngle: 0.58 + math.sin(t * 2.8 - 0.4) * 0.18 + yawnStretch * 0.12,
          ankleLAngle: 0.34 + math.sin(t * 2.8 - 0.8) * 0.16 + yawnStretch * 0.18,
          legRAngle: 0.22 - kick * 0.14 - winkKick,
          kneeRAngle: -0.58 - math.sin(t * 2.8 - 0.4) * 0.18 - yawnStretch * 0.12,
          ankleRAngle: -0.34 - math.sin(t * 2.8 - 0.8) * 0.16 - yawnStretch * 0.18,
          armLAngle: -0.10 + math.sin(t * 1.8) * 0.04 + yawnStretch * 0.34,
          elbowLAngle: -0.36 + yawnStretch * 0.38,
          wristLAngle: 0.18 + yawnStretch * 0.16,
          fingerSpreadL: 0.20 + yawnStretch * 0.45,
          armRAngle: 0.10 - math.sin(t * 1.8) * 0.04 - yawnStretch * 0.34,
          elbowRAngle: 0.36 - yawnStretch * 0.38,
          wristRAngle: -0.18 - yawnStretch * 0.16,
          fingerSpreadR: 0.20 + yawnStretch * 0.45,
          headAngle: math.sin(t * 1.1) * 0.065 + (isWinkBeat ? -0.10 : 0.0) - yawnStretch * 0.10,
          pigtailLBase: math.sin(t * 1.1 - 0.4) * 0.08 + (isWinkBeat ? 0.10 : 0.0),
          pigtailRBase: -math.sin(t * 1.1 - 0.4) * 0.08 - (isWinkBeat ? 0.10 : 0.0),
          ahogeBase: math.sin(t * 2.0) * 0.10 + (isWinkBeat ? 0.20 : 0.0),
          useCenterPivot: 0.0,
        );

      case ChibiMood.lounging:
        // Cozy 10.5s Laying-Back Relaxing Idle!
        // Pivots cleanly around body center so she stays 100% centered right over her
        // cozy pillow: reclines -42° propped back on her left hand, right arm resting
        // lazily on her lap / wiggling fingers, left leg stretched forward & right knee
        // casually propped up tapping her sneaker!
        final lCycle = t % 10.5;
        final breath = math.sin(t * 1.7);
        final chillBob = math.sin(t * 2.6);
        final isYawnBeat = lCycle >= 3.4 && lCycle < 5.4;
        final isWinkBeat = lCycle >= 5.6 && lCycle < 7.9;
        final stretch = isYawnBeat
            ? math.sin(((lCycle - 3.4) / 2.0) * math.pi)
            : 0.0;

        return _ChibiPose(
          bodyAngle: -0.72 - stretch * 0.08 + breath * 0.022,
          bodyOffsetX: s * 0.02,
          bodyOffsetY: s * 0.13,
          bodyBob: breath * 1.5,
          torsoScaleY: 1.0 + breath * 0.018 + stretch * 0.022,
          skirtAngle: -0.14 + breath * 0.03,
          // Left leg stretched casually forward along the floor/pillow; right knee propped up tapping!
          legLAngle: -0.76 + breath * 0.03,
          kneeLAngle: 0.24 - stretch * 0.14,
          ankleLAngle: 0.34 + stretch * 0.22 + math.sin(t * 2.6) * 0.10,
          legRAngle: -0.46 + chillBob * 0.08,
          kneeRAngle: 0.78 + chillBob * 0.16 - stretch * 0.24,
          ankleRAngle: 0.24 + math.sin(t * 2.6 - 0.6) * 0.20 + stretch * 0.18,
          // Left arm reaches cleanly DOWN behind her onto the pillow propping her weight!
          armLAngle: 0.42 + breath * 0.03,
          elbowLAngle: 0.16,
          wristLAngle: -0.52,
          fingerSpreadL: 0.28,
          // Right arm rests lazily over her lap / stretches joyfully during yawn!
          armRAngle: -0.34 - stretch * 0.46 + math.sin(t * 1.9) * 0.06,
          elbowRAngle: -0.52 - stretch * 0.28 + math.sin(t * 2.6) * 0.12,
          wristRAngle: 0.22 + math.sin(t * 3.8) * 0.16,
          fingerSpreadR: 0.28 + (isWinkBeat ? 0.45 : 0.0) + stretch * 0.45,
          // Head tilts comfortably forward so she looks warmly right at you!
          headAngle: 0.50 + math.sin(t * 1.2) * 0.05 + (isWinkBeat ? 0.08 : 0.0) - stretch * 0.08,
          // Hair drapes softly back with reclining gravity!
          pigtailLBase: 0.40 + breath * 0.05,
          pigtailRBase: 0.32 + breath * 0.04,
          sideHairLBase: 0.18,
          sideHairRBase: 0.14,
          ahogeBase: 0.24 + math.sin(t * 2.2) * 0.10,
          armRInFront: true,
          useCenterPivot: 1.0,
        );

      case ChibiMood.sleepy:
        final snore = math.sin(t * 1.5);
        return _ChibiPose(
          bodyBob: s * 0.078 + snore * 1.8,
          torsoScaleY: 1.0 + snore * 0.022,
          legLAngle: -0.18,
          kneeLAngle: 0.48,
          ankleLAngle: 0.30,
          legRAngle: 0.18,
          kneeRAngle: -0.48,
          ankleRAngle: -0.30,
          armLAngle: -0.14,
          elbowLAngle: -0.32,
          wristLAngle: 0.16,
          fingerSpreadL: -0.15,
          armRAngle: 0.14,
          elbowRAngle: 0.32,
          wristRAngle: -0.16,
          fingerSpreadR: -0.15,
          headAngle: -0.16 + math.sin(t * 1.5 - 0.3) * 0.055,
          pigtailLBase: -0.08,
          pigtailRBase: 0.06,
          ahogeBase: -0.15 + snore * 0.05,
          useCenterPivot: 0.0,
        );

      case ChibiMood.falling:
        final flail = math.sin(t * 13.0);
        return _ChibiPose(
          bodyBob: -s * 0.02,
          legLAngle: 0.22 + flail * 0.20,
          kneeLAngle: 0.34 - flail * 0.22,
          ankleLAngle: 0.28,
          legRAngle: -0.22 - flail * 0.20,
          kneeRAngle: -0.34 + flail * 0.22,
          ankleRAngle: -0.28,
          armLAngle: 0.84 + flail * 0.22,
          elbowLAngle: 0.42 + flail * 0.28,
          wristLAngle: flail * 0.32,
          fingerSpreadL: 0.90,
          armRAngle: -0.84 - flail * 0.22,
          elbowRAngle: -0.42 - flail * 0.28,
          wristRAngle: -flail * 0.32,
          fingerSpreadR: 0.90,
          headAngle: flail * 0.07,
          pigtailLBase: 0.36,
          pigtailRBase: -0.36,
          sideHairLBase: 0.22,
          sideHairRBase: -0.22,
          ahogeBase: -0.34,
          useCenterPivot: 1.0,
        );

      case ChibiMood.hopping:
        final h = t * 5.8;
        final air = math.sin(h).abs();
        return _ChibiPose(
          bodyBob: -air * (s * 0.082),
          legLAngle: math.sin(h) * 0.20,
          kneeLAngle: air * 0.48,
          ankleLAngle: air * 0.34,
          legRAngle: -math.sin(h) * 0.20,
          kneeRAngle: -air * 0.48,
          ankleRAngle: -air * 0.34,
          armLAngle: 0.56 + math.sin(h) * 0.22,
          elbowLAngle: 0.36 + air * 0.28,
          wristLAngle: air * 0.20,
          fingerSpreadL: 0.65,
          armRAngle: -0.56 - math.sin(h) * 0.22,
          elbowRAngle: -0.36 - air * 0.28,
          wristRAngle: -air * 0.20,
          fingerSpreadR: 0.65,
          headAngle: math.sin(h) * 0.09,
          pigtailLBase: 0.28 + math.sin(h - 0.5) * 0.22,
          pigtailRBase: -0.28 - math.sin(h - 0.5) * 0.22,
          sideHairLBase: 0.16,
          sideHairRBase: -0.16,
          ahogeBase: -0.26 + math.sin(h - 0.4) * 0.24,
          armLInFront: true,
          armRInFront: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.happy:
        final h = t * 5.2;
        final air = math.sin(h).abs();
        return _ChibiPose(
          bodyBob: -air * (s * 0.055),
          legLAngle: math.sin(h) * 0.12,
          kneeLAngle: air * 0.24,
          ankleLAngle: air * 0.18,
          legRAngle: -math.sin(h) * 0.12,
          kneeRAngle: -air * 0.24,
          ankleRAngle: -air * 0.18,
          armLAngle: math.sin(h * 2) * 0.14,
          armRAngle: -0.32 - math.sin(h) * 0.16,
          elbowRAngle: -0.34 - air * 0.22,
          wristRAngle: -0.18,
          fingerSpreadR: 0.65,
          headAngle: math.sin(h) * 0.085,
          pigtailLBase: 0.18 + math.sin(h - 0.5) * 0.16,
          pigtailRBase: -0.18 - math.sin(h - 0.5) * 0.16,
          ahogeBase: math.sin(h * 2) * 0.22,
          useThumbsUp: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.musicChill:
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
        final speed = mood == ChibiMood.musicHype
            ? 8.5
            : (mood == ChibiMood.musicUpbeat ? 5.6 : 3.2);
        final m = t * speed;
        final bounce = mood == ChibiMood.musicChill
            ? 0.022
            : (mood == ChibiMood.musicHype ? 0.062 : 0.044);
        final sway = mood == ChibiMood.musicHype ? 0.095 : 0.052;
        final beatPop = math.sin(m * 2).abs();
        return _ChibiPose(
          bodyAngle: math.sin(m) * sway,
          bodyBob: -beatPop * (s * bounce),
          skirtAngle: math.sin(m - 0.3) * sway * 1.4,
          kneeLAngle: beatPop * 0.22,
          ankleLAngle: -beatPop * 0.20,
          kneeRAngle: -beatPop * 0.22,
          ankleRAngle: beatPop * 0.20,
          legLLift: math.max(0.0, math.sin(m)) * (s * 0.022),
          legRLift: math.max(0.0, -math.sin(m)) * (s * 0.022),
          armLAngle: 0.34 + math.sin(m) * 0.28,
          elbowLAngle: 0.44 + math.sin(m - 0.5) * 0.34,
          wristLAngle: math.sin(m - 0.9) * 0.26,
          fingerSpreadL: 0.45 + beatPop * 0.35,
          armRAngle: -0.34 + math.sin(m) * 0.28,
          elbowRAngle: -0.44 + math.sin(m - 0.5) * 0.34,
          wristRAngle: math.sin(m - 0.9) * 0.26,
          fingerSpreadR: 0.45 + beatPop * 0.35,
          headAngle: math.sin(m) * 0.125,
          pigtailLBase: 0.14 + math.sin(m - 0.5) * 0.24,
          pigtailRBase: -0.14 + math.sin(m - 0.5) * 0.24,
          sideHairLBase: math.sin(m - 0.4) * 0.12,
          sideHairRBase: math.sin(m - 0.4) * 0.12,
          ahogeBase: math.sin(m * 2 - 0.5) * 0.26,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.dizzy:
        final d = t * 7.2;
        return _ChibiPose(
          bodyAngle: math.sin(d) * 0.135,
          headAngle: math.cos(d) * 0.19,
          armLAngle: 0.26 + math.sin(d) * 0.26,
          elbowLAngle: 0.32 + math.cos(d) * 0.34,
          wristLAngle: math.sin(d * 1.3) * 0.30,
          fingerSpreadL: 0.70,
          armRAngle: -0.26 + math.cos(d) * 0.26,
          elbowRAngle: -0.32 + math.sin(d) * 0.34,
          wristRAngle: math.cos(d * 1.3) * 0.30,
          fingerSpreadR: 0.70,
          pigtailLBase: math.sin(d - 0.6) * 0.24,
          pigtailRBase: math.cos(d - 0.6) * 0.24,
          ahogeBase: math.sin(d * 1.5) * 0.32,
          useCenterPivot: 0.0,
        );

      case ChibiMood.charging:
        final c = t * 5.8;
        return _ChibiPose(
          bodyBob: -math.sin(c).abs() * (s * 0.042),
          armLAngle: math.sin(c * 2) * 0.14,
          armRAngle: -0.34 + math.sin(c) * 0.18,
          elbowRAngle: -0.38,
          wristRAngle: -0.16,
          fingerSpreadR: 0.55,
          headAngle: math.sin(c) * 0.075,
          pigtailLBase: 0.15 + math.sin(c - 0.4) * 0.14,
          pigtailRBase: -0.15 - math.sin(c - 0.4) * 0.14,
          ahogeBase: math.sin(c * 2) * 0.22,
          useThumbsUp: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      // ================================================================
      // 6. APP DELETE / REMOVAL CUTSCENE ACTION POSES (MULTI-JOINT 60–120 FPS!)
      // ================================================================
      case ChibiMood.watchingUp:
        final alert = math.sin(t * 11.0);
        return _ChibiPose(
          bodyAngle: -0.04 + alert * 0.02,
          bodyBob: s * 0.018 + math.sin(t * 9.0).abs() * 2.0,
          torsoScaleY: 0.985,
          legLAngle: 0.10,
          kneeLAngle: 0.16,
          ankleLAngle: -0.16,
          legRAngle: -0.10,
          kneeRAngle: -0.16,
          ankleRAngle: 0.16,
          armLAngle: 0.46 + alert * 0.08,
          elbowLAngle: 0.32 + alert * 0.08,
          wristLAngle: 0.18,
          fingerSpreadL: 0.72,
          armRAngle: -0.46 - alert * 0.08,
          elbowRAngle: -0.32 - alert * 0.08,
          wristRAngle: -0.18,
          fingerSpreadR: 0.72,
          headAngle: -0.14 + alert * 0.03,
          pigtailLBase: 0.12 + alert * 0.08,
          pigtailRBase: -0.12 - alert * 0.08,
          sideHairLBase: 0.06,
          sideHairRBase: -0.06,
          ahogeBase: -0.26 + math.sin(t * 15.0) * 0.14,
          useCenterPivot: 0.0,
        );

      case ChibiMood.catchingAir:
        // Mid-air catch! Bent elbows & open spreading catching fingers reaching up!
        final airWobble = math.sin(t * 12.0);
        return _ChibiPose(
          bodyAngle: 0.03 + airWobble * 0.025,
          bodyBob: -s * 0.025,
          torsoScaleY: 1.02,
          skirtAngle: airWobble * 0.08,
          legLAngle: 0.22 + airWobble * 0.06,
          kneeLAngle: 0.46,
          ankleLAngle: 0.34,
          legRAngle: -0.22 - airWobble * 0.06,
          kneeRAngle: -0.46,
          ankleRAngle: -0.34,
          legLLift: s * 0.026,
          legRLift: s * 0.026,
          armLAngle: 1.24 + airWobble * 0.05,
          elbowLAngle: 0.78 + airWobble * 0.06,
          wristLAngle: 0.20,
          fingerSpreadL: 0.85,
          armRAngle: -1.24 - airWobble * 0.05,
          elbowRAngle: -0.78 - airWobble * 0.06,
          wristRAngle: -0.20,
          fingerSpreadR: 0.85,
          headAngle: -0.06 + airWobble * 0.04,
          pigtailLBase: 0.36 + airWobble * 0.10,
          pigtailRBase: -0.36 - airWobble * 0.10,
          sideHairLBase: 0.18,
          sideHairRBase: -0.18,
          ahogeBase: -0.30 + airWobble * 0.14,
          armLInFront: true,
          armRInFront: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.sweepingApp:
        // Holds caught app cleanly with bent right elbow while LEFT ELBOW & WRIST
        // whip briskly OVER THE FRONT with neat flat brushing fingers!
        final sw = math.sin(mt * 13.5);
        final swBounce = math.sin(mt * 13.5).abs();
        return _ChibiPose(
          bodyAngle: 0.08 + sw * 0.04,
          bodyBob: -swBounce * (s * 0.016),
          torsoScaleY: 1.0 + swBounce * 0.012,
          skirtAngle: sw * 0.08,
          legLAngle: 0.08,
          kneeLAngle: 0.12,
          ankleLAngle: -0.12,
          legRAngle: -0.08,
          kneeRAngle: -0.12,
          ankleRAngle: 0.12,
          // Bent sweeping elbow + snapping wrist + neat flat fingers!
          armLAngle: -0.76 + sw * 0.18,
          elbowLAngle: -0.96 + sw * 0.42,
          wristLAngle: -0.34 + math.sin(mt * 13.5 - 0.5) * 0.38,
          fingerSpreadL: -0.22,
          // Holding right arm cradles the app cleanly with cupped palm!
          armRAngle: -0.34 + sw * 0.04,
          elbowRAngle: -0.36,
          wristRAngle: 0.24,
          fingerSpreadR: 0.25,
          headAngle: 0.07 + sw * 0.055,
          pigtailLBase: 0.14 + sw * 0.18,
          pigtailRBase: -0.10 + sw * 0.14,
          sideHairLBase: 0.06 + sw * 0.08,
          sideHairRBase: -0.05 + sw * 0.06,
          ahogeBase: 0.12 + sw * 0.24,
          armLInFront: true,
          armRInFront: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.placingTrash:
        // Leans toward open trash can, extending forearm & opening fingers to release app!
        final lean = math.sin(mt * 4.5) * 0.03;
        return _ChibiPose(
          bodyAngle: 0.16 + lean,
          bodyBob: s * 0.012,
          torsoScaleY: 0.99,
          skirtAngle: 0.10,
          legLAngle: -0.14,
          kneeLAngle: 0.14,
          ankleLAngle: -0.12,
          legRAngle: 0.12,
          kneeRAngle: -0.10,
          ankleRAngle: 0.08,
          armLAngle: -0.18,
          elbowLAngle: -0.24,
          wristLAngle: 0.12,
          fingerSpreadL: 0.15,
          armRAngle: -0.62 + lean * 1.1,
          elbowRAngle: -0.44 + lean * 0.8,
          wristRAngle: -0.24,
          fingerSpreadR: 0.70,
          headAngle: 0.12 + lean,
          pigtailLBase: 0.20,
          pigtailRBase: -0.12,
          sideHairLBase: 0.10,
          sideHairRBase: -0.06,
          ahogeBase: 0.16,
          armRInFront: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.watchingVideo:
        final nod = math.sin(t * 1.9);
        return _ChibiPose(
          bodyAngle: 0.03 + nod * 0.015,
          bodyBob: s * 0.03 + nod * 1.5,
          torsoScaleY: 0.99,
          legLAngle: -0.22,
          kneeLAngle: 0.32,
          legRAngle: 0.22,
          kneeRAngle: -0.32,
          armLAngle: 0.14,
          elbowLAngle: -0.32,
          armRAngle: -0.14,
          elbowRAngle: 0.32,
          headAngle: -0.05 + nod * 0.05,
          useCenterPivot: 0.0,
        );

      case ChibiMood.cheeringGame:
        final pump = math.sin(t * 8.2);
        final hop = math.sin(t * 4.1).abs();
        return _ChibiPose(
          bodyAngle: pump * 0.06,
          bodyBob: -hop * s * 0.05,
          torsoScaleY: 1.0 + pump * 0.03,
          legLAngle: -0.12 * hop,
          kneeLAngle: 0.22 * hop,
          legRAngle: 0.12 * hop,
          kneeRAngle: -0.22 * hop,
          armLAngle: 2.1 + pump * 0.28,
          elbowLAngle: -0.24,
          armRAngle: -2.1 + pump * 0.28,
          elbowRAngle: 0.24,
          headAngle: -pump * 0.08,
          armLInFront: true,
          armRInFront: true,
          forceHappyEyes: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.angry:
        // Planted left leg + crisp SINGLE-FOOT right ankle stomp with hands on hips!
        final cycle = (t * 2.8) % 1.0;
        final footLift = cycle < 0.42
            ? math.sin((cycle / 0.42) * math.pi * 0.5)
            : (cycle < 0.62 ? (1.0 - (cycle - 0.42) / 0.20) : 0.0);
        final impact = (cycle >= 0.58 && cycle < 0.78)
            ? math.sin(((cycle - 0.58) / 0.20) * math.pi)
            : 0.0;
        return _ChibiPose(
          bodyAngle: -0.02 + impact * 0.03,
          bodyBob: impact * s * 0.02,
          torsoScaleY: 1.0 - impact * 0.03,
          legLAngle: 0.0,
          kneeLAngle: 0.0,
          ankleLAngle: 0.0,
          legRAngle: -0.05 * footLift,
          kneeRAngle: 0.12 * footLift,
          ankleRAngle: -0.52 * footLift,
          legRLift: s * 0.015 * footLift,
          armLAngle: 0.42,
          elbowLAngle: -1.12,
          armRAngle: -0.42,
          elbowRAngle: 1.12,
          headAngle: math.sin(t * 20.0) * 0.055,
          armLInFront: true,
          armRInFront: true,
          useCenterPivot: 0.0,
        );

      case ChibiMood.carryingPlatform:
      case ChibiMood.pressingElevatorButton:
      case ChibiMood.ridingElevator:
      case ChibiMood.groundSplat:
      case ChibiMood.roofSplat:
      case ChibiMood.fallingSplat:
      case ChibiMood.wallSplat:
      case ChibiMood.wallSlide:
      case ChibiMood.wallSlideCrumple:
      case ChibiMood.flying:
      case ChibiMood.carryingBox:
        final w = t * 5.4;
        final sWalk = math.sin(w);
        return _ChibiPose(
          bodyAngle: 0.08 + sWalk * 0.03,
          bodyBob: math.sin(w * 2.0).abs() * s * 0.02,
          legLAngle: sWalk * 0.35,
          legRAngle: -sWalk * 0.35,
          armLAngle: -0.45,
          elbowLAngle: -0.65,
          armRAngle: -0.40,
          elbowRAngle: -0.60,
          useCenterPivot: 0.0,
        );
    }
  }

  /// Natural non-robotic double & single blink schedule across an 8.4s cycle.
  bool _isBlinkingNow() {
    final c = _elapsed % 8.4;
    // Single calm blink at 2.35s, cute quick double-blink at 6.10s & 6.38s
    return (c >= 2.35 && c <= 2.49) ||
        (c >= 6.10 && c <= 6.23) ||
        (c >= 6.38 && c <= 6.50);
  }

  /// Resolves the active automatic or user-selected facial expression!
  ChibiExpression _activeExpression() {
    if (widget.expressionOverride != ChibiExpression.auto) {
      return widget.expressionOverride;
    }
    final t = _elapsed;
    switch (widget.mood) {
      case ChibiMood.sitting:
        final c = t % 9.6;
        if (c >= 3.2 && c < 5.2) return ChibiExpression.winkBlep;
        if (c >= 7.4 && c < 9.2) return ChibiExpression.yawn;
        return ChibiExpression.auto;
      case ChibiMood.lounging:
        final c = t % 10.5;
        if (c < 3.2) return ChibiExpression.smug;
        if (c >= 3.4 && c < 5.4) return ChibiExpression.yawn;
        if (c >= 5.6 && c < 7.9) return ChibiExpression.winkBlep;
        return ChibiExpression.chill;
      case ChibiMood.musicHype:
        return ((t * 1.4) % 2.0) < 1.1
            ? ChibiExpression.starryFang
            : ChibiExpression.happy;
      case ChibiMood.charging:
        return ChibiExpression.starryFang;
      default:
        return ChibiExpression.auto;
    }
  }

  bool _showExtraBlush() {
    final expr = _activeExpression();
    return expr == ChibiExpression.winkBlep ||
        expr == ChibiExpression.starryFang ||
        expr == ChibiExpression.pout ||
        expr == ChibiExpression.angry ||
        widget.mouthOverride == ChibiMouth.blep ||
        widget.mouthOverride == ChibiMouth.pout;
  }

  String _eyesAsset() {
    final p = widget.rigBasePath;
    switch (_activeExpression()) {
      case ChibiExpression.calm:
        return _isBlinkingNow() ? '$p/13b_eyes_blink.png' : '$p/13_eyes_idle.png';
      case ChibiExpression.happy:
        return '$p/13c_eyes_happy.png';
      case ChibiExpression.winkBlep:
        return '$p/13h_eyes_wink.png';
      case ChibiExpression.starryFang:
        return '$p/13i_eyes_starry.png';
      case ChibiExpression.smug:
      case ChibiExpression.chill:
        return '$p/13j_eyes_smug.png';
      case ChibiExpression.pout:
        return '$p/13k_eyes_pout.png';
      case ChibiExpression.yawn:
      case ChibiExpression.sleepy:
        return '$p/13e_eyes_sleepy.png';
      case ChibiExpression.panic:
        return '$p/13d_eyes_held.png';
      case ChibiExpression.shocked:
        return '$p/13l_eyes_shocked.png';
      case ChibiExpression.angry:
        return '$p/13m_eyes_angry.png';
      case ChibiExpression.dizzy:
        return '$p/13f_eyes_dizzy.png';
      case ChibiExpression.auto:
        break;
    }

    switch (widget.mood) {
      case ChibiMood.held:
        return '$p/13d_eyes_held.png';
      case ChibiMood.falling:
      case ChibiMood.watchingUp:
        return '$p/13g_eyes_wide.png';
      case ChibiMood.sleepy:
        return '$p/13e_eyes_sleepy.png';
      case ChibiMood.dizzy:
        return '$p/13f_eyes_dizzy.png';
      case ChibiMood.angry:
        return '$p/13m_eyes_angry.png';
      case ChibiMood.happy:
      case ChibiMood.charging:
      case ChibiMood.musicChill:
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
      case ChibiMood.catchingAir:
      case ChibiMood.sweepingApp:
      case ChibiMood.placingTrash:
      case ChibiMood.cheeringGame:
        return '$p/13c_eyes_happy.png';
      case ChibiMood.waving:
        if (_pose.forceHappyEyes) return '$p/13c_eyes_happy.png';
        return _isBlinkingNow() ? '$p/13b_eyes_blink.png' : '$p/13_eyes_idle.png';
      case ChibiMood.idle:
      case ChibiMood.walking:
      case ChibiMood.running:
      case ChibiMood.sitting:
      case ChibiMood.lounging:
      case ChibiMood.hopping:
      case ChibiMood.watchingVideo:
      case ChibiMood.carryingPlatform:
      case ChibiMood.pressingElevatorButton:
      case ChibiMood.ridingElevator:
      case ChibiMood.groundSplat:
      case ChibiMood.roofSplat:
      case ChibiMood.fallingSplat:
      case ChibiMood.wallSplat:
      case ChibiMood.wallSlide:
      case ChibiMood.wallSlideCrumple:
      case ChibiMood.flying:
      case ChibiMood.carryingBox:
        return _isBlinkingNow() ? '$p/13b_eyes_blink.png' : '$p/13_eyes_idle.png';
    }
  }

  String _eyebrowsAsset() {
    final p = widget.rigBasePath;
    switch (_activeExpression()) {
      case ChibiExpression.smug:
        return '$p/19c_eyebrows_smug.png';
      case ChibiExpression.pout:
        return '$p/19d_eyebrows_pout.png';
      case ChibiExpression.shocked:
        return '$p/19e_eyebrows_shocked.png';
      case ChibiExpression.angry:
        return '$p/19f_eyebrows_angry.png';
      case ChibiExpression.panic:
      case ChibiExpression.dizzy:
        return '$p/19b_eyebrows_held.png';
      case ChibiExpression.auto:
        break;
      default:
        return '$p/19_eyebrows.png';
    }
    if (widget.mood == ChibiMood.held ||
        widget.mood == ChibiMood.falling ||
        widget.mood == ChibiMood.dizzy) {
      return '$p/19b_eyebrows_held.png';
    }
    return '$p/19_eyebrows.png';
  }

  /// Choreographed animated mouth layer matching every mood, expression & beat!
  String _mouthAsset() {
    final p = widget.rigBasePath;
    final t = _elapsed;
    switch (widget.mouthOverride) {
      case ChibiMouth.catSmile:
        return '$p/12b_mouth_idle.png';
      case ChibiMouth.happyOpen:
        return '$p/12c_mouth_happy_open.png';
      case ChibiMouth.blep:
        return '$p/12k_mouth_blep.png';
      case ChibiMouth.fangGrin:
        return '$p/12l_mouth_grin_fang.png';
      case ChibiMouth.smug:
        return '$p/12h_mouth_smug.png';
      case ChibiMouth.pout:
        return '$p/12i_mouth_pout.png';
      case ChibiMouth.oh:
        return '$p/12e_mouth_oh.png';
      case ChibiMouth.yawn:
        return '$p/12j_mouth_yawn.png';
      case ChibiMouth.sleepy:
        return '$p/12g_mouth_sleepy.png';
      case ChibiMouth.wavy:
        return '$p/12f_mouth_wavy.png';
      case ChibiMouth.panicOpen:
        return math.sin(t * 17.0) > -0.35
            ? '$p/12d_mouth_panic_open.png'
            : '$p/12e_mouth_oh.png';
      case ChibiMouth.shocked:
        return '$p/12n_mouth_shocked.png';
      case ChibiMouth.angry:
        return '$p/12o_mouth_angry.png';
      case ChibiMouth.auto:
        break;
    }

    switch (_activeExpression()) {
      case ChibiExpression.calm:
      case ChibiExpression.chill:
        return '$p/12b_mouth_idle.png';
      case ChibiExpression.happy:
        return '$p/12c_mouth_happy_open.png';
      case ChibiExpression.winkBlep:
        return '$p/12k_mouth_blep.png';
      case ChibiExpression.starryFang:
        return '$p/12l_mouth_grin_fang.png';
      case ChibiExpression.smug:
        return '$p/12h_mouth_smug.png';
      case ChibiExpression.pout:
        return '$p/12i_mouth_pout.png';
      case ChibiExpression.yawn:
        return '$p/12j_mouth_yawn.png';
      case ChibiExpression.panic:
        return math.sin(t * 17.0) > -0.35
            ? '$p/12d_mouth_panic_open.png'
            : '$p/12e_mouth_oh.png';
      case ChibiExpression.shocked:
        return '$p/12n_mouth_shocked.png';
      case ChibiExpression.angry:
        return '$p/12o_mouth_angry.png';
      case ChibiExpression.dizzy:
        return '$p/12f_mouth_wavy.png';
      case ChibiExpression.sleepy:
        return '$p/12g_mouth_sleepy.png';
      case ChibiExpression.auto:
        break;
    }

    switch (widget.mood) {
      case ChibiMood.idle:
        final cycle = t % 8.4;
        if (cycle >= 4.4 && cycle < 5.9 && math.sin((cycle - 4.4) * 5.0) > -0.1) {
          return '$p/12e_mouth_oh.png';
        }
        return '$p/12b_mouth_idle.png';
      case ChibiMood.waving:
        return _pose.forceHappyEyes
            ? '$p/12c_mouth_happy_open.png'
            : '$p/12b_mouth_idle.png';
      case ChibiMood.held:
        return math.sin(t * 17.0) > -0.35
            ? '$p/12d_mouth_panic_open.png'
            : '$p/12e_mouth_oh.png';
      case ChibiMood.falling:
        return '$p/12d_mouth_panic_open.png';
      case ChibiMood.happy:
      case ChibiMood.charging:
      case ChibiMood.catchingAir:
      case ChibiMood.placingTrash:
      case ChibiMood.cheeringGame:
        return '$p/12c_mouth_happy_open.png';
      case ChibiMood.sweepingApp:
        return math.sin(t * 13.5) > -0.25
            ? '$p/12c_mouth_happy_open.png'
            : '$p/12b_mouth_idle.png';
      case ChibiMood.hopping:
      case ChibiMood.watchingUp:
        return '$p/12e_mouth_oh.png';
      case ChibiMood.musicChill:
        return math.sin(t * 2.8) > 0.15
            ? '$p/12e_mouth_oh.png'
            : '$p/12b_mouth_idle.png';
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
        final beatSpeed = widget.mood == ChibiMood.musicHype ? 7.2 : 5.0;
        final beat = (t * beatSpeed) % 4.0;
        if (beat < 1.6) return '$p/12l_mouth_grin_fang.png';
        if (beat < 2.7) return '$p/12e_mouth_oh.png';
        if (beat < 3.4) return '$p/12c_mouth_happy_open.png';
        return '$p/12b_mouth_idle.png';
      case ChibiMood.dizzy:
        return '$p/12f_mouth_wavy.png';
      case ChibiMood.angry:
        return '$p/12o_mouth_angry.png';
      case ChibiMood.sleepy:
        return '$p/12g_mouth_sleepy.png';
      case ChibiMood.running:
        return math.sin(t * 2.4) > -0.25
            ? '$p/12c_mouth_happy_open.png'
            : '$p/12b_mouth_idle.png';
      case ChibiMood.sitting:
        final c = t % 9.6;
        if (c >= 5.2 && c < 7.0 && math.sin((c - 5.2) * 4.5) > 0.0) {
          return '$p/12e_mouth_oh.png';
        }
        return '$p/12b_mouth_idle.png';
      case ChibiMood.walking:
      case ChibiMood.lounging:
      case ChibiMood.watchingVideo:
      case ChibiMood.carryingPlatform:
      case ChibiMood.pressingElevatorButton:
      case ChibiMood.ridingElevator:
      case ChibiMood.groundSplat:
      case ChibiMood.roofSplat:
      case ChibiMood.fallingSplat:
      case ChibiMood.wallSplat:
      case ChibiMood.wallSlide:
      case ChibiMood.wallSlideCrumple:
      case ChibiMood.flying:
      case ChibiMood.carryingBox:
        return '$p/12b_mouth_idle.png';
    }
  }

  /// Subtle squash/stretch life on expressive open, yawn, singing, panic, & sleepy mouths.
  double _mouthScaleY() {
    final t = _elapsed;
    switch (widget.mouthOverride) {
      case ChibiMouth.yawn:
        return 0.78 + math.sin(t * 2.2).abs() * 0.42;
      case ChibiMouth.fangGrin:
        return 0.96 + math.sin(t * 9.0) * 0.10;
      case ChibiMouth.blep:
        return 0.96 + math.sin(t * 5.0) * 0.06;
      case ChibiMouth.pout:
        return 0.96 + math.sin(t * 4.0) * 0.05;
      case ChibiMouth.shocked:
        return 0.96 + math.sin(t * 16.0) * 0.09;
      case ChibiMouth.angry:
        return 0.95 + math.sin(t * 14.0).abs() * 0.14;
      case ChibiMouth.panicOpen:
        return 0.92 + math.sin(t * 20.0) * 0.12;
      case ChibiMouth.wavy:
        return 0.94 + math.sin(t * 9.0) * 0.10;
      case ChibiMouth.sleepy:
        return 0.84 + math.sin(t * 1.5) * 0.18;
      case ChibiMouth.happyOpen:
        return 0.96 + math.sin(t * 7.5) * 0.08;
      case ChibiMouth.oh:
        return 0.96 + math.sin(t * 8.0) * 0.08;
      case ChibiMouth.catSmile:
      case ChibiMouth.smug:
        return 1.0;
      case ChibiMouth.auto:
        break;
    }
    final expr = _activeExpression();
    if (expr == ChibiExpression.yawn) {
      return 0.78 + math.sin(t * 2.2).abs() * 0.42;
    }
    if (expr == ChibiExpression.starryFang) {
      return 0.96 + math.sin(t * 9.0) * 0.10;
    }
    if (expr == ChibiExpression.winkBlep) {
      return 0.96 + math.sin(t * 5.0) * 0.06;
    }
    if (expr == ChibiExpression.pout) {
      return 0.96 + math.sin(t * 4.0) * 0.05;
    }
    if (expr == ChibiExpression.shocked) {
      return 0.96 + math.sin(t * 16.0) * 0.09;
    }
    if (expr == ChibiExpression.angry) {
      return 0.95 + math.sin(t * 14.0).abs() * 0.14;
    }
    switch (widget.mood) {
      case ChibiMood.held:
        return 0.92 + math.sin(t * 24.0) * 0.14;
      case ChibiMood.falling:
        return 1.04 + math.sin(t * 16.0) * 0.10;
      case ChibiMood.waving:
        return _pose.forceHappyEyes ? (0.96 + math.sin(t * 9.0) * 0.08) : 1.0;
      case ChibiMood.happy:
      case ChibiMood.charging:
      case ChibiMood.catchingAir:
      case ChibiMood.placingTrash:
      case ChibiMood.cheeringGame:
        return 0.96 + math.sin(t * 7.5) * 0.08;
      case ChibiMood.sweepingApp:
        return 0.94 + math.sin(t * 13.5).abs() * 0.12;
      case ChibiMood.watchingUp:
        return 0.98 + math.sin(t * 11.0) * 0.08;
      case ChibiMood.musicChill:
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
        final spd = widget.mood == ChibiMood.musicHype ? 11.0 : 6.5;
        return 0.94 + math.sin(t * spd) * 0.12;
      case ChibiMood.sleepy:
        return 0.84 + math.sin(t * 1.5) * 0.18;
      case ChibiMood.dizzy:
        return 0.94 + math.sin(t * 9.0) * 0.10;
      case ChibiMood.angry:
        return 0.95 + math.sin(t * 14.0).abs() * 0.14;
      case ChibiMood.hopping:
        return 0.94 + math.sin(t * 5.8).abs() * 0.16;
      case ChibiMood.idle:
        final cycle = t % 8.4;
        if (cycle >= 4.4 && cycle < 5.9) {
          return 0.94 + math.sin((cycle - 4.4) * 10.0) * 0.10;
        }
        return 1.0;
      case ChibiMood.walking:
      case ChibiMood.running:
      case ChibiMood.sitting:
      case ChibiMood.lounging:
      case ChibiMood.watchingVideo:
      case ChibiMood.carryingPlatform:
      case ChibiMood.pressingElevatorButton:
      case ChibiMood.ridingElevator:
      case ChibiMood.groundSplat:
      case ChibiMood.roofSplat:
      case ChibiMood.fallingSplat:
      case ChibiMood.wallSplat:
      case ChibiMood.wallSlide:
      case ChibiMood.wallSlideCrumple:
      case ChibiMood.flying:
      case ChibiMood.carryingBox:
        return 1.0;
    }
  }

  /// Renders either a pure blurry cartoon smear (when loose during hold) OR
  /// the full 7-part articulated arm chain (Upper Arm → Forearm → Wrist/Palm + 4 Digits!).
  Widget _buildArmChain({
    required bool isLeft,
    required bool isBlurred,
    required bool useThumbsUp,
    required double size,
    required double shoulderAngle,
    required double elbowAngle,
    required double wristAngle,
    required double fingerSpread,
    required Offset offset,
    required double echoLagRad,
  }) {
    final base = widget.rigBasePath;
    final pf = isLeft ? '08' : '09';
    final sd = isLeft ? 'l' : 'r';
    final shPivot = isLeft ? _leftShoulderPivot : _rightShoulderPivot;

    if (isBlurred) {
      return _buildBlurLimb(
        blurAsset: '$base/${pf}_arm_${sd}_blur.png',
        size: size,
        pivot: shPivot,
        angle: shoulderAngle,
        offset: offset,
        echoLagRad: echoLagRad,
      );
    }
    if (isLeft && useThumbsUp) {
      return _RigLayer(
        asset: '$base/08b_arm_l_thumbsup.png',
        size: size,
        pivot: shPivot,
        angle: shoulderAngle,
        offset: offset,
      );
    }

    final elPivot = isLeft ? _leftElbowPivot : _rightElbowPivot;
    final wrPivot = isLeft ? _leftWristPivot : _rightWristPivot;
    final thPivot = isLeft ? _leftThumbPivot : _rightThumbPivot;
    final f1Pivot = isLeft ? _leftF1Pivot : _rightF1Pivot;
    final f2Pivot = isLeft ? _leftF2Pivot : _rightF2Pivot;
    final f3Pivot = isLeft ? _leftF3Pivot : _rightF3Pivot;

    final sign = isLeft ? 1.0 : -1.0;
    final f1Ang = sign * fingerSpread * 0.24;
    final f2Ang = sign * fingerSpread * 0.06;
    final f3Ang = -sign * fingerSpread * 0.16;
    final thAng = -sign * fingerSpread * 0.28;

    return Positioned.fill(
      child: Transform.translate(
        offset: offset,
        child: Transform(
          alignment: shPivot,
          transform: Matrix4.rotationZ(shoulderAngle),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Upper Arm ("back arm" + hidden rounded elbow cap)
              _RigLayer(
                asset: '$base/${pf}a_arm_${sd}_upper.png',
                size: size,
                pivot: shPivot,
                angle: 0.0,
              ),
              // Forearm ("front arm") + Articulated Hand & Fingers rotated at Elbow!
              Positioned.fill(
                child: Transform(
                  alignment: elPivot,
                  transform: Matrix4.rotationZ(elbowAngle),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Hand + 4 Digits rotated at Wrist BEHIND cream cuff (zero wrist gap!)
                      Positioned.fill(
                        child: Transform(
                          alignment: wrPivot,
                          transform: Matrix4.rotationZ(wristAngle),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              _RigLayer(
                                asset: '$base/${pf}c_hand_${sd}_palm.png',
                                size: size,
                                pivot: wrPivot,
                                angle: 0.0,
                              ),
                              _RigLayer(
                                asset: '$base/${pf}g_hand_${sd}_finger_3.png',
                                size: size,
                                pivot: f3Pivot,
                                angle: f3Ang,
                              ),
                              _RigLayer(
                                asset: '$base/${pf}f_hand_${sd}_finger_2.png',
                                size: size,
                                pivot: f2Pivot,
                                angle: f2Ang,
                              ),
                              _RigLayer(
                                asset: '$base/${pf}e_hand_${sd}_finger_1.png',
                                size: size,
                                pivot: f1Pivot,
                                angle: f1Ang,
                              ),
                              _RigLayer(
                                asset: '$base/${pf}d_hand_${sd}_thumb.png',
                                size: size,
                                pivot: thPivot,
                                angle: thAng,
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Forearm sleeve + cuff sits OVER wrist socket!
                      _RigLayer(
                        asset: '$base/${pf}b_arm_${sd}_forearm.png',
                        size: size,
                        pivot: elPivot,
                        angle: 0.0,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Renders either a pure blurry cartoon smear (when loose during hold) OR
  /// the full 3-part articulated leg chain (Upper Leg → Bottom Leg → Foot!).
  Widget _buildLegChain({
    required bool isLeft,
    required bool isBlurred,
    required double size,
    required double hipAngle,
    required double kneeAngle,
    required double ankleAngle,
    required Offset offset,
    required double echoLagRad,
  }) {
    final base = widget.rigBasePath;
    final pf = isLeft ? '05' : '06';
    final sd = isLeft ? 'l' : 'r';
    final hipPivot = isLeft ? _leftHipPivot : _rightHipPivot;

    if (isBlurred) {
      return _buildBlurLimb(
        blurAsset: '$base/${pf}_leg_${sd}_blur.png',
        size: size,
        pivot: hipPivot,
        angle: hipAngle,
        offset: offset,
        echoLagRad: echoLagRad,
      );
    }

    final kneePivot = isLeft ? _leftKneePivot : _rightKneePivot;
    final anklePivot = isLeft ? _leftAnklePivot : _rightAnklePivot;

    return Positioned.fill(
      child: Transform.translate(
        offset: offset,
        child: Transform(
          alignment: hipPivot,
          transform: Matrix4.rotationZ(hipAngle),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Upper Leg (Thigh + hidden circular knee cap!)
              _RigLayer(
                asset: '$base/${pf}a_leg_${sd}_upper.png',
                size: size,
                pivot: hipPivot,
                angle: 0.0,
              ),
              // Bottom Leg (Shin + feathered knee + white sock) + Articulated Foot!
              Positioned.fill(
                child: Transform(
                  alignment: kneePivot,
                  transform: Matrix4.rotationZ(kneeAngle),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _RigLayer(
                        asset: '$base/${pf}b_leg_${sd}_lower.png',
                        size: size,
                        pivot: kneePivot,
                        angle: 0.0,
                      ),
                      _RigLayer(
                        asset: '$base/${pf}c_foot_$sd.png',
                        size: size,
                        pivot: anklePivot,
                        angle: ankleAngle,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBlurLimb({
    required String blurAsset,
    required double size,
    required Alignment pivot,
    required double angle,
    required Offset offset,
    required double echoLagRad,
  }) {
    return Positioned.fill(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Trailing phase-lagged motion-blur echo for hyper-speed multiple-limb illusion!
          _RigLayer(
            asset: blurAsset,
            size: size,
            pivot: pivot,
            angle: angle - echoLagRad,
            offset: offset,
            opacity: 0.48,
          ),
          // Primary blurry multi-limb smear fan (NO sharp static limb!)
          _RigLayer(
            asset: blurAsset,
            size: size,
            pivot: pivot,
            angle: angle,
            offset: offset,
            opacity: 0.96,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.rigBasePath;
    final size = widget.size;
    final p = _pose;

    final pigtailLAng = p.pigtailLBase + _pigtailSpring.position;
    final pigtailRAng = p.pigtailRBase + _pigtailSpring.position;
    final sideHairLAng = p.sideHairLBase + _sideHairSpring.position;
    final sideHairRAng = p.sideHairRBase + _sideHairSpring.position;
    final bangsAng = p.bangsBase + _bangsSpring.position;
    final ahogeAng = p.ahogeBase + _ahogeSpring.position;
    final skirtAng = p.skirtAngle + _skirtSpring.position;

    // Smoothly blend between grounded sneaker pivot (standing/walking) and
    // center body pivot (held / upside-down / falling) so she stays centered!
    final bodyPivot = Alignment.lerp(
      _groundPivot,
      _centerPivot,
      p.useCenterPivot.clamp(0.0, 1.0),
    )!;

    // Velocity-aligned phase lag for blurry cartoon motion-smear echoes
    final armEchoLag = math.cos(_elapsed * 21.0) * 0.26;
    final legEchoLag = math.cos(_elapsed * 23.0) * 0.22;

    // Left/right multi-joint arms dynamically move IN FRONT OF torso, face & hair when
    // waving, sweeping, or pinned up by a grabbed hand — loose held arms use pure blurry smears!
    final leftArmWidget = _buildArmChain(
      isLeft: true,
      isBlurred: p.blurArmL,
      useThumbsUp: p.useThumbsUp,
      size: size,
      shoulderAngle: p.armLAngle,
      elbowAngle: p.elbowLAngle,
      wristAngle: p.wristLAngle,
      fingerSpread: p.fingerSpreadL,
      offset: Offset(0, p.bodyBob),
      echoLagRad: armEchoLag,
    );
    final rightArmWidget = _buildArmChain(
      isLeft: false,
      isBlurred: p.blurArmR,
      useThumbsUp: false,
      size: size,
      shoulderAngle: p.armRAngle,
      elbowAngle: p.elbowRAngle,
      wristAngle: p.wristRAngle,
      fingerSpread: p.fingerSpreadR,
      offset: Offset(0, p.bodyBob),
      echoLagRad: -armEchoLag,
    );

    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: Transform.translate(
        offset: Offset(p.bodyOffsetX, p.bodyOffsetY),
        child: Transform(
          alignment: bodyPivot,
          transform: Matrix4.rotationZ(p.bodyAngle),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // === REAR HEAD CHILDREN (01–03): Pigtails & Back Hair ===
              _HeadChildGroup(
                size: size,
                neckPivot: _neckPivot,
                headAngle: p.headAngle,
                offset: Offset(0, p.bodyBob),
                children: [
                  _RigLayer(
                    asset: '$base/01_pigtail_l.png',
                    size: size,
                    pivot: _pigtailLPivot,
                    angle: pigtailLAng,
                  ),
                  _RigLayer(
                    asset: '$base/02_pigtail_r.png',
                    size: size,
                    pivot: _pigtailRPivot,
                    angle: pigtailRAng,
                  ),
                  _RigLayer(
                    asset: '$base/03_hair_back.png',
                    size: size,
                    pivot: _neckPivot,
                    angle: 0.0,
                  ),
                ],
              ),

              // === 04: BEHIND-BODY HIP/PELVIS UNDER-LAYER ===
              _RigLayer(
                asset: '$base/04_hip_pelvis_under.png',
                size: size,
                pivot: _skirtPivot,
                angle: skirtAng * 0.35,
                offset: Offset(0, p.bodyBob * 0.7),
              ),

              // === 05 & 06: MULTI-JOINT LEGS + ARTICULATED FEET (Crisp 3-part chains OR blurry smears!) ===
              _buildLegChain(
                isLeft: true,
                isBlurred: p.blurLegL,
                size: size,
                hipAngle: p.legLAngle,
                kneeAngle: p.kneeLAngle,
                ankleAngle: p.ankleLAngle,
                offset: Offset(0, p.bodyBob * 0.45 - p.legLLift),
                echoLagRad: legEchoLag,
              ),
              _buildLegChain(
                isLeft: false,
                isBlurred: p.blurLegR,
                size: size,
                hipAngle: p.legRAngle,
                kneeAngle: p.kneeRAngle,
                ankleAngle: p.ankleRAngle,
                offset: Offset(0, p.bodyBob * 0.45 - p.legRLift),
                echoLagRad: -legEchoLag,
              ),

              // === 07: BEHIND-BODY SHOULDER SOCKETS UNDER-LAYER ===
              _RigLayer(
                asset: '$base/07_shoulder_sockets_under.png',
                size: size,
                pivot: _torsoPivot,
                angle: 0.0,
                scaleY: p.torsoScaleY,
                offset: Offset(0, p.bodyBob),
              ),

              // === 08 & 09: ARMS BEHIND TORSO (normal idle/walk/run) ===
              if (!p.armLInFront) leftArmWidget,
              if (!p.armRInFront) rightArmWidget,

              // === 10: ARTICULATED 3-PANEL PLEATED SKIRT CLOTH PHYSICS! ===
              Positioned.fill(
                child: Transform.translate(
                  offset: Offset(0, p.bodyBob * 0.85),
                  child: Transform(
                    alignment: _skirtPivot,
                    transform: Matrix4.rotationZ(skirtAng),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        _RigLayer(
                          asset: '$base/10b_skirt_center.png',
                          size: size,
                          pivot: _skirtPivot,
                          angle: 0.0,
                        ),
                        _RigLayer(
                          asset: '$base/10a_skirt_pleat_l.png',
                          size: size,
                          pivot: _skirtPleatLPivot,
                          angle: _skirtPleatLSpring.position,
                        ),
                        _RigLayer(
                          asset: '$base/10c_skirt_pleat_r.png',
                          size: size,
                          pivot: _skirtPleatRPivot,
                          angle: _skirtPleatRSpring.position,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // === 11: HOODIE TORSO + REAL SWINGING SPRING-PHYSICS DRAWSTRINGS! ===
              _RigLayer(
                asset: '$base/11_torso_hoodie.png',
                size: size,
                pivot: _torsoPivot,
                angle: 0.0,
                scaleY: p.torsoScaleY,
                offset: Offset(0, p.bodyBob),
              ),
              _RigLayer(
                asset: '$base/11b_cloth_string_l.png',
                size: size,
                pivot: _stringLPivot,
                angle: _stringLSpring.position,
                offset: Offset(0, p.bodyBob),
              ),
              _RigLayer(
                asset: '$base/11c_cloth_string_r.png',
                size: size,
                pivot: _stringRPivot,
                angle: _stringRSpring.position,
                offset: Offset(0, p.bodyBob),
              ),

              // === FRONT HEAD CHILDREN (12–19): Face, Blush, Mouth, Eyes, Headphones, Hair & Brows ===
              _HeadChildGroup(
                size: size,
                neckPivot: _neckPivot,
                headAngle: p.headAngle,
                offset: Offset(0, p.bodyBob),
                children: [
                  _RigLayer(
                    asset: '$base/12_head_face.png',
                    size: size,
                    pivot: _neckPivot,
                    angle: 0.0,
                  ),
                  if (_showExtraBlush())
                    _RigLayer(
                      asset: '$base/12m_cheek_blush_extra.png',
                      size: size,
                      pivot: _neckPivot,
                      angle: 0.0,
                    ),
                  _RigLayer(
                    asset: _mouthAsset(),
                    size: size,
                    pivot: _mouthPivot,
                    angle: 0.0,
                    scaleY: _mouthScaleY(),
                  ),
                  _RigLayer(
                    asset: _eyesAsset(),
                    size: size,
                    pivot: _neckPivot,
                    angle: 0.0,
                  ),
                  _RigLayer(
                    asset: '$base/14_headphones.png',
                    size: size,
                    pivot: _neckPivot,
                    angle: 0.0,
                  ),
                  _RigLayer(
                    asset: '$base/15_ahoge.png',
                    size: size,
                    pivot: _ahogePivot,
                    angle: ahogeAng,
                  ),
                  _RigLayer(
                    asset: '$base/16_hair_side_l.png',
                    size: size,
                    pivot: _sideHairLPivot,
                    angle: sideHairLAng,
                  ),
                  _RigLayer(
                    asset: '$base/17_hair_side_r.png',
                    size: size,
                    pivot: _sideHairRPivot,
                    angle: sideHairRAng,
                  ),
                  _RigLayer(
                    asset: '$base/18_hair_bangs.png',
                    size: size,
                    pivot: _bangsPivot,
                    angle: bangsAng,
                  ),
                  _RigLayer(
                    asset: _eyebrowsAsset(),
                    size: size,
                    pivot: _neckPivot,
                    angle: 0.0,
                  ),
                ],
              ),

              // === FOREGROUND ARMS (Waving Hand / Pinned Raised Arm / Sweeping Hand OVER Prop!) ===
              if (p.armRInFront) rightArmWidget,
              if (widget.heldBetweenHandsProp != null)
                Positioned.fill(
                  child: Transform.translate(
                    offset: Offset(0, p.bodyBob),
                    child: widget.heldBetweenHandsProp!,
                  ),
                ),
              if (p.armLInFront) leftArmWidget,
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _HeadChildGroup extends StatelessWidget {
  const _HeadChildGroup({
    required this.size,
    required this.neckPivot,
    required this.headAngle,
    required this.offset,
    required this.children,
  });

  final double size;
  final Alignment neckPivot;
  final double headAngle;
  final Offset offset;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Transform.translate(
        offset: offset,
        child: Transform(
          alignment: neckPivot,
          transform: Matrix4.rotationZ(headAngle),
          child: Stack(
            clipBehavior: Clip.none,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _RigLayer extends StatefulWidget {
  const _RigLayer({
    required this.asset,
    required this.size,
    required this.pivot,
    required this.angle,
    this.offset = Offset.zero,
    this.scaleY = 1.0,
    this.opacity = 1.0,
  });

  final String asset;
  final double size;
  final Alignment pivot;
  final double angle;
  final Offset offset;
  final double scaleY;
  final double opacity;

  @override
  State<_RigLayer> createState() => _RigLayerState();
}

class _RigLayerState extends State<_RigLayer> {
  late Image _image;

  @override
  void initState() {
    super.initState();
    _image = _buildImage();
  }

  @override
  void didUpdateWidget(_RigLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.asset != oldWidget.asset ||
        widget.size != oldWidget.size ||
        widget.opacity != oldWidget.opacity) {
      _image = _buildImage();
    }
  }

  // Pose changes only affect transforms. Reuse the Image widget so Flutter
  // can skip updating its element, provider and render object each tick.
  Image _buildImage() {
    final opacity = widget.opacity;
    final hasOpacity = opacity < 0.999;
    return Image.asset(
      widget.asset,
      width: widget.size,
      height: widget.size,
      cacheWidth: 360,
      cacheHeight: 360,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      color: hasOpacity
          ? Colors.white.withValues(alpha: opacity.clamp(0.0, 1.0))
          : null,
      colorBlendMode: hasOpacity ? BlendMode.modulate : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget img = _image;
    final angle = widget.angle;
    final scaleY = widget.scaleY;
    final offset = widget.offset;
    if (angle != 0.0 || scaleY != 1.0) {
      img = Transform(
        alignment: widget.pivot,
        transform: Matrix4.identity()
          ..rotateZ(angle)
          ..scaleByDouble(1.0, scaleY, 1.0, 1.0),
        child: img,
      );
    }

    if (offset != Offset.zero) {
      img = Transform.translate(offset: offset, child: img);
    }

    return Positioned.fill(child: img);
  }
}

/// Smooth damped 1D spring for organic hair & skirt follow-through.
class _Spring1D {
  _Spring1D({required this.stiffness, required this.damping});

  final double stiffness;
  final double damping;
  double position = 0.0;
  double velocity = 0.0;

  void step(double dt, {required double target}) {
    final force = (target - position) * stiffness - velocity * damping;
    velocity += force * dt;
    position += velocity * dt;
  }
}

/// Complete bone snapshot for smooth exponential interpolation between states.
class _ChibiPose {
  const _ChibiPose({
    this.bodyAngle = 0.0,
    this.bodyOffsetX = 0.0,
    this.bodyOffsetY = 0.0,
    this.bodyBob = 0.0,
    this.torsoScaleY = 1.0,
    this.skirtAngle = 0.0,
    this.legLAngle = 0.0,
    this.kneeLAngle = 0.0,
    this.ankleLAngle = 0.0,
    this.legRAngle = 0.0,
    this.kneeRAngle = 0.0,
    this.ankleRAngle = 0.0,
    this.legLLift = 0.0,
    this.legRLift = 0.0,
    this.armLAngle = 0.0,
    this.elbowLAngle = 0.0,
    this.wristLAngle = 0.0,
    this.fingerSpreadL = 0.0,
    this.armRAngle = 0.0,
    this.elbowRAngle = 0.0,
    this.wristRAngle = 0.0,
    this.fingerSpreadR = 0.0,
    this.headAngle = 0.0,
    this.pigtailLBase = 0.0,
    this.pigtailRBase = 0.0,
    this.sideHairLBase = 0.0,
    this.sideHairRBase = 0.0,
    this.bangsBase = 0.0,
    this.ahogeBase = 0.0,
    this.useCenterPivot = 0.0,
    this.armLInFront = false,
    this.armRInFront = false,
    this.blurArmL = false,
    this.blurArmR = false,
    this.blurLegL = false,
    this.blurLegR = false,
    this.useThumbsUp = false,
    this.forceHappyEyes = false,
  });

  factory _ChibiPose.rest() => const _ChibiPose();

  final double bodyAngle;
  final double bodyOffsetX;
  final double bodyOffsetY;
  final double bodyBob;
  final double torsoScaleY;
  final double skirtAngle;
  final double legLAngle;
  final double kneeLAngle;
  final double ankleLAngle;
  final double legRAngle;
  final double kneeRAngle;
  final double ankleRAngle;
  final double legLLift;
  final double legRLift;
  final double armLAngle;
  final double elbowLAngle;
  final double wristLAngle;
  final double fingerSpreadL;
  final double armRAngle;
  final double elbowRAngle;
  final double wristRAngle;
  final double fingerSpreadR;
  final double headAngle;
  final double pigtailLBase;
  final double pigtailRBase;
  final double sideHairLBase;
  final double sideHairRBase;
  final double bangsBase;
  final double ahogeBase;
  final double useCenterPivot;
  final bool armLInFront;
  final bool armRInFront;
  final bool blurArmL;
  final bool blurArmR;
  final bool blurLegL;
  final bool blurLegR;
  final bool useThumbsUp;
  final bool forceHappyEyes;

  static double _l(double a, double b, double t) => a + (b - a) * t;

  static _ChibiPose lerp(_ChibiPose a, _ChibiPose b, double t) {
    final armL = _l(a.armLAngle, b.armLAngle, t);
    final armR = _l(a.armRAngle, b.armRAngle, t);
    return _ChibiPose(
      bodyAngle: _l(a.bodyAngle, b.bodyAngle, t),
      bodyOffsetX: _l(a.bodyOffsetX, b.bodyOffsetX, t),
      bodyOffsetY: _l(a.bodyOffsetY, b.bodyOffsetY, t),
      bodyBob: _l(a.bodyBob, b.bodyBob, t),
      torsoScaleY: _l(a.torsoScaleY, b.torsoScaleY, t),
      skirtAngle: _l(a.skirtAngle, b.skirtAngle, t),
      legLAngle: _l(a.legLAngle, b.legLAngle, t),
      kneeLAngle: _l(a.kneeLAngle, b.kneeLAngle, t),
      ankleLAngle: _l(a.ankleLAngle, b.ankleLAngle, t),
      legRAngle: _l(a.legRAngle, b.legRAngle, t),
      kneeRAngle: _l(a.kneeRAngle, b.kneeRAngle, t),
      ankleRAngle: _l(a.ankleRAngle, b.ankleRAngle, t),
      legLLift: _l(a.legLLift, b.legLLift, t),
      legRLift: _l(a.legRLift, b.legRLift, t),
      armLAngle: armL,
      elbowLAngle: _l(a.elbowLAngle, b.elbowLAngle, t),
      wristLAngle: _l(a.wristLAngle, b.wristLAngle, t),
      fingerSpreadL: _l(a.fingerSpreadL, b.fingerSpreadL, t),
      armRAngle: armR,
      elbowRAngle: _l(a.elbowRAngle, b.elbowRAngle, t),
      wristRAngle: _l(a.wristRAngle, b.wristRAngle, t),
      fingerSpreadR: _l(a.fingerSpreadR, b.fingerSpreadR, t),
      headAngle: _l(a.headAngle, b.headAngle, t),
      pigtailLBase: _l(a.pigtailLBase, b.pigtailLBase, t),
      pigtailRBase: _l(a.pigtailRBase, b.pigtailRBase, t),
      sideHairLBase: _l(a.sideHairLBase, b.sideHairLBase, t),
      sideHairRBase: _l(a.sideHairRBase, b.sideHairRBase, t),
      bangsBase: _l(a.bangsBase, b.bangsBase, t),
      ahogeBase: _l(a.ahogeBase, b.ahogeBase, t),
      useCenterPivot: _l(a.useCenterPivot, b.useCenterPivot, t),
      // Switch front-arm layering cleanly for BOTH raised waves/holds AND cross-body front sweeps!
      armLInFront: b.armLInFront
          ? ((armL + _l(a.elbowLAngle, b.elbowLAngle, t) * 0.5).abs() > 0.52)
          : (a.armLInFront &&
              (armL + _l(a.elbowLAngle, b.elbowLAngle, t) * 0.5).abs() > 0.52),
      armRInFront: b.armRInFront
          ? ((armR + _l(a.elbowRAngle, b.elbowRAngle, t) * 0.5).abs() > 0.42)
          : (a.armRInFront &&
              (armR + _l(a.elbowRAngle, b.elbowRAngle, t) * 0.5).abs() > 0.42),
      blurArmL: b.blurArmL,
      blurArmR: b.blurArmR,
      blurLegL: b.blurLegL,
      blurLegR: b.blurLegR,
      useThumbsUp: b.useThumbsUp,
      forceHappyEyes: b.forceHappyEyes,
    );
  }
}
