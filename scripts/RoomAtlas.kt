import dev.ddgrcf.docklet.motion.*
import dev.ddgrcf.docklet.motion.growth.Activity
import dev.ddgrcf.docklet.motion.growth.Growth
import java.awt.RenderingHints
import java.awt.image.BufferedImage
import java.io.File
import javax.imageio.ImageIO
import kotlin.math.*

/**
 * 在 Android :core:motion 的测试类路径和 buildAvatarHost 的本地库上执行。
 * 参数为临时输出目录。图集列为帧，行序与 BotMotion.CabinClip 一致。
 */
private enum class Clip {
    IDLE, WALK_LEFT, WALK_RIGHT, CATCH, WAVE_LEFT, WAVE_RIGHT, EAR_LEFT, EAR_RIGHT, FOCUS, ORBIT, SIGNATURE;

    fun pose(actor: PixelCharacter, frame: Int, track: MotionTrack): StackPose {
        val phase = frame / 16f * 2f * PI.toFloat()
        val side = when (this) {
            WALK_LEFT, WAVE_LEFT, EAR_LEFT -> -1f
            else -> 1f
        }
        val grounded = Locomotion.of(actor.id) == Locomotion.GROUND
        val action = when (this) {
            CATCH -> if (grounded) "clap" else Locomotion.of(actor.id).clip
            EAR_LEFT, EAR_RIGHT -> "shy"
            FOCUS -> "thinking"
            SIGNATURE -> "signature"
            ORBIT -> return StackPose(yaw = phase, oriented = true)
            else -> "idle"
        }
        val duration = PixelStack.clipDurationMs(Locomotion.actionFor(actor.id, action))
        val time = duration * frame / 16
        val base = track.sample(actor, action, time, context = MotionContext.PLAYROOM)
            .copy(badge = null, fxMark = null)
        val swing = (1f - cos(phase)) * 0.5f
        return when (this) {
            WALK_LEFT, WALK_RIGHT -> {
                val stride = if (grounded) sin(phase) else 0f
                base.copy(
                    yaw = side * 0.58f, gazeX = side, stride = stride,
                    stepLift = if (grounded) cos(phase) else 0f,
                    pawL = base.pawL + max(0f, stride) * 1.7f,
                    pawR = base.pawR + max(0f, -stride) * 1.7f,
                    bobY = base.bobY - abs(stride) * 1.4f,
                    roll = base.roll + stride * 0.08f + if (grounded) 0f else side * 0.10f,
                    reach = if (grounded) base.reach else 0.48f,
                )
            }
            CATCH -> base.copy(
                reach = max(swing, base.reach), gazeZ = swing,
                pawL = base.pawL + 3f * swing, pawR = base.pawR + 3f * swing,
                pawIn = base.pawIn + 1.6f * swing,
            )
            WAVE_LEFT, WAVE_RIGHT -> base.copy(
                pawL = base.pawL + if (side < 0) 5f * swing else 0f,
                pawR = base.pawR + if (side > 0) 5f * swing else 0f,
                roll = base.roll + side * swing * 0.14f, gazeX = side * swing,
            )
            EAR_LEFT, EAR_RIGHT -> {
                val ear = sin(phase * 2f) * exp(-phase * 0.5f)
                base.copy(
                    earLeft = if (side < 0) ear else 0f, earRight = if (side > 0) -ear else 0f,
                    earLag = base.earLag + ear * 0.5f, gazeX = side * swing,
                    roll = base.roll + side * swing * 0.22f,
                )
            }
            else -> base
        }
    }
}

private fun play(slot: Int, output: File) {
    val actor = PixelStack.character(slot)
    val size = 96
    val resolution = AvatarResolution.LIST
    val n = resolution.side
    val tile = BufferedImage(n, n, BufferedImage.TYPE_INT_ARGB)
    val sheet = BufferedImage(size * 16, size * Clip.entries.size, BufferedImage.TYPE_INT_ARGB)
    val graphics = sheet.createGraphics()
    graphics.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR)
    for (clip in Clip.entries) {
        val track = MotionTrack(slot)
        val unique = mutableSetOf<Int>()
        for (frame in 0 until 16) {
            val pixels = PixelStack.renderFrame(actor, clip.pose(actor, frame, track), resolution)
            check(pixels.any { it ushr 24 != 0 }) { "空帧 $slot $clip $frame" }
            unique += pixels.contentHashCode()
            tile.setRGB(0, 0, n, n, pixels, 0, n)
            graphics.drawImage(tile, size * frame, size * clip.ordinal, size, size, null)
        }
        check(unique.size > 1) { "静止动作 $slot $clip" }
    }
    graphics.dispose()
    check(ImageIO.write(sheet, "png", File(output, "play-$slot.png")))
}

private fun growth(slot: Int, output: File) {
    val n = PixelStack.RESOLUTION
    val strip = BufferedImage(n * 5, n, BufferedImage.TYPE_INT_ARGB)
    var sample = Growth(101)
    repeat(30) { sample = sample.experience(Activity.entries[it % 3], task = true) }
    for (stage in 0..4) {
        val actor = PixelStack.character(slot, sample.preview(stage))
        strip.setRGB(stage * n, 0, n, n, PixelStack.renderFrame(actor, StackPose()), 0, n)
    }
    check(ImageIO.write(strip, "png", File(output, "growth-$slot.png")))
}

fun main(args: Array<String>) {
    val output = File(args.single())
    check(output.isDirectory && RoomModels.slots == (0..53).toList())
    ImageIO.setUseCache(false)
    for (slot in RoomModels.slots) {
        play(slot, output)
        growth(slot, output)
        val actor = PixelStack.character(slot)
        println("$slot ${actor.id} ${actor.bgArgb.toUInt().toString(16)} ${Locomotion.of(actor.id)}")
    }
}
