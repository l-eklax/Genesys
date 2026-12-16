package app.genesys

import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

// Спутник-кнопка из Windows Genesys 1.0 (560x360 SatStage):
// - Раскрывающиеся/складывающиеся солнечные крылья (0.13 <-> 1.0, 2.0 с)
// - Разворот и плавное слежение параболической тарелки (38° <-> -8° + осцилляция -10°..+6°)
// - Светящаяся линза (SatEye), пульсирующие диоды (SatLeds), кромка (SatRim), маячки (Blk1..4)
// - 3 мерцающих плазменных факела двигателей (SatFlames)
// - 3 расходящихся сигнальных кольца от антенны (Sig1..3) + ударная волна при включении (SatShock)
// - Плавное парение (SwayRot / SwayY), управляемое Cfg.orbit; 0% GPU при сворачивании

object SatState {
    var time by mutableStateOf(0f)
    var wingScale by mutableStateOf(0.13f)       // 0.13 (сложены) .. 1.0 (раскрыты)
    var dishAngle by mutableStateOf(38f)         // 38° (сложена) .. -8° (рабочая)
    var trackAngle by mutableStateOf(0f)         // слежение тарелки (-10° + 0..16°)
    var eyeAlpha by mutableStateOf(0.12f)        // яркость линзы 0.12 .. 1.0
    var rimAlpha by mutableStateOf(0f)           // свечение нижней кромки 0 .. 1
    var sigWrapAlpha by mutableStateOf(0f)       // видимость сигнальных колец 0 .. 1
    var auraAlpha by mutableStateOf(0f)          // аура 0 .. 1
    var glowAlpha by mutableStateOf(0.30f)       // свечение за спутником
    var shockProg by mutableStateOf(1f)          // 0..1 прогресс ударной волны (1 = скрыта)
    var pressScale by mutableStateOf(1f)         // 0.94 при нажатии, 1.0 в покое

    // внутренние таймеры переходов (секунды с момента переключения)
    var transT = 10f
    var targetOn = false
    var fromWing = 0.13f
    var fromDish = 38f
    var fromTrack = 0f
    var fromEye = 0.12f
    var fromRim = 0f
    var fromSig = 0f
    var onTime = 0f
    var pressed = false
}

private fun easeInOutCubic(x: Float): Float {
    val t = x.coerceIn(0f, 1f)
    return if (t < 0.5f) 4f * t * t * t else 1f - (-2f * t + 2f).let { it * it * it } / 2f
}

private fun easeOutQuad(x: Float): Float {
    val t = x.coerceIn(0f, 1f)
    return 1f - (1f - t) * (1f - t)
}

private fun lerpF(a: Float, b: Float, t: Float): Float = a + (b - a) * t

