package com.yourscreenchibi.your_screen_chibi

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.Choreographer
import android.view.Gravity
import android.view.MotionEvent
import android.view.Surface
import android.view.VelocityTracker
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.FrameLayout
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.random.Random

/**
 * Foreground service that renders Your Screen Chibi grounded along the bottom
 * of your phone's main screen & over other apps using a transparent FlutterView.
 *
 * Features:
 *  - Grounded human stance right on the bottom edge of the screen
 *  - Lively autonomous behavior brain (walking, running, hopping, sitting, looking around)
 *  - Zero-jitter raw-coordinate Hold, Drag, Dangle & Toss with gravity & wall bounces
 *  - Accelerometer shake detection -> dizzy animation
 *  - Battery & charging state -> sleepy pillow / charging spark
 *  - Live system music playback check -> music mood sync
 *  - Real app uninstall detector (ACTION_PACKAGE_REMOVED) -> catches deleted app icon & dunks in trash can
 */
class ChibiOverlayService : Service(), SensorEventListener {

    companion object {
        private const val TAG = "ChibiOverlay"
        const val CHANNEL_ID = "chibi_overlay_channel"
        const val NOTIF_ID = 4201
        const val OVERLAY_METHOD_CHANNEL = "com.yourscreenchibi/overlay"

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        private var instance: ChibiOverlayService? = null

        fun sendToOverlay(method: String, args: Any? = null) {
            instance?.postToOverlay(method, args)
        }

        fun triggerCutscene(type: String, payload: Map<String, Any?> = emptyMap()) {
            instance?.startStageCutscene(type, payload)
        }

        fun setActivityLevel(level: String) {
            instance?.updateActivityLevel(level)
        }

        fun setChibiScale(scale: Float) {
            instance?.updateChibiScale(scale)
        }

        fun triggerHop() {
            instance?.performGroundedHop()
        }

        fun triggerWave() {
            instance?.performGreetingWave()
        }

        fun triggerCozySit() {
            instance?.performCozySit()
        }

        fun triggerLounge() {
            instance?.performCozySit()
        }

        fun triggerIdleLookAround() {
            instance?.performFourSideLookAround()
        }

        fun triggerAppRemovedFromHome(appLabel: String, normX: Float, normY: Float) {
            instance?.handleHomeScreenShortcutRemoved(appLabel, normX, normY)
        }

        fun setContextMode(mode: String) {
            instance?.updateContextMode(mode)
        }

        fun notifyForegroundAppContext(contextType: String) {
            instance?.updateDetectedContext(contextType)
        }

        fun resetContextAndRoaming() {
            instance?.performResetToRoaming()
        }

        fun notifyKeyboardState(isOpen: Boolean, topY: Int) {
            instance?.handleKeyboardState(isOpen, topY)
        }

        fun triggerKeyboardSlamDemo() {
            instance?.performKeyboardSlamDemo()
        }
    }

    private data class CachedApp(val label: String, val iconPng: ByteArray)

    private enum class RoamAction { IDLE, WALK, RUN, SIT, LOUNGE, WAVE }

    private enum class IdleBoxPhase {
        NONE,
        RUN_TO_EDGE,
        CARRY_IN,
        SEATED,
        CARRY_OUT,
        WALK_BACK_IN
    }

    private enum class GravitySide(
        val quarterTurns: Int,
        val gDirX: Float,
        val gDirY: Float
    ) {
        BOTTOM(0, 0f, 1f),
        LEFT(1, -1f, 0f),
        TOP(2, 0f, -1f),
        RIGHT(3, 1f, 0f)
    }

    private enum class ContextPlatformPhase {
        NONE,
        // Playing Game -> Side-rail elevator plate rising to screen middle!
        RUN_TO_BUTTON,
        PRESS_BUTTON,
        STEP_BACK,
        STEP_ON,
        LIFT_UP,
        SIT_SETTLE,
        SEATED,
        STAND_FOR_DESCENT,
        LOWER_DOWN,
        STEP_OFF,
        RETRACT_PLATE,
        // Watching Video -> Cozy wooden platform fetched from screen edge on the ground!
        WOOD_RUN_TO_EDGE,
        WOOD_CARRY_IN,
        WOOD_SEATED,
        WOOD_CARRY_OUT,
        WOOD_WALK_BACK_IN
    }

    private lateinit var windowManager: WindowManager
    private lateinit var mainHandler: Handler
    private var flutterEngine: FlutterEngine? = null
    private var flutterView: FlutterView? = null
    private var overlayContainer: FrameLayout? = null
    private var layoutParams: WindowManager.LayoutParams? = null
    private var overlayChannel: MethodChannel? = null

    private var sensorManager: SensorManager? = null
    private var audioManager: AudioManager? = null
    private val backgroundExecutor = Executors.newSingleThreadExecutor()
    private val cachedApps = ConcurrentHashMap<String, CachedApp>()

    // Screen & grounded window dimensions
    private var screenWidth = 1080
    private var screenHeight = 2400
    private var density = 3f
    private var cachedDisplayRotation = Surface.ROTATION_0
    private var chibiScale = 1.0f
    private var buddyWidthPx = 420
    private var buddyHeightPx = 460
    private var elevatorDockWidthPx = 768
    private var isElevatorDockWindow = false

    // Touch drag & gravity physics state
    private var touchSlop = 16
    private var downRawX = 0f
    private var downRawY = 0f
    private var startWinX = 0
    private var startWinY = 0
    private var lastRawX = 0f
    private var lastRawY = 0f
    private var isDragging = false
    private var isTouchDown = false
    private var currentHoldZone = "torso"
    private var velocityTracker: VelocityTracker? = null
    private var lastDragIpcMs = 0L
    private var lastAppliedWinX = Int.MIN_VALUE
    private var lastAppliedWinY = Int.MIN_VALUE
    private var isScreenInteractive = true

    private val holdDetectRunnable = Runnable {
        if (isTouchDown && !isDragging && !isStageMode && !isUntouchableForContext()) {
            isDragging = true
            isPhysicsActive = false
            pinWindowToHeldLimbAnchor()
            postToOverlay(
                "onDragState",
                mapOf("held" to true, "vx" to 0.0, "holdZone" to currentHoldZone)
            )
        }
    }

    private var posX = 0f
    private var posY = 0f
    private var velX = 0f
    private var velY = 0f
    private var isPhysicsActive = false
    private var isStageMode = false

    // Lively autonomous behavior brain
    private var activityLevel = "lively" // chill | lively | hyper
    private var currentAction = RoamAction.WALK
    private var facingRight = true
    private var roamTargetX = 200f
    private var actionTicksRemaining = 90
    private var isPausedForMood = false
    private var contextModeSetting = "auto" // auto | normal | video | game
    private var detectedContext = "normal" // normal | video | game
    private var isPausedForContext = false
    private var platformPhase = ContextPlatformPhase.NONE
    private var platformEdgeLeft = true
    private var elevatorPhaseTicks = 0

    // Grounded Idle Sitting Box choreography (fetch box from screen edge -> sit on box -> return box!)
    private var idleBoxPhase = IdleBoxPhase.NONE
    private var boxEdgeLeft = true
    private var boxTargetX = 320f
    private var boxSitTicksRemaining = 0

    // Uncut keyboard-launch anticipation & post-rotation hold timers
    private var keyboardAnticipationTicks = 0
    private var keyboardPendingLaunchVelY = 0f
    private var keyboardPendingLaunchVelX = 0f
    private var rotationHoldTicks = 0
    private var statusBarHeightPx = 96f

    // Realistic gravity slam / orientation tumble / hard-shake screen bounce state
    private var pendingSplatOnLand = false
    private var splatReason = "slam" // slam | rotation | shake
    private var peakFallSpeedPx = 0f
    private var lastDropStartY = 0f
    private var shakeBounceActive = false
    private var lastHardShakeBounceMs = 0L
    private val recentShakeHitsMs = ArrayDeque<Long>()
    private var isKeyboardOpen = false
    private var keyboardTopY = 0
    private var lastKeyboardSlamMs = 0L
    private var isKeyboardRoofSlam = false
    private var roofStickTicks = 0
    private var fallingInSplatPose = false
    private var isGroundedHop = false
    private var isUserReleaseFall = false

    // Side-wall slam stick, phone-move cross-screen fling, & slow glass slip state
    private var isWallStuck = false
    private var isWallSliding = false
    private var wallSideLeft = false
    private var wallStickTicks = 0
    private var wallSlidePhaseTicks = 0
    private var wallEnteredAtMs = 0L
    private var usingLinearAccel = false
    private var gravityFilterX = 0f
    private var gravityFilterY = 0f
    private var gravityFilterZ = SensorManager.GRAVITY_EARTH
    private var hasGravityFilterInit = false

    // Physical phone-turn gravity orientation (works even when OS auto-rotate is OFF!)
    private var gravitySide = GravitySide.BOTTOM
    private var pendingGravitySide: GravitySide? = null
    private var pendingGravitySinceMs = 0L
    private var usingGravitySensor = false
    private var gravEstX = 0f
    private var gravEstY = SensorManager.GRAVITY_EARTH
    private var gravEstZ = 0f
    private var hasGravEstInit = false
    private var lastDropStartDistPx = 0f

    private fun clearWallState() {
        isWallStuck = false
        isWallSliding = false
        wallStickTicks = 0
        wallSlidePhaseTicks = 0
    }

    // Sensor / audio / cutscene deduplication tracking
    private var lastShakeTimeMs = 0L
    private var lastMusicActive: Boolean? = null
    private var lastAppTrashTriggerMs = 0L

    private fun effectiveContextMode(): String {
        return if (contextModeSetting == "auto") detectedContext else contextModeSetting
    }

    /** When watching a video or playing a game, Melo becomes completely untouchable so all touches pass straight through! */
    private fun isUntouchableForContext(): Boolean {
        val mode = effectiveContextMode()
        return mode == "game" || mode == "video"
    }

    private fun normalWindowFlags(): Int {
        val base = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        return if (isUntouchableForContext()) {
            base or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        } else {
            base
        }
    }

    private fun syncWindowTouchability() {
        if (isUntouchableForContext()) {
            isTouchDown = false
            mainHandler.removeCallbacks(holdDetectRunnable)
            if (isDragging) {
                isDragging = false
                postToOverlay(
                    "onDragState",
                    mapOf("held" to false, "vx" to 0.0, "holdZone" to "none")
                )
            }
        }
        val params = layoutParams ?: return
        val container = overlayContainer ?: return
        if (isStageMode) return
        val desiredFlags = normalWindowFlags()
        if (params.flags != desiredFlags) {
            params.flags = desiredFlags
            try {
                windowManager.updateViewLayout(container, params)
            } catch (_: Exception) {
            }
        }
    }

    private fun computeGroundFloorY(): Float {
        // Rest sneakers neatly right above the bottom Android gesture bar (adapts cleanly for 16:9 & 9:16!)
        val isLandscape = screenWidth > screenHeight
        val bottomInset = if (isLandscape) (10f * density) else (24f * density)
        return (screenHeight - buddyHeightPx - bottomInset).coerceAtLeast(0f)
    }

    private fun computeFloorY(): Float {
        val groundY = computeGroundFloorY()
        if (isKeyboardOpen && keyboardTopY > 0 && platformPhase == ContextPlatformPhase.NONE) {
            return (keyboardTopY - buddyHeightPx + (14f * density))
                .coerceIn(28f * density, groundY)
        }
        return groundY
    }

    /** Vertical middle height on BOTH 16:9 landscape AND 9:16 portrait where the elevator stops! */
    private fun computeElevatorLiftTargetY(): Float {
        val floorY = computeGroundFloorY()
        val isLandscape = screenWidth > screenHeight
        val rawMid = (screenHeight - buddyHeightPx) * (if (isLandscape) 0.44f else 0.45f)
        val minTop = (if (isLandscape) 14f else 36f) * density
        val maxBottom = (floorY - 36f * density).coerceAtLeast(minTop)
        return rawMid.coerceIn(minTop, maxBottom)
    }

    private fun computeRoofY(): Float {
        // Places Melo's inverted roof-splat contact line cleanly BELOW the Android status bar /
        // camera punch hole so her head, sparks, and bottom speech bubble are NEVER cut off!
        return (statusBarHeightPx - 28f * density * chibiScale).coerceAtLeast(8f * density)
    }

    private fun isSidewaysGravity(side: GravitySide = gravitySide): Boolean {
        return side == GravitySide.LEFT || side == GravitySide.RIGHT
    }

    private fun currentWinW(): Int {
        return when {
            isElevatorDockWindow -> elevatorDockWidthPx
            isSidewaysGravity() -> buddyHeightPx
            else -> buddyWidthPx
        }
    }

    private fun currentWinH(): Int {
        return if (isSidewaysGravity()) buddyWidthPx else buddyHeightPx
    }

    private fun computeTopFloorY(): Float {
        return (statusBarHeightPx - 4f * density).coerceAtLeast(22f * density)
    }

    private fun computeRightFloorX(): Float {
        return (screenWidth - currentWinW()).coerceAtLeast(0).toFloat()
    }

    private fun computeSideMinY(): Float {
        return statusBarHeightPx.coerceAtLeast(28f * density)
    }

    private fun computeSideMaxY(): Float {
        return (screenHeight - currentWinH() - 24f * density).coerceAtLeast(computeSideMinY())
    }

    private fun walkAxisMin(): Float {
        return if (isSidewaysGravity()) computeSideMinY() else 0f
    }

    private fun walkAxisMax(): Float {
        return if (isSidewaysGravity()) {
            computeSideMaxY()
        } else {
            (screenWidth - currentWinW()).coerceAtLeast(0).toFloat()
        }
    }

    private fun currentWalkAxisPos(): Float {
        return if (isSidewaysGravity()) posY else posX
    }

    private fun setWalkAxisPos(value: Float) {
        if (isSidewaysGravity()) {
            posY = value
        } else {
            posX = value
        }
    }

    private fun snapToActiveEdgeFloor() {
        when (gravitySide) {
            GravitySide.BOTTOM -> posY = computeFloorY()
            GravitySide.TOP -> posY = computeTopFloorY()
            GravitySide.LEFT -> posX = 0f
            GravitySide.RIGHT -> posX = computeRightFloorX()
        }
    }

    private fun isOffActiveEdgeFloor(): Boolean {
        return when (gravitySide) {
            GravitySide.BOTTOM -> abs(posY - computeFloorY()) > 2f
            GravitySide.TOP -> abs(posY - computeTopFloorY()) > 2f
            GravitySide.LEFT -> abs(posX) > 2f
            GravitySide.RIGHT -> abs(posX - computeRightFloorX()) > 2f
        }
    }

    private fun distanceToActiveEdgeFloor(): Float {
        return when (gravitySide) {
            GravitySide.BOTTOM -> (computeFloorY() - posY).coerceAtLeast(0f)
            GravitySide.TOP -> (posY - computeTopFloorY()).coerceAtLeast(0f)
            GravitySide.LEFT -> posX.coerceAtLeast(0f)
            GravitySide.RIGHT -> (computeRightFloorX() - posX).coerceAtLeast(0f)
        }
    }

    private fun facingRightForAxisDelta(delta: Float): Boolean {
        return when (gravitySide) {
            GravitySide.BOTTOM, GravitySide.LEFT -> delta >= 0f
            GravitySide.TOP, GravitySide.RIGHT -> delta <= 0f
        }
    }

    private fun axisSignForFacingRight(right: Boolean): Float {
        return when (gravitySide) {
            GravitySide.BOTTOM, GravitySide.LEFT -> if (right) 1f else -1f
            GravitySide.TOP, GravitySide.RIGHT -> if (right) -1f else 1f
        }
    }

