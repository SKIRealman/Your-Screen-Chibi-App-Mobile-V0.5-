import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/chibi_character.dart';
import '../models/chibi_state.dart';
import 'articulated_chibi_rig.dart';
import 'rive_chibi_view.dart';
import 'spine_mesh_rig.dart';

/// Unified high-FPS Chibi Avatar widget.
///
/// - Automatically loads the character pack's Rive 2D skeletal rig (`.riv`) at
///   60–120 FPS whenever the file exists in `assets/chibis/<version>/`.
/// - Until your `.riv` file is exported from Rive Editor, seamlessly renders
///   our built-in 60–120 FPS grounded [ArticulatedChibiRig] with full leg
///   strides, arm swings, blinking eyes, and secondary hair physics!
class ChibiAvatar extends StatefulWidget {
  const ChibiAvatar({
    super.key,
    required this.pack,
    required this.mood,
    this.holdZone = HoldZone.none,
    this.expressionOverride = ChibiExpression.auto,
    this.mouthOverride = ChibiMouth.auto,
    this.size = 128,
    this.facingRight = true,
    this.dragTilt = 0.0,
    this.squashTrigger = 0,
    this.tapTrigger = 0,
    this.speechBubble,
    this.heldWidget,
    this.inHandSweepProp,
  });

  final ChibiCharacterPack pack;
  final ChibiMood mood;
  final HoldZone holdZone;
  final ChibiExpression expressionOverride;
  final ChibiMouth mouthOverride;
  final double size;
  final bool facingRight;
  final double dragTilt;
  final int squashTrigger;
  final int tapTrigger;
  final String? speechBubble;
  final Widget? heldWidget;
  final Widget? inHandSweepProp;

  @override
  State<ChibiAvatar> createState() => _ChibiAvatarState();
}