@Composable
fun SatDriver(state: St) {
    val uiVis by Engine.uiVisible.collectAsState()
    val isActive = state == St.ON || state == St.STARTING
    val isErr = state == St.ERROR
    val stateNow by rememberUpdatedState(state)
    val fps = Cfg.fps.coerceIn(15, 60)

    LaunchedEffect(isActive) {
        if (SatState.targetOn != isActive) {
            SatState.targetOn = isActive
            SatState.transT = 0f
            SatState.fromWing = SatState.wingScale
            SatState.fromDish = SatState.dishAngle
            SatState.fromTrack = SatState.trackAngle
            SatState.fromEye = SatState.eyeAlpha
            SatState.fromRim = SatState.rimAlpha
            SatState.fromSig = SatState.sigWrapAlpha
            if (isActive) {
                SatState.onTime = 0f
                SatState.shockProg = 0f
            }
        }
    }

    // 0% GPU в фоне: при сворачивании приложения цикл анимации спутника полностью засыпает
    LaunchedEffect(uiVis, fps) {
        if (!uiVis) return@LaunchedEffect
        val step = 1000L / fps
        var last = System.nanoTime()
        while (true) {
            delay(step)
            withFrameNanos { }
            val now = System.nanoTime()
            val dt = ((now - last) / 1_000_000_000f).coerceAtMost(0.15f)
            last = now
            SatState.time += dt
            SatState.transT += dt

            val on = SatState.targetOn
            val tt = SatState.transT

            // крылья: 0..2.0с
            val wP = easeInOutCubic(tt / 2.0f)
            SatState.wingScale = lerpF(SatState.fromWing, if (on) 1.0f else 0.13f, wP)

            // тарелка: задержка 0.5с, длительность 2.2с
            val dP = easeInOutCubic((tt - 0.5f) / 2.2f)
            SatState.dishAngle = lerpF(SatState.fromDish, if (on) -8f else 38f, dP)

            // слежение тарелки
            if (on) {
                SatState.onTime += dt
                val leadP = easeInOutCubic(tt / 2.7f)
                val lead = lerpF(SatState.fromTrack, -10f, leadP)
                val osc = if (tt > 2.7f) {
                    val ph = ((tt - 2.7f) / 7.0f) * PI.toFloat()
                    8f - 8f * cos(ph)   // 0..16° плавная синусоида (7с полупериод)
                } else 0f
                SatState.trackAngle = lead + osc
            } else {
                val retP = easeInOutCubic(tt / 1.2f)
                SatState.trackAngle = lerpF(SatState.fromTrack, 0f, retP)
            }

            // линза, кромка, обёртка сигнальных колец: задержка 0.6с, 1.2с
            val eP = easeInOutCubic((tt - 0.6f) / 1.2f)
            SatState.eyeAlpha = lerpF(SatState.fromEye, if (on) 1.0f else 0.12f, eP)
            SatState.rimAlpha = lerpF(SatState.fromRim, if (on) 1.0f else 0.0f, eP)
            SatState.sigWrapAlpha = lerpF(SatState.fromSig, if (on) 1.0f else 0.0f, eP)

            // ударная волна (2.2с)
            if (SatState.shockProg < 1f) {
                SatState.shockProg = (SatState.shockProg + dt / 2.2f).coerceAtMost(1f)
            }

            // аура и пульсация свечения
            val st = stateNow
            val targetAura = when (st) { St.ON -> 1.0f; St.STARTING -> 0.7f; St.ERROR -> 0.6f; else -> 0f }
            SatState.auraAlpha += (targetAura - SatState.auraAlpha) * minOf(1f, dt * 3.5f)
            val targetGlow = when (st) {
                St.ON -> 0.75f + 0.20f * sin(SatState.time * (PI.toFloat() / 1.8f))
                St.STARTING -> 0.60f + 0.20f * sin(SatState.time * 4f)
                St.ERROR -> 0.45f
                else -> 0.28f
            }
            SatState.glowAlpha += (targetGlow - SatState.glowAlpha) * minOf(1f, dt * 4f)

            // плавный масштаб при нажатии
            val tp = if (SatState.pressed) 0.94f else 1.0f
            SatState.pressScale += (tp - SatState.pressScale) * minOf(1f, dt * 16f)
        }
    }
}

// Заглушка для совместимости с Ui.kt (хвост больше не нужен — новый спутник самодостаточен)
@Composable
fun SatTail(state: St) { /* новый спутник v5g3-1.0 не использует фоновый хвост */ }

// Кэшированный шрифт для надписи "G E N E S Y S" на корпусе
private val hullTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    color = android.graphics.Color.argb(217, 201, 214, 232)
    textAlign = Paint.Align.CENTER
    typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
    textSize = 5.4f
}

private val HULL_OUTER = Path().apply {
    moveTo(252f, 148f); lineTo(308f, 148f); lineTo(318f, 158f); lineTo(318f, 204f)
    lineTo(308f, 214f); lineTo(252f, 214f); lineTo(242f, 204f); lineTo(242f, 158f); close()
}

private val HULL_INNER = Path().apply {
    moveTo(255f, 152f); lineTo(305f, 152f); lineTo(314f, 160f); lineTo(314f, 202f)
    lineTo(305f, 210f); lineTo(255f, 210f); lineTo(246f, 202f); lineTo(246f, 160f); close()
}

private val HULL_RIM = Path().apply {
    moveTo(242f, 204f); lineTo(252f, 214f); lineTo(308f, 214f); lineTo(318f, 204f)
}

