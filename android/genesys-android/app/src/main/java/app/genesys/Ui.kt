package app.genesys

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

// 9 цветов акцента — точный паритет с Windows Genesys 1.0
val ACCENTS = listOf(
    Triple("blue", Color(0xFF4DA3FF), "Blue"),
    Triple("cyan", Color(0xFF38E8FF), "Cyan"),
    Triple("teal", Color(0xFF2DD4BF), "Teal"),
    Triple("green", Color(0xFF3DDC97), "Green"),
    Triple("gold", Color(0xFFF5C451), "Gold"),
    Triple("orange", Color(0xFFFF9A3D), "Orange"),
    Triple("pink", Color(0xFFFF6EA8), "Pink"),
    Triple("crimson", Color(0xFFFF4D6D), "Crimson"),
    Triple("violet", Color(0xFF9B7BFF), "Violet")
)

object C {
    val Accent: Color get() = (ACCENTS.firstOrNull { it.first == Cfg.accent } ?: ACCENTS[0]).second
    val AccentLight: Color get() = lerp(Accent, Color.White, 0.55f)
    val AccentMid: Color get() = lerp(Accent, Color.White, 0.25f)
    val Bg: Color get() = when (Cfg.bg) { "deep" -> Color(0xFF060C16); "black" -> Color(0xFF000000); else -> Color(0xFF0B0F14) }
    val Card: Color get() = when (Cfg.cardStyle) {
        "dark" -> Color(0xE00B0D14)
        "clear" -> Color(0x660A0D14)
        else -> Color(0xB3101015)
    }
    val CardBorder: Color get() = when (Cfg.cardBorder) {
        "accent" -> Accent.copy(alpha = 0.55f)
        "none" -> Color.Transparent
        else -> Color(0x22FFFFFF)
    }
    val IconBg: Color get() = lerp(Color(0xFF101822), Accent, 0.18f)
    val Err = Color(0xFFFF5C6C)
    val Warn = Color(0xFFF2B84B)
    val Text = Color(0xFFF4F4F5)
    val Dim = Color(0xFF8A94A6)
}

@Composable
fun GCard(icon: String, title: String, sub: String, onClick: (() -> Unit)? = null, trailing: (@Composable () -> Unit)? = null) {
    val shape = RoundedCornerShape(16.dp)
    val base = Modifier.fillMaxWidth().padding(top = 10.dp).clip(shape).background(C.Card)
        .then(if (Cfg.cardBorder != "none") Modifier.border(1.dp, C.CardBorder, shape) else Modifier)
    val mod = if (onClick != null) base.clickable(onClick = onClick) else base
    Row(mod.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(40.dp).clip(RoundedCornerShape(12.dp)).background(C.IconBg), contentAlignment = Alignment.Center) { Text(icon, fontSize = 18.sp) }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            Text(sub, color = C.Dim, fontSize = 12.sp, maxLines = 2)
        }
        if (trailing != null) { Spacer(Modifier.width(8.dp)); trailing() }
    }
}

@Composable
private fun StatusChip(dotColor: Color, text: String) {
    val shape = RoundedCornerShape(13.dp)
    Row(
        Modifier
            .clip(shape)
            .background(Color(0x99101015))
            .border(1.dp, Color(0x22FFFFFF), shape)
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
        Spacer(Modifier.width(6.dp))
        Text(text, fontSize = 11.sp, color = Color(0xFFA8B4C4))
    }
}

@Composable
fun Section(text: String) {
    Text(text, color = C.Dim, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp, top = 18.dp))
}

fun fmtTime(sec: Long): String = "%d:%02d:%02d".format(sec / 3600, sec % 3600 / 60, sec % 60)