    private fun applyGravitySideChange(newSide: GravitySide) {
        if (!isRunning || isStageMode || isDragging || isKeyboardOpen ||
            platformPhase != ContextPlatformPhase.NONE || isElevatorDockWindow
        ) return
        if (newSide == gravitySide) return

        val oldW = currentWinW()
        val oldH = currentWinH()
        val cx = posX + oldW * 0.5f
        val cy = posY + oldH * 0.5f

        gravitySide = newSide
        val newW = currentWinW()
        val newH = currentWinH()
        val maxX = (screenWidth - newW).coerceAtLeast(0).toFloat()
        val minY = computeTopFloorY()
        val maxY = (screenHeight - newH).coerceAtLeast(minY.roundToInt()).toFloat()

        posX = (cx - newW * 0.5f).coerceIn(0f, maxX)
        posY = (cy - newH * 0.5f).coerceIn(minY, maxY)

        layoutParams?.apply {
            width = newW
            height = newH
            x = posX.roundToInt()
            y = posY.roundToInt()
            lastAppliedWinX = x
            lastAppliedWinY = y
            flags = normalWindowFlags()
        }
        try {
            windowManager.updateViewLayout(overlayContainer, layoutParams)
        } catch (_: Exception) {
        }

        postToOverlay("onGravityOrientation", mapOf("quarterTurns" to newSide.quarterTurns))

        clearWallState()
        idleBoxPhase = IdleBoxPhase.NONE
        keyboardAnticipationTicks = 0
        rotationHoldTicks = 0
        roofStickTicks = 0
        isKeyboardRoofSlam = false
        shakeBounceActive = false
        isPausedForMood = false
        isGroundedHop = false
        isUserReleaseFall = false

        val densityScale = density / 3f
        val dist = distanceToActiveEdgeFloor()
        lastDropStartY = posY
        lastDropStartDistPx = dist
        peakFallSpeedPx = 0f

        velX = newSide.gDirX * (150f * densityScale) +
            (if (newSide.gDirX == 0f) (if (facingRight) 1f else -1f) * (55f * densityScale) else 0f)
        velY = newSide.gDirY * (150f * densityScale) +
            (if (newSide.gDirY == 0f) (if (facingRight) 1f else -1f) * (55f * densityScale) else 0f)

        splatReason = "gravity_turn"
        pendingSplatOnLand = dist >= 32f * density
        fallingInSplatPose = dist >= 22f * density
        isPhysicsActive = true
        wakePhysicsLoopNow()

        if (fallingInSplatPose) {
            postToOverlay(
                "onFallingSplat",
                mapOf("preserveExpression" to false, "reason" to "gravity_turn")
            )
        }
    }

    private fun resetGravityToBottomImmediate() {
        pendingGravitySide = null
        pendingGravitySinceMs = 0L
        if (gravitySide == GravitySide.BOTTOM) return
        val oldW = currentWinW()
        val oldH = currentWinH()
        val cx = posX + oldW * 0.5f
        val cy = posY + oldH * 0.5f
        gravitySide = GravitySide.BOTTOM
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
        posX = (cx - buddyWidthPx * 0.5f).coerceIn(0f, maxX)
        posY = (cy - buddyHeightPx * 0.5f).coerceIn(computeTopFloorY(), computeFloorY())
        if (!isStageMode && !isElevatorDockWindow && layoutParams != null && overlayContainer != null) {
            layoutParams?.apply {
                width = buddyWidthPx
                height = buddyHeightPx
                x = posX.roundToInt()
                y = posY.roundToInt()
                lastAppliedWinX = x
                lastAppliedWinY = y
                flags = normalWindowFlags()
            }
            try {
                windowManager.updateViewLayout(overlayContainer, layoutParams)
            } catch (_: Exception) {
            }
        }
        postToOverlay("onGravityOrientation", mapOf("quarterTurns" to 0))
    }

    private fun launchKeyboardSlamToRoof(startY: Float) {
        val densityScale = density / 3f
        val gravity = 2550f * densityScale
        val roofY = computeRoofY()
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
        val heightToRoof = (startY - roofY).coerceAtLeast(120f * density)
        val roofImpactSpeed = 680f * densityScale
        val requiredUpSpeed = sqrt(
            2f * gravity * heightToRoof + roofImpactSpeed * roofImpactSpeed
        ).coerceIn(1750f * densityScale, 4100f * densityScale)

        idleBoxPhase = IdleBoxPhase.NONE
        clearWallState()
        posX = posX.coerceIn(16f * density, (maxX - 16f * density).coerceAtLeast(0f))
        posY = startY
        // Brief ~83ms shocked anticipation right on top of the popping keyboard so the user sees her
        // startled reaction cleanly BEFORE she rockets up in her flying animation!
        keyboardAnticipationTicks = 5
        keyboardPendingLaunchVelY = -requiredUpSpeed
        keyboardPendingLaunchVelX = (if (posX < maxX * 0.5f) 1f else -1f) * (135f * densityScale)
        rotationHoldTicks = 0
        velY = 0f
        velX = 0f
        facingRight = keyboardPendingLaunchVelX >= 0f
        lastDropStartY = startY
        peakFallSpeedPx = 0f
        isPausedForMood = false
        isPhysicsActive = true
        shakeBounceActive = false
        isKeyboardRoofSlam = true
        roofStickTicks = 0
        fallingInSplatPose = false
        isGroundedHop = false
        isUserReleaseFall = false
        pendingSplatOnLand = true
        splatReason = "keyboard"
        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
        wakePhysicsLoopNow()
        postToOverlay(
            "onAirborneTumble",
            mapOf("reason" to "keyboard", "vx" to keyboardPendingLaunchVelX.toDouble())
        )
    }

    private fun handleKeyboardState(isOpen: Boolean, topY: Int) {
        mainHandler.post {
            if (!isRunning || isStageMode || !isScreenInteractive) return@post
            val wasOpen = isKeyboardOpen
            isKeyboardOpen = isOpen
            keyboardTopY = if (isOpen) topY else 0

            if (platformPhase != ContextPlatformPhase.NONE || isElevatorDockWindow || isDragging ||
                gravitySide != GravitySide.BOTTOM
            ) {
                return@post
            }

            val densityScale = density / 3f
            val now = System.currentTimeMillis()

            if (!wasOpen && isOpen && topY > 0) {
                // KEYBOARD JUST POPPED UP -> rocket Melo straight up into the ROOF!
                // Sequence: Flies Up -> BONK Roof Splat -> Falls Down in Slam Pose -> Slams Floor -> Dizzy!
                val kbFloorY = computeFloorY()
                if (posY >= kbFloorY - (36f * density) && (now - lastKeyboardSlamMs) > 650L) {
                    lastKeyboardSlamMs = now
                    launchKeyboardSlamToRoof(minOf(posY, kbFloorY))
                }
            } else if (wasOpen && !isOpen) {
                // KEYBOARD CLOSED -> floor disappears beneath her, weighty gravity drops her straight down in slam pose!
                val groundY = computeGroundFloorY()
                if (posY < groundY - (28f * density)) {
                    velY = 120f * densityScale
                    velX = (if (facingRight) 1f else -1f) * (110f * densityScale)
                    lastDropStartY = posY
                    peakFallSpeedPx = 0f
                    isPausedForMood = false
                    isPhysicsActive = true
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    isGroundedHop = false
                    isUserReleaseFall = false
                    fallingInSplatPose = true
                    pendingSplatOnLand = true
                    splatReason = "keyboard_drop"
                    wakePhysicsLoopNow()
                    postToOverlay(
                        "onFallingSplat",
                        mapOf("preserveExpression" to false, "reason" to "keyboard_drop")
                    )
                }
            }
        }
    }

    private fun performKeyboardSlamDemo() {
        mainHandler.post {
            if (!isRunning || isStageMode || isDragging || platformPhase != ContextPlatformPhase.NONE) {
                return@post
            }
            resetGravityToBottomImmediate()
            launchKeyboardSlamToRoof(posY)
        }
    }

    /** Exact canvas Y offset between standing-on-plate (`+82/1024`) and seated-on-plate (`0`) so the plate stays 100% stationary when Melo sits! */
    private fun plateSeatCompensatePx(): Float {
        val rigSizePx = 112f * chibiScale * density
        return (82f / 1024f) * rigSizePx
    }

    private fun computeSeatedMidY(): Float {
        return (computeElevatorLiftTargetY() + plateSeatCompensatePx())
            .coerceAtMost(computeFloorY())
    }

    private fun computeSeatX(): Float {
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
        return if (platformEdgeLeft) 0f else maxX
    }

    private fun isElevatorPhase(phase: ContextPlatformPhase = platformPhase): Boolean {
        return when (phase) {
            ContextPlatformPhase.RUN_TO_BUTTON,
            ContextPlatformPhase.PRESS_BUTTON,
            ContextPlatformPhase.STEP_BACK,
            ContextPlatformPhase.STEP_ON,
            ContextPlatformPhase.LIFT_UP,
            ContextPlatformPhase.SIT_SETTLE,
            ContextPlatformPhase.SEATED,
            ContextPlatformPhase.STAND_FOR_DESCENT,
            ContextPlatformPhase.LOWER_DOWN,
            ContextPlatformPhase.STEP_OFF,
            ContextPlatformPhase.RETRACT_PLATE -> true
            else -> false
        }
    }

    private fun isWoodPhase(phase: ContextPlatformPhase = platformPhase): Boolean {
        return when (phase) {
            ContextPlatformPhase.WOOD_RUN_TO_EDGE,
            ContextPlatformPhase.WOOD_CARRY_IN,
            ContextPlatformPhase.WOOD_SEATED,
            ContextPlatformPhase.WOOD_CARRY_OUT,
            ContextPlatformPhase.WOOD_WALK_BACK_IN -> true
            else -> false
        }
    }

    private fun computeWoodEdgeX(): Float {
        return if (platformEdgeLeft) {
            -buddyWidthPx * 0.28f
        } else {
            screenWidth - buddyWidthPx * 0.72f
        }
    }

    private fun computeWoodSeatX(): Float {
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
        val inset = (10f * density).coerceAtMost(maxX * 0.35f)
        return if (platformEdgeLeft) inset else (maxX - inset).coerceAtLeast(0f)
    }

    private fun enterElevatorDockWindow(phase: String) {
        val params = layoutParams ?: return
        val container = overlayContainer ?: return
        if (isStageMode) return
        val dockX = if (platformEdgeLeft) 0 else (screenWidth - elevatorDockWidthPx).coerceAtLeast(0)
        val floorY = computeFloorY()
        isElevatorDockWindow = true
        posX = dockX.toFloat()
        posY = floorY
        params.width = elevatorDockWidthPx
        params.height = buddyHeightPx
        params.x = dockX
        params.y = floorY.roundToInt()
        lastAppliedWinX = params.x
        lastAppliedWinY = params.y
        params.flags = normalWindowFlags()
        try {
            windowManager.updateViewLayout(container, params)
        } catch (_: Exception) {
        }
        postToOverlay(
            "onElevatorDock",
            mapOf(
                "active" to true,
                "edgeLeft" to platformEdgeLeft,
                "phase" to phase,
                "progress" to 0.0
            )
        )
    }

    private fun exitElevatorDockWindow(targetX: Float, targetY: Float) {
        val params = layoutParams ?: return
        val container = overlayContainer ?: return
        isElevatorDockWindow = false
        posX = targetX
        posY = targetY
        postToOverlay(
            "onElevatorDock",
            mapOf(
                "active" to false,
                "edgeLeft" to platformEdgeLeft,
                "phase" to "none",
                "progress" to 0.0
            )
        )
        if (isStageMode) return
        params.width = buddyWidthPx
        params.height = buddyHeightPx
        params.x = targetX.roundToInt()
        params.y = targetY.roundToInt()
        lastAppliedWinX = params.x
        lastAppliedWinY = params.y
        params.flags = normalWindowFlags()
        try {
            windowManager.updateViewLayout(container, params)
        } catch (_: Exception) {
        }
    }

    private var lastPhysicsFrameNs = 0L
    private var physicsTickAccum = 0f
    private var isChoreographerPosted = false

    private val choreographerCallback = Choreographer.FrameCallback { frameTimeNanos ->
        isChoreographerPosted = false
        stepPhysicsFrame(frameTimeNanos)
    }

    private val physicsRunnable = Runnable {
        stepPhysicsFrame(System.nanoTime())
    }

    // Only the running physics step schedules its successor. Its callback has
    // already left the queue, so avoid scanning the main queue on each frame.
    // External wakeups still cancel pending work via stopPhysicsLoop().
    private fun schedulePhysicsNext(stationaryDelayMs: Long = 0L) {
        if (!isRunning || isStageMode || !isScreenInteractive) return
        if (stationaryDelayMs <= 0L) {
            if (!isChoreographerPosted) {
                isChoreographerPosted = true
                Choreographer.getInstance().postFrameCallback(choreographerCallback)
            }
        } else {
            if (isChoreographerPosted) {
                try {
                    Choreographer.getInstance().removeFrameCallback(choreographerCallback)
                } catch (_: Exception) {
                }
                isChoreographerPosted = false
            }
            lastPhysicsFrameNs = 0L
            physicsTickAccum = 0f
            mainHandler.postDelayed(physicsRunnable, stationaryDelayMs)
        }
    }

    private fun stopPhysicsLoop() {
        mainHandler.removeCallbacks(physicsRunnable)
        if (isChoreographerPosted) {
            try {
                Choreographer.getInstance().removeFrameCallback(choreographerCallback)
            } catch (_: Exception) {
            }
            isChoreographerPosted = false
        }
        lastPhysicsFrameNs = 0L
        physicsTickAccum = 0f
    }