private val DISH_MOUNT = Path().apply {
    moveTo(270f, 148f); lineTo(274f, 138f); lineTo(286f, 138f); lineTo(290f, 148f); close()
}

private val NOZZLES = Path().apply {
    for (x in listOf(261f, 274f, 287f)) {
        moveTo(x, 222f); lineTo(x + 12f, 222f); lineTo(x + 14f, 231f); lineTo(x - 2f, 231f); close()
    }
}

private val HAZARD_STRIPES = Path().apply {
    for (i in 0 until 7) {
        val x = 244f + i * 10f
        moveTo(x, 210f); lineTo(x + 3f, 204f); lineTo(x + 8f, 204f); lineTo(x + 5f, 210f); close()
    }
}

private val WING_ZIGZAG = Path().apply {
    moveTo(338f, 176f)
    for (i in 0 until 9) {
        val x = 338f + i * 16f
        lineTo(x + 8f, 186f); lineTo(x + 16f, 176f)
    }
}

private val PANEL_FILL_GRAD = Brush.linearGradient(
    colorStops = arrayOf(
        0.0f to Color(0x00FFFFFF),
        0.26f to Color(0x57FFFFFF),
        0.36f to Color(0x08FFFFFF),
        1.0f to Color(0x80000000)
    ),
    start = Offset(0f, 0f),
    end = Offset(40f, 38f)
)

private val METAL_H = Brush.linearGradient(
    listOf(Color(0xFF5A6C86), Color(0xFF2A3546)),
    start = Offset(318f, 164f),
    end = Offset(340f, 196f)
)

private val HULL_GRAD = Brush.linearGradient(
    colorStops = arrayOf(
        0.0f to Color(0xFF7B8EA8),
        0.35f to Color(0xFF4A5A72),
        1.0f to Color(0xFF1D2634)
    ),
    start = Offset(280f, 148f),
    end = Offset(280f, 214f)
)

private fun DrawScope.drawSolarWing(blinkAlpha: Float) {
    // шарнир крыла
    drawRoundRect(METAL_H, Offset(318f, 164f), Size(22f, 32f), CornerRadius(3f, 3f))
    drawRoundRect(Color(0xFFA8B9CF), Offset(318f, 164f), Size(22f, 32f), CornerRadius(3f, 3f), style = Stroke(0.8f))
    drawCircle(Color(0xFF161E2B), 7f, Offset(329f, 180f))
    drawCircle(Color(0xFFF2A93B), 7f, Offset(329f, 180f), style = Stroke(1.3f))
    drawCircle(Color(0xFF8CA0B8), 2.6f, Offset(329f, 180f))
    for (p in listOf(Offset(322f, 168f), Offset(336f, 168f), Offset(322f, 192f), Offset(336f, 192f))) {
        drawCircle(Color(0xFFB7C7DB), 1.1f, p)
    }

    // ферма-балка
    drawRect(Color(0xFF9FB1C8), Offset(340f, 173.5f), Size(140f, 2.2f))
    drawRect(Color(0xFF9FB1C8), Offset(340f, 184.3f), Size(140f, 2.2f))
    drawPath(WING_ZIGZAG, Color(0xFF7E92AD), style = Stroke(1f))
    for (i in 0 until 10) {
        val x = 338f + i * 16f
        drawLine(Color(0xFF7E92AD), Offset(x, 174f), Offset(x, 188f), strokeWidth = 0.8f)
    }

    // наконечник и маячок
    drawRoundRect(Color(0xFF425268), Offset(478f, 170f), Size(6f, 20f), CornerRadius(1.5f, 1.5f))
    drawRoundRect(Color(0xFFA8B9CF), Offset(478f, 170f), Size(6f, 20f), CornerRadius(1.5f, 1.5f), style = Stroke(0.6f))
    drawCircle(Color(0xFFF2A93B).copy(alpha = blinkAlpha), 2.4f, Offset(487f, 180f))

    // 6 секций солнечных панелей (3 сверху + 3 снизу)
    val xs = listOf(342f, 386f, 430f)
    val ys = listOf(134f, 188f)
    for (px in xs) {
        // стойки крепления к балке
        drawLine(Color(0xFF9FB1C8), Offset(px + 20f, 172f), Offset(px + 20f, 174f), strokeWidth = 1f)
        drawLine(Color(0xFF9FB1C8), Offset(px + 20f, 186f), Offset(px + 20f, 188f), strokeWidth = 1f)
        for (py in ys) {
            drawRect(Color(0xFF12356D), Offset(px, py), Size(40f, 38f))
            // тёмная сетка ячеек
            for (c in 1..4) {
                val lx = px + c * 8f
                drawLine(Color(0xFF050F24), Offset(lx, py), Offset(lx, py + 38f), strokeWidth = 0.9f)
            }
            for (r in 1..4) {
                val ly = py + r * 7.6f
                drawLine(Color(0xFF050F24), Offset(px, ly), Offset(px + 40f, ly), strokeWidth = 0.8f)
            }
            // тонкая синяя подсетка
            for (c in 0..4) {
                val lx = px + 4f + c * 8f
                drawLine(Color(0xFF2A5CA8), Offset(lx, py), Offset(lx, py + 38f), strokeWidth = 0.35f)
            }
            // блик стекла
            withTransform({ translate(px, py) }) {
                drawRect(PANEL_FILL_GRAD, Offset.Zero, Size(40f, 38f))
            }
            drawRect(Color(0xFFB4C5DA), Offset(px, py), Size(40f, 38f), style = Stroke(1.4f))
        }
        // заклёпки по углам секций
        for (pt in listOf(Offset(px + 3f, 137f), Offset(px + 37f, 137f), Offset(px + 3f, 223f), Offset(px + 37f, 223f))) {
            drawCircle(Color(0xFFB7C7DB), 0.9f, pt)
        }
    }
}

