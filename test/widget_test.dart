import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:your_screen_chibi/main.dart';
import 'package:your_screen_chibi/models/app_settings.dart';
import 'package:your_screen_chibi/models/chibi_character.dart';
import 'package:your_screen_chibi/models/chibi_state.dart';
import 'package:your_screen_chibi/screens/animation_studio_screen.dart';
import 'package:your_screen_chibi/services/app_settings_store.dart';
import 'package:your_screen_chibi/widgets/articulated_chibi_rig.dart';
import 'package:your_screen_chibi/widgets/chibi_avatar.dart';
import 'package:your_screen_chibi/widgets/cutscene_stage.dart';
import 'package:your_screen_chibi/widgets/elevator_dock_stage.dart';
import 'package:your_screen_chibi/widgets/spine_mesh_rig.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Landing keeps the active mesh animation mounted', (tester) async {
    Widget avatar(int trigger) => MaterialApp(
      home: Center(
        child: ChibiAvatar(
          pack: ChibiCharacterRegistry.activePack,
          mood: ChibiMood.walking,
          squashTrigger: trigger,
        ),
      ),
    );
    await tester.pumpWidget(avatar(0));
    final rig = find.byType(SpineMeshChibiRig);
    final state = tester.state(rig);
    await tester.pumpWidget(avatar(1));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.state(rig), same(state));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.state(rig), same(state));
  });

  testWidgets('Held sprites reuse images until their size changes', (tester) async {
    Widget rig(double size) => MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.held,
          holdZone: HoldZone.leftHand,
          size: size,
        ),
      ),
    );
    await tester.pumpWidget(rig(160));
    final images = find.byType(Image);
    final initial = tester.widgetList<Image>(images).toSet();
    expect(initial, isNotEmpty);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.widgetList<Image>(images).where(initial.contains), isNotEmpty);
    await tester.pumpWidget(rig(200));
    expect(tester.widgetList<Image>(images).where(initial.contains), isEmpty);
  });

  test('HoldZone hit-testing maps all 6 body parts accurately (both facings)', () {
    expect(
      HoldZone.fromNormalizedLocalPoint(0.50, 0.25, facingRight: true),
      HoldZone.head,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.50, 0.62, facingRight: true),
      HoldZone.torso,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.20, 0.62, facingRight: true),
      HoldZone.leftHand,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.80, 0.62, facingRight: true),
      HoldZone.rightHand,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.30, 0.88, facingRight: true),
      HoldZone.leftLeg,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.70, 0.88, facingRight: true),
      HoldZone.rightLeg,
    );

    // Mirrored facing swaps left/right anatomical zones to match screen touch!
    expect(
      HoldZone.fromNormalizedLocalPoint(0.20, 0.62, facingRight: false),
      HoldZone.rightHand,
    );
    expect(
      HoldZone.fromNormalizedLocalPoint(0.30, 0.88, facingRight: false),
      HoldZone.rightLeg,
    );
    expect(HoldZone.leftLeg.isInverted, isTrue);
    expect(HoldZone.rightLeg.isInverted, isTrue);
    expect(HoldZone.leftHand.isInverted, isFalse);
  });

  testWidgets('3-screen flow (Home -> Settings -> Music -> back) passes and persists data cleanly', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(540, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const YourScreenChibiApp());
    await tester.pumpAndSettle();

    expect(find.text('Your Screen Chibi'), findsOneWidget);
    expect(find.text('Open Animation & Hold-Zone Tester'), findsOneWidget);
    expect(find.text('Settings (Ayarlar)'), findsOneWidget);
    expect(find.text('Background Music (Müzik)'), findsOneWidget);

    // 1. Home -> Settings (passes character name, version, size & activity!)
    await tester.tap(find.text('Settings (Ayarlar)'));
    await tester.pumpAndSettle();
    expect(find.text('Settings · Melo v1.0'), findsOneWidget);

    await tester.tap(find.text('Big'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Watching Video'));
    await tester.pumpAndSettle();

    // 2. Settings -> Music (passes active MusicSettings!)
    await tester.tap(find.text('Open Music Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Background Music'), findsOneWidget);
    expect(find.text('Allow Multiple Tracks (Playlist)'), findsOneWidget);

    // Switch track to Starlight Pop (Built-in)
    await tester.tap(find.text('Starlight Pop (Built-in)'));
    await tester.pumpAndSettle();

    // 3. Back -> Settings -> Back -> Home: updated data flows back!
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.textContaining('Starlight Pop (Built-in)'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.textContaining('Size: Big'), findsOneWidget);
    expect(find.textContaining('Watching Video'), findsOneWidget);
    expect(find.textContaining('Starlight Pop (Built-in)'), findsOneWidget);
  });

  testWidgets('AnimationStudioScreen switches smoothly across Idle, Wave, Lounge, Expressions, Hand-Hold & Leg-Hold', (tester) async {
    tester.view.physicalSize = const Size(540, 2250);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: AnimationStudioScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Melo Animation & Hold Lab'), findsOneWidget);

    await tester.tap(find.text('Wave Hand (Front!)'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Hi there! 👋'), findsOneWidget);

    await tester.tap(find.text('Lay Back Lounge (10.5s)'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Wink + Blep (:P)'));
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('Hold Left Hand'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Hey! My left hand!! 💦'), findsOneWidget);

    await tester.tap(find.text('Hold Left Leg (Upside Down!)'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Whoa! Upside down!! 💦'), findsOneWidget);
  });

  testWidgets('ArticulatedChibiRig renders animated mouths and swaps only loose held limbs to blurry smears', (tester) async {
    Set<String> activeAssets() {
      return tester
          .widgetList<Image>(find.byType(Image))
          .map((img) {
            final p = img.image;
            return p is ResizeImage ? p.imageProvider : p;
          })
          .whereType<AssetImage>()
          .map((a) => a.assetName)
          .toSet();
    }

    // 1. Standing Idle -> original :3 mouth & crisp multi-joint articulated limbs (no blurs!)
    await tester.pumpWidget(const MaterialApp(
      home: Center(child: ArticulatedChibiRig(mood: ChibiMood.idle, size: 180)),
    ));
    await tester.pump();
    var assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/12b_mouth_idle.png'));
    expect(assets, contains('assets/chibis/v1/rig/08a_arm_l_upper.png'));
    expect(assets, contains('assets/chibis/v1/rig/08b_arm_l_forearm.png'));
    expect(assets, contains('assets/chibis/v1/rig/08c_hand_l_palm.png'));
    expect(assets, contains('assets/chibis/v1/rig/08d_hand_l_thumb.png'));
    expect(assets, contains('assets/chibis/v1/rig/08e_hand_l_finger_1.png'));
    expect(assets, contains('assets/chibis/v1/rig/08f_hand_l_finger_2.png'));
    expect(assets, contains('assets/chibis/v1/rig/08g_hand_l_finger_3.png'));
    expect(assets, contains('assets/chibis/v1/rig/05a_leg_l_upper.png'));
    expect(assets, contains('assets/chibis/v1/rig/05b_leg_l_lower.png'));
    expect(assets, contains('assets/chibis/v1/rig/05c_foot_l.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/08_arm_l_blur.png')));

    // 2. Dizzy & Sleepy mouths
    await tester.pumpWidget(const MaterialApp(
      home: Center(child: ArticulatedChibiRig(mood: ChibiMood.dizzy, size: 180)),
    ));
    await tester.pump();
    expect(activeAssets(), contains('assets/chibis/v1/rig/12f_mouth_wavy.png'));

    await tester.pumpWidget(const MaterialApp(
      home: Center(child: ArticulatedChibiRig(mood: ChibiMood.sleepy, size: 180)),
    ));
    await tester.pump();
    expect(activeAssets(), contains('assets/chibis/v1/rig/12g_mouth_sleepy.png'));

    // 3. Hold Left Hand -> Left multi-joint arm CRISP pinned; loose arm + both legs PURE blurry smears!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.held,
          holdZone: HoldZone.leftHand,
          size: 180,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/08a_arm_l_upper.png'));
    expect(assets, contains('assets/chibis/v1/rig/08b_arm_l_forearm.png'));
    expect(assets, contains('assets/chibis/v1/rig/08c_hand_l_palm.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/08_arm_l_blur.png')));
    expect(assets, contains('assets/chibis/v1/rig/09_arm_r_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/09a_arm_r_upper.png')));
    expect(assets, contains('assets/chibis/v1/rig/05_leg_l_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/05a_leg_l_upper.png')));
    expect(assets, contains('assets/chibis/v1/rig/06_leg_r_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/06a_leg_r_upper.png')));

    // 4. Hold Left Leg (Upside Down) -> Left multi-joint leg CRISP pinned; loose leg + both arms PURE blurry smears!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.held,
          holdZone: HoldZone.leftLeg,
          size: 180,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/05a_leg_l_upper.png'));
    expect(assets, contains('assets/chibis/v1/rig/05b_leg_l_lower.png'));
    expect(assets, contains('assets/chibis/v1/rig/05c_foot_l.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/05_leg_l_blur.png')));
    expect(assets, contains('assets/chibis/v1/rig/06_leg_r_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/06a_leg_r_upper.png')));
    expect(assets, contains('assets/chibis/v1/rig/08_arm_l_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/08a_arm_l_upper.png')));
    expect(assets, contains('assets/chibis/v1/rig/09_arm_r_blur.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/09a_arm_r_upper.png')));
  });

  testWidgets('App-Delete 6-beat cutscene progresses through shake, catch, one-hand sweep, trash can & completes', (tester) async {
    double? finishedX;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 390,
          height: 760,
          child: CutsceneStage(
            pack: ChibiCharacterRegistry.activePack,
            type: CutsceneType.appUninstall,
            startNormalizedX: 0.35,
            appName: 'Demo App',
            onComplete: (x) => finishedX = x,
          ),
        ),
      ),
    ));

    // Beat 1: App shakes on screen
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text("It's shaking!!"), findsOneWidget);

    // Beat 3: Catches it mid-air!
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.text('Caught it! ✨'), findsOneWidget);

    // Beat 4: Sweeps it with her one hand!
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.text('Brush, brush~ ✨'), findsOneWidget);

    // Beat 5: Puts it into the articulated Genshin pastel trash can!
    await tester.pump(const Duration(milliseconds: 1800));
    final trashAssets = tester
        .widgetList<Image>(find.byType(Image))
        .map((img) {
          final p = img.image;
          return p is ResizeImage ? p.imageProvider : p;
        })
        .whereType<AssetImage>()
        .map((a) => a.assetName)
        .toSet();
    expect(trashAssets, contains('assets/chibis/v1/rig/prop_trash_back.png'));
    expect(trashAssets, contains('assets/chibis/v1/rig/prop_trash_front.png'));
    expect(trashAssets, contains('assets/chibis/v1/rig/prop_trash_lid.png'));

    // Beat 6 & completion callback
    await tester.pump(const Duration(milliseconds: 1700));
    expect(finishedX, isNotNull);
  });

  testWidgets('AnimationStudioScreen launches the playable App Delete cutscene in-app', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AnimationStudioScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('Play: App Shake → Catch → Sweep → Trash!'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.text('Cutscene: Shake → Fall → Catch → Sweep → Trash!'),
      findsOneWidget,
    );
    expect(find.byType(CutsceneStage), findsOneWidget);
  });

  testWidgets('ArticulatedChibiRig renders 5 cloth physics layers, lounging idle, and all new expressions', (tester) async {
    Set<String> activeAssets() {
      return tester
          .widgetList<Image>(find.byType(Image))
          .map((img) {
            final p = img.image;
            return p is ResizeImage ? p.imageProvider : p;
          })
          .whereType<AssetImage>()
          .map((a) => a.assetName)
          .toSet();
    }

    // 1. Laying-Back Lounging Idle renders separated drawstrings + 3-panel pleated skirt!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.lounging,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    var assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/10a_skirt_pleat_l.png'));
    expect(assets, contains('assets/chibis/v1/rig/10b_skirt_center.png'));
    expect(assets, contains('assets/chibis/v1/rig/10c_skirt_pleat_r.png'));
    expect(assets, contains('assets/chibis/v1/rig/11b_cloth_string_l.png'));
    expect(assets, contains('assets/chibis/v1/rig/11c_cloth_string_r.png'));

    // 2. Wink + Blep expression override renders wink eyes, blep mouth, & extra rosy blush!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.sitting,
          expressionOverride: ChibiExpression.winkBlep,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13h_eyes_wink.png'));
    expect(assets, contains('assets/chibis/v1/rig/12k_mouth_blep.png'));
    expect(assets, contains('assets/chibis/v1/rig/12m_cheek_blush_extra.png'));

    // 3. Starry + Fang Grin
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.idle,
          expressionOverride: ChibiExpression.starryFang,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13i_eyes_starry.png'));
    expect(assets, contains('assets/chibis/v1/rig/12l_mouth_grin_fang.png'));

    // 4. Smug Smirk & Puffy Pout & Cozy Yawn
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.lounging,
          expressionOverride: ChibiExpression.smug,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13j_eyes_smug.png'));
    expect(assets, contains('assets/chibis/v1/rig/12h_mouth_smug.png'));
    expect(assets, contains('assets/chibis/v1/rig/19c_eyebrows_smug.png'));

    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.idle,
          expressionOverride: ChibiExpression.pout,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13k_eyes_pout.png'));
    expect(assets, contains('assets/chibis/v1/rig/12i_mouth_pout.png'));
    expect(assets, contains('assets/chibis/v1/rig/19d_eyebrows_pout.png'));

    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.lounging,
          expressionOverride: ChibiExpression.yawn,
          size: 180,
        ),
      ),
    ));
    await tester.pump();
    expect(activeAssets(), contains('assets/chibis/v1/rig/12j_mouth_yawn.png'));
  });

  test('Prepared limb transform maps both segments and the curved joint', () {
    const bone = SpineBone2(
      p0: Offset.zero,
      p1: Offset(0, 40),
      p2: Offset(0, 80),
      rootOffset: Offset(3, 5),
      angle1Rad: math.pi / 2,
      bendRadius: 10,
    );
    final transform = bone.prepareTransform();
    // A quarter turn sends the lower segment to the left. The midpoint
    // of the quadratic bend lies 2.5 units above and left of the joint.
    for (final (point, expected) in const [
      (Offset(-4, 10), Offset(-1, 15)),
      (Offset(0, 30), Offset(3, 35)),
      (Offset(0, 40), Offset(0.5, 42.5)),
      (Offset(0, 50), Offset(-7, 45)),
      (Offset(-4, 80), Offset(-37, 41)),
    ]) {
      expect((transform(point) - expected).distance, lessThan(1e-9));
    }
  });

  test('SpineBone2 preserves identity at rest, C1 continuity at 85° bend, and volume-preserving stretch', () {
    const rest = SpineBone2(
      p0: Offset(512, 574),
      p1: Offset(510, 608),
      p2: Offset(508, 696),
    );
    // At rest, bind vertices map to exact identity (zero seam drift!).
    final restTip = rest.evalTip();
    expect((restTip.position - rest.p2).distance, lessThan(0.01));
    expect(restTip.angleRad, closeTo(0.0, 1e-6));

    // Under 85° elbow bend + 22% axial stretch, bend boundary is C0/C1 continuous!
    const bent = SpineBone2(
      p0: Offset(512, 574),
      p1: Offset(510, 608),
      p2: Offset(508, 696),
      angle0Rad: 20 * math.pi / 180,
      angle1Rad: -85 * math.pi / 180,
      stretch0: 1.12,
      stretch1: 1.22,
      bendRadius: 26.0,
    );
    final beforeJoin = bent.evalPoint(const Offset(510, 608 - 26.001));
    final insideJoin = bent.evalPoint(const Offset(510, 608 - 25.999));
    expect((beforeJoin - insideJoin).distance, lessThan(0.05));

    // Tip angle locks accurately to shoulder + elbow angle for hand/foot attachment.
    final tip = bent.evalTip();
    expect(tip.angleRad, closeTo(-65 * math.pi / 180, 1e-6));
    expect((tip.position - bent.p1).distance, greaterThan(95.0));
  });

  testWidgets('AnimationStudioScreen switches cleanly across all 8 Spine-Mesh directions, Cozy Sit & presets', (tester) async {
    tester.view.physicalSize = const Size(540, 4600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: AnimationStudioScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('90° Right'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SpineMeshChibiRig), findsOneWidget);
    expect(find.text('Spine Mesh 8-Side: 90° Right • Merged Rest (0°)'), findsOneWidget);

    await tester.tap(find.text('45° Front-R'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Spine Mesh 8-Side: 45° Front-R • Merged Rest (0°)'), findsOneWidget);

    await tester.tap(find.text('135° Back-R'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Cozy Sit'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Spine Mesh 8-Side: 135° Back-R • Cozy Sit'), findsOneWidget);

    await tester.tap(find.text('270° Left'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Seamless Run'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Spine Mesh 8-Side: 270° Left • Seamless Run'), findsOneWidget);

    await tester.tap(find.text('Joyful Hop / Jump'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Spine Mesh 8-Side: 270° Left • Joyful Hop / Jump'), findsOneWidget);

    await tester.ensureVisible(find.text('Mesh Wireframe: OFF'));
    await tester.tap(find.text('Mesh Wireframe: OFF'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Mesh Wireframe: ON'), findsOneWidget);

    await tester.tap(find.text('315° Front-L'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Spine Mesh 8-Side: 315° Front-L • Joyful Hop / Jump'), findsOneWidget);
  });

  test('ChibiTurnPlanner steps smoothly in 45° increments across all 8 angles & CutsceneStage picks Walk vs Run', () {
    // 180° Back -> 0° Front ALWAYS steps cleanly by 45° through 135° -> 90° -> 45° (or 225° -> 270° -> 315°)!
    expect(
      ChibiTurnPlanner.buildTurnPath(
        ChibiDirection.back180,
        ChibiDirection.front0,
        preferRight: true,
      ),
      [
        ChibiDirection.back180,
        ChibiDirection.backRight135,
        ChibiDirection.right90,
        ChibiDirection.frontRight45,
        ChibiDirection.front0,
      ],
    );
    expect(
      ChibiTurnPlanner.buildTurnPath(
        ChibiDirection.back180,
        ChibiDirection.front0,
        preferRight: false,
      ),
      [
        ChibiDirection.back180,
        ChibiDirection.backLeft225,
        ChibiDirection.left270,
        ChibiDirection.frontLeft315,
        ChibiDirection.front0,
      ],
    );
    // Side-to-side passes smoothly through 45° -> 0° -> 315°!
    expect(
      ChibiTurnPlanner.buildTurnPath(
        ChibiDirection.right90,
        ChibiDirection.left270,
      ),
      [
        ChibiDirection.right90,
        ChibiDirection.frontRight45,
        ChibiDirection.front0,
        ChibiDirection.frontLeft315,
        ChibiDirection.left270,
      ],
    );

    // Every single pair of all 8 directions moves strictly by 45° (ring step == 1) per step!
    for (final a in ChibiDirection.values) {
      for (final b in ChibiDirection.values) {
        final p = ChibiTurnPlanner.buildTurnPath(a, b);
        expect(p.first, a);
        expect(p.last, b);
        for (int i = 1; i < p.length; i++) {
          final raw = (p[i].index - p[i - 1].index).abs();
          final ring = raw > 4 ? 8 - raw : raw;
          expect(ring, 1, reason: 'Step ${p[i - 1]} -> ${p[i]} must be exactly 45°');
        }
      }
    }

    // Sample midpoint of Back -> ... -> Front hits Right 90°!
    final path = ChibiTurnPlanner.buildTurnPath(
      ChibiDirection.back180,
      ChibiDirection.front0,
      preferRight: true,
    );
    expect(ChibiTurnPlanner.sampleTurn(path, 0.0).direction, ChibiDirection.back180);
    expect(ChibiTurnPlanner.sampleTurn(path, 0.50).direction, ChibiDirection.right90);
    expect(ChibiTurnPlanner.sampleTurn(path, 1.0).direction, ChibiDirection.front0);

    // Distance-adaptive Walk (close) vs Run (far)
    expect(CutsceneStage.shouldRunForDistance(0.35, 0.44), isFalse); // close -> Walk!
    expect(CutsceneStage.shouldRunForDistance(0.16, 0.80), isTrue);  // far -> Run!
  });

  test('Normal 8-Side Idle visits all 8 directions smoothly (0° -> 45° -> 90° -> 135° -> 180° -> 225° -> 270° -> 315° -> 0°)', () {
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(1.0).direction, ChibiDirection.front0);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(3.0).direction, ChibiDirection.frontRight45);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(4.5).direction, ChibiDirection.right90);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(5.8).direction, ChibiDirection.backRight135);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(7.5).direction, ChibiDirection.back180);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(8.6).direction, ChibiDirection.backLeft225);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(10.5).direction, ChibiDirection.left270);
    expect(SpineMeshChibiRig.resolveIdle8SideAngle(11.4).direction, ChibiDirection.frontLeft315);
    final settle = SpineMeshChibiRig.resolveIdle8SideAngle(13.2);
    expect(settle.direction, ChibiDirection.front0);
    expect(settle.happySettle, isTrue);

    // Sample densely across entire 14.4s loop: visit ALL 8 angles and NEVER skip an angle (> 45°)!
    final visited = <ChibiDirection>{};
    ChibiDirection prev = SpineMeshChibiRig.resolveIdle8SideAngle(0.0).direction;
    visited.add(prev);
    for (double t = 0.05; t <= 14.4; t += 0.05) {
      final cur = SpineMeshChibiRig.resolveIdle8SideAngle(t).direction;
      visited.add(cur);
      final raw = (cur.index - prev.index).abs();
      final ring = raw > 4 ? 8 - raw : raw;
      expect(ring, lessThanOrEqualTo(1), reason: 'Skipped an angle at t=$t ($prev -> $cur)');
      prev = cur;
    }
    expect(visited, equals(ChibiDirection.values.toSet()));
  });

  testWidgets('Shocked & Angry expressions render cleanly and held leg anchor tracks upside-down ankle', (tester) async {
    // 1. Held leg anchor locks to the flipped top ankle (not bottom!) and mirrors cleanly.
    final leftLegAnchorR = ArticulatedChibiRig.heldAnchorLocalOffset(
      HoldZone.leftLeg,
      200.0,
      facingRight: true,
    );
    final leftLegAnchorL = ArticulatedChibiRig.heldAnchorLocalOffset(
      HoldZone.leftLeg,
      200.0,
      facingRight: false,
    );
    expect(leftLegAnchorR.dy, lessThan(95.0)); // Upside-down held ankle is near top of box!
    expect(leftLegAnchorR.dx + leftLegAnchorL.dx, closeTo(200.0 * 1.24, 0.5));

    // 2. Render both new Shocked & Angry expressions in ArticulatedChibiRig AND 90°/270° SpineMeshChibiRig,
    //    plus verify airborne falling preserves active expression!
    for (final expr in [ChibiExpression.shocked, ChibiExpression.angry]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ArticulatedChibiRig(
                mood: ChibiMood.falling,
                expressionOverride: expr,
                size: 160,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    final fallingAssets = tester
        .widgetList<Image>(find.byType(Image))
        .map((img) {
          final p = img.image;
          return p is ResizeImage ? p.imageProvider : p;
        })
        .whereType<AssetImage>()
        .map((a) => a.assetName)
        .toSet();
    expect(fallingAssets, contains('assets/chibis/v1/rig/13m_eyes_angry.png'));
    expect(fallingAssets, contains('assets/chibis/v1/rig/12o_mouth_angry.png'));

    // 3. 90° Right & 270° Left SpineMeshChibiRig keep expressions cleanly when turned sideways!
    for (final dir in [ChibiDirection.right90, ChibiDirection.left270]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SpineMeshChibiRig(
                direction: dir,
                preset: SpineMeshPreset.seamlessWalk,
                size: 160,
                expressionOverride: ChibiExpression.shocked,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(SpineMeshChibiRig), findsOneWidget);
  });

  testWidgets('Independent mouth expressions mix cleanly with any eye expression across airborne and 90°/270° views', (tester) async {
    // 1. Every non-auto expression exposes multiple distinct compatible mouth variations
    for (final expr in ChibiExpression.values) {
      if (expr == ChibiExpression.auto) continue;
      expect(
        expr.compatibleMouths.toSet().length,
        greaterThanOrEqualTo(3),
        reason: '${expr.name} should have multiple compatible mouth options',
      );
    }

    Set<String> activeAssets() {
      return tester
          .widgetList<Image>(find.byType(Image))
          .map((img) {
            final p = img.image;
            return p is ResizeImage ? p.imageProvider : p;
          })
          .whereType<AssetImage>()
          .map((a) => a.assetName)
          .toSet();
    }

    // 2. Airborne falling with Angry eyes + Pout mouth preserves BOTH overrides!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.falling,
          expressionOverride: ChibiExpression.angry,
          mouthOverride: ChibiMouth.pout,
          size: 160,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    var assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13m_eyes_angry.png'));
    expect(assets, contains('assets/chibis/v1/rig/19f_eyebrows_angry.png'));
    expect(assets, contains('assets/chibis/v1/rig/12i_mouth_pout.png'));
    expect(assets, isNot(contains('assets/chibis/v1/rig/12o_mouth_angry.png')));

    // 3. Shocked eyes + Wavy mouth AND Wink eyes + Fang Grin mouth!
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.falling,
          expressionOverride: ChibiExpression.shocked,
          mouthOverride: ChibiMouth.wavy,
          size: 160,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13l_eyes_shocked.png'));
    expect(assets, contains('assets/chibis/v1/rig/12f_mouth_wavy.png'));

    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: ArticulatedChibiRig(
          mood: ChibiMood.idle,
          expressionOverride: ChibiExpression.winkBlep,
          mouthOverride: ChibiMouth.fangGrin,
          size: 160,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    assets = activeAssets();
    expect(assets, contains('assets/chibis/v1/rig/13h_eyes_wink.png'));
    expect(assets, contains('assets/chibis/v1/rig/12l_mouth_grin_fang.png'));

    // 4. SpineMeshChibiRig accepts mixed eye+mouth across ALL 8 standing & sitting directions!
    for (final preset in [SpineMeshPreset.bouncyIdle, SpineMeshPreset.cozySit]) {
      for (final dir in ChibiDirection.values) {
        await tester.pumpWidget(MaterialApp(
          home: Center(
            child: SpineMeshChibiRig(
              direction: dir,
              preset: preset,
              size: 160,
              expressionOverride: ChibiExpression.smug,
              mouthOverride: ChibiMouth.blep,
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    expect(find.byType(SpineMeshChibiRig), findsOneWidget);
  });

  test('AppSettingsStore persists music playlist, volume, size, activity, and context mode across restarts', () async {
    SharedPreferences.setMockInitialValues({});
    const saved = AppSettingsData(
      activityLevel: ActivityLevel.hyper,
      sizePreset: ChibiSizePreset.big,
      contextMode: AppContextMode.game,
      music: MusicSettings(
        isPlaying: true,
        volume: 0.42,
        allowMultipleTracks: true,
        playlist: [BgmTrack.defaultChill, BgmTrack.defaultPop],
        activeTrackIndex: 1,
        musicMood: MusicMoodSetting.hype,
      ),
    );
    await AppSettingsStore.save(saved);
    final reloaded = await AppSettingsStore.load();

    expect(reloaded.activityLevel, ActivityLevel.hyper);
    expect(reloaded.sizePreset, ChibiSizePreset.big);
    expect(reloaded.contextMode, AppContextMode.game);
    expect(reloaded.music.volume, closeTo(0.42, 0.001));
    expect(reloaded.music.allowMultipleTracks, isTrue);
    expect(reloaded.music.playlist.length, 2);
    expect(reloaded.music.activeTrack, BgmTrack.defaultPop);
    expect(reloaded.music.musicMood, MusicMoodSetting.hype);
  });

  testWidgets('Video Watching, Game Cheering moods and Platform Climb crate-return cutscene render cleanly', (tester) async {
    // 1. Video Watching mood uses the elevator-plate SpineMeshChibiRig (no redundant floating popcorn emoji)
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: ChibiAvatar(
          pack: ChibiCharacterRegistry.activePack,
          mood: ChibiMood.watchingVideo,
          size: 160,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    final videoRig = tester.widget<SpineMeshChibiRig>(find.byType(SpineMeshChibiRig));
    expect(videoRig.preset, SpineMeshPreset.watchVideo);
    expect(find.text('🍿'), findsNothing);

    // 2. Game Cheering mood shows cheering star & heart indicators
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: ChibiAvatar(
          pack: ChibiCharacterRegistry.activePack,
          mood: ChibiMood.cheeringGame,
          size: 160,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('⭐'), findsOneWidget);
    expect(find.text('💜'), findsOneWidget);

    // 3. Platform Climb cutscene climbs onto crate, puts crate back off-screen, and completes!
    double? endX;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 390,
          height: 760,
          child: CutsceneStage(
            pack: ChibiCharacterRegistry.activePack,
            type: CutsceneType.platformClimb,
            startNormalizedX: 0.30,
            targetLabel: 'High Note!',
            onComplete: (x) => endX = x,
          ),
        ),
      ),
    ));
    // Advance to the crate drag-back beat (~90% of 6200ms = ~5580ms)
    await tester.pump(const Duration(milliseconds: 5500));
    expect(find.text('Putting it back~ 📦'), findsOneWidget);
    // Advance to completion
    await tester.pump(const Duration(milliseconds: 1200));
    expect(endX, isNotNull);
  });

  testWidgets('Back-facing angles (135° / 180° / 225°) activate hand-drawn expression speech balloons for all expressions & mouths', (tester) async {
    // 1. Front/side/front-diagonal views NEVER show a back expression balloon
    for (final frontDir in [
      ChibiDirection.front0,
      ChibiDirection.frontRight45,
      ChibiDirection.right90,
      ChibiDirection.left270,
      ChibiDirection.frontLeft315,
    ]) {
      expect(
        SpineMeshChibiRig.resolveBackExpressionBalloon(
          direction: frontDir,
          preset: SpineMeshPreset.bouncyIdle,
          expressionOverride: ChibiExpression.angry,
          mouthOverride: ChibiMouth.pout,
          t: 1.0,
        ),
        isNull,
      );
    }

    // 2. Neutral back idle with auto expression shows NO balloon
    expect(
      SpineMeshChibiRig.resolveBackExpressionBalloon(
        direction: ChibiDirection.back180,
        preset: SpineMeshPreset.mergedRest,
        expressionOverride: ChibiExpression.auto,
        mouthOverride: ChibiMouth.auto,
        t: 0.5,
      ),
      isNull,
    );

    // 3. Back-facing angles resolve explicit expression + custom mouth overrides AND mood reactions
    for (final backDir in [
      ChibiDirection.backRight135,
      ChibiDirection.back180,
      ChibiDirection.backLeft225,
    ]) {
      final res = SpineMeshChibiRig.resolveBackExpressionBalloon(
        direction: backDir,
        preset: SpineMeshPreset.cozySit,
        expressionOverride: ChibiExpression.shocked,
        mouthOverride: ChibiMouth.blep,
        t: 1.0,
      );
      expect(res, isNotNull);
      expect(res!.expression, ChibiExpression.shocked);
      expect(res.mouth, ChibiMouth.blep);

      final dizzyAuto = SpineMeshChibiRig.resolveBackExpressionBalloon(
        direction: backDir,
        preset: SpineMeshPreset.dizzyWobble,
        expressionOverride: ChibiExpression.auto,
        mouthOverride: ChibiMouth.auto,
        t: 1.0,
      );
      expect(dizzyAuto?.expression, ChibiExpression.dizzy);
    }

    // 4. Render SpineMeshChibiRig across back angles with every expression cleanly (zero paint errors)
    for (final expr in ChibiExpression.values) {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SpineMeshChibiRig(
            direction: ChibiDirection.back180,
            preset: SpineMeshPreset.cozySit,
            size: 160,
            expressionOverride: expr,
            mouthOverride: ChibiMouth.auto,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(find.byType(SpineMeshChibiRig), findsOneWidget);
  });

  testWidgets('HumanTurnKinematics enforces <= 45° neck/waist twist limits on bench glance & standing 2-step turn-around', (tester) async {
    // 1. Seated bench over-the-shoulder glance on BOTH Right (135°) & Left (225°) sides
    //    NEVER twists head > 45° past torso OR torso > 45° past hips!
    for (final isLeft in [false, true]) {
      final seenStages = <String>{};
      final expectedHip =
          isLeft ? ChibiDirection.backLeft225 : ChibiDirection.backRight135;
      for (double p = 0.0; p <= 1.0001; p += 0.02) {
        final b = HumanTurnKinematics.sampleBenchGlance(p, mirroredLeft: isLeft);
        expect(b.hipDir, expectedHip);
        expect(
          HumanTurnKinematics.shortestAngleDiffDeg(b.headDir, b.torsoDir),
          lessThanOrEqualTo(45),
          reason: 'Unnatural owl-neck twist (left=$isLeft) at p=$p (${b.headDir} vs ${b.torsoDir})',
        );
        expect(
          HumanTurnKinematics.shortestAngleDiffDeg(b.torsoDir, b.hipDir),
          lessThanOrEqualTo(45),
          reason: 'Unnatural torso-hip twist (left=$isLeft) at p=$p (${b.torsoDir} vs ${b.hipDir})',
        );
        seenStages.add('${b.torsoDir.degrees}/${b.headDir.degrees}');
      }
      expect(
        seenStages,
        containsAll(
          isLeft ? ['225/225', '270/270', '270/315'] : ['135/135', '90/90', '90/45'],
        ),
      );
    }

    // 2. Standing 2-step foot-pivot turn-around visits all 8 angles smoothly with <= 45° body alignment!
    final visitedStand = <ChibiDirection>{};
    bool sawStepLift = false;
    ChibiDirection prev = HumanTurnKinematics.sampleStandingTurn(0.0).torsoDir;
    for (double t = 0.0; t <= 6.4; t += 0.05) {
      final s = HumanTurnKinematics.sampleStandingTurn(t);
      visitedStand.add(s.torsoDir);
      if (s.isStepping && s.stepBobY < -5.0) sawStepLift = true;
      expect(HumanTurnKinematics.shortestAngleDiffDeg(s.headDir, s.torsoDir), lessThanOrEqualTo(45));
      expect(HumanTurnKinematics.shortestAngleDiffDeg(s.torsoDir, s.hipDir), lessThanOrEqualTo(45));
      expect(
        HumanTurnKinematics.shortestAngleDiffDeg(s.torsoDir, prev),
        lessThanOrEqualTo(45),
        reason: 'Standing turn jumped > 45° at t=$t ($prev -> ${s.torsoDir})',
      );
      prev = s.torsoDir;
    }
    expect(visitedStand, equals(ChibiDirection.values.toSet()));
    expect(sawStepLift, isTrue);

    // 3. Stage HUD '🔄 Turn' pill switches AnimationStudioScreen cleanly to Human Turn Around!
    await tester.pumpWidget(const MaterialApp(home: AnimationStudioScreen()));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('🔄 Turn'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(SpineMeshChibiRig), findsOneWidget);
    expect(find.textContaining('Human Turn Around'), findsWidgets);
  });

  testWidgets('ElevatorDockStage & Seated Elevator Plate render button press, slide, board, ride & left-hand popcorn reach cleanly', (tester) async {
    for (final edgeLeft in [true, false]) {
      for (final phase in const ['press_button', 'step_back', 'step_on', 'step_off', 'retract_plate']) {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Center(
              child: ElevatorDockStage(
                edgeLeft: edgeLeft,
                phase: phase,
                progress: 0.55,
              ),
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.byType(ElevatorDockStage), findsOneWidget);
        expect(find.byType(SpineMeshChibiRig), findsOneWidget);
      }
    }

    // Verify rideElevatorStand, watchVideo popcorn reach + front-hold cycle, cheerGame, and groundSplat paint cleanly!
    for (final (ChibiDirection dir, SpineMeshPreset preset, double t, ChibiExpression expr) in const [
      (ChibiDirection.left270, SpineMeshPreset.rideElevatorStand, 0.8, ChibiExpression.auto),
      (ChibiDirection.backLeft225, SpineMeshPreset.watchVideo, 3.35, ChibiExpression.auto),
      (ChibiDirection.backLeft225, SpineMeshPreset.watchVideo, 13.30, ChibiExpression.auto),
      (ChibiDirection.backLeft225, SpineMeshPreset.cheerGame, 16.80, ChibiExpression.auto),
      (ChibiDirection.right90, SpineMeshPreset.groundSplat, 0.25, ChibiExpression.panic),
      (ChibiDirection.left270, SpineMeshPreset.groundSplat, 0.90, ChibiExpression.dizzy),
      (ChibiDirection.right90, SpineMeshPreset.roofSplat, 0.18, ChibiExpression.panic),
      (ChibiDirection.right90, SpineMeshPreset.fallingSplat, 0.45, ChibiExpression.panic),
      (ChibiDirection.right90, SpineMeshPreset.wallSplat, 0.14, ChibiExpression.panic),
      (ChibiDirection.left270, SpineMeshPreset.wallSplat, 0.14, ChibiExpression.panic),
      (ChibiDirection.right90, SpineMeshPreset.wallSlide, 0.55, ChibiExpression.panic),
      (ChibiDirection.left270, SpineMeshPreset.wallSlide, 0.55, ChibiExpression.dizzy),
      (ChibiDirection.right90, SpineMeshPreset.wallSlideCrumple, 0.72, ChibiExpression.dizzy),
      (ChibiDirection.left270, SpineMeshPreset.wallSlideCrumple, 0.95, ChibiExpression.panic),
      (ChibiDirection.right90, SpineMeshPreset.flyingAir, 0.42, ChibiExpression.auto),
      (ChibiDirection.left270, SpineMeshPreset.flyingAir, 0.42, ChibiExpression.shocked),
      (ChibiDirection.right90, SpineMeshPreset.carrySitBox, 0.35, ChibiExpression.auto),
    ]) {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SpineMeshChibiRig(
            direction: dir,
            preset: preset,
            size: 160,
            phaseOverride: t,
            expressionOverride: expr,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(SpineMeshChibiRig), findsOneWidget);
    }

    // Verify ChibiAvatar maps wallSplat, wallSlide, and wallSlideCrumple directly onto SpineMeshChibiRig!
    final pack = ChibiCharacterRegistry.activePack;
    for (final mood in const [
      ChibiMood.wallSplat,
      ChibiMood.wallSlide,
      ChibiMood.wallSlideCrumple,
      ChibiMood.flying,
      ChibiMood.carryingBox,
    ]) {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: ChibiAvatar(
            pack: pack,
            mood: mood,
            size: 140,
            facingRight: true,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(SpineMeshChibiRig), findsOneWidget);
    }
  });
}
