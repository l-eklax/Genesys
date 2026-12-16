package app.genesys

import android.content.Context
import android.graphics.BitmapFactory
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.roundToInt
import kotlin.math.sin

private class BgAssets(
    val space: ImageBitmap?,
    val starsFar: ImageBitmap?,
    val starsNear: ImageBitmap?,
    val twinkA: ImageBitmap?,
    val twinkB: ImageBitmap?,
    val sats: List<ImageBitmap?>
)

private object BgCache {
    @Volatile var loaded: BgAssets? = null

    fun load(ctx: Context): BgAssets {
        loaded?.let { return it }
        fun bmp(name: String, sample: Int = 1): ImageBitmap? = try {
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            ctx.assets.open("bg/$name").use { BitmapFactory.decodeStream(it, null, opts)?.asImageBitmap() }
        } catch (_: Exception) { null }

        val built = BgAssets(
            space = bmp("space.jpg", 1),
            starsFar = bmp("stars_far.png", 1),
            starsNear = bmp("stars_near.png", 1),
            twinkA = bmp("twinkle_a.png", 1),
            twinkB = bmp("twinkle_b.png", 1),
            sats = listOf(
                bmp("sat_voyager.png", 2),
                bmp("sat_sputnik.png", 2),
                bmp("sat_comsat.png", 2),
                bmp("sat_hubble.png", 2)
            )
        )
        loaded = built
        return built
    }
}

private class StarDot(val x: Float, val y: Float, val r: Float, val ph: Float, val m: Int, val halo: Boolean)
private class SatTrack(
    val x0: Float, val y0: Float, val x1: Float, val y1: Float,
    val period: Float, val offset: Float, val kind: Int,
    val wDp: Float, val lxFrac: Float, val lyFrac: Float
)

private val BG_SATS = listOf(
    SatTrack(-0.14f, 0.11f, 1.14f, 0.42f, 70f, 0f, 0, 56f, 160f / 360f, 126f / 200f),
    SatTrack(1.14f, 0.65f, -0.14f, 0.46f, 95f, 30f, 1, 48f, 236f / 360f, 83f / 200f),
    SatTrack(-0.14f, 0.86f, 1.14f, 0.62f, 55f, 20f, 2, 46f, 150f / 360f, 100f / 200f),
    SatTrack(1.14f, 0.06f, -0.14f, 0.27f, 120f, 60f, 3, 52f, 60f / 360f, 100f / 200f)
)

private fun DrawScope.drawScrollingTile(
    bmp: ImageBitmap,
    scrollFrac: Float,
    px: Float,
    py: Float,
    alpha: Float
) {
    if (alpha <= 0.01f) return
    val scale = (size.width + 120f) / bmp.width.toFloat()
    val tw = (bmp.width * scale).roundToInt().coerceAtLeast(1)
    val th = (bmp.height * scale).roundToInt().coerceAtLeast(1)
    val ox = ((size.width - tw) / 2f + px).roundToInt()
    val yOff = ((scrollFrac % 1f) * th).roundToInt()
    val pyi = py.roundToInt()
    // 2 стыкующихся кадра сверху вниз — бесконечный бесшовный скролл
    drawImage(bmp, dstOffset = IntOffset(ox, yOff + pyi), dstSize = IntSize(tw, th), alpha = alpha)
    drawImage(bmp, dstOffset = IntOffset(ox, yOff - th + pyi), dstSize = IntSize(tw, th), alpha = alpha)
    if (yOff + th + pyi < size.height) {
        drawImage(bmp, dstOffset = IntOffset(ox, yOff + th + pyi), dstSize = IntSize(tw, th), alpha = alpha)
    }
}