    private fun stepPhysicsFrame(frameTimeNanos: Long) {
        if (!isRunning || isStageMode || !isScreenInteractive) return

        val dt = if (lastPhysicsFrameNs == 0L) {
            1f / 60f
        } else {
            ((frameTimeNanos - lastPhysicsFrameNs) / 1_000_000_000f).coerceIn(0.004f, 0.045f)
        }
        lastPhysicsFrameNs = frameTimeNanos
        // Exact 60Hz-normalized step multiplier & tick accumulator so motion runs at native
        // 120Hz VSync smoothness with identical physical speed on 60Hz, 90Hz, and 120Hz screens!
        val frameScale = (dt * 60f).coerceIn(0.24f, 2.5f)
        physicsTickAccum += frameScale
        val elapsedTicks = physicsTickAccum.toInt()
        physicsTickAccum -= elapsedTicks
        val dragFactor = (1f - 0.014f * frameScale).coerceIn(0.94f, 0.999f)

        val floorY = computeFloorY()
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()

        // 1. Realistic Airborne Gravity + Roof Splat + Fall-In-Slam-Pose + Floor Dizzy Physics
        //    (handles keyboard-to-roof slam, grab & slam, screen flip tumbles, and hard-shake bounces!)
        if (isPhysicsActive && !isDragging) {
            val densityScale = density / 3f

            // 1-TURN. Physical Phone-Turn 2D Vector Gravity (LEFT, RIGHT, or TOP edge without OS rotation!)
            if (gravitySide != GravitySide.BOTTOM) {
                val gX = gravitySide.gDirX
                val gY = gravitySide.gDirY
                val gravity = 2850f * densityScale
                velX += gX * gravity * dt
                velY += gY * gravity * dt
                if (!shakeBounceActive) {
                    if (isSidewaysGravity()) {
                        velY *= dragFactor
                    } else {
                        velX *= dragFactor
                    }
                }

                val vAlongG = velX * gX + velY * gY
                if (vAlongG > peakFallSpeedPx) {
                    peakFallSpeedPx = vAlongG
                }
                posX += velX * dt
                posY += velY * dt

                val distToFloor = distanceToActiveEdgeFloor()
                if (!isGroundedHop &&
                    !fallingInSplatPose &&
                    vAlongG > 90f * densityScale &&
                    distToFloor > 24f * density
                ) {
                    fallingInSplatPose = true
                    postToOverlay(
                        "onFallingSplat",
                        mapOf(
                            "preserveExpression" to isUserReleaseFall,
                            "reason" to splatReason
                        )
                    )
                }

                val minAxis = walkAxisMin()
                val maxAxis = walkAxisMax()
                val sideRestitution = if (shakeBounceActive) 0.58f else 0.40f
                if (isSidewaysGravity()) {
                    if (posY < minAxis) {
                        posY = minAxis
                        if (velY < 0f) velY = -velY * sideRestitution
                    } else if (posY > maxAxis) {
                        posY = maxAxis
                        if (velY > 0f) velY = -velY * sideRestitution
                    }
                    val rightFloorX = computeRightFloorX()
                    if (gravitySide == GravitySide.LEFT && posX > rightFloorX) {
                        posX = rightFloorX
                        if (velX > 0f) velX = -velX * 0.38f
                    } else if (gravitySide == GravitySide.RIGHT && posX < 0f) {
                        posX = 0f
                        if (velX < 0f) velX = -velX * 0.38f
                    }
                } else {
                    // GravitySide.TOP
                    if (posX < minAxis) {
                        posX = minAxis
                        if (velX < 0f) velX = -velX * sideRestitution
                    } else if (posX > maxAxis) {
                        posX = maxAxis
                        if (velX > 0f) velX = -velX * sideRestitution
                    }
                    val bottomMaxY = computeGroundFloorY()
                    if (posY > bottomMaxY) {
                        posY = bottomMaxY
                        if (velY > 0f) velY = -velY * 0.38f
                    }
                }

                val landedOnActiveEdge = when (gravitySide) {
                    GravitySide.LEFT -> posX <= 0f
                    GravitySide.RIGHT -> posX >= computeRightFloorX()
                    GravitySide.TOP -> posY <= computeTopFloorY()
                    GravitySide.BOTTOM -> posY >= floorY
                }
                if (landedOnActiveEdge) {
                    snapToActiveEdgeFloor()
                    val slamSpeedThreshold = 980f * densityScale
                    val highDropPx = 115f * density
                    if (!isGroundedHop && (
                        vAlongG >= slamSpeedThreshold ||
                        peakFallSpeedPx >= slamSpeedThreshold ||
                        lastDropStartDistPx >= highDropPx ||
                        splatReason == "shake"
                    )) {
                        pendingSplatOnLand = true
                    }
                    velX = 0f
                    velY = 0f
                    isPhysicsActive = false
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    fallingInSplatPose = false
                    isGroundedHop = false
                    isUserReleaseFall = false
                    peakFallSpeedPx = 0f
                    if (pendingSplatOnLand) {
                        val reason = splatReason
                        pendingSplatOnLand = false
                        postToOverlay(
                            "onGroundSplat",
                            mapOf("reason" to reason, "durationMs" to 2600)
                        )
                    } else {
                        postToOverlay("onLanded", null)
                    }
                    actionTicksRemaining = 24
                }

                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            val roofY = computeRoofY()

            // 1A-PREP. Brief ~83ms shocked keyboard-popup anticipation BEFORE rocketing up cleanly!
            if (keyboardAnticipationTicks > 0) {
                keyboardAnticipationTicks = (keyboardAnticipationTicks - elapsedTicks).coerceAtLeast(0)
                if (keyboardAnticipationTicks <= 0) {
                    velY = keyboardPendingLaunchVelY
                    velX = keyboardPendingLaunchVelX
                }
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            // 1A-ROT. Brief ~165ms hold right after screen rotation so Android's OS flip transition
            // finishes first — then the entire startled reaction + mid-air fall plays 100% UNCUT!
            if (rotationHoldTicks > 0) {
                rotationHoldTicks = (rotationHoldTicks - elapsedTicks).coerceAtLeast(0)
                if (rotationHoldTicks <= 0) {
                    velY = 120f * densityScale
                    velX = (if (facingRight) 1f else -1f) * (95f * densityScale)
                    fallingInSplatPose = true
                    postToOverlay(
                        "onFallingSplat",
                        mapOf("preserveExpression" to false, "reason" to "rotation")
                    )
                }
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            // 1A. Brief comedic cartoon ceiling stick right after BONKing the roof!
            if (roofStickTicks > 0) {
                roofStickTicks = (roofStickTicks - elapsedTicks).coerceAtLeast(0)
                posY = roofY
                if (roofStickTicks <= 0) {
                    // Peel off the roof & fall straight down STILL IN HER SLAM POSE!
                    fallingInSplatPose = true
                    velY = 180f * densityScale
                    velX = (if (facingRight) 1f else -1f) * (65f * densityScale)
                    postToOverlay(
                        "onFallingSplat",
                        mapOf("preserveExpression" to isUserReleaseFall, "reason" to splatReason)
                    )
                }
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            // 1B-WALL. Side-wall slam stick -> slow cartoon glass slip -> floor crumple!
            if (isWallStuck) {
                posX = if (wallSideLeft) 0f else maxX
                wallStickTicks = (wallStickTicks - elapsedTicks).coerceAtLeast(0)
                if (wallStickTicks <= 0) {
                    isWallStuck = false
                    isWallSliding = true
                    wallSlidePhaseTicks = 0
                    postToOverlay(
                        "onWallSlide",
                        mapOf("sideLeft" to wallSideLeft)
                    )
                }
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            if (isWallSliding) {
                posX = if (wallSideLeft) 0f else maxX
                wallSlidePhaseTicks += elapsedTicks
                // Snappier rubbery cartoon glass-squeak slip down the side edge until she hits the floor!
                val baseSlipSpeed = (225f + minOf(wallSlidePhaseTicks * 0.85f, 95f)) * densityScale
                val squeakMod = 0.82f + 0.28f * abs(sin(wallSlidePhaseTicks * 0.17f))
                posY += baseSlipSpeed * squeakMod * dt

                if (posY >= floorY) {
                    posY = floorY
                    val slidFromLeft = wallSideLeft
                    clearWallState()
                    velY = 0f
                    velX = 0f
                    isPhysicsActive = false
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    fallingInSplatPose = false
                    isGroundedHop = false
                    isUserReleaseFall = false
                    pendingSplatOnLand = false
                    peakFallSpeedPx = 0f
                    // Back leans against the wall she slid down; legs splay forward into the screen!
                    facingRight = slidFromLeft
                    postToOverlay(
                        "onWallSlideCrumple",
                        mapOf("sideLeft" to slidFromLeft, "durationMs" to 3000)
                    )
                    actionTicksRemaining = 24
                }
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                schedulePhysicsNext(0L)
                return
            }

            // Consistent weighty keyboard-style gravity + gentle horizontal air drag
            // so normal throws don't drift endlessly into the side edges!
            val gravity = if (isKeyboardRoofSlam) (2550f * densityScale) else (2850f * densityScale)
            velY += gravity * dt
            if (!shakeBounceActive) {
                velX *= dragFactor
            }
            if (velY > peakFallSpeedPx) {
                peakFallSpeedPx = velY
            }
            posX += velX * dt
            posY += velY * dt

            val activeShakeBurst = shakeBounceActive &&
                (System.currentTimeMillis() - lastHardShakeBounceMs) < 550L

            // Keep Melo in her horizontal mid-air slam pose whenever she is falling downward from mid-air!
            if (!isGroundedHop &&
                !fallingInSplatPose &&
                !isKeyboardRoofSlam &&
                !activeShakeBurst &&
                velY > 90f * densityScale &&
                (floorY - posY) > 24f * density
            ) {
                fallingInSplatPose = true
                postToOverlay(
                    "onFallingSplat",
                    mapOf(
                        "preserveExpression" to isUserReleaseFall,
                        "reason" to splatReason
                    )
                )
            }

            val wallRestitution = if (shakeBounceActive) 0.72f else 0.45f
            val wallSlamThreshold = if (shakeBounceActive) (680f * densityScale) else (1350f * densityScale)
            if (posX <= 0f && velX < 0f) {
                posX = 0f
                if (!isGroundedHop &&
                    abs(velX) > wallSlamThreshold &&
                    (floorY - posY) > 18f * density
                ) {
                    // SLAMMED INTO LEFT WALL -> Splat & stick, then slip down unless phone moves!
                    isWallStuck = true
                    isWallSliding = false
                    wallSideLeft = true
                    wallStickTicks = 16
                    wallSlidePhaseTicks = 0
                    wallEnteredAtMs = System.currentTimeMillis()
                    velX = 0f
                    velY = 0f
                    facingRight = false
                    fallingInSplatPose = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    pendingSplatOnLand = false
                    postToOverlay("onWallSplat", mapOf("sideLeft" to true))
                    applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    schedulePhysicsNext(0L)
                    return
                }
                if (abs(velX) > 760f * densityScale) {
                    pendingSplatOnLand = true
                }
                velX = -velX * wallRestitution
                facingRight = true
            } else if (posX >= maxX && velX > 0f) {
                posX = maxX
                if (!isGroundedHop &&
                    abs(velX) > wallSlamThreshold &&
                    (floorY - posY) > 18f * density
                ) {
                    // SLAMMED INTO RIGHT WALL -> Splat & stick, then slip down unless phone moves!
                    isWallStuck = true
                    isWallSliding = false
                    wallSideLeft = false
                    wallStickTicks = 16
                    wallSlidePhaseTicks = 0
                    wallEnteredAtMs = System.currentTimeMillis()
                    velX = 0f
                    velY = 0f
                    facingRight = true
                    fallingInSplatPose = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    pendingSplatOnLand = false
                    postToOverlay("onWallSplat", mapOf("sideLeft" to false))
                    applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    schedulePhysicsNext(0L)
                    return
                }
                if (abs(velX) > 760f * densityScale) {
                    pendingSplatOnLand = true
                }
                velX = -velX * wallRestitution
                facingRight = false
            }

            val topBound = if (isKeyboardRoofSlam) roofY else (28f * density)
            if (posY <= topBound && velY < 0f) {
                posY = topBound
                if (isKeyboardRoofSlam || abs(velY) > 1280f * densityScale) {
                    // ROOF SLAM BONK! Stick squished to the ceiling for ~0.38s, then fall down in slam pose!
                    isKeyboardRoofSlam = false
                    roofStickTicks = 24
                    velY = 0f
                    velX = 0f
                    pendingSplatOnLand = true
                    lastDropStartY = topBound
                    postToOverlay("onRoofSplat", null)
                    applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    schedulePhysicsNext(0L)
                    return
                }
                if (abs(velY) > 880f * densityScale) {
                    pendingSplatOnLand = true
                }
                val ceilRestitution = if (shakeBounceActive) 0.62f else 0.38f
                velY = abs(velY) * ceilRestitution
            }

            if (posY >= floorY) {
                posY = floorY
                val slamSpeedThreshold = 980f * densityScale
                val highDropPx = 115f * density
                val dropDist = floorY - lastDropStartY
                if (!isGroundedHop && (
                    velY >= slamSpeedThreshold ||
                    peakFallSpeedPx >= slamSpeedThreshold ||
                    dropDist >= highDropPx ||
                    splatReason == "keyboard" ||
                    splatReason == "keyboard_drop" ||
                    splatReason == "rotation" ||
                    splatReason == "shake"
                )) {
                    pendingSplatOnLand = true
                }

                // Avoid repetitive vertical bouncing on shake: only a tiny dampened skip if
                // hitting the floor super fast during active shake; otherwise ZERO-bounce thud!
                if (activeShakeBurst && abs(velY) > 780f * densityScale) {
                    velY = -velY * 0.34f
                    velX *= 0.88f
                } else {
                    velY = 0f
                    velX = 0f
                    isPhysicsActive = false
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    fallingInSplatPose = false
                    isGroundedHop = false
                    isUserReleaseFall = false
                    peakFallSpeedPx = 0f
                    if (pendingSplatOnLand) {
                        val reason = splatReason
                        pendingSplatOnLand = false
                        postToOverlay(
                            "onGroundSplat",
                            mapOf("reason" to reason, "durationMs" to 2800)
                        )
                    } else {
                        postToOverlay("onLanded", null)
                    }
                    actionTicksRemaining = 24
                }
            }

            applyWindowPosition(posX.roundToInt(), posY.roundToInt())
            schedulePhysicsNext(0L)
            return
        }

        // 1B. Context Platform Choreography:
        //     - Watching Video -> Grounded Wooden Platform (fetch from edge -> carry in -> sit -> carry back!)
        //     - Playing Game   -> Side-Rail Elevator Plate (button -> slide out -> step on -> lift to middle -> sit!)
        if (!isDragging && !isPhysicsActive && !isPausedForMood &&
            platformPhase != ContextPlatformPhase.NONE
        ) {
            val groundFloorY = computeGroundFloorY()
            val seatX = computeSeatX()
            val liftTargetY = computeElevatorLiftTargetY()
            val seatedMidY = computeSeatedMidY()
            val woodEdgeX = computeWoodEdgeX()
            val woodSeatX = computeWoodSeatX()

            when (platformPhase) {
                // === PLAYING GAME: SIDE-RAIL ELEVATOR SEQUENCE ===
                ContextPlatformPhase.RUN_TO_BUTTON -> {
                    if (abs(posY - groundFloorY) > 2f) {
                        posY = groundFloorY
                    }
                    val step = (5.4f * density / 2.625f) * frameScale
                    val diff = seatX - posX
                    if (abs(diff) <= step + 2f) {
                        posX = seatX
                        platformPhase = ContextPlatformPhase.PRESS_BUTTON
                        elevatorPhaseTicks = 0
                        facingRight = !platformEdgeLeft
                        enterElevatorDockWindow("press_button")
                    } else {
                        posX += step * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.PRESS_BUTTON -> {
                    if (elapsedTicks > 0) {
                        elevatorPhaseTicks += elapsedTicks
                        val totalTicks = 48 // ~0.77s reach & press glowing wall button
                        val progress = (elevatorPhaseTicks.toFloat() / totalTicks).coerceIn(0f, 1f)
                        postToOverlay(
                            "onElevatorDock",
                            mapOf(
                                "active" to true,
                                "edgeLeft" to platformEdgeLeft,
                                "phase" to "press_button",
                                "progress" to progress.toDouble()
                            )
                        )
                        if (elevatorPhaseTicks >= totalTicks) {
                            platformPhase = ContextPlatformPhase.STEP_BACK
                            elevatorPhaseTicks = 0
                        }
                    }
                }

                ContextPlatformPhase.STEP_BACK -> {
                    if (elapsedTicks > 0) {
                        elevatorPhaseTicks += elapsedTicks
                        val totalTicks = 52 // ~0.83s run away while plate slides out along ground
                        val progress = (elevatorPhaseTicks.toFloat() / totalTicks).coerceIn(0f, 1f)
                        postToOverlay(
                            "onElevatorDock",
                            mapOf(
                                "active" to true,
                                "edgeLeft" to platformEdgeLeft,
                                "phase" to "step_back",
                                "progress" to progress.toDouble()
                            )
                        )
                        if (elevatorPhaseTicks >= totalTicks) {
                            platformPhase = ContextPlatformPhase.STEP_ON
                            elevatorPhaseTicks = 0
                        }
                    }
                }

                ContextPlatformPhase.STEP_ON -> {
                    if (elapsedTicks > 0) {
                        elevatorPhaseTicks += elapsedTicks
                        val totalTicks = 58 // ~0.93s run back & hop cleanly onto elevator plate
                        val progress = (elevatorPhaseTicks.toFloat() / totalTicks).coerceIn(0f, 1f)
                        postToOverlay(
                            "onElevatorDock",
                            mapOf(
                                "active" to true,
                                "edgeLeft" to platformEdgeLeft,
                                "phase" to "step_on",
                                "progress" to progress.toDouble()
                            )
                        )
                        if (elevatorPhaseTicks >= totalTicks) {
                            platformPhase = ContextPlatformPhase.LIFT_UP
                            elevatorPhaseTicks = 0
                            facingRight = platformEdgeLeft
                            postToOverlay(
                                "onBehaviorState",
                                mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                            )
                            exitElevatorDockWindow(seatX, groundFloorY)
                        }
                    }
                }

                ContextPlatformPhase.LIFT_UP -> {
                    posX = seatX
                    val totalLift = (groundFloorY - liftTargetY).coerceAtLeast(1f)
                    // Smooth 1.25s elevator rise speed (adaptive for both 9:16 tall and 16:9 landscape!)
                    val speed = (totalLift / 76f).coerceIn(3.5f * density / 3f, 18f * density / 3f) * frameScale
                    val diff = liftTargetY - posY
                    if (abs(diff) <= speed + 2f) {
                        posY = liftTargetY
                        platformPhase = ContextPlatformPhase.SIT_SETTLE
                        elevatorPhaseTicks = 0
                    } else {
                        posY += speed * if (diff > 0f) 1f else -1f
                    }
                    applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                }

                ContextPlatformPhase.SIT_SETTLE -> {
                    // Brief pause at target middle height, then compensate Y by exact plate offset
                    // so the physical elevator plate stays 100% locked at the exact screen pixel as Melo sits!
                    elevatorPhaseTicks += elapsedTicks
                    if (elevatorPhaseTicks >= 10) {
                        posX = seatX
                        posY = seatedMidY
                        platformPhase = ContextPlatformPhase.SEATED
                        elevatorPhaseTicks = 0
                        facingRight = platformEdgeLeft
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "idle", "facingRight" to facingRight)
                        )
                    }
                }

                ContextPlatformPhase.SEATED -> {
                    // Seated cozily at middle height on the side-rail elevator plate!
                    if (abs(posX - seatX) > 2f || abs(posY - seatedMidY) > 2f) {
                        posX = seatX
                        posY = seatedMidY
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.STAND_FOR_DESCENT -> {
                    // Stand back up cleanly on the elevator plate (exact Y compensation!) before descending
                    val prevTicks = elevatorPhaseTicks
                    elevatorPhaseTicks += elapsedTicks
                    if (prevTicks == 0 && elevatorPhaseTicks > 0) {
                        posX = seatX
                        posY = liftTargetY
                        facingRight = platformEdgeLeft
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                        )
                    }
                    if (elevatorPhaseTicks >= 14) {
                        platformPhase = ContextPlatformPhase.LOWER_DOWN
                        elevatorPhaseTicks = 0
                    }
                }

                ContextPlatformPhase.LOWER_DOWN -> {
                    posX = seatX
                    val totalDrop = (groundFloorY - liftTargetY).coerceAtLeast(1f)
                    val speed = (totalDrop / 72f).coerceIn(3.5f * density / 3f, 18f * density / 3f) * frameScale
                    val diff = groundFloorY - posY
                    if (abs(diff) <= speed + 2f) {
                        posY = groundFloorY
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        platformPhase = ContextPlatformPhase.STEP_OFF
                        elevatorPhaseTicks = 0
                        enterElevatorDockWindow("step_off")
                    } else {
                        posY += speed * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.STEP_OFF -> {
                    if (elapsedTicks > 0) {
                        elevatorPhaseTicks += elapsedTicks
                        val totalTicks = 44 // ~0.70s hop off plate onto ground
                        val progress = (elevatorPhaseTicks.toFloat() / totalTicks).coerceIn(0f, 1f)
                        postToOverlay(
                            "onElevatorDock",
                            mapOf(
                                "active" to true,
                                "edgeLeft" to platformEdgeLeft,
                                "phase" to "step_off",
                                "progress" to progress.toDouble()
                            )
                        )
                        if (elevatorPhaseTicks >= totalTicks) {
                            platformPhase = ContextPlatformPhase.RETRACT_PLATE
                            elevatorPhaseTicks = 0
                        }
                    }
                }

                ContextPlatformPhase.RETRACT_PLATE -> {
                    if (elapsedTicks > 0) {
                        elevatorPhaseTicks += elapsedTicks
                        val totalTicks = 42 // ~0.67s plate slides smoothly back into wall edge
                        val progress = (elevatorPhaseTicks.toFloat() / totalTicks).coerceIn(0f, 1f)
                        postToOverlay(
                            "onElevatorDock",
                            mapOf(
                                "active" to true,
                                "edgeLeft" to platformEdgeLeft,
                                "phase" to "retract_plate",
                                "progress" to progress.toDouble()
                            )
                        )
                        if (elevatorPhaseTicks >= totalTicks) {
                            val resumeX = if (platformEdgeLeft) {
                                ((178f - 73f) * chibiScale * density).coerceIn(0f, maxX)
                            } else {
                                (screenWidth - (178f + 73f) * chibiScale * density).coerceIn(0f, maxX)
                            }
                            platformPhase = ContextPlatformPhase.NONE
                            elevatorPhaseTicks = 0
                            isPausedForContext = false
                            currentAction = RoamAction.IDLE
                            actionTicksRemaining = 24
                            exitElevatorDockWindow(resumeX, groundFloorY)
                            val eff = effectiveContextMode()
                            if (eff == "video" || eff == "game") {
                                refreshContextPause()
                            } else {
                                emitBehaviorState()
                            }
                        }
                    }
                }

                // === WATCHING VIDEO: GROUNDED WOODEN PLATFORM SEQUENCE ===
                ContextPlatformPhase.WOOD_RUN_TO_EDGE -> {
                    if (abs(posY - groundFloorY) > 2f) {
                        posY = groundFloorY
                    }
                    val step = (5.4f * density / 2.625f) * frameScale
                    val diff = woodEdgeX - posX
                    if (abs(diff) <= step + 2f) {
                        posX = woodEdgeX
                        platformPhase = ContextPlatformPhase.WOOD_CARRY_IN
                        facingRight = platformEdgeLeft
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_wood", "facingRight" to facingRight)
                        )
                    } else {
                        posX += step * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.WOOD_CARRY_IN -> {
                    if (abs(posY - groundFloorY) > 2f) {
                        posY = groundFloorY
                    }
                    val step = (3.2f * density / 2.625f) * frameScale
                    val diff = woodSeatX - posX
                    if (abs(diff) <= step + 2f) {
                        posX = woodSeatX
                        posY = groundFloorY
                        platformPhase = ContextPlatformPhase.WOOD_SEATED
                        facingRight = platformEdgeLeft
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "idle", "facingRight" to facingRight)
                        )
                    } else {
                        posX += step * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.WOOD_SEATED -> {
                    if (abs(posX - woodSeatX) > 2f || abs(posY - groundFloorY) > 2f) {
                        posX = woodSeatX
                        posY = groundFloorY
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.WOOD_CARRY_OUT -> {
                    if (abs(posY - groundFloorY) > 2f) {
                        posY = groundFloorY
                    }
                    val step = (3.4f * density / 2.625f) * frameScale
                    val diff = woodEdgeX - posX
                    if (abs(diff) <= step + 2f) {
                        posX = woodEdgeX
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        if (effectiveContextMode() == "game") {
                            // Switched directly from Video -> Game: already at edge, head straight to elevator button!
                            platformPhase = ContextPlatformPhase.RUN_TO_BUTTON
                            elevatorPhaseTicks = 0
                            facingRight = platformEdgeLeft
                            postToOverlay(
                                "onBehaviorState",
                                mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                            )
                        } else {
                            platformPhase = ContextPlatformPhase.WOOD_WALK_BACK_IN
                            facingRight = platformEdgeLeft
                            postToOverlay(
                                "onBehaviorState",
                                mapOf("behavior" to "walk", "facingRight" to facingRight)
                            )
                        }
                    } else {
                        posX += step * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.WOOD_WALK_BACK_IN -> {
                    if (abs(posY - groundFloorY) > 2f) {
                        posY = groundFloorY
                    }
                    val resumeX = if (platformEdgeLeft) {
                        (44f * density).coerceIn(0f, maxX)
                    } else {
                        (maxX - 44f * density).coerceIn(0f, maxX)
                    }
                    val step = (3.8f * density / 2.625f) * frameScale
                    val diff = resumeX - posX
                    if (abs(diff) <= step + 2f) {
                        posX = resumeX
                        posY = groundFloorY
                        platformPhase = ContextPlatformPhase.NONE
                        isPausedForContext = false
                        currentAction = RoamAction.IDLE
                        actionTicksRemaining = 24
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        val eff = effectiveContextMode()
                        if (eff == "video" || eff == "game") {
                            refreshContextPause()
                        } else {
                            emitBehaviorState()
                        }
                    } else {
                        posX += step * if (diff > 0f) 1f else -1f
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                ContextPlatformPhase.NONE -> Unit
            }
            val isStationarySeated =
                platformPhase == ContextPlatformPhase.SEATED ||
                    platformPhase == ContextPlatformPhase.WOOD_SEATED
            schedulePhysicsNext(if (isStationarySeated) 120L else 0L)
            return
        }

        // 1C. Grounded Idle Sitting Box Choreography (works on ALL 4 physical gravity edges!):
        //     RUN_TO_EDGE -> CARRY_IN wooden box -> SEATED on box -> CARRY_OUT -> WALK_BACK_IN!
        if (!isDragging && !isPhysicsActive && !isPausedForMood && !isPausedForContext &&
            idleBoxPhase != IdleBoxPhase.NONE
        ) {
            val axisMin = walkAxisMin()
            val axisMax = walkAxisMax()
            val boxEdgeAxis = if (isSidewaysGravity()) {
                if (boxEdgeLeft) (axisMin - buddyWidthPx * 0.12f) else (axisMax + buddyWidthPx * 0.18f)
            } else {
                if (boxEdgeLeft) -buddyWidthPx * 0.26f else (screenWidth - buddyWidthPx * 0.74f)
            }
            var boxDelayMs = 0L
            when (idleBoxPhase) {
                IdleBoxPhase.RUN_TO_EDGE -> {
                    if (isOffActiveEdgeFloor()) snapToActiveEdgeFloor()
                    val step = (5.0f * density / 2.625f) * frameScale
                    val curAxis = currentWalkAxisPos()
                    val diff = boxEdgeAxis - curAxis
                    if (abs(diff) <= step + 2f) {
                        setWalkAxisPos(boxEdgeAxis)
                        idleBoxPhase = IdleBoxPhase.CARRY_IN
                        facingRight = facingRightForAxisDelta(if (boxEdgeLeft) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_box", "facingRight" to facingRight)
                        )
                    } else {
                        setWalkAxisPos(curAxis + step * if (diff > 0f) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                IdleBoxPhase.CARRY_IN -> {
                    if (isOffActiveEdgeFloor()) snapToActiveEdgeFloor()
                    val step = (3.2f * density / 2.625f) * frameScale
                    val curAxis = currentWalkAxisPos()
                    val diff = boxTargetX - curAxis
                    if (abs(diff) <= step + 2f) {
                        setWalkAxisPos(boxTargetX)
                        snapToActiveEdgeFloor()
                        idleBoxPhase = IdleBoxPhase.SEATED
                        currentAction = RoamAction.SIT
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "sit", "facingRight" to facingRight)
                        )
                    } else {
                        setWalkAxisPos(curAxis + step * if (diff > 0f) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                IdleBoxPhase.SEATED -> {
                    if (isOffActiveEdgeFloor()) {
                        snapToActiveEdgeFloor()
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                    if (boxSitTicksRemaining > 6) {
                        boxSitTicksRemaining -= 6
                        boxDelayMs = 96L
                    } else if (boxSitTicksRemaining > 0) {
                        boxSitTicksRemaining = (boxSitTicksRemaining - elapsedTicks.coerceAtLeast(1)).coerceAtLeast(0)
                        boxDelayMs = 32L
                    } else {
                        idleBoxPhase = IdleBoxPhase.CARRY_OUT
                        facingRight = facingRightForAxisDelta(if (boxEdgeLeft) -1f else 1f)
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_box", "facingRight" to facingRight)
                        )
                    }
                }

                IdleBoxPhase.CARRY_OUT -> {
                    if (isOffActiveEdgeFloor()) snapToActiveEdgeFloor()
                    val step = (3.4f * density / 2.625f) * frameScale
                    val curAxis = currentWalkAxisPos()
                    val diff = boxEdgeAxis - curAxis
                    if (abs(diff) <= step + 2f) {
                        setWalkAxisPos(boxEdgeAxis)
                        idleBoxPhase = IdleBoxPhase.WALK_BACK_IN
                        facingRight = facingRightForAxisDelta(if (boxEdgeLeft) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "walk", "facingRight" to facingRight)
                        )
                    } else {
                        setWalkAxisPos(curAxis + step * if (diff > 0f) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                IdleBoxPhase.WALK_BACK_IN -> {
                    if (isOffActiveEdgeFloor()) snapToActiveEdgeFloor()
                    val resumeAxis = if (boxEdgeLeft) {
                        (axisMin + 44f * density).coerceIn(axisMin, axisMax)
                    } else {
                        (axisMax - 44f * density).coerceIn(axisMin, axisMax)
                    }
                    val step = (3.8f * density / 2.625f) * frameScale
                    val curAxis = currentWalkAxisPos()
                    val diff = resumeAxis - curAxis
                    if (abs(diff) <= step + 2f) {
                        setWalkAxisPos(resumeAxis)
                        snapToActiveEdgeFloor()
                        idleBoxPhase = IdleBoxPhase.NONE
                        currentAction = RoamAction.IDLE
                        actionTicksRemaining = 40
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        emitBehaviorState()
                    } else {
                        setWalkAxisPos(curAxis + step * if (diff > 0f) 1f else -1f)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }
                }

                IdleBoxPhase.NONE -> Unit
            }
            schedulePhysicsNext(boxDelayMs)
            return
        }

        // 2. Grounded lively autonomous roaming across whichever physical edge is currently down!
        var nextDelayMs = 0L
        if (!isDragging && !isPhysicsActive && !isPausedForMood && !isPausedForContext) {
            val axisMin = walkAxisMin()
            val axisMax = walkAxisMax()
            // Keep her feet firmly planted on the active ground edge
            if (isOffActiveEdgeFloor()) {
                snapToActiveEdgeFloor()
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
            }

            if (actionTicksRemaining <= 0) {
                pickNextRoamBehavior(axisMin, axisMax)
            } else {
                when (currentAction) {
                    RoamAction.WALK, RoamAction.RUN -> {
                        actionTicksRemaining = (actionTicksRemaining - elapsedTicks).coerceAtLeast(0)
                        val baseSpeed = if (currentAction == RoamAction.RUN) 4.1f else 2.3f
                        val mult = when (activityLevel) {
                            "chill" -> 0.78f
                            "hyper" -> 1.32f
                            else -> 1.0f
                        }
                        val step = (baseSpeed * mult * density / 2.625f) * frameScale
                        val curAxis = currentWalkAxisPos()
                        val diff = roamTargetX - curAxis
                        if (abs(diff) <= step + 2f) {
                            setWalkAxisPos(roamTargetX.coerceIn(axisMin, axisMax))
                            actionTicksRemaining = 0
                        } else {
                            val dir = if (diff > 0f) 1f else -1f
                            setWalkAxisPos((curAxis + step * dir).coerceIn(axisMin, axisMax))
                            val nowRight = facingRightForAxisDelta(dir)
                            if (nowRight != facingRight) {
                                facingRight = nowRight
                                emitBehaviorState()
                            }
                        }
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    }

                    RoamAction.IDLE, RoamAction.SIT, RoamAction.LOUNGE, RoamAction.WAVE -> {
                        // Stationary grounded animation (Flutter paints at native 60/120fps);
                        // sleep Android loop ~96ms with ZERO Choreographer wakeups!
                        if (actionTicksRemaining > 6) {
                            actionTicksRemaining -= 6
                            nextDelayMs = 96L
                        } else {
                            actionTicksRemaining = (actionTicksRemaining - elapsedTicks.coerceAtLeast(1)).coerceAtLeast(0)
                            nextDelayMs = 32L
                        }
                    }
                }
            }
        } else if (isPausedForMood || isDragging) {
            nextDelayMs = 96L
        }

        schedulePhysicsNext(nextDelayMs)
    }

    private fun pickNextRoamBehavior(axisMin: Float, axisMax: Float) {
        val roll = (0..99).random()
        val span = (axisMax - axisMin).coerceAtLeast(0f)

        // Main-Screen Roaming uses ONLY the clean 4-Side Seamless Mesh animations from the video:
        //   - Full 4-Side Look Around (0° -> 90° -> 180° -> 270° -> 0°)
        //   - True 90° Right / 270° Left Side-Profile Walk & Run
        //   - 4-Side Cozy Seated Sway (on wooden sitting box), Front Wave, & Joyful Hop
        val walkCut = when (activityLevel) {
            "chill" -> 26
            "hyper" -> 38
            else -> 32
        }
        val runCut = when (activityLevel) {
            "chill" -> 36
            "hyper" -> 64
            else -> 50
        }
        val hopCut = when (activityLevel) {
            "chill" -> 42
            "hyper" -> 72
            else -> 58
        }
        val sitCut = when (activityLevel) {
            "chill" -> 54
            "hyper" -> 78
            else -> 66
        }
        val waveCut = when (activityLevel) {
            "chill" -> 60
            "hyper" -> 84
            else -> 72
        }

        when {
            roll < walkCut -> {
                currentAction = RoamAction.WALK
                roamTargetX = pickDistantTargetAxis(axisMin, axisMax, minDist = span * 0.25f)
                facingRight = facingRightForAxisDelta(roamTargetX - currentWalkAxisPos())
                actionTicksRemaining = (120..240).random()
                emitBehaviorState()
            }

            roll < runCut -> {
                currentAction = RoamAction.RUN
                roamTargetX = pickDistantTargetAxis(axisMin, axisMax, minDist = span * 0.40f)
                facingRight = facingRightForAxisDelta(roamTargetX - currentWalkAxisPos())
                actionTicksRemaining = (90..170).random()
                emitBehaviorState()
            }

            roll < hopCut -> {
                performGroundedHop()
            }

            roll < sitCut -> {
                // Real Physical Box Sitting: run to edge -> carry in wooden box -> sit on box -> return box!
                val sitTicks = when (activityLevel) {
                    "chill" -> (320..450).random()
                    "hyper" -> (160..240).random()
                    else -> (240..360).random()
                }
                startIdleBoxSit(axisMin, axisMax, sitTicks)
            }

            roll < waveCut -> {
                currentAction = RoamAction.WAVE
                actionTicksRemaining = 210 // ~3.5s cheerful foreground wave!
                emitBehaviorState()
            }

            else -> {
                // ~28% chance: Full 4-Side Look Around (11–15.5s touring 0° -> 90° -> 180° -> 270° -> 0°!)
                currentAction = RoamAction.IDLE
                actionTicksRemaining = when (activityLevel) {
                    "chill" -> (820..980).random()
                    "hyper" -> (560..720).random()
                    else -> (720..930).random()
                }
                emitBehaviorState()
            }
        }
    }

    private fun pickDistantTargetAxis(axisMin: Float, axisMax: Float, minDist: Float): Float {
        val span = axisMax - axisMin
        if (span <= 10f) return axisMin
        val curAxis = currentWalkAxisPos()
        repeat(6) {
            val candidate = axisMin + Random.nextFloat() * span
            if (abs(candidate - curAxis) >= minDist) return candidate
        }
        return if (curAxis > axisMin + span * 0.5f) {
            axisMin + span * 0.1f
        } else {
            axisMin + span * 0.9f
        }
    }

    private fun performGroundedHop() {
        mainHandler.post {
            if (!isRunning || isStageMode || isDragging || isPausedForMood) return@post
            val densityScale = density / 3f
            val tangentSpeed = axisSignForFacingRight(facingRight) * 190f * densityScale
            val hopSpeed = 880f * densityScale
            if (isSidewaysGravity()) {
                velX = -gravitySide.gDirX * hopSpeed
                velY = tangentSpeed
            } else {
                velX = tangentSpeed
                velY = -gravitySide.gDirY * hopSpeed
            }
            pendingSplatOnLand = false
            shakeBounceActive = false
            isKeyboardRoofSlam = false
            roofStickTicks = 0
            fallingInSplatPose = false
            isGroundedHop = true
            isUserReleaseFall = false
            peakFallSpeedPx = 0f
            lastDropStartY = posY
            lastDropStartDistPx = 0f
            isPhysicsActive = true
            wakePhysicsLoopNow()
            postToOverlay(
                "onBehaviorState",
                mapOf("behavior" to "hop", "facingRight" to facingRight)
            )
        }
    }

    private fun performGreetingWave() {
        mainHandler.post {
            if (!isRunning || isStageMode || isDragging || isPausedForMood) return@post
            currentAction = RoamAction.WAVE
            actionTicksRemaining = 245 // ~4.1s smooth front-hand wave
            emitBehaviorState()
            postToOverlay("onWave", null)
        }
    }

    private fun startIdleBoxSit(axisMin: Float, axisMax: Float, sitTicks: Int) {
        val curAxis = currentWalkAxisPos()
        val span = (axisMax - axisMin).coerceAtLeast(0f)
        boxEdgeLeft = curAxis < (axisMin + span * 0.5f)
        val minSeat = (axisMin + span * 0.16f).coerceAtLeast(axisMin + 16f * density).coerceAtMost(axisMax)
        val maxSeat = (axisMin + span * 0.84f).coerceAtLeast(minSeat).coerceAtMost(axisMax)
        boxTargetX = pickDistantTargetAxis(axisMin, axisMax, minDist = span * 0.18f).coerceIn(minSeat, maxSeat)
        boxSitTicksRemaining = sitTicks
        idleBoxPhase = IdleBoxPhase.RUN_TO_EDGE
        facingRight = facingRightForAxisDelta(if (boxEdgeLeft) -1f else 1f)
        wakePhysicsLoopNow()
        postToOverlay(
            "onBehaviorState",
            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
        )
    }

    private fun performCozySit() {
        mainHandler.post {
            if (!isRunning || isStageMode || isDragging || isPausedForMood ||
                platformPhase != ContextPlatformPhase.NONE
            ) return@post
            startIdleBoxSit(walkAxisMin(), walkAxisMax(), 360)
        }
    }

    private fun performFourSideLookAround() {
        mainHandler.post {
            if (!isRunning || isStageMode || isDragging || isPausedForMood) return@post
            currentAction = RoamAction.IDLE
            actionTicksRemaining = 900 // Full 15s 4-Side Look Around (0° -> 90° -> 180° -> 270° -> 0°!)
            emitBehaviorState()
        }
    }

    private fun emitBehaviorState() {
        val name = when (currentAction) {
            RoamAction.IDLE -> "idle"
            RoamAction.WALK -> "walk"
            RoamAction.RUN -> "run"
            RoamAction.SIT -> "sit"
            RoamAction.LOUNGE -> "lounge"
            RoamAction.WAVE -> "wave"
        }
        postToOverlay(
            "onBehaviorState",
            mapOf("behavior" to name, "facingRight" to facingRight)
        )
    }

    private fun updateActivityLevel(level: String) {
        mainHandler.post {
            activityLevel = level
            actionTicksRemaining = 5
            postToOverlay("onActivityLevel", mapOf("level" to level))
        }
    }

    private fun refreshContextPause() {
        val effective = effectiveContextMode()
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()

        // Immediately toggle FLAG_NOT_TOUCHABLE when entering or leaving video/game mode!
        syncWindowTouchability()
        wakePhysicsLoopNow()

        when (effective) {
            "video" -> {
                // Watching Video -> Cozy grounded WOODEN platform fetched from the screen edge!
                resetGravityToBottomImmediate()
                idleBoxPhase = IdleBoxPhase.NONE
                if (isWallStuck || isWallSliding) {
                    clearWallState()
                    isPhysicsActive = false
                    posY = computeGroundFloorY()
                }
                isPausedForContext = true
                when (platformPhase) {
                    ContextPlatformPhase.NONE -> {
                        platformEdgeLeft = posX < (maxX * 0.5f)
                        platformPhase = ContextPlatformPhase.WOOD_RUN_TO_EDGE
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.WOOD_CARRY_OUT -> {
                        platformPhase = ContextPlatformPhase.WOOD_CARRY_IN
                        facingRight = platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_wood", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.WOOD_WALK_BACK_IN -> {
                        platformPhase = ContextPlatformPhase.WOOD_RUN_TO_EDGE
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.WOOD_RUN_TO_EDGE,
                    ContextPlatformPhase.WOOD_CARRY_IN,
                    ContextPlatformPhase.WOOD_SEATED -> Unit
                    // Switching directly from Game (Elevator) -> Video (Wood): cleanly retract elevator first!
                    ContextPlatformPhase.SEATED -> {
                        platformPhase = ContextPlatformPhase.STAND_FOR_DESCENT
                        elevatorPhaseTicks = 0
                        facingRight = platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.LIFT_UP,
                    ContextPlatformPhase.SIT_SETTLE -> {
                        platformPhase = ContextPlatformPhase.LOWER_DOWN
                        elevatorPhaseTicks = 0
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.STEP_BACK,
                    ContextPlatformPhase.STEP_ON -> {
                        platformPhase = ContextPlatformPhase.RETRACT_PLATE
                        elevatorPhaseTicks = 0
                    }
                    ContextPlatformPhase.PRESS_BUTTON -> {
                        exitElevatorDockWindow(computeSeatX(), computeGroundFloorY())
                        platformPhase = ContextPlatformPhase.WOOD_RUN_TO_EDGE
                        elevatorPhaseTicks = 0
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.RUN_TO_BUTTON -> {
                        platformPhase = ContextPlatformPhase.WOOD_RUN_TO_EDGE
                        elevatorPhaseTicks = 0
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    else -> Unit // Already descending/retracting elevator; will auto-start wood on NONE!
                }
            }

            "game" -> {
                // Playing Game -> Sleek side-rail ELEVATOR plate rising smoothly to vertical middle!
                resetGravityToBottomImmediate()
                idleBoxPhase = IdleBoxPhase.NONE
                if (isWallStuck || isWallSliding) {
                    clearWallState()
                    isPhysicsActive = false
                    posY = computeGroundFloorY()
                }
                isPausedForContext = true
                when (platformPhase) {
                    ContextPlatformPhase.NONE -> {
                        platformEdgeLeft = posX < (maxX * 0.5f)
                        platformPhase = ContextPlatformPhase.RUN_TO_BUTTON
                        elevatorPhaseTicks = 0
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.STAND_FOR_DESCENT,
                    ContextPlatformPhase.LOWER_DOWN -> {
                        platformPhase = ContextPlatformPhase.LIFT_UP
                        elevatorPhaseTicks = 0
                    }
                    ContextPlatformPhase.STEP_OFF,
                    ContextPlatformPhase.RETRACT_PLATE -> {
                        platformPhase = ContextPlatformPhase.STEP_ON
                        elevatorPhaseTicks = 0
                    }
                    // Switching directly from Video (Wood) -> Game (Elevator): carry wood away first!
                    ContextPlatformPhase.WOOD_SEATED,
                    ContextPlatformPhase.WOOD_CARRY_IN -> {
                        platformPhase = ContextPlatformPhase.WOOD_CARRY_OUT
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_wood", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.WOOD_RUN_TO_EDGE,
                    ContextPlatformPhase.WOOD_WALK_BACK_IN -> {
                        platformPhase = ContextPlatformPhase.RUN_TO_BUTTON
                        elevatorPhaseTicks = 0
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "fetch_run", "facingRight" to facingRight)
                        )
                    }
                    else -> Unit // Already entering/seated on elevator or carrying wood out!
                }
            }

            else -> {
                // Back to Normal roaming -> cleanly put away whichever platform is active!
                when (platformPhase) {
                    ContextPlatformPhase.SEATED -> {
                        platformPhase = ContextPlatformPhase.STAND_FOR_DESCENT
                        elevatorPhaseTicks = 0
                        facingRight = platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.LIFT_UP,
                    ContextPlatformPhase.SIT_SETTLE -> {
                        platformPhase = ContextPlatformPhase.LOWER_DOWN
                        elevatorPhaseTicks = 0
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "elevator_ride", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.STEP_BACK,
                    ContextPlatformPhase.STEP_ON -> {
                        platformPhase = ContextPlatformPhase.RETRACT_PLATE
                        elevatorPhaseTicks = 0
                    }
                    ContextPlatformPhase.PRESS_BUTTON -> {
                        platformPhase = ContextPlatformPhase.NONE
                        elevatorPhaseTicks = 0
                        isPausedForContext = false
                        exitElevatorDockWindow(computeSeatX(), computeGroundFloorY())
                        emitBehaviorState()
                    }
                    ContextPlatformPhase.RUN_TO_BUTTON -> {
                        platformPhase = ContextPlatformPhase.NONE
                        elevatorPhaseTicks = 0
                        isPausedForContext = false
                        emitBehaviorState()
                    }
                    ContextPlatformPhase.WOOD_SEATED,
                    ContextPlatformPhase.WOOD_CARRY_IN -> {
                        platformPhase = ContextPlatformPhase.WOOD_CARRY_OUT
                        facingRight = !platformEdgeLeft
                        postToOverlay(
                            "onBehaviorState",
                            mapOf("behavior" to "carry_wood", "facingRight" to facingRight)
                        )
                    }
                    ContextPlatformPhase.WOOD_RUN_TO_EDGE -> {
                        platformPhase = ContextPlatformPhase.NONE
                        isPausedForContext = false
                        posX = posX.coerceIn(0f, maxX)
                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                        emitBehaviorState()
                    }
                    ContextPlatformPhase.NONE -> {
                        isPausedForContext = false
                    }
                    else -> Unit // Already descending/retracting/carrying wood back!
                }
            }
        }
    }

    private fun performResetToRoaming() {
        mainHandler.post {
            contextModeSetting = "auto"
            isPausedForMood = false
            isPausedForContext = false
            isKeyboardOpen = false
            keyboardTopY = 0
            isKeyboardRoofSlam = false
            roofStickTicks = 0
            keyboardAnticipationTicks = 0
            rotationHoldTicks = 0
            fallingInSplatPose = false
            isGroundedHop = false
            isUserReleaseFall = false
            idleBoxPhase = IdleBoxPhase.NONE
            clearWallState()
            pendingSplatOnLand = false
            shakeBounceActive = false
            platformPhase = ContextPlatformPhase.NONE
            elevatorPhaseTicks = 0
            resetGravityToBottomImmediate()
            if (isElevatorDockWindow) {
                exitElevatorDockWindow(computeSeatX(), computeFloorY())
            } else {
                posY = computeFloorY()
                syncWindowTouchability()
                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
            }
            currentAction = RoamAction.IDLE
            actionTicksRemaining = 24
            postToOverlay("resetMood", null)
            emitBehaviorState()
        }
    }

    private fun updateContextMode(mode: String) {
        mainHandler.post {
            contextModeSetting = mode
            refreshContextPause()
            postToOverlay("setContextMode", mapOf("mode" to mode))
        }
    }

    private fun updateDetectedContext(contextType: String) {
        mainHandler.post {
            if (detectedContext == contextType) return@post
            detectedContext = contextType
            refreshContextPause()
            postToOverlay("onAppContext", mapOf("context" to contextType))
        }
    }

    private fun updateChibiScale(scale: Float) {
        mainHandler.post {
            chibiScale = scale.coerceIn(0.75f, 1.35f)
            updateDisplayMetrics()
            val curW = currentWinW()
            val curH = currentWinH()
            if (isElevatorDockWindow) {
                posX = if (platformEdgeLeft) 0f else (screenWidth - curW).coerceAtLeast(0).toFloat()
                posY = computeGroundFloorY()
            } else if (platformPhase == ContextPlatformPhase.SEATED) {
                posX = computeSeatX()
                posY = computeSeatedMidY()
            } else if (platformPhase == ContextPlatformPhase.WOOD_SEATED) {
                posX = computeWoodSeatX()
                posY = computeGroundFloorY()
            } else if (isWoodPhase()) {
                posX = posX.coerceIn(-buddyWidthPx * 0.28f, screenWidth - buddyWidthPx * 0.72f)
                posY = computeGroundFloorY()
            } else {
                setWalkAxisPos(currentWalkAxisPos().coerceIn(walkAxisMin(), walkAxisMax()))
                snapToActiveEdgeFloor()
            }
            if (!isStageMode && layoutParams != null && overlayContainer != null) {
                layoutParams?.apply {
                    width = curW
                    height = curH
                    x = posX.roundToInt()
                    y = posY.roundToInt()
                    lastAppliedWinX = x
                    lastAppliedWinY = y
                    flags = normalWindowFlags()
                }
                try {
                    windowManager.updateViewLayout(overlayContainer, layoutParams)
                } catch (_: Exception) {
                }
            }
            postToOverlay("onScale", mapOf("scale" to chibiScale.toDouble()))
        }
    }

    private val musicPollRunnable = object : Runnable {
        override fun run() {
            if (!isRunning) return
            val active = audioManager?.isMusicActive ?: false
            if (active != lastMusicActive) {
                lastMusicActive = active
                postToOverlay("onSystemMusic", mapOf("isPlaying" to active))
            }
            mainHandler.postDelayed(this, 1200L)
        }
    }

    private val stageTimeoutRunnable = Runnable {
        exitStageMode()
    }

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent == null) return
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            val pct = if (level >= 0 && scale > 0) (level * 100) / scale else 100
            val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            // Keep battery indicator synced without pausing 4-side roaming on emulators
            isPausedForMood = false
            postToOverlay("onBattery", mapOf("level" to pct, "isCharging" to isCharging, "isDemo" to false))
        }
    }

    private val packageReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent == null) return
            val pkgName = intent.data?.schemeSpecificPart ?: return
            when (intent.action) {
                Intent.ACTION_PACKAGE_ADDED -> {
                    backgroundExecutor.execute { cacheSinglePackage(pkgName) }
                }
                Intent.ACTION_PACKAGE_REMOVED -> {
                    val isReplacing = intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)
                    if (!isReplacing) {
                        val now = System.currentTimeMillis()
                        if (now - lastAppTrashTriggerMs < 4000L) return
                        lastAppTrashTriggerMs = now
                        val cached = cachedApps.remove(pkgName)
                        val label = cached?.label ?: pkgName.substringAfterLast('.')
                        val hintX = ChibiHomeScreenWatcherService.lastRemovedHintNormX ?: 0.44f
                        val hintY = ChibiHomeScreenWatcherService.lastRemovedHintNormY ?: 0.22f
                        val payload = hashMapOf<String, Any?>(
                            "appName" to label,
                            "iconBytes" to cached?.iconPng,
                            "startAppNormX" to hintX.toDouble(),
                            "startAppNormY" to hintY.toDouble()
                        )
                        startStageCutscene("app_uninstall", payload)
                    }
                }
            }
        }
    }

    private fun handleHomeScreenShortcutRemoved(appLabel: String, normX: Float, normY: Float) {
        val now = System.currentTimeMillis()
        if (now - lastAppTrashTriggerMs < 4000L) return
        lastAppTrashTriggerMs = now
        val matched = cachedApps.values.firstOrNull {
            it.label.equals(appLabel, ignoreCase = true)
        } ?: cachedApps.values.firstOrNull {
            it.label.contains(appLabel, ignoreCase = true) ||
                appLabel.contains(it.label, ignoreCase = true)
        }
        val payload = hashMapOf<String, Any?>(
            "appName" to (matched?.label ?: appLabel),
            "iconBytes" to matched?.iconPng,
            "startAppNormX" to normX.toDouble(),
            "startAppNormY" to normY.toDouble()
        )
        startStageCutscene("app_uninstall", payload)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Log.i(TAG, "ChibiOverlayService.onCreate()")
        instance = this
        isRunning = true
        mainHandler = Handler(Looper.getMainLooper())
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        audioManager = getSystemService(AUDIO_SERVICE) as AudioManager
        sensorManager = getSystemService(SENSOR_SERVICE) as SensorManager
        touchSlop = ViewConfiguration.get(this).scaledTouchSlop

        try {
            updateDisplayMetrics()
            startForegroundNotification()
            setupFlutterOverlay()
            Log.i(TAG, "Grounded overlay added at ($posX, $posY) size ${buddyWidthPx}x${buddyHeightPx}")
            registerSystemListeners()
        } catch (t: Throwable) {
            Log.e(TAG, "Error in ChibiOverlayService.onCreate", t)
        }

        // Delay launcher icon pre-caching by 4.5s so startup never contends with Flutter texture decoding!
        mainHandler.postDelayed({
            if (isRunning) {
                backgroundExecutor.execute { cacheLauncherApps() }
            }
        }, 4500L)

        // Start with a lively 4-Side Look Around on summon so the user sees all 4 angles right away!
        val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
        roamTargetX = (maxX * 0.24f)
        facingRight = true
        currentAction = RoamAction.IDLE
        actionTicksRemaining = 860 // ~14.4s complete 4-side tour right after summoning!

        mainHandler.postDelayed({
            emitBehaviorState()
            val initialCtx = ChibiHomeScreenWatcherService.currentDetectedContext
            if (initialCtx != "normal") {
                updateDetectedContext(initialCtx)
            }
            wakePhysicsLoopNow()
        }, 450L)
        mainHandler.postDelayed(musicPollRunnable, 900L)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!isRunning || isStageMode) return
        mainHandler.post {
            val prevW = screenWidth
            val prevH = screenHeight
            val prevY = posY
            updateDisplayMetrics()
            val floorY = computeFloorY()
            val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
            val orientationFlipped = (prevW > prevH) != (screenWidth > screenHeight)
            val screenSizeChanged = (prevW != screenWidth || prevH != screenHeight)

            // If Android itself rotated/resized the display, OS rotation wins cleanly over sensor tilt!
            if (orientationFlipped || (screenSizeChanged && gravitySide != GravitySide.BOTTOM)) {
                resetGravityToBottomImmediate()
            }

            val curW = currentWinW()
            val curH = currentWinH()
            val groundFloorY = computeGroundFloorY()
            when {
                isElevatorDockWindow -> {
                    posX = if (platformEdgeLeft) 0f else (screenWidth - curW).coerceAtLeast(0).toFloat()
                    posY = groundFloorY
                }
                platformPhase == ContextPlatformPhase.SEATED -> {
                    // Seamlessly re-center vertically in the middle on BOTH 16:9 and 9:16 rotations!
                    posX = computeSeatX()
                    posY = computeSeatedMidY()
                }
                isElevatorPhase() -> {
                    posX = computeSeatX()
                    posY = posY.coerceIn(computeElevatorLiftTargetY(), groundFloorY)
                }
                platformPhase == ContextPlatformPhase.WOOD_SEATED -> {
                    // Stay cozily anchored on her wooden platform at the bottom edge across 16:9 <-> 9:16!
                    posX = computeWoodSeatX()
                    posY = groundFloorY
                }
                isWoodPhase() -> {
                    posX = posX.coerceIn(-buddyWidthPx * 0.28f, screenWidth - buddyWidthPx * 0.72f)
                    posY = groundFloorY
                }
                (orientationFlipped || (screenSizeChanged && (isWallStuck || isWallSliding))) && !isDragging -> {
                    // Screen rotated or resized -> wait 260ms for Android's OS flip transition to finish
                    // while showing Melo's startled flying reaction, then drop 100% UNCUT into slam fall!
                    clearWallState()
                    idleBoxPhase = IdleBoxPhase.NONE
                    val densityScale = density / 3f
                    val safeMarginX = (24f * density).coerceAtMost(maxX * 0.35f)
                    val normFromPrevY = (prevY / prevH.coerceAtLeast(1).toFloat()).coerceIn(0.20f, 0.80f)
                    posX = (normFromPrevY * maxX).coerceIn(safeMarginX, (maxX - safeMarginX).coerceAtLeast(safeMarginX))
                    val safeTop = (statusBarHeightPx + 12f * density).coerceAtLeast(28f * density)
                    val dropTop = (screenHeight * 0.16f).coerceIn(
                        safeTop,
                        (floorY - 64f * density).coerceAtLeast(safeTop)
                    )
                    posY = dropTop
                    velX = 0f
                    velY = 0f
                    facingRight = posX < maxX * 0.5f
                    lastDropStartY = posY
                    peakFallSpeedPx = 0f
                    isPausedForMood = false
                    isPhysicsActive = true
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    keyboardAnticipationTicks = 0
                    rotationHoldTicks = 10 // ~165ms crisp hold so Android rotation fade finishes uncut!
                    isGroundedHop = false
                    isUserReleaseFall = false
                    fallingInSplatPose = false
                    pendingSplatOnLand = true
                    splatReason = "rotation"
                    postToOverlay(
                        "onAirborneTumble",
                        mapOf("reason" to "rotation", "vx" to (if (facingRight) 120.0 else -120.0))
                    )
                }
                isWallStuck || isWallSliding -> {
                    // Screen size did NOT change -> stay cleanly glued/sliding on the same side wall!
                    posX = if (wallSideLeft) 0f else maxX
                    posY = posY.coerceIn(28f * density, floorY)
                }
                else -> {
                    setWalkAxisPos(currentWalkAxisPos().coerceIn(walkAxisMin(), walkAxisMax()))
                    snapToActiveEdgeFloor()
                }
            }
            layoutParams?.apply {
                width = curW
                height = curH
                x = posX.roundToInt()
                y = posY.roundToInt()
                lastAppliedWinX = x
                lastAppliedWinY = y
                flags = normalWindowFlags()
            }
            try {
                windowManager.updateViewLayout(overlayContainer, layoutParams)
            } catch (_: Exception) {
            }
            if (isPhysicsActive) {
                wakePhysicsLoopNow()
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        instance = null
        stopPhysicsLoop()
        mainHandler.removeCallbacksAndMessages(null)
        unregisterSystemListeners()
        velocityTracker?.recycle()
        velocityTracker = null

        overlayContainer?.let { view ->
            try {
                windowManager.removeView(view)
            } catch (_: Exception) {
            }
        }
        flutterView?.detachFromFlutterEngine()
        flutterEngine?.destroy()
        flutterView = null
        flutterEngine = null
        overlayContainer = null
        backgroundExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun updateDisplayMetrics() {
        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        windowManager.defaultDisplay.getRealMetrics(dm)
        screenWidth = dm.widthPixels
        screenHeight = dm.heightPixels
        density = dm.density
        @Suppress("DEPRECATION")
        cachedDisplayRotation = try {
            windowManager.defaultDisplay.rotation
        } catch (_: Exception) {
            Surface.ROTATION_0
        }
        buddyWidthPx = (146f * chibiScale * density).roundToInt()
        buddyHeightPx = (160f * chibiScale * density).roundToInt()
        elevatorDockWidthPx = (256f * chibiScale * density).roundToInt().coerceAtMost(screenWidth)
        val resId = resources.getIdentifier("status_bar_height", "dimen", "android")
        statusBarHeightPx = if (resId > 0) {
            resources.getDimensionPixelSize(resId).toFloat().coerceIn(24f * density, 56f * density)
        } else {
            32f * density
        }
    }

    private fun startForegroundNotification() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Your Screen Chibi Overlay",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps your chibi companion roaming on your screen"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }

        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val notification = builder
            .setContentTitle("Your Screen Chibi is roaming")
            .setContentText("Tap to open controls • Drag, toss, shake, or play music!")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun setupFlutterOverlay() {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)

        val engine = FlutterEngine(this)
        val entrypoint = DartExecutor.DartEntrypoint(
            loader.findAppBundlePath(),
            "overlayMain"
        )
        engine.dartExecutor.executeDartEntrypoint(entrypoint)
        engine.lifecycleChannel.appIsResumed()

        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, OVERLAY_METHOD_CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "finishCutscene" -> {
                    val endNormX = (call.argument<Double>("endNormalizedX") ?: 0.5).toFloat()
                    exitStageMode(endNormX)
                    result.success(true)
                }
                "setPausedForMood" -> {
                    isPausedForMood = call.argument<Boolean>("paused") ?: false
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val textureView = FlutterTextureView(this)
        textureView.isOpaque = false
        val fView = FlutterView(this, textureView)
        fView.setBackgroundColor(Color.TRANSPARENT)
        fView.attachToFlutterEngine(engine)

        val container = object : FrameLayout(this) {
            override fun onInterceptTouchEvent(ev: MotionEvent): Boolean {
                return !isStageMode && !isUntouchableForContext()
            }

            override fun onTouchEvent(ev: MotionEvent): Boolean {
                if (isStageMode || isUntouchableForContext()) return false
                handleOverlayTouch(ev)
                return true
            }
        }
        container.setBackgroundColor(Color.TRANSPARENT)
        container.addView(
            fView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )

        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        posX = ((screenWidth - buddyWidthPx) * 0.72f).coerceAtLeast(0f)
        posY = computeFloorY()

        val params = WindowManager.LayoutParams(
            buddyWidthPx,
            buddyHeightPx,
            posX.roundToInt(),
            posY.roundToInt(),
            windowType,
            normalWindowFlags(),
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
        }

        windowManager.addView(container, params)

        flutterEngine = engine
        flutterView = fView
        overlayContainer = container
        layoutParams = params
        overlayChannel = channel
    }

    private fun classifyHoldZone(localX: Float, localY: Float): String {
        // Transform window-local touch coordinates back into upright child space (buddyWidthPx x buddyHeightPx)
        // so grabbing Melo's head/hands/legs works accurately in all 4 physical gravity orientations!
        val (ux, uy) = when (gravitySide) {
            GravitySide.BOTTOM -> localX to localY
            GravitySide.LEFT -> localY to (buddyHeightPx - localX)
            GravitySide.TOP -> (buddyWidthPx - localX) to (buddyHeightPx - localY)
            GravitySide.RIGHT -> (buddyWidthPx - localY) to localX
        }
        val rigSizePx = (112f * chibiScale * density).coerceAtLeast(1f)
        val rigLeftPx = (buddyWidthPx - rigSizePx) * 0.5f
        val rigTopPx = buddyHeightPx - (4f * density) - rigSizePx
        val nx = ((ux - rigLeftPx) / rigSizePx).coerceIn(0f, 1f)
        val ny = ((uy - rigTopPx) / rigSizePx).coerceIn(0f, 1f)
        val x = if (facingRight) nx else (1f - nx)
        return when {
            ny < 0.50f -> "head"
            ny >= 0.74f -> if (x < 0.50f) "left_leg" else "right_leg"
            x < 0.39f -> "left_hand"
            x > 0.61f -> "right_hand"
            else -> "torso"
        }
    }

    /**
     * Exact `(x, y)` inside the floating overlay window where the pinned held
     * limb (upside-down left/right ankle or raised pinned hand) sits during
     * `ChibiMood.held`, rotated cleanly for the active physical gravity orientation!
     */
    private fun heldAnchorInWindow(zone: String): Pair<Float, Float> {
        val rigSizePx = 112f * chibiScale * density
        val rigLeftPx = (buddyWidthPx - rigSizePx) * 0.5f
        val rigTopPx = buddyHeightPx - (4f * density) - rigSizePx
        val (rx, ry) = when (zone) {
            "left_leg" -> 0.480f to 0.138f
            "right_leg" -> 0.445f to 0.127f
            "left_hand" -> 0.456f to 0.412f
            "right_hand" -> 0.544f to 0.412f
            "head" -> 0.500f to 0.268f
            else -> 0.500f to 0.554f
        }
        val mirroredRx = if (facingRight) rx else (1f - rx)
        val ax = rigLeftPx + mirroredRx * rigSizePx
        val ay = rigTopPx + ry * rigSizePx
        return when (gravitySide) {
            GravitySide.BOTTOM -> ax to ay
            GravitySide.LEFT -> (buddyHeightPx - ay) to ax
            GravitySide.TOP -> (buddyWidthPx - ax) to (buddyHeightPx - ay)
            GravitySide.RIGHT -> ay to (buddyWidthPx - ax)
        }
    }

    private fun pinWindowToHeldLimbAnchor() {
        val (ax, ay) = heldAnchorInWindow(currentHoldZone)
        val winW = currentWinW()
        val winH = currentWinH()
        val minDragX = -winW * 0.35f
        val maxDragX = (screenWidth - winW * 0.65f).coerceAtLeast(0f)
        val maxDragY = (screenHeight - (28f * density)).coerceAtLeast(0f)
        val targetX = (downRawX - ax).coerceIn(minDragX, maxDragX)
        val targetY = (downRawY - ay).coerceIn(-winH * 0.25f, maxDragY)
        startWinX = targetX.roundToInt()
        startWinY = targetY.roundToInt()
        posX = targetX
        posY = targetY
        applyWindowPosition(startWinX, startWinY)
    }

    private fun handleOverlayTouch(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downRawX = event.rawX
                downRawY = event.rawY
                lastRawX = event.rawX
                lastRawY = event.rawY
                startWinX = layoutParams?.x ?: posX.roundToInt()
                startWinY = layoutParams?.y ?: posY.roundToInt()
                isDragging = false
                isTouchDown = true
                isPhysicsActive = false
                isKeyboardRoofSlam = false
                roofStickTicks = 0
                keyboardAnticipationTicks = 0
                rotationHoldTicks = 0
                fallingInSplatPose = false
                isGroundedHop = false
                isUserReleaseFall = false
                idleBoxPhase = IdleBoxPhase.NONE
                clearWallState()
                currentHoldZone = classifyHoldZone(event.x, event.y)

                // Pressing & holding in place for 115ms starts zone-aware dangling immediately!
                mainHandler.removeCallbacks(holdDetectRunnable)
                mainHandler.postDelayed(holdDetectRunnable, 115L)

                velocityTracker?.recycle()
                velocityTracker = VelocityTracker.obtain().also { it.addMovement(event) }
            }

            MotionEvent.ACTION_MOVE -> {
                velocityTracker?.addMovement(event)
                val dxTotal = event.rawX - downRawX
                val dyTotal = event.rawY - downRawY

                if (!isDragging && (abs(dxTotal) > touchSlop || abs(dyTotal) > touchSlop)) {
                    mainHandler.removeCallbacks(holdDetectRunnable)
                    isDragging = true
                    pinWindowToHeldLimbAnchor()
                    postToOverlay(
                        "onDragState",
                        mapOf("held" to true, "vx" to 0.0, "holdZone" to currentHoldZone)
                    )
                }

                if (isDragging) {
                    val stepDx = (event.rawX - lastRawX).toDouble()
                    val stepDy = (event.rawY - lastRawY).toDouble()
                    lastRawX = event.rawX
                    lastRawY = event.rawY
                    val localStep = when (gravitySide) {
                        GravitySide.BOTTOM -> stepDx
                        GravitySide.LEFT -> stepDy
                        GravitySide.TOP -> -stepDx
                        GravitySide.RIGHT -> -stepDy
                    }
                    val winW = currentWinW()
                    val winH = currentWinH()
                    val minDragX = -winW * 0.35f
                    val maxDragX = (screenWidth - winW * 0.65f).coerceAtLeast(0f)
                    val maxDragY = (screenHeight - (28f * density)).coerceAtLeast(0f)
                    posX = (startWinX + dxTotal).coerceIn(minDragX, maxDragX)
                    posY = (startWinY + dyTotal).coerceIn(-winH * 0.25f, maxDragY)
                    applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                    // Throttle MethodChannel drag tilt IPC to ~30Hz while keeping window drag native 120Hz!
                    val nowMs = System.currentTimeMillis()
                    if (nowMs - lastDragIpcMs >= 32L) {
                        lastDragIpcMs = nowMs
                        postToOverlay(
                            "onDragState",
                            mapOf("held" to true, "vx" to localStep, "holdZone" to currentHoldZone)
                        )
                    }
                }
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                isTouchDown = false
                mainHandler.removeCallbacks(holdDetectRunnable)
                if (isDragging) {
                    val densityScale = density / 3f
                    velocityTracker?.addMovement(event)
                    velocityTracker?.computeCurrentVelocity(1000, 4200f * densityScale)
                    val rawVx = velocityTracker?.xVelocity ?: 0f
                    val rawVy = velocityTracker?.yVelocity ?: 0f

                    val vAlongRelease: Float
                    val localVxRelease: Float
                    if (gravitySide == GravitySide.BOTTOM) {
                        // Tame sideways horizontal pull on throws/drops so vertical releases don't drift into walls!
                        velX = if (abs(rawVx) < 340f * densityScale) {
                            rawVx * 0.14f
                        } else {
                            (rawVx * 0.42f).coerceIn(-1650f * densityScale, 1650f * densityScale)
                        }
                        velY = (rawVy * 0.68f).coerceIn(-2900f * densityScale, 2600f * densityScale)
                        vAlongRelease = velY
                        localVxRelease = velX
                    } else {
                        val rawAlong = rawVx * gravitySide.gDirX + rawVy * gravitySide.gDirY
                        val rawTangent = if (isSidewaysGravity()) rawVy else rawVx
                        val tamedTangent = if (abs(rawTangent) < 340f * densityScale) {
                            rawTangent * 0.14f
                        } else {
                            (rawTangent * 0.42f).coerceIn(-1650f * densityScale, 1650f * densityScale)
                        }
                        val scaledAlong = (rawAlong * 0.68f).coerceIn(-2900f * densityScale, 2600f * densityScale)
                        if (isSidewaysGravity()) {
                            velX = scaledAlong * gravitySide.gDirX
                            velY = tamedTangent
                        } else {
                            velX = tamedTangent
                            velY = scaledAlong * gravitySide.gDirY
                        }
                        vAlongRelease = scaledAlong
                        localVxRelease = tamedTangent * axisSignForFacingRight(true)
                    }

                    val releaseSpeed = sqrt(velX * velX + velY * velY)
                    val distToFloor = distanceToActiveEdgeFloor()
                    lastDropStartY = posY
                    lastDropStartDistPx = distToFloor
                    peakFallSpeedPx = vAlongRelease.coerceAtLeast(0f)
                    splatReason = "slam"
                    pendingSplatOnLand =
                        vAlongRelease > 820f * densityScale || releaseSpeed > 1250f * densityScale
                    shakeBounceActive = false
                    isKeyboardRoofSlam = false
                    roofStickTicks = 0
                    isGroundedHop = false
                    isUserReleaseFall = true
                    fallingInSplatPose = false
                    isDragging = false
                    isPhysicsActive = true
                    wakePhysicsLoopNow()
                    postToOverlay(
                        "onDragState",
                        mapOf("held" to false, "vx" to localVxRelease.toDouble(), "holdZone" to "none")
                    )
                    // If released/slammed toward the active gravity edge from mid-air, enter mid-air slam pose right away!
                    if (vAlongRelease >= 0f && distToFloor > 28f * density) {
                        fallingInSplatPose = true
                        postToOverlay(
                            "onFallingSplat",
                            mapOf("preserveExpression" to true, "reason" to "slam")
                        )
                    }
                } else if (event.actionMasked == MotionEvent.ACTION_UP) {
                    postToOverlay("onTap", null)
                    if (platformPhase == ContextPlatformPhase.NONE) {
                        performGroundedHop()
                    }
                }
                velocityTracker?.recycle()
                velocityTracker = null
            }
        }
    }

    private fun startStageCutscene(type: String, payload: Map<String, Any?>) {
        mainHandler.post {
            if (!isRunning || layoutParams == null || overlayContainer == null) return@post
            updateDisplayMetrics()
            resetGravityToBottomImmediate()
            isStageMode = true
            isElevatorDockWindow = false
            isDragging = false
            isPhysicsActive = false
            idleBoxPhase = IdleBoxPhase.NONE
            keyboardAnticipationTicks = 0
            rotationHoldTicks = 0
            clearWallState()
            stopPhysicsLoop()
            postToOverlay(
                "onElevatorDock",
                mapOf("active" to false, "edgeLeft" to platformEdgeLeft, "phase" to "none", "progress" to 0.0)
            )

            val currentCenterNormX =
                ((posX + buddyWidthPx / 2f) / screenWidth.coerceAtLeast(1)).coerceIn(0.15f, 0.85f)

            layoutParams?.apply {
                width = WindowManager.LayoutParams.MATCH_PARENT
                height = WindowManager.LayoutParams.MATCH_PARENT
                x = 0
                y = 0
                flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
            }
            try {
                windowManager.updateViewLayout(overlayContainer, layoutParams)
            } catch (_: Exception) {
            }

            val fullArgs = HashMap<String, Any?>(payload)
            fullArgs["type"] = type
            fullArgs["startNormalizedX"] = currentCenterNormX.toDouble()
            postToOverlay("onCutscene", fullArgs)

            mainHandler.removeCallbacks(stageTimeoutRunnable)
            mainHandler.postDelayed(stageTimeoutRunnable, 11500L)
        }
    }

    private fun exitStageMode(endNormalizedX: Float? = null) {
        mainHandler.post {
            if (!isRunning || !isStageMode || layoutParams == null || overlayContainer == null) return@post
            mainHandler.removeCallbacks(stageTimeoutRunnable)
            isStageMode = false

            val floorY = computeFloorY()
            if (endNormalizedX != null) {
                val targetCenter = endNormalizedX.coerceIn(0.12f, 0.88f) * screenWidth
                posX = (targetCenter - buddyWidthPx / 2f)
                    .coerceIn(0f, (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat())
            }
            posY = floorY

            layoutParams?.apply {
                width = buddyWidthPx
                height = buddyHeightPx
                x = posX.roundToInt()
                y = posY.roundToInt()
                flags = normalWindowFlags()
            }
            try {
                windowManager.updateViewLayout(overlayContainer, layoutParams)
            } catch (_: Exception) {
            }
            isPausedForMood = false
            isDragging = false
            isPhysicsActive = false
            velX = 0f
            velY = 0f
            currentAction = RoamAction.IDLE
            actionTicksRemaining = 20
            emitBehaviorState()
            // Resume VSync-synced physics & autonomous roaming loop!
            wakePhysicsLoopNow()
        }
    }

    private fun wakePhysicsLoopNow() {
        if (isRunning && !isStageMode && isScreenInteractive) {
            stopPhysicsLoop()
            isChoreographerPosted = true
            Choreographer.getInstance().postFrameCallback(choreographerCallback)
        }
    }

    private fun applyWindowPosition(x: Int, y: Int) {
        val params = layoutParams ?: return
        val container = overlayContainer ?: return
        if (isStageMode) return
        if (x == lastAppliedWinX && y == lastAppliedWinY && params.x == x && params.y == y) {
            return
        }
        lastAppliedWinX = x
        lastAppliedWinY = y
        params.x = x
        params.y = y
        try {
            windowManager.updateViewLayout(container, params)
        } catch (_: Exception) {
        }
    }

    private fun registerMotionSensor() {
        val lin = sensorManager?.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
        val grav = sensorManager?.getDefaultSensor(Sensor.TYPE_GRAVITY)
        usingLinearAccel = lin != null
        usingGravitySensor = grav != null

        // SENSOR_DELAY_GAME (~50Hz / 20ms) gives 3x faster shake & tilt reactions while still
        // automatically unregistering on ACTION_SCREEN_OFF for zero standby battery drain!
        if (lin != null) {
            sensorManager?.registerListener(this, lin, SensorManager.SENSOR_DELAY_GAME)
        }
        if (grav != null) {
            sensorManager?.registerListener(this, grav, SensorManager.SENSOR_DELAY_GAME)
        }
        if (lin == null || grav == null) {
            hasGravityFilterInit = false
            hasGravEstInit = false
            val accel = sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            if (accel != null) {
                sensorManager?.registerListener(this, accel, SensorManager.SENSOR_DELAY_GAME)
            }
        }
    }

    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    isScreenInteractive = false
                    stopPhysicsLoop()
                    try {
                        sensorManager?.unregisterListener(this@ChibiOverlayService)
                    } catch (_: Exception) {
                    }
                }
                Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> {
                    if (!isScreenInteractive) {
                        isScreenInteractive = true
                        registerMotionSensor()
                        if (isRunning && !isStageMode) {
                            wakePhysicsLoopNow()
                        }
                    }
                }
            }
        }
    }

    private fun postToOverlay(method: String, args: Any?) {
        // Zero-hop synchronous invoke when already on Android Main Thread -> eliminates 1-2 frames of reaction lag!
        if (Looper.myLooper() == Looper.getMainLooper()) {
            try {
                overlayChannel?.invokeMethod(method, args)
            } catch (_: Exception) {
            }
        } else {
            mainHandler.post {
                try {
                    overlayChannel?.invokeMethod(method, args)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun registerSystemListeners() {
        registerMotionSensor()

        val batteryFilter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val stickyBattery = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(batteryReceiver, batteryFilter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(batteryReceiver, batteryFilter)
        }
        stickyBattery?.let { batteryReceiver.onReceive(this, it) }

        val pkgFilter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addDataScheme("package")
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(packageReceiver, pkgFilter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(packageReceiver, pkgFilter)
        }

        val screenFilter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(screenStateReceiver, screenFilter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(screenStateReceiver, screenFilter)
        }
    }

    private fun unregisterSystemListeners() {
        try {
            sensorManager?.unregisterListener(this)
        } catch (_: Exception) {
        }
        try {
            unregisterReceiver(batteryReceiver)
        } catch (_: Exception) {
        }
        try {
            unregisterReceiver(packageReceiver)
        } catch (_: Exception) {
        }
        try {
            unregisterReceiver(screenStateReceiver)
        } catch (_: Exception) {
        }
    }

    private fun mapLinearAccelToScreen(ax: Float, ay: Float): Pair<Float, Float> {
        // Returns (sx, sy) in screen coordinates: +sx = RIGHT, -sx = LEFT, +sy = DOWN, -sy = UP!
        return when (cachedDisplayRotation) {
            Surface.ROTATION_90 -> (-ay) to (-ax)
            Surface.ROTATION_180 -> (-ax) to ay
            Surface.ROTATION_270 -> ay to ax
            else -> ax to (-ay)
        }
    }

    private fun mapGravityToScreenDown(gx: Float, gy: Float): Pair<Float, Float> {
        // Maps Android's gravity reaction vector to screen-space downward pull (+downX=Right, +downY=Down)!
        return when (cachedDisplayRotation) {
            Surface.ROTATION_90 -> gy to gx
            Surface.ROTATION_180 -> gx to (-gy)
            Surface.ROTATION_270 -> (-gy) to (-gx)
            else -> (-gx) to gy
        }
    }

    private fun handleGravityReading(gx: Float, gy: Float, gz: Float, now: Long) {
        if (!isRunning || isStageMode || isDragging || isKeyboardOpen ||
            platformPhase != ContextPlatformPhase.NONE || isElevatorDockWindow
        ) {
            pendingGravitySide = null
            pendingGravitySinceMs = 0L
            return
        }
        // Only ignore when truly lying almost flat on a table (> ~62° flat) so holding
        // the phone naturally leaned back in your hand still responds immediately to turns!
        if (abs(gz) > 8.7f) {
            pendingGravitySide = null
            pendingGravitySinceMs = 0L
            return
        }
        val (downX, downY) = mapGravityToScreenDown(gx, gy)
        val planarMag = sqrt(downX * downX + downY * downY)
        if (planarMag < 3.4f) {
            pendingGravitySide = null
            pendingGravitySinceMs = 0L
            return
        }

        // Normalize via in-plane angle (-180°..+180°: 0°=BOTTOM, +90°=RIGHT, -90°=LEFT, ±180°=TOP)
        // so sensitivity is identical whether the phone is held upright or leaned back in your hand!
        val angleDeg = Math.toDegrees(atan2(downX.toDouble(), downY.toDouble())).toFloat()
        val absAngle = abs(angleDeg)

        // Sensitive slight-turn thresholds (32° from upright!) with clean 12° hysteresis deadbands
        // between every adjacent edge pair so Melo tumbles on slight turns with ZERO ping-ponging!
        val candidate: GravitySide? = when (gravitySide) {
            GravitySide.BOTTOM -> when {
                angleDeg in 32f..145f -> GravitySide.RIGHT
                angleDeg in -145f..-32f -> GravitySide.LEFT
                absAngle > 145f -> GravitySide.TOP
                else -> null
            }
            GravitySide.RIGHT -> when {
                absAngle <= 20f -> GravitySide.BOTTOM
                angleDeg in -145f..-32f -> GravitySide.LEFT
                absAngle >= 132f -> GravitySide.TOP
                else -> null
            }
            GravitySide.LEFT -> when {
                absAngle <= 20f -> GravitySide.BOTTOM
                angleDeg in 32f..145f -> GravitySide.RIGHT
                absAngle >= 132f -> GravitySide.TOP
                else -> null
            }
            GravitySide.TOP -> when {
                absAngle <= 24f -> GravitySide.BOTTOM
                angleDeg in 24f..120f -> GravitySide.RIGHT
                angleDeg in -120f..-24f -> GravitySide.LEFT
                else -> null
            }
        }

        if (candidate == null || candidate == gravitySide) {
            pendingGravitySide = null
            pendingGravitySinceMs = 0L
            return
        }

        // Ultra-snappy 90ms steady debounce (~4-5 samples at 50Hz SENSOR_DELAY_GAME)
        if (candidate != pendingGravitySide) {
            pendingGravitySide = candidate
            pendingGravitySinceMs = now
            return
        }
        if ((now - pendingGravitySinceMs) >= 90L) {
            pendingGravitySide = null
            pendingGravitySinceMs = 0L
            val targetSide = candidate
            mainHandler.post {
                applyGravitySideChange(targetSide)
            }
        }
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event == null) return
        val sensorType = event.sensor?.type ?: return
        val now = System.currentTimeMillis()

        if (sensorType == Sensor.TYPE_GRAVITY) {
            handleGravityReading(event.values[0], event.values[1], event.values[2], now)
            return
        }

        val linX: Float
        val linY: Float
        val linZ: Float
        if (usingLinearAccel && sensorType == Sensor.TYPE_LINEAR_ACCELERATION) {
            linX = event.values[0]
            linY = event.values[1]
            linZ = event.values[2]
        } else if (sensorType == Sensor.TYPE_ACCELEROMETER) {
            val rx = event.values[0]
            val ry = event.values[1]
            val rz = event.values[2]
            if (!usingGravitySensor) {
                if (!hasGravEstInit) {
                    gravEstX = rx
                    gravEstY = ry
                    gravEstZ = rz
                    hasGravEstInit = true
                } else {
                    val ga = 0.84f
                    gravEstX = ga * gravEstX + (1f - ga) * rx
                    gravEstY = ga * gravEstY + (1f - ga) * ry
                    gravEstZ = ga * gravEstZ + (1f - ga) * rz
                    handleGravityReading(gravEstX, gravEstY, gravEstZ, now)
                }
            }
            if (usingLinearAccel) return
            if (!hasGravityFilterInit) {
                gravityFilterX = rx
                gravityFilterY = ry
                gravityFilterZ = rz
                hasGravityFilterInit = true
                return
            }
            val alpha = 0.80f
            gravityFilterX = alpha * gravityFilterX + (1f - alpha) * rx
            gravityFilterY = alpha * gravityFilterY + (1f - alpha) * ry
            gravityFilterZ = alpha * gravityFilterZ + (1f - alpha) * rz
            linX = rx - gravityFilterX
            linY = ry - gravityFilterY
            linZ = rz - gravityFilterZ
        } else {
            return
        }

        val (sx, sy) = mapLinearAccelToScreen(linX, linY)
        val lin3D = sqrt(linX * linX + linY * linY + linZ * linZ)

        // Prune stale shake hits outside a 1.8s rolling window
        while (recentShakeHitsMs.isNotEmpty() && (now - recentShakeHitsMs.first()) > 1800L) {
            recentShakeHitsMs.removeFirst()
        }

        // 1. If Melo is currently stuck or sliding on a side wall:
        //    - If the phone stays STILL, she slips cleanly down -> Wall Slide Floor Crumple!
        //    - If the phone MOVES / shakes again, match direction: UP -> roof, DOWN -> floor, else OTHER wall!
        if ((isWallStuck || isWallSliding) &&
            platformPhase == ContextPlatformPhase.NONE &&
            !isStageMode &&
            !isDragging
        ) {
            val elapsedOnWall = now - wallEnteredAtMs
            if (elapsedOnWall >= 210L && lin3D > 5.6f && (now - lastHardShakeBounceMs) > 220L) {
                lastHardShakeBounceMs = now
                val densityScale = density / 3f
                val snapSx = sx
                val snapSy = sy
                mainHandler.post {
                    if (!isRunning || isStageMode || isDragging ||
                        platformPhase != ContextPlatformPhase.NONE ||
                        (!isWallStuck && !isWallSliding)
                    ) {
                        return@post
                    }
                    val toRight = wallSideLeft
                    val maxX = (screenWidth - buddyWidthPx).coerceAtLeast(0).toFloat()
                    val floorY = computeFloorY()
                    val roofY = computeRoofY()
                    clearWallState()
                    posX = if (toRight) (4f * density).coerceAtMost(maxX) else (maxX - 4f * density).coerceAtLeast(0f)

                    val upDominant = snapSy < -4.4f && abs(snapSy) > abs(snapSx) * 1.1f
                    val downDominant = snapSy > 4.4f && abs(snapSy) > abs(snapSx) * 1.1f

                    isPausedForMood = false
                    isPhysicsActive = true
                    shakeBounceActive = true
                    roofStickTicks = 0
                    keyboardAnticipationTicks = 0
                    rotationHoldTicks = 0
                    isGroundedHop = false
                    isUserReleaseFall = false
                    pendingSplatOnLand = true
                    splatReason = "shake"
                    lastDropStartY = posY

                    when {
                        upDominant -> {
                            // Vertical UP flick off wall -> rocket straight into ROOF SLAM!
                            val gravity = 2550f * densityScale
                            val hToRoof = (posY - roofY).coerceAtLeast(100f * density)
                            val roofSpd = 680f * densityScale
                            velY = -sqrt(2f * gravity * hToRoof + roofSpd * roofSpd)
                                .coerceIn(1750f * densityScale, 3900f * densityScale)
                            velX = (if (toRight) 1f else -1f) * (420f * densityScale)
                            facingRight = toRight
                            isKeyboardRoofSlam = true
                            fallingInSplatPose = false
                            applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                            wakePhysicsLoopNow()
                            postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                        }
                        downDominant -> {
                            // Vertical DOWN flick off wall -> slam straight DOWN onto the floor!
                            velX = (if (toRight) 1f else -1f) * (280f * densityScale)
                            velY = 2350f * densityScale
                            facingRight = toRight
                            isKeyboardRoofSlam = false
                            fallingInSplatPose = true
                            applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                            wakePhysicsLoopNow()
                            postToOverlay("onFallingSplat", mapOf("preserveExpression" to false, "reason" to "shake"))
                        }
                        else -> {
                            // Horizontal / general move -> fling across to the OTHER side wall!
                            val speedX = (2100f + Random.nextFloat() * 680f) * densityScale
                            velX = if (toRight) speedX else -speedX
                            val nearFloor = posY > floorY - (140f * density)
                            velY = if (nearFloor) {
                                -(560f + Random.nextFloat() * 380f) * densityScale
                            } else {
                                (-520f + Random.nextFloat() * 640f) * densityScale
                            }
                            facingRight = toRight
                            isKeyboardRoofSlam = false
                            fallingInSplatPose = false
                            applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                            wakePhysicsLoopNow()
                            postToOverlay("onAirborneTumble", mapOf("reason" to "wall_fling", "vx" to velX.toDouble()))
                        }
                    }
                }
            }
            return
        }

        // 2. Normal / Airborne TRUE 4-Way Directional Phone Shake Matching (Left / Right / UP Roof / DOWN Floor)!
        if (lin3D > 10.4f && (now - lastHardShakeBounceMs) > 160L) {
            recentShakeHitsMs.addLast(now)
            val tooMuchShake = recentShakeHitsMs.size >= 2 || lin3D > 15.0f
            if (tooMuchShake &&
                platformPhase == ContextPlatformPhase.NONE &&
                !isStageMode &&
                !isDragging
            ) {
                lastHardShakeBounceMs = now
                val densityScale = density / 3f
                val snapSx = sx
                val snapSy = sy
                val snapMag = lin3D
                mainHandler.post {
                    if (!isRunning || isStageMode || isDragging || platformPhase != ContextPlatformPhase.NONE) {
                        return@post
                    }
                    val floorY = computeFloorY()
                    val roofY = computeRoofY()
                    val extra = ((snapMag - 11.5f) / 9.81f).coerceIn(0f, 2.8f)

                    clearWallState()
                    idleBoxPhase = IdleBoxPhase.NONE
                    keyboardAnticipationTicks = 0
                    rotationHoldTicks = 0
                    isPausedForMood = false
                    shakeBounceActive = true
                    roofStickTicks = 0
                    isGroundedHop = false
                    isUserReleaseFall = false
                    pendingSplatOnLand = true
                    splatReason = "shake"
                    lastDropStartY = posY
                    lastDropStartDistPx = distanceToActiveEdgeFloor()

                    // If phone is currently held turned (LEFT/RIGHT/TOP), fling off active edge & fall back onto it!
                    if (gravitySide != GravitySide.BOTTOM) {
                        val kick = (1350f + extra * 340f) * densityScale
                        val dirVx = (snapSx * 135f * densityScale) - gravitySide.gDirX * kick
                        val dirVy = (snapSy * 135f * densityScale) - gravitySide.gDirY * kick
                        velX = dirVx.coerceIn(-2600f * densityScale, 2600f * densityScale)
                        velY = dirVy.coerceIn(-2600f * densityScale, 2600f * densityScale)
                        val tangentV = if (isSidewaysGravity()) velY else velX
                        facingRight = facingRightForAxisDelta(tangentV)
                        isKeyboardRoofSlam = false
                        fallingInSplatPose = false
                        isPhysicsActive = true
                        wakePhysicsLoopNow()
                        postToOverlay(
                            "onAirborneTumble",
                            mapOf("reason" to "shake", "vx" to (tangentV * axisSignForFacingRight(true)).toDouble())
                        )
                        return@post
                    }

                    val absX = abs(snapSx)
                    val absY = abs(snapSy)
                    val isUpShake = snapSy < -5.2f && absY >= absX * 0.78f
                    val isDownShake = snapSy > 5.2f && absY >= absX * 0.78f
                    val isHorizontalShake = absX >= 4.5f && !isUpShake && !isDownShake

                    when {
                        isUpShake -> {
                            // MATCHED UPWARD SHAKE -> Rocket UP into ROOF SLAM!
                            val gravity = 2550f * densityScale
                            val hToRoof = (posY - roofY).coerceAtLeast(100f * density)
                            val roofSpd = (680f + extra * 220f) * densityScale
                            velY = -sqrt(2f * gravity * hToRoof + roofSpd * roofSpd)
                                .coerceIn(1850f * densityScale, 4200f * densityScale)
                            velX = (snapSx * 58f * densityScale).coerceIn(-680f * densityScale, 680f * densityScale)
                            facingRight = velX >= 0f
                            isKeyboardRoofSlam = true
                            fallingInSplatPose = false
                            isPhysicsActive = true
                            wakePhysicsLoopNow()
                            postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                        }
                        isDownShake -> {
                            // MATCHED DOWNWARD SHAKE -> Slam STRAIGHT DOWN into the FLOOR!
                            if (posY < floorY - (34f * density)) {
                                velX = (snapSx * 65f * densityScale).coerceIn(-750f * densityScale, 750f * densityScale)
                                velY = (2350f + extra * 420f) * densityScale
                                facingRight = velX >= 0f
                                isKeyboardRoofSlam = false
                                fallingInSplatPose = true
                                isPhysicsActive = true
                                wakePhysicsLoopNow()
                                postToOverlay("onFallingSplat", mapOf("preserveExpression" to false, "reason" to "shake"))
                            } else {
                                // Already on the floor & slammed sharply DOWN -> instant ground splat!
                                posY = floorY
                                velX = 0f
                                velY = 0f
                                isPhysicsActive = false
                                shakeBounceActive = false
                                isKeyboardRoofSlam = false
                                fallingInSplatPose = false
                                pendingSplatOnLand = false
                                applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                                postToOverlay("onGroundSplat", mapOf("reason" to "shake", "durationMs" to 2600))
                            }
                        }
                        isHorizontalShake -> {
                            // MATCHED LEFT / RIGHT SHAKE -> Slam straight into THAT side wall!
                            val dirX = if (snapSx >= 0f) 1f else -1f
                            val vx = dirX * (1850f + extra * 340f + Random.nextFloat() * 480f) * densityScale
                            var vy = (snapSy * 115f) * densityScale
                            if (posY >= floorY - (36f * density) && vy > -460f * densityScale) {
                                vy = -(560f + Random.nextFloat() * 440f) * densityScale
                            }
                            velX = vx.coerceIn(-2950f * densityScale, 2950f * densityScale)
                            velY = vy.coerceIn(-2200f * densityScale, 1400f * densityScale)
                            facingRight = velX >= 0f
                            isKeyboardRoofSlam = false
                            fallingInSplatPose = false
                            isPhysicsActive = true
                            wakePhysicsLoopNow()
                            postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                        }
                        else -> {
                            // Z-axis / ambiguous shake -> true 4-way random (Left / Right / UP Roof / DOWN Floor)!
                            when ((0..3).random()) {
                                0 -> {
                                    // UP Roof slam!
                                    val gravity = 2550f * densityScale
                                    val hToRoof = (posY - roofY).coerceAtLeast(100f * density)
                                    val roofSpd = 680f * densityScale
                                    velY = -sqrt(2f * gravity * hToRoof + roofSpd * roofSpd)
                                        .coerceIn(1850f * densityScale, 4100f * densityScale)
                                    velX = (-380f + Random.nextFloat() * 760f) * densityScale
                                    facingRight = velX >= 0f
                                    isKeyboardRoofSlam = true
                                    fallingInSplatPose = false
                                    isPhysicsActive = true
                                    wakePhysicsLoopNow()
                                    postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                                }
                                1 -> {
                                    // DOWN Floor slam (or high drop slam if on floor)!
                                    if (posY < floorY - (34f * density)) {
                                        velX = (-240f + Random.nextFloat() * 480f) * densityScale
                                        velY = 2400f * densityScale
                                        facingRight = velX >= 0f
                                        isKeyboardRoofSlam = false
                                        fallingInSplatPose = true
                                        isPhysicsActive = true
                                        wakePhysicsLoopNow()
                                        postToOverlay("onFallingSplat", mapOf("preserveExpression" to false, "reason" to "shake"))
                                    } else {
                                        posY = floorY
                                        velX = 0f
                                        velY = 0f
                                        isPhysicsActive = false
                                        shakeBounceActive = false
                                        isKeyboardRoofSlam = false
                                        fallingInSplatPose = false
                                        pendingSplatOnLand = false
                                        applyWindowPosition(posX.roundToInt(), posY.roundToInt())
                                        postToOverlay("onGroundSplat", mapOf("reason" to "shake", "durationMs" to 2600))
                                    }
                                }
                                2 -> {
                                    // LEFT wall slam!
                                    velX = -(1950f + Random.nextFloat() * 680f) * densityScale
                                    velY = -(560f + Random.nextFloat() * 480f) * densityScale
                                    facingRight = false
                                    isKeyboardRoofSlam = false
                                    fallingInSplatPose = false
                                    isPhysicsActive = true
                                    wakePhysicsLoopNow()
                                    postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                                }
                                else -> {
                                    // RIGHT wall slam!
                                    velX = (1950f + Random.nextFloat() * 680f) * densityScale
                                    velY = -(560f + Random.nextFloat() * 480f) * densityScale
                                    facingRight = true
                                    isKeyboardRoofSlam = false
                                    fallingInSplatPose = false
                                    isPhysicsActive = true
                                    wakePhysicsLoopNow()
                                    postToOverlay("onAirborneTumble", mapOf("reason" to "shake", "vx" to velX.toDouble()))
                                }
                            }
                        }
                    }
                }
            } else if (lin3D > 13.0f && now - lastShakeTimeMs > 2400L) {
                lastShakeTimeMs = now
                postToOverlay("onShake", null)
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    private fun cacheLauncherApps() {
        try {
            val pm = packageManager
            val launcherIntent = Intent(Intent.ACTION_MAIN, null).apply {
                addCategory(Intent.CATEGORY_LAUNCHER)
            }
            val apps = pm.queryIntentActivities(launcherIntent, 0)
            for (info in apps) {
                val pkg = info.activityInfo?.packageName ?: continue
                if (pkg == packageName) continue
                try {
                    val label = info.loadLabel(pm)?.toString() ?: pkg
                    val drawable = info.loadIcon(pm)
                    val png = drawableToPngBytes(drawable, 96)
                    if (png != null) {
                        cachedApps[pkg] = CachedApp(label, png)
                    }
                } catch (_: Exception) {
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun cacheSinglePackage(pkgName: String) {
        if (pkgName == packageName) return
        try {
            val pm = packageManager
            val appInfo = pm.getApplicationInfo(pkgName, 0)
            val label = pm.getApplicationLabel(appInfo)?.toString() ?: pkgName
            val drawable = pm.getApplicationIcon(appInfo)
            val png = drawableToPngBytes(drawable, 96)
            if (png != null) {
                cachedApps[pkgName] = CachedApp(label, png)
            }
        } catch (_: Exception) {
        }
    }

    private fun drawableToPngBytes(drawable: Drawable, sizePx: Int): ByteArray? {
        return try {
            val bmp = if (drawable is BitmapDrawable && drawable.bitmap != null) {
                Bitmap.createScaledBitmap(drawable.bitmap, sizePx, sizePx, true)
            } else {
                val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                drawable.setBounds(0, 0, sizePx, sizePx)
                drawable.draw(canvas)
                bitmap
            }
            val stream = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.PNG, 90, stream)
            stream.toByteArray()
        } catch (_: Exception) {
            null
        }
    }
}