class _ChibiAvatarState extends State<ChibiAvatar>
    with TickerProviderStateMixin {
  late final AnimationController _loopController;
  late final AnimationController _squashController;
  bool _hasRiveFile = false;

  bool _needsParticleLoop(ChibiMood mood) {
    switch (mood) {
      case ChibiMood.musicChill:
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
      case ChibiMood.dizzy:
      case ChibiMood.sleepy:
      case ChibiMood.charging:
      case ChibiMood.angry:
      case ChibiMood.cheeringGame:
      case ChibiMood.waving:
      case ChibiMood.held:
      case ChibiMood.happy:
      case ChibiMood.lounging:
        return true;
      default:
        return false;
    }
  }

  void _syncLoopTicker() {
    if (_needsParticleLoop(widget.mood)) {
      if (!_loopController.isAnimating) {
        _loopController.repeat();
      }
    } else if (_loopController.isAnimating) {
      _loopController.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _loopController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _syncLoopTicker();

    _squashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );

    _checkRiveAsset();
  }

  Future<void> _checkRiveAsset() async {
    final exists = await RiveAssetProbe.hasRiveAsset(widget.pack.riveAsset);
    if (mounted && exists != _hasRiveFile) {
      setState(() => _hasRiveFile = exists);
    }
  }

  @override
  void didUpdateWidget(covariant ChibiAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pack.riveAsset != widget.pack.riveAsset) {
      _checkRiveAsset();
    }
    if (widget.squashTrigger != oldWidget.squashTrigger) {
      _squashController.forward(from: 0);
    }
    if (widget.mood != oldWidget.mood) {
      _syncLoopTicker();
    }
  }

  @override
  void dispose() {
    _loopController.dispose();
    _squashController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final boxW = widget.size * 1.24;
    final boxH = widget.size * 1.32;
    // SpineMeshChibiRig now supports ALL 14 Genshin-chibi expressions + all 4-side animations!
    // Keep ArticulatedChibiRig ONLY for Hold-By-Limb multi-limb smears, falling, and explicit lounge.
    final use4SideMesh = !_hasRiveFile &&
        widget.holdZone == HoldZone.none &&
        widget.inHandSweepProp == null &&
        (widget.mood == ChibiMood.idle ||
            widget.mood == ChibiMood.walking ||
            widget.mood == ChibiMood.running ||
            widget.mood == ChibiMood.sitting ||
            widget.mood == ChibiMood.waving ||
            widget.mood == ChibiMood.hopping ||
            widget.mood == ChibiMood.musicChill ||
            widget.mood == ChibiMood.musicUpbeat ||
            widget.mood == ChibiMood.musicHype ||
            widget.mood == ChibiMood.dizzy ||
            widget.mood == ChibiMood.sleepy ||
            widget.mood == ChibiMood.watchingVideo ||
            widget.mood == ChibiMood.cheeringGame ||
            widget.mood == ChibiMood.angry ||
            widget.mood == ChibiMood.carryingPlatform ||
            widget.mood == ChibiMood.pressingElevatorButton ||
            widget.mood == ChibiMood.ridingElevator ||
            widget.mood == ChibiMood.groundSplat ||
            widget.mood == ChibiMood.roofSplat ||
            widget.mood == ChibiMood.fallingSplat ||
            widget.mood == ChibiMood.wallSplat ||
            widget.mood == ChibiMood.wallSlide ||
            widget.mood == ChibiMood.wallSlideCrumple ||
            widget.mood == ChibiMood.flying ||
            widget.mood == ChibiMood.carryingBox);

    final SpineMeshPreset meshPreset = switch (widget.mood) {
      ChibiMood.walking => SpineMeshPreset.seamlessWalk,
      ChibiMood.running => SpineMeshPreset.seamlessRun,
      ChibiMood.sitting => SpineMeshPreset.cozySit,
      ChibiMood.waving => SpineMeshPreset.stretchyWave,
      ChibiMood.hopping => SpineMeshPreset.happyHop,
      ChibiMood.musicChill ||
      ChibiMood.musicUpbeat ||
      ChibiMood.musicHype =>
        SpineMeshPreset.musicGroove,
      ChibiMood.dizzy => SpineMeshPreset.dizzyWobble,
      ChibiMood.sleepy => SpineMeshPreset.sleepyNap,
      ChibiMood.watchingVideo => SpineMeshPreset.watchVideo,
      ChibiMood.cheeringGame => SpineMeshPreset.cheerGame,
      ChibiMood.angry => SpineMeshPreset.angryStomp,
      ChibiMood.carryingPlatform => SpineMeshPreset.carryWoodPlatform,
      ChibiMood.pressingElevatorButton =>
        SpineMeshPreset.pressElevatorButton,
      ChibiMood.ridingElevator => SpineMeshPreset.rideElevatorStand,
      ChibiMood.groundSplat => SpineMeshPreset.groundSplat,
      ChibiMood.roofSplat => SpineMeshPreset.roofSplat,
      ChibiMood.fallingSplat => SpineMeshPreset.fallingSplat,
      ChibiMood.wallSplat => SpineMeshPreset.wallSplat,
      ChibiMood.wallSlide => SpineMeshPreset.wallSlide,
      ChibiMood.wallSlideCrumple => SpineMeshPreset.wallSlideCrumple,
      ChibiMood.flying => SpineMeshPreset.flyingAir,
      ChibiMood.carryingBox => SpineMeshPreset.carrySitBox,
      _ => SpineMeshPreset.idleLookSides,
    };
    final ChibiDirection meshDir = switch (widget.mood) {
      ChibiMood.walking ||
      ChibiMood.running ||
      ChibiMood.sitting ||
      ChibiMood.carryingPlatform ||
      ChibiMood.pressingElevatorButton ||
      ChibiMood.ridingElevator ||
      ChibiMood.groundSplat ||
      ChibiMood.roofSplat ||
      ChibiMood.fallingSplat ||
      ChibiMood.wallSplat ||
      ChibiMood.wallSlide ||
      ChibiMood.wallSlideCrumple ||
      ChibiMood.flying ||
      ChibiMood.carryingBox =>
        widget.facingRight ? ChibiDirection.right90 : ChibiDirection.left270,
      ChibiMood.watchingVideo || ChibiMood.cheeringGame =>
        widget.facingRight
            ? ChibiDirection.backRight135
            : ChibiDirection.backLeft225,
      _ => ChibiDirection.front0,
    };

    // Build the heavy character widget ONCE — never rebuilt on particle/squash ticks!
    final Widget characterChild = _hasRiveFile
        ? RiveChibiView(
            pack: widget.pack,
            mood: widget.mood,
            size: widget.size,
            facingRight: widget.facingRight,
            tapTrigger: widget.tapTrigger,
            landTrigger: widget.squashTrigger,
          )
        : use4SideMesh
            ? SpineMeshChibiRig(
                direction: meshDir,
                preset: meshPreset,
                size: widget.size,
                autoSmoothTurn: true,
                expressionOverride: widget.expressionOverride,
                mouthOverride: widget.mouthOverride,
              )
            : Transform(
                alignment: Alignment.center,
                transform: Matrix4.diagonal3Values(
                  widget.facingRight ? 1.0 : -1.0,
                  1.0,
                  1.0,
                ),
                child: ArticulatedChibiRig(
                  mood: widget.mood,
                  holdZone: widget.holdZone,
                  expressionOverride: widget.expressionOverride,
                  mouthOverride: widget.mouthOverride,
                  dragTilt: widget.dragTilt,
                  size: widget.size,
                  heldBetweenHandsProp: widget.inHandSweepProp,
                ),
              );

    return SizedBox(
      width: boxW,
      height: boxH,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          // Ground contact shadow directly beneath her planted sneakers
          if (widget.mood != ChibiMood.held &&
              widget.mood != ChibiMood.falling &&
              widget.mood != ChibiMood.catchingAir &&
              widget.mood != ChibiMood.watchingVideo &&
              widget.mood != ChibiMood.cheeringGame &&
              widget.mood != ChibiMood.ridingElevator &&
              widget.mood != ChibiMood.groundSplat &&
              widget.mood != ChibiMood.roofSplat &&
              widget.mood != ChibiMood.fallingSplat &&
              widget.mood != ChibiMood.wallSplat &&
              widget.mood != ChibiMood.wallSlide &&
              widget.mood != ChibiMood.wallSlideCrumple &&
              widget.mood != ChibiMood.flying &&
              widget.mood != ChibiMood.sitting)
            Positioned(
              bottom: 2,
              child: Container(
                width: widget.size * 0.56,
                height: 10,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),

          // Cozy pillow ONLY for the explicit Lay-Back Lounge preset (never shown during 4-side mesh!)
          if (!use4SideMesh &&
              (widget.mood == ChibiMood.sleepy ||
                  widget.mood == ChibiMood.lounging))
            Positioned(
              bottom: 2,
              child: _SleepyPillow(
                width: widget.size *
                    (widget.mood == ChibiMood.lounging ? 0.96 : 0.88),
              ),
            ),

          // Charging golden-cyan energy aura (isolated AnimatedBuilder INSIDE Positioned!)
          if (widget.mood == ChibiMood.charging)
            Positioned(
              bottom: 8,
              child: AnimatedBuilder(
                animation: _loopController,
                builder: (_, _) {
                  final t = _loopController.value * 2 * math.pi;
                  return Container(
                    width: widget.size * (0.92 + math.sin(t * 4) * 0.07),
                    height: widget.size * (0.92 + math.sin(t * 4) * 0.07),
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          Color(0x66FFE066),
                          Color(0x334CE8FF),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),

          // Main Character wrapped in isolated GPU squash Transform (Positioned OUTSIDE!)
          Positioned(
            bottom: 4,
            child: AnimatedBuilder(
              animation: _squashController,
              child: characterChild,
              builder: (_, child) {
                // Keep the same parent across landing so the character's
                // ticker, pose and image state survive both transitions.
                final s = _squashController.isAnimating
                    ? math.sin(_squashController.value * math.pi)
                    : 0.0;
                final scaleX = 1.0 + s * 0.14;
                final scaleY = 1.0 - s * 0.12;
                final squashDy = s * 5.0;
                return Transform.translate(
                  offset: Offset(0, squashDy),
                  child: Transform(
                    alignment: Alignment.bottomCenter,
                    transform: Matrix4.diagonal3Values(scaleX, scaleY, 1.0),
                    child: child,
                  ),
                );
              },
            ),
          ),

          // Optional prop held overhead (e.g. caught deleted app icon)
          if (widget.heldWidget != null)
            Positioned(top: 0, child: widget.heldWidget!),

          // Floating mood particles (ONLY rebuilt when mood actually has particles!)
          if (_needsParticleLoop(widget.mood))
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _loopController,
                builder: (_, _) {
                  final t = _loopController.value * 2 * math.pi;
                  return Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: _buildMoodParticles(t),
                  );
                },
              ),
            ),

          // Optional sticker speech bubble (placed BELOW Melo during roofSplat so it's never cut off!)
          if (widget.speechBubble != null &&
              widget.speechBubble!.isNotEmpty)
            Positioned(
              top: widget.mood == ChibiMood.roofSplat ? null : -4,
              bottom: widget.mood == ChibiMood.roofSplat ? 6 : null,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFF472549),
                    width: 2,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Text(
                  widget.speechBubble!,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF3A2D54),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildMoodParticles(double t) {
    final s = widget.size;
    switch (widget.mood) {
      case ChibiMood.musicChill:
      case ChibiMood.musicUpbeat:
      case ChibiMood.musicHype:
        final speed = widget.mood == ChibiMood.musicHype
            ? 3.0
            : (widget.mood == ChibiMood.musicUpbeat ? 2.0 : 1.0);
        final p1 = ((_loopController.value * speed) % 1.0);
        final p2 = ((_loopController.value * speed + 0.5) % 1.0);
        final noteColor1 = widget.mood == ChibiMood.musicHype
            ? const Color(0xFFFF4D9D)
            : const Color(0xFF7B68EE);
        final noteColor2 = widget.mood == ChibiMood.musicHype
            ? const Color(0xFF00D2FF)
            : const Color(0xFFFF85B3);
        return [
          Positioned(
            right: 6 + math.sin(p1 * math.pi * 2) * 8,
            bottom: s * (0.45 + p1 * 0.65),
            child: Opacity(
              opacity: (1.0 - p1).clamp(0.0, 1.0),
              child: Text(
                '♪',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: noteColor1,
                  shadows: const [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 8 + math.cos(p2 * math.pi * 2) * 8,
            bottom: s * (0.40 + p2 * 0.65),
            child: Opacity(
              opacity: (1.0 - p2).clamp(0.0, 1.0),
              child: Text(
                '♫',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: noteColor2,
                  shadows: const [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ];

      case ChibiMood.dizzy:
        return List.generate(3, (i) {
          final a = t * 3 + i * (2 * math.pi / 3);
          return Positioned(
            left: s * 0.52 + math.cos(a) * (s * 0.36),
            top: 8 + math.sin(a) * 10,
            child: const Text(
              '✦',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: Color(0xFFFFC93C),
                shadows: [Shadow(color: Color(0xFF5A3E00), blurRadius: 2)],
              ),
            ),
          );
        });

      case ChibiMood.sleepy:
        final z1 = _loopController.value;
        final z2 = (_loopController.value + 0.45) % 1.0;
        return [
          Positioned(
            right: 12 + z1 * 12,
            bottom: s * (0.55 + z1 * 0.45),
            child: Opacity(
              opacity: (1.0 - z1).clamp(0.0, 1.0),
              child: const Text(
                'Z',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF7B8CDE),
                  shadows: [Shadow(color: Colors.white, blurRadius: 3)],
                ),
              ),
            ),
          ),
          Positioned(
            right: 22 + z2 * 10,
            bottom: s * (0.50 + z2 * 0.40),
            child: Opacity(
              opacity: (1.0 - z2).clamp(0.0, 1.0),
              child: const Text(
                'z',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFA7B5F8),
                  shadows: [Shadow(color: Colors.white, blurRadius: 3)],
                ),
              ),
            ),
          ),
        ];

      case ChibiMood.charging:
        return [
          Positioned(
            right: 8,
            top: 12 + math.sin(t * 5) * 4,
            child: const Text(
              '⚡',
              style: TextStyle(
                fontSize: 22,
                shadows: [Shadow(color: Colors.white, blurRadius: 6)],
              ),
            ),
          ),
          Positioned(
            left: 10,
            top: 24 + math.cos(t * 5) * 4,
            child: const Text(
              '✦',
              style: TextStyle(
                fontSize: 16,
                color: Color(0xFF00E5FF),
                shadows: [Shadow(color: Colors.white, blurRadius: 4)],
              ),
            ),
          ),
        ];

      case ChibiMood.watchingVideo:
        // Keep video watching clean — Melo already has her real popcorn bucket on the elevator plate!
        return const [];

      case ChibiMood.angry:
        final puff = (_loopController.value * 2.5) % 1.0;
        return [
          Positioned(
            right: 8,
            top: 10 + math.sin(t * 14) * 2.5,
            child: const Text(
              '💢',
              style: TextStyle(
                fontSize: 18,
                shadows: [Shadow(color: Colors.white, blurRadius: 4)],
              ),
            ),
          ),
          Positioned(
            left: 8,
            bottom: s * (0.52 + puff * 0.28),
            child: Opacity(
              opacity: (1.0 - puff).clamp(0.0, 1.0),
              child: const Text(
                '💨',
                style: TextStyle(fontSize: 15),
              ),
            ),
          ),
        ];

      case ChibiMood.cheeringGame:
        final p1 = (_loopController.value * 2.2) % 1.0;
        final p2 = ((_loopController.value * 2.2) + 0.5) % 1.0;
        return [
          Positioned(
            right: 6 + math.sin(p1 * math.pi * 2) * 8,
            bottom: s * (0.48 + p1 * 0.62),
            child: Opacity(
              opacity: (1.0 - p1).clamp(0.0, 1.0),
              child: const Text(
                '⭐',
                style: TextStyle(
                  fontSize: 18,
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 6 + math.cos(p2 * math.pi * 2) * 8,
            bottom: s * (0.44 + p2 * 0.62),
            child: Opacity(
              opacity: (1.0 - p2).clamp(0.0, 1.0),
              child: const Text(
                '💜',
                style: TextStyle(
                  fontSize: 17,
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ];

      case ChibiMood.waving:
        final w = _loopController.value;
        return [
          Positioned(
            left: 10 + math.sin(t * 2) * 5,
            bottom: s * (0.68 + w * 0.28),
            child: Opacity(
              opacity: (1.0 - w).clamp(0.0, 1.0),
              child: const Text(
                '✦',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFFFA94D),
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 26,
            bottom: s * (0.78 + ((w + 0.45) % 1.0) * 0.24),
            child: Opacity(
              opacity: (1.0 - ((w + 0.45) % 1.0)).clamp(0.0, 1.0),
              child: const Text(
                '♪',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF7B68EE),
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ];

      case ChibiMood.held:
        final p = (_loopController.value * 3.0) % 1.0;
        final inverted = widget.holdZone.isInverted;
        return [
          Positioned(
            right: 10 + math.sin(t * 5) * 4,
            top: inverted ? null : (14 + p * 14),
            bottom: inverted ? (16 + p * 16) : null,
            child: Opacity(
              opacity: (1.0 - p).clamp(0.0, 1.0),
              child: const Text(
                '💦',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
          Positioned(
            left: 8 + math.cos(t * 6) * 4,
            top: inverted ? null : 24,
            bottom: inverted ? 24 : null,
            child: const Text(
              '!!',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: Color(0xFFFF5C8A),
                shadows: [Shadow(color: Colors.white, blurRadius: 3)],
              ),
            ),
          ),
        ];

      case ChibiMood.happy:
        final h = _loopController.value;
        return [
          Positioned(
            right: 14,
            bottom: s * (0.72 + h * 0.35),
            child: Opacity(
              opacity: (1.0 - h).clamp(0.0, 1.0),
              child: const Text(
                '♥',
                style: TextStyle(
                  fontSize: 18,
                  color: Color(0xFFFF5C93),
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ];

      case ChibiMood.lounging:
        final l = _loopController.value;
        return [
          Positioned(
            right: 12 + math.sin(t * 2) * 5,
            bottom: s * (0.62 + l * 0.28),
            child: Opacity(
              opacity: (1.0 - l).clamp(0.0, 1.0),
              child: const Text(
                '♪',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFA78BFA),
                  shadows: [Shadow(color: Colors.white, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ];

      default:
        return const [];
    }
  }
}

class _SleepyPillow extends StatelessWidget {
  const _SleepyPillow({required this.width});
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: 24,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFFE4F2), Color(0xFFE0D7FF)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF5D4B7A), width: 2.5),
      ),
    );
  }
}