@Composable
fun Space(active: Boolean) {
    val ctx = LocalContext.current
    val uiVis by Engine.uiVisible.collectAsState()
    var assets by remember { mutableStateOf(BgCache.loaded) }
    LaunchedEffect(Unit) {
        if (assets == null) assets = withContext(Dispatchers.IO) { BgCache.load(ctx) }
    }

    val isSpaceScene = Cfg.scene != "min"
    val useTilt = uiVis && Cfg.parallax && isSpaceScene
    var parX by remember { mutableStateOf(0f) }   // -1..1
    var parY by remember { mutableStateOf(0f) }   // -1..1

    // Параллакс по наклону телефона (Sensor.TYPE_GRAVITY), полностью отключается в фоне
    DisposableEffect(useTilt) {
        if (!useTilt) {
            parX = 0f; parY = 0f
            return@DisposableEffect onDispose { }
        }
        val sm = ctx.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val sensor = sm?.getDefaultSensor(Sensor.TYPE_GRAVITY) ?: sm?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
        if (sm == null || sensor == null) return@DisposableEffect onDispose { }
        var sx = 0f; var sy = 0f
        val listener = object : SensorEventListener {
            override fun onSensorChanged(ev: SensorEvent) {
                val nx = (ev.values[0] / 4.5f).coerceIn(-1f, 1f)
                val ny = ((ev.values[1] - 5.5f) / 4.5f).coerceIn(-1f, 1f)
                sx += (nx - sx) * 0.12f
                sy += (ny - sy) * 0.12f
                parX = sx
                parY = sy
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        try { sm.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI) } catch (_: Exception) {}
        onDispose { try { sm.unregisterListener(listener) } catch (_: Exception) {} }
    }

    val n = when (Cfg.starCount) { "low" -> 36; "high" -> 115; else -> 72 }
    val stars = remember(n) {
        val rnd = java.util.Random(7)
        List(n) { StarDot(rnd.nextFloat(), rnd.nextFloat(), 0.7f + rnd.nextFloat() * 1.5f, rnd.nextFloat() * 6.2832f, 1 + rnd.nextInt(3), it % 9 == 0) }
    }

    val activeNow by rememberUpdatedState(active)
    var time by remember { mutableStateOf(0f) }
    var phase by remember { mutableStateOf(0f) }
    val animated = uiVis && (Cfg.stars || isSpaceScene)
    val fps = Cfg.fps.coerceIn(15, 60)

    LaunchedEffect(animated, fps) {
        if (!animated) return@LaunchedEffect
        val step = 1000L / fps
        var last = System.nanoTime()
        while (true) {
            delay(step)
            withFrameNanos { }
            val now = System.nanoTime()
            val dt = ((now - last) / 1_000_000_000f).coerceAtMost(0.3f)
            last = now
            time += dt
            phase += dt * (if (activeNow) 1.6f else 0.7f)
        }
    }

    Canvas(Modifier.fillMaxSize()) {
        val w = size.width; val h = size.height
        val tm = time; val ph = phase
        val bright = when (Cfg.bgBright) { "dim" -> 0.58f; "bright" -> 1.15f; else -> 0.92f }
        val px = parX * density; val py = parY * density
        val bg = assets

        if (isSpaceScene && bg?.space != null) {
            // === РЕЖИМ «КОСМОС» (RTX-галактика + дрейф + тайловые звёзды + виньетка) ===
            drawRect(Color(0xFF050A14))
            val img = bg.space
            val coverScale = maxOf((w + 90f) / img.width, (h + 110f) / img.height)
            val dw = (img.width * coverScale).roundToInt()
            val dh = (img.height * coverScale).roundToInt()
            val driftX = 8f * density * sin(tm * (PI.toFloat() / 75f))
            val driftY = 10f * density * sin(tm * (PI.toFloat() / 97f))
            val dx = ((w - dw) / 2f + driftX + px * 12f).roundToInt()
            val dy = ((h - dh) / 2f + driftY + py * 12f).roundToInt()
            drawImage(img, dstOffset = IntOffset(dx, dy), dstSize = IntSize(dw, dh), alpha = bright.coerceAtMost(1f))

            if (Cfg.stars) {
                bg.starsFar?.let { drawScrollingTile(it, tm / 260f, px * 18f, py * 18f, 0.85f * bright.coerceAtMost(1f)) }
                bg.starsNear?.let { drawScrollingTile(it, tm / 130f, px * 32f, py * 32f, 0.90f * bright.coerceAtMost(1f)) }
                bg.twinkA?.let {
                    val a = 0.12f + 0.88f * (0.5f + 0.5f * sin(tm * (PI.toFloat() / 1.9f)))
                    drawScrollingTile(it, tm / 190f, px * 24f, py * 24f, a * bright.coerceAtMost(1f))
                }
                bg.twinkB?.let {
                    val a = 0.15f + 0.85f * (0.5f + 0.5f * sin(tm * (PI.toFloat() / 3.1f) + 1.5f))
                    drawScrollingTile(it, tm / 165f, px * 38f, py * 38f, a * bright.coerceAtMost(1f))
                }
            }

            // Тёмная виньетка (BgShade) для идеальной читаемости карточек
            val shadeMul = when (Cfg.bgBright) { "dim" -> 1.0f; "bright" -> 0.58f; else -> 0.86f }
            drawRect(
                Brush.verticalGradient(
                    colorStops = arrayOf(
                        0.0f to Color(0x14050A14).copy(alpha = 0.10f * shadeMul),
                        0.30f to Color(0x0A050A14).copy(alpha = 0.06f * shadeMul),
                        0.62f to Color(0x78050A14).copy(alpha = 0.52f * shadeMul),
                        1.0f to Color(0xEE050A14).copy(alpha = 0.92f * shadeMul)
                    )
                )
            )
        } else {
            // === РЕЖИМ «МИНИМАЛ» (градиент + цветные туманности) ===
            val topCol = when (Cfg.bg) { "deep" -> Color(0xFF0B1A33); "black" -> Color(0xFF05070A); else -> Color(0xFF0A1424) }
            val botCol = when (Cfg.bg) { "deep" -> Color(0xFF050E20); "black" -> Color(0xFF000000); else -> Color(0xFF060C16) }
            drawRect(Brush.verticalGradient(listOf(topCol, botCol)))
            val nf = (when (Cfg.neb) { "off" -> 0f; "soft" -> 0.5f; else -> 1f }) * bright
            if (nf > 0f) {
                val c1 = Offset(w * 0.15f, h * 0.18f)
                val c2 = Offset(w * 0.9f, h * 0.7f)
                val c3 = Offset(w * 0.5f, h * 0.44f)
                drawCircle(Brush.radialGradient(listOf(C.Accent.copy(alpha = (0.24f * nf).coerceAtMost(0.42f)), Color.Transparent), center = c1, radius = w * 0.85f), radius = w * 0.85f, center = c1)
                drawCircle(Brush.radialGradient(listOf(Color(0xFFA03CFF).copy(alpha = (0.18f * nf).coerceAtMost(0.35f)), Color.Transparent), center = c2, radius = w * 0.95f), radius = w * 0.95f, center = c2)
                drawCircle(Brush.radialGradient(listOf(C.Accent.copy(alpha = (0.14f * nf).coerceAtMost(0.28f)), Color.Transparent), center = c3, radius = w * 0.7f), radius = w * 0.7f, center = c3)
            }
        }

        // Общий небесный слой: мерцающие звёзды, 4 спрайта спутников (носом вперёд), падающие звёзды
        if (Cfg.stars) {
            val tint = if (activeNow) C.AccentLight else Color(0xFFC9D6FF)
            val starMul = if (isSpaceScene) 0.70f else 1.0f
            for (s in stars) {
                val a = ((0.22f + 0.65f * (0.5f + 0.5f * sin(ph * s.m + s.ph))) * bright * starMul).coerceIn(0.05f, 1f)
                val c = Offset(s.x * w, s.y * h)
                if (s.halo) drawCircle(tint.copy(alpha = (a * 0.18f).coerceAtMost(0.35f)), radius = s.r * 4f * density, center = c)
                drawCircle(tint.copy(alpha = a), radius = s.r * density, center = c)
            }

            if (Cfg.sats) {
                val lampA = 0.15f + 0.85f * (0.5f + 0.5f * sin(tm * (PI.toFloat() / 0.7f)))
                for (tr in BG_SATS) {
                    val u = ((tm + tr.offset) % tr.period) / tr.period
                    val x = (tr.x0 + (tr.x1 - tr.x0) * u) * w
                    val y = (tr.y0 + (tr.y1 - tr.y0) * u) * h
                    val angDeg = (atan2((tr.y1 - tr.y0) * h, (tr.x1 - tr.x0) * w) * 180.0 / PI).toFloat()
                    val satBmp = bg?.sats?.getOrNull(tr.kind)
                    if (satBmp != null) {
                        val sw = (tr.wDp * density).roundToInt()
                        val sh = (sw * (200f / 360f)).roundToInt()
                        withTransform({
                            translate(x, y)
                            rotate(angDeg, Offset(sw / 2f, sh / 2f))
                        }) {
                            drawImage(satBmp, dstOffset = IntOffset.Zero, dstSize = IntSize(sw, sh), alpha = 0.94f)
                            drawCircle(C.AccentLight.copy(alpha = lampA), radius = 1.6f * density, center = Offset(sw * tr.lxFrac, sh * tr.lyFrac))
                        }
                    } else {
                        drawCircle(Color.White.copy(alpha = 0.75f), radius = 1.5f * density, center = Offset(x, y))
                    }
                }
            }

            if (Cfg.shoot) {
                val period = if (activeNow) 6.5f else 12f
                val idx = (tm / period).toInt()
                val p = (tm % period) / 0.75f
                if (p in 0f..1f) {
                    val rnd = java.util.Random(idx * 7919L + 13)
                    val sx = (0.12f + rnd.nextFloat() * 0.55f) * w
                    val sy = (0.04f + rnd.nextFloat() * 0.28f) * h
                    val dx = 0.45f * w
                    val dy = 0.24f * w
                    val hx = sx + dx * p; val hy = sy + dy * p
                    val tx = hx - dx * 0.26f; val ty = hy - dy * 0.26f
                    drawLine(
                        Brush.linearGradient(listOf(Color.Transparent, Color.White.copy(alpha = 0.95f * (1f - p))), start = Offset(tx, ty), end = Offset(hx, hy)),
                        Offset(tx, ty), Offset(hx, hy), strokeWidth = 1.6f * density
                    )
                }
            }
        }
    }
}