@Composable
fun GenesysRoot(onToggle: () -> Unit) {
    var screen by rememberSaveable { mutableStateOf("main") }
    val state by Engine.state.collectAsState()
    val rtl = Lang.isRtl
    BackHandler(enabled = screen != "main") { screen = "main" }
    CompositionLocalProvider(LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr) {
        MaterialTheme(colorScheme = darkColorScheme(primary = C.Accent, onPrimary = C.Bg, background = C.Bg, surface = C.Card, onSurface = C.Text, onBackground = C.Text)) {
            Surface(Modifier.fillMaxSize(), color = Color.Transparent, contentColor = C.Text) {
                Box(Modifier.fillMaxSize()) {
                    Space(active = state == St.ON)
                    SatDriver(state)
                    SatTail(state)
                    Column(Modifier.fillMaxSize().systemBarsPadding().padding(horizontal = 16.dp)) {
                        Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (screen != "main") TextButton(onClick = { screen = "main" }) { Text("‹", fontSize = 26.sp, color = C.Accent) }
                            Text(
                                when (screen) { "tg" -> T("Telegram"); "apps" -> T("Приложения"); "diag" -> T("Диагностика"); "set" -> T("Настройки"); else -> "G E N E S Y S" },
                                fontSize = if (screen == "main") 15.sp else 22.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (screen == "main") Color(0xFFB8C6D8) else C.Text,
                                modifier = Modifier.weight(1f).padding(start = if (screen == "main") 6.dp else 0.dp)
                            )
                            if (screen == "main") {
                                Box(
                                    Modifier
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(Color(0xCC060A12))
                                        .border(1.dp, C.AccentLight.copy(alpha = 0.35f), RoundedCornerShape(14.dp))
                                        .clickable { screen = "set" }
                                        .padding(horizontal = 12.dp, vertical = 6.dp)
                                ) {
                                    Text("⚙", fontSize = 18.sp, color = Color.White)
                                }
                            }
                        }
                        if (Cfg.pageAnim) {
                            Crossfade(targetState = screen, modifier = Modifier.fillMaxSize(), label = "page") { s -> Page(s, state, onToggle) { screen = it } }
                        } else {
                            Page(screen, state, onToggle) { screen = it }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Page(screen: String, state: St, onToggle: () -> Unit, go: (String) -> Unit) {
    when (screen) {
        "tg" -> TgScreen()
        "apps" -> AppsScreen()
        "diag" -> DiagScreen()
        "set" -> SettingsScreen()
        else -> MainScreen(state, onToggle, go)
    }
}

@Composable
fun MainScreen(state: St, onToggle: () -> Unit, go: (String) -> Unit) {
    val ctx = LocalContext.current
    val tgOn by Engine.tgOn.collectAsState()
    val running by AutoTune.running.collectAsState()
    val progress by AutoTune.progress.collectAsState()
    val msg by Engine.message.collectAsState()
    var showProfiles by remember { mutableStateOf(false) }
    val up by produceState("", state) {
        while (true) {
            value = if (state == St.ON) {
                val s = fmtTime((System.currentTimeMillis() - Engine.startedAt) / 1000)
                val off = Engine.offAt
                if (off > 0) s + "  ·  ${T("выкл. через")} " + fmtTime(maxOf(0L, (off - System.currentTimeMillis()) / 1000)) else s
            } else ""
            delay(1000)
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        PowerButton(state, onToggle)
        Text(
            when (state) { St.ON -> T("Защита включена"); St.STARTING -> T("Подключение…"); St.ERROR -> T("Ошибка"); else -> T("Защита выключена") },
            fontSize = 24.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 2.dp)
        )
        Text(
            when (state) { St.ON -> "${Profiles.nameOf(Cfg.profile)}  ·  $up"; St.ERROR -> msg.ifEmpty { T("см. диагностику") }; else -> T("Нажмите на кнопку") },
            color = if (state == St.ERROR) C.Err else C.Dim, fontSize = 13.sp, modifier = Modifier.padding(top = 4.dp)
        )
        Row(
            Modifier.padding(top = 12.dp, bottom = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            StatusChip(if (Cfg.ipv6) C.Accent else Color(0xFF4A4A54), if (Cfg.ipv6) T("IPv6: вкл") else T("IPv6: выкл"))
            StatusChip(if (Cfg.blockQuic) Color(0xFF6C8CFF) else Color(0xFF4A4A54), if (Cfg.blockQuic) T("QUIC: блок") else T("QUIC: авто"))
            StatusChip(if (Cfg.hostlist) C.AccentLight else Color(0xFF4A4A54), if (Cfg.hostlist) T("Hostlist: вкл") else T("Hostlist: все"))
        }
        Column(Modifier.fillMaxWidth()) {
            GCard("⚡", "${T("Профиль")}: " + Profiles.nameOf(Cfg.profile), Profiles.descOf(Cfg.profile), onClick = { showProfiles = true })
            GCard("🔎", T("Автоподбор"), progress.ifEmpty { T("Найти лучший профиль для вашей сети") }, trailing = {
                Button(onClick = { if (running) AutoTune.stop() else AutoTune.start(ctx) }) { Text(if (running) T("Стоп") else T("Подобрать")) }
            })
            GCard("✈", T("Telegram-прокси"), if (tgOn) "127.0.0.1:${Cfg.tgPort} · ${T("работает")}" else T("выключен"), onClick = { go("tg") }, trailing = {
                Switch(checked = tgOn, onCheckedChange = { if (it) TgRuntime.startService(ctx) else TgRuntime.stopService(ctx) })
            })
            GCard("📱", T("Приложения"), when (Cfg.appsMode) {
                1 -> "${T("только выбранные")} (${Cfg.appSet().size})"
                2 -> "${T("все, кроме выбранных")} (${Cfg.appSet().size})"
                else -> T("все приложения")
            }, onClick = { go("apps") })
            GCard("🩺", T("Диагностика"), T("Система, связь, журнал, статистика"), onClick = { go("diag") })
        }
    }
    if (showProfiles) {
        val options = Profiles.all.map { Triple(it.key, it.name, it.desc) } + Triple(Profiles.CUSTOM, T("Свои аргументы"), T("Задаются в настройках"))
        AlertDialog(
            onDismissRequest = { showProfiles = false },
            confirmButton = { TextButton(onClick = { showProfiles = false }) { Text(T("Закрыть")) } },
            title = { Text(T("Профиль обхода")) },
            text = {
                LazyColumn(Modifier.heightIn(max = 380.dp)) {
                    items(options) { (k, n, d) ->
                        Row(Modifier.fillMaxWidth().clickable {
                            Cfg.profile = k; Cfg.save(); GenesysVpnService.instance?.restartDpi(); showProfiles = false
                        }, verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selected = Cfg.profile == k, onClick = null)
                            Column(Modifier.padding(start = 10.dp, top = 8.dp, bottom = 8.dp)) {
                                Text(n, fontWeight = FontWeight.SemiBold)
                                Text(d, color = C.Dim, fontSize = 12.sp)
                            }
                        }
                    }
                }
            }
        )
    }
}