private fun DrawScope.drawDish(blinkAlpha: Float, accMid: Color) {
    drawPath(DISH_MOUNT, Color(0xFF425268))
    drawPath(DISH_MOUNT, Color(0xFFA8B9CF), style = Stroke(0.7f))
    drawCircle(Color(0xFF161E2B), 5.5f, Offset(280f, 134f))
    drawCircle(Color(0xFFF2A93B), 5.5f, Offset(280f, 134f), style = Stroke(1.2f))

    // тарелка
    drawOval(Color(0xFF141C28), Offset(241f, 110.5f), Size(78f, 27f))
    drawOval(Color(0xFF2B3648), Offset(241f, 108.5f), Size(78f, 27f))
    drawOval(Color(0xFFB7C7DB), Offset(241f, 108.5f), Size(78f, 27f), style = Stroke(1.6f))
    drawOval(Color(0xFF55667E), Offset(249f, 113f), Size(62f, 20f), style = Stroke(0.8f))
    drawOval(Color(0xFF55667E), Offset(259f, 117f), Size(42f, 13f), style = Stroke(0.8f))
    drawOval(Color(0xFF1B2330), Offset(270f, 121f), Size(20f, 6f))
    drawOval(Color(0xFF55667E), Offset(270f, 121f), Size(20f, 6f), style = Stroke(0.7f))

    // рёбра тарелки
    val c = Offset(280f, 123f)
    for (p in listOf(
        Offset(241f, 122f), Offset(248f, 114f), Offset(264f, 109f), Offset(296f, 109f),
        Offset(312f, 114f), Offset(319f, 122f), Offset(252f, 132f), Offset(308f, 132f)
    )) {
        drawLine(Color(0xFF55667E), c, p, strokeWidth = 0.6f)
    }

    // блик кромки
    drawArc(Color(0xB3FFFFFF), startAngle = 195f, sweepAngle = 62f, useCenter = false, topLeft = Offset(243f, 109f), size = Size(74f, 24f), style = Stroke(1.3f, cap = StrokeCap.Round))

    // стойки и облучатель
    drawLine(Color(0xFFB7C7DB), Offset(250f, 118f), Offset(278f, 88f), strokeWidth = 1f)
    drawLine(Color(0xFFB7C7DB), Offset(310f, 118f), Offset(282f, 88f), strokeWidth = 1f)
    drawLine(Color(0xFFB7C7DB), Offset(280f, 133f), Offset(280f, 88f), strokeWidth = 1f)
    drawRoundRect(Color(0xFF4A5A72), Offset(275.5f, 82f), Size(9f, 9f), CornerRadius(2f, 2f))
    drawRoundRect(Color(0xFFB7C7DB), Offset(275.5f, 82f), Size(9f, 9f), CornerRadius(2f, 2f), style = Stroke(0.8f))
    drawCircle(accMid.copy(alpha = blinkAlpha), 2f, Offset(280f, 86.5f))
}

private fun DrawScope.drawSatFull(state: St) {
    val t = SatState.time
    val acc = C.Accent
    val accLt = C.AccentLight
    val accMd = C.AccentMid
    val glowCol = if (state == St.ERROR) C.Err else acc

    val scale = minOf(size.width / 540f, size.height / 340f) * SatState.pressScale
    val ox = (size.width - 560f * scale) / 2f
    val oy = (size.height - 360f * scale) / 2f

    // 1. Аура + пульсирующее свечение позади спутника
    val center = Offset(size.width / 2f, size.height / 2f)
    if (SatState.auraAlpha > 0.01f) {
        val rA = size.width * 0.52f
        drawCircle(
            Brush.radialGradient(listOf(glowCol.copy(alpha = 0.30f * SatState.auraAlpha), Color.Transparent), center = center, radius = rA),
            radius = rA, center = center
        )
    }
    if (SatState.glowAlpha > 0.01f) {
        val rG = size.width * 0.36f
        drawCircle(
            Brush.radialGradient(listOf(glowCol.copy(alpha = 0.45f * SatState.glowAlpha), Color.Transparent), center = center, radius = rG),
            radius = rG, center = center
        )
    }

    withTransform({
        translate(ox, oy)
        scale(scale, scale, Offset.Zero)
    }) {
        // 2. Сигнальные кольца от антенны (3 штуки, смещённые на 1.3с, цикл 4с)
        if (SatState.sigWrapAlpha > 0.01f) {
            val sigCenter = Offset(280f, 100f)
            for (i in 0 until 3) {
                val raw = ((t + i * 1.33f) % 4.0f) / 4.0f
                val p = easeOutQuad(raw)
                val rad = 150f * lerpF(0.08f, 1.0f, p)
                val a = lerpF(0.8f, 0f, p) * SatState.sigWrapAlpha
                if (a > 0.01f) {
                    drawCircle(accMd.copy(alpha = a), radius = rad, center = sigCenter, style = Stroke(1.5f))
                }
            }
        }

        // 3. Основной спутник с масштабом 1.15x вокруг (280, 180) + покачивание (Sway)
        val swayAng = if (Cfg.orbit) -0.5f + 2.0f * sin(t * (PI.toFloat() / 4.5f)) else 0f
        val swayY = if (Cfg.orbit) -3.5f + 3.5f * sin(t * (PI.toFloat() / 4.5f)) else 0f
        val blink = 0.65f + 0.35f * sin(t * (PI.toFloat() / 0.8f))
        val flameA = 0.80f + 0.20f * sin(t * (PI.toFloat() / 0.25f))
        val ledA = if (state == St.ON) 0.65f + 0.35f * sin(t * (PI.toFloat() / 0.9f)) else 0.25f

        withTransform({
            scale(1.15f, 1.15f, Offset(280f, 180f))
            translate(0f, swayY)
            rotate(swayAng, Offset(280f, 180f))
        }) {
            // Правое крыло (масштаб по X от 0.13 до 1.0 вокруг 318, 180)
            withTransform({ scale(SatState.wingScale, 1f, Offset(318f, 180f)) }) {
                drawSolarWing(blink)
            }
            // Левое крыло (отзеркаленное по X вокруг 280, масштаб вокруг 242, 180)
            withTransform({
                scale(SatState.wingScale, 1f, Offset(242f, 180f))
                scale(-1f, 1f, Offset(280f, 180f))
            }) {
                drawSolarWing(blink)
            }

            // Боковые антенны-усы
            drawLine(Color(0xFF9FB1C8), Offset(306f, 150f), Offset(336f, 100f), strokeWidth = 1.6f)
            drawLine(Color(0xFF9FB1C8), Offset(254f, 150f), Offset(232f, 118f), strokeWidth = 1.6f)
            drawCircle(Color(0xFFF2A93B).copy(alpha = blink), 2.6f, Offset(336f, 98f))
            drawCircle(Color(0xFF7E92AD), 2.8f, Offset(231f, 116f))
            drawCircle(Color(0xFFB7C7DB), 2.8f, Offset(231f, 116f), style = Stroke(0.6f))

            // Двигательный блок и 3 сопла
            drawRoundRect(Color(0xFF232D3D), Offset(256f, 214f), Size(48f, 8f), CornerRadius(1.5f, 1.5f))
            drawRoundRect(Color(0xFF8CA0B8), Offset(256f, 214f), Size(48f, 8f), CornerRadius(1.5f, 1.5f), style = Stroke(0.7f))
            drawPath(NOZZLES, Color(0xFF3A475C))
            drawPath(NOZZLES, Color(0xFF8CA0B8), style = Stroke(0.6f))

            // Плазменные факелы двигателей (мерцают)
            val fBoost = if (state == St.ON) 1.15f else 0.85f
            val flames = listOf(
                Triple(Offset(267f, 240f), Size(9f, 18f * fBoost), flameA),
                Triple(Offset(280f, 242f), Size(11f, 24f * fBoost), flameA),
                Triple(Offset(293f, 240f), Size(9f, 18f * fBoost), flameA)
            )
            for ((fc, fs, fa) in flames) {
                val br = Brush.radialGradient(
                    colorStops = arrayOf(
                        0.0f to Color.White.copy(alpha = fa),
                        0.45f to accLt.copy(alpha = 0.80f * fa),
                        1.0f to Color.Transparent
                    ),
                    center = Offset(fc.x, fc.y - fs.height * 0.15f),
                    radius = fs.height * 0.6f
                )
                drawOval(br, Offset(fc.x - fs.width / 2f, fc.y - fs.height / 2f), fs)
            }

            // Параболическая тарелка (DishRot + TrkRot/TrkOsc вокруг 280, 134)
            withTransform({
                rotate(SatState.dishAngle + SatState.trackAngle, Offset(280f, 134f))
            }) {
                drawDish(blink, accMd)
            }

            // Главный восьмиугольный корпус
            drawPath(HULL_OUTER, HULL_GRAD)
            drawPath(HULL_OUTER, Color(0xFFB7C7DB), style = Stroke(1f))
            drawPath(HULL_INNER, Color(0x809FB1C8), style = Stroke(0.7f))
            drawLine(Color(0xCC141C28), Offset(246f, 168f), Offset(314f, 168f), strokeWidth = 0.9f)
            drawLine(Color(0xCC141C28), Offset(246f, 194f), Offset(314f, 194f), strokeWidth = 0.9f)
            drawLine(Color(0xFF141C28), Offset(262f, 148f), Offset(262f, 152f), strokeWidth = 1.2f)
            drawLine(Color(0xFF141C28), Offset(298f, 148f), Offset(298f, 152f), strokeWidth = 1.2f)

            // Боковые прорези радиаторов
            for (vy in listOf(183f, 186.5f, 190f)) {
                drawLine(Color(0xFF0F1622), Offset(252f, vy), Offset(264f, vy), strokeWidth = 1.1f, cap = StrokeCap.Round)
                drawLine(Color(0xFF0F1622), Offset(296f, vy), Offset(308f, vy), strokeWidth = 1.1f, cap = StrokeCap.Round)
            }

            // Предупреждающие жёлто-чёрные полосы внизу корпуса
            drawRect(Color(0xFF161E2B), Offset(244f, 204f), Size(72f, 6f))
            drawPath(HAZARD_STRIPES, Color(0xFFF2A93B))

            // Надпись G E N E S Y S на корпусе
            drawContext.canvas.nativeCanvas.drawText("G E N E S Y S", 280f, 201f, hullTextPaint)

            // 4 угловых заклёпки корпуса
            for (p in listOf(Offset(250f, 156f), Offset(310f, 156f), Offset(250f, 200f), Offset(310f, 200f))) {
                drawCircle(Color(0xFFB7C7DB), 1.1f, p)
            }

            // Кольцо-оправа объектива + 8 заклёпок
            drawCircle(Color(0xFF2A3547), 19f, Offset(280f, 172f))
            drawCircle(Color(0xFFC9D6E8), 19f, Offset(280f, 172f), style = Stroke(1.5f))
            for (i in 0 until 8) {
                val ang = i * (PI / 4.0)
                val rx = 280f + (15.2 * cos(ang)).toFloat()
                val ry = 172f + (15.2 * sin(ang)).toFloat()
                drawCircle(Color(0xFFB7C7DB), 1.1f, Offset(rx, ry))
            }

            // Линза камеры (SatEye)
            drawCircle(Color(0xFF0B1426), 11.5f, Offset(280f, 172f))
            drawCircle(Color(0xFF0F1622), 11.5f, Offset(280f, 172f), style = Stroke(1f))
            val ea = SatState.eyeAlpha
            if (ea > 0.01f) {
                val eyeGrad = Brush.radialGradient(
                    colorStops = arrayOf(
                        0.0f to Color(0xFFE4F6FF).copy(alpha = ea),
                        0.32f to accMd.copy(alpha = ea),
                        0.72f to acc.copy(alpha = 0.85f * ea),
                        1.0f to Color(0xFF0A2A66).copy(alpha = ea)
                    ),
                    center = Offset(277.5f, 168.5f),
                    radius = 12f
                )
                drawCircle(eyeGrad, 10.5f, Offset(280f, 172f))
                drawLine(accLt.copy(alpha = 0.45f * ea), Offset(270f, 172f), Offset(290f, 172f), strokeWidth = 0.5f)
                drawLine(accLt.copy(alpha = 0.45f * ea), Offset(280f, 162f), Offset(280f, 182f), strokeWidth = 0.5f)
                drawCircle(accLt.copy(alpha = 0.6f * ea), 5.5f, Offset(280f, 172f), style = Stroke(0.7f))
            }
            // блик на стекле объектива
            drawArc(Color(0xD9FFFFFF), startAngle = 205f, sweepAngle = 62f, useCenter = false, topLeft = Offset(271f, 163f), size = Size(18f, 18f), style = Stroke(1.3f, cap = StrokeCap.Round))

            // Диоды на корпусе
            drawCircle(acc.copy(alpha = ledA), 2f, Offset(256f, 175f))
            drawCircle(accMd.copy(alpha = ledA), 2f, Offset(256f, 168f))
            drawCircle(acc.copy(alpha = ledA), 2f, Offset(304f, 175f))
            drawCircle(Color(0xFFF2A93B), 2f, Offset(304f, 168f))

            // Блик верхней левой грани и светящаяся нижняя кромка (SatRim)
            drawLine(Color(0xB3FFFFFF), Offset(246f, 162f), Offset(252f, 148f), strokeWidth = 1.2f)
            if (SatState.rimAlpha > 0.01f) {
                drawPath(HULL_RIM, accLt.copy(alpha = SatState.rimAlpha), style = Stroke(1.7f, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
        }

        // 4. Ударная волна (SatShock) при включении
        if (SatState.shockProg < 0.999f) {
            val sp = easeOutQuad(SatState.shockProg)
            val rad = lerpF(40f, 200f, sp)
            val a = lerpF(0.9f, 0f, sp)
            drawCircle(accLt.copy(alpha = a), radius = rad, center = Offset(280f, 180f), style = Stroke(2.2f))
        }
    }
}

@Composable
fun PowerButton(state: St, onClick: () -> Unit) {
    val clickNow by rememberUpdatedState(onClick)
    Box(
        Modifier
            .fillMaxWidth()
            .height(235.dp)
            .pointerInput(Unit) {
                detectTapGestures(
                    onPress = {
                        SatState.pressed = true
                        tryAwaitRelease()
                        SatState.pressed = false
                    },
                    onTap = { clickNow() }
                )
            },
        contentAlignment = Alignment.Center
    ) {
        Canvas(Modifier.fillMaxWidth().height(235.dp)) {
            drawSatFull(state)
        }
    }
}
