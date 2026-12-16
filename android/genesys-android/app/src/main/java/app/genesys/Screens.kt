package app.genesys

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

fun openUrl(ctx: Context, url: String) {
    try { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    catch (e: Exception) { Engine.log("не удалось открыть ссылку: ${e.message}") }
}

@Composable
fun Field(label: String, value: String, onChange: (String) -> Unit, lines: Int = 1) {
    OutlinedTextField(
        value = value, onValueChange = onChange, label = { Text(label) },
        modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
        minLines = lines, maxLines = if (lines > 1) lines + 3 else 1
    )
}

@Composable
fun BoxCard(content: @Composable () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    Column(
        Modifier.fillMaxWidth().padding(top = 10.dp).clip(shape).background(C.Card)
            .then(if (Cfg.cardBorder != "none") Modifier.border(1.dp, C.CardBorder, shape) else Modifier)
            .padding(14.dp)
    ) { content() }
}

@Composable
fun TgScreen() {
    val ctx = LocalContext.current
    val cb = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val tgOn by Engine.tgOn.collectAsState()
    val logs by Engine.logs.collectAsState()
    var port by remember { mutableStateOf(Cfg.tgPort.toString()) }
    var dcTest by remember { mutableStateOf<List<DcTestRes>?>(null) }
    var testing by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        GCard("✈", T("Telegram-прокси"), if (tgOn) "127.0.0.1:${Cfg.tgPort} · ${T("работает")}" else T("выключен"), trailing = {
            Switch(checked = tgOn, onCheckedChange = { if (it) TgRuntime.startService(ctx) else TgRuntime.stopService(ctx) })
        })
        BoxCard {
            Text(T("Ссылка для Telegram"), fontSize = 14.sp)
            Text(TgRuntime.link(), color = C.Dim, fontSize = 11.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.padding(top = 6.dp))
            Row(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { TgRuntime.startService(ctx); openUrl(ctx, TgRuntime.link()) }) { Text(T("Открыть в Telegram")) }
                TextButton(onClick = { cb.setText(AnnotatedString(TgRuntime.webLink())) }) { Text(T("Копировать")) }
            }
        }
        BoxCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(T("Сервер") + " · 127.0.0.1:${Cfg.tgPort}", fontSize = 14.sp, modifier = Modifier.weight(1f))
                Button(enabled = !testing, onClick = {
                    testing = true
                    scope.launch {
                        dcTest = TgRuntime.testAllDcs()
                        testing = false
                    }
                }) { Text(if (testing) T("Проверяю…") else T("Проверить DC1–DC5")) }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = { cb.setText(AnnotatedString("127.0.0.1")) }) { Text(T("Копировать адрес")) }
                TextButton(onClick = { cb.setText(AnnotatedString(Cfg.tgPort.toString())) }) { Text(T("Копировать порт")) }
            }
            val res = dcTest
            if (res != null) {
                for (r in res) {
                    val mark = if (r.ok) "✓  DC${r.dc}  ·  ${r.via}  ·  ${r.ms} ms" else "✗  DC${r.dc}  ·  ${T("нет ответа")}"
                    Text(mark, fontSize = 12.sp, color = if (r.ok) C.Accent else C.Err, modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
        Section(T("Настройки").uppercase())
        Field(T("Порт"), port, { v ->
            port = v.filter { it.isDigit() }.take(5)
            val n = port.toIntOrNull()
            if (n != null && n in 1024..65535) { Cfg.tgPort = n; Cfg.save() }
        })
        Field(T("Секрет (32 hex-символа)"), Cfg.tgSecret, { v ->
            Cfg.tgSecret = v.trim().lowercase().take(32)
            if (Regex("^[0-9a-f]{32}$").matches(Cfg.tgSecret)) Cfg.save()
        })
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TextButton(onClick = { Cfg.tgSecret = Cfg.newSecret(); Cfg.save() }) { Text(T("Новый секрет")) }
            TextButton(onClick = { cb.setText(AnnotatedString("dd" + Cfg.tgSecret)) }) { Text(T("Копировать секрет")) }
        }
        Field(T("DC → IP (по строке: 2:149.154.167.220)"), Cfg.tgDc, { Cfg.tgDc = it; Cfg.save() }, lines = 4)
        Field(T("Запасной домен Cloudflare (необязательно)"), Cfg.tgCfDomain, { Cfg.tgCfDomain = it.trim(); Cfg.save() })
        Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = { TgRuntime.restartAsync() }, enabled = tgOn) { Text(T("Применить")) }
            TextButton(onClick = { Cfg.tgDc = DEFAULT_DC; Cfg.save() }) { Text(T("Сбросить DC")) }
        }
        Row(Modifier.fillMaxWidth().padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(T("Запускать вместе с защитой"), modifier = Modifier.weight(1f))
            Switch(checked = Cfg.tgAuto, onCheckedChange = { Cfg.tgAuto = it; Cfg.save() })
        }
        TextButton(onClick = {
            Cfg.tgPort = 1443; port = "1443"; Cfg.tgDc = DEFAULT_DC; Cfg.tgCfDomain = ""; Cfg.save()
            if (tgOn) TgRuntime.restartAsync()
        }) { Text(T("Сбросить настройки Telegram")) }
        BoxCard {
            Text(T("Журнал Telegram"), fontSize = 14.sp)
            Text(logs.filter { it.contains("tg:") }.takeLast(18).joinToString("\n").ifEmpty { T("пусто") }, fontSize = 10.5.sp, fontFamily = FontFamily.Monospace, color = C.Dim, modifier = Modifier.padding(top = 6.dp))
        }
    }
}

@Composable
fun AppsScreen() {
    val ctx = LocalContext.current
    val apps by produceState<List<Pair<String, String>>>(emptyList()) {
        value = withContext(Dispatchers.IO) {
            val pm = ctx.packageManager
            val i = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            pm.queryIntentActivities(i, 0).map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
                .distinctBy { it.first }.filter { it.first != ctx.packageName }.sortedBy { it.second.lowercase() }
        }
    }
    val sel = Cfg.appSet()
    fun setSel(s: Set<String>) { Cfg.apps = s.joinToString(","); Cfg.save() }
    Column(Modifier.fillMaxSize()) {
        Text(T("Какие приложения идут через защиту. Изменения применяются при следующем включении."), color = C.Dim, fontSize = 12.sp)
        Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for ((m, n) in listOf(0 to T("Все"), 1 to T("Только выбранные"), 2 to T("Все, кроме"))) {
                val on = Cfg.appsMode == m
                Box(
                    Modifier.clip(RoundedCornerShape(10.dp)).background(if (on) C.Accent else C.Card)
                        .clickable { Cfg.appsMode = m; Cfg.save() }.padding(horizontal = 12.dp, vertical = 8.dp)
                ) { Text(n, fontSize = 13.sp, color = if (on) C.Bg else C.Text) }
            }
        }
        Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            TextButton(onClick = {
                val want = setOf("com.discord", "com.google.android.youtube", "org.telegram.messenger", "org.telegram.messenger.web", "com.android.chrome")
                setSel(apps.map { it.first }.filter { it in want }.toSet()); Cfg.appsMode = 1; Cfg.save()
            }) { Text("Discord + YT + TG + Chrome") }
            TextButton(onClick = { setSel(emptySet()) }) { Text(T("Сбросить")) }
        }
        LazyColumn(Modifier.weight(1f)) {
            items(apps) { (pkg, label) ->
                Row(Modifier.fillMaxWidth().clickable { setSel(if (pkg in sel) sel - pkg else sel + pkg) }, verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = pkg in sel, onCheckedChange = null)
                    Column(Modifier.padding(start = 10.dp, top = 6.dp, bottom = 6.dp)) {
                        Text(label, fontSize = 14.sp)
                        Text(pkg, fontSize = 10.sp, color = C.Dim)
                    }
                }
            }
        }
    }
}

private fun systemChecks(ctx: Context): List<Pair<Int, String>> {
    val r = ArrayList<Pair<Int, String>>()
    val bin = File(ctx.applicationInfo.nativeLibraryDir, "libbyedpi.so")
    r.add(if (bin.exists()) 1 to "ByeDPI (libbyedpi.so): OK" else 0 to "ByeDPI (libbyedpi.so) missing")
    val tun = try { Class.forName("hev.htproxy.TProxyService"); true } catch (_: Throwable) { false }
    r.add(if (tun) 1 to "hev-socks5-tunnel: OK" else 0 to "hev-socks5-tunnel failed")
    r.add(if (VpnService.prepare(ctx) == null) 1 to "VPN permission: OK" else 2 to "VPN permission not granted yet")
    if (Engine.state.value == St.ON) {
        r.add(if (Engine.portOpen(Engine.activePort)) 1 to "ByeDPI SOCKS5 :${Engine.activePort}: OK" else 0 to "ByeDPI :${Engine.activePort} not responding")
    }
    if (Engine.tgOn.value) {
        r.add(if (Engine.portOpen(Cfg.tgPort)) 1 to "Telegram proxy :${Cfg.tgPort}: OK" else 0 to "Telegram proxy :${Cfg.tgPort} not responding")
    }
    val dns = try { Settings.Global.getString(ctx.contentResolver, "private_dns_mode") } catch (_: Exception) { null }
    r.add(if (dns == "hostname") 2 to "Strict Private DNS active — may bypass Genesys (set Auto/Off)" else 1 to "Private DNS: OK")
    val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    r.add(if (pm.isIgnoringBatteryOptimizations(ctx.packageName)) 1 to "Battery optimization: OK" else 2 to "Battery optimization enabled (may stop background VPN)")
    r.add(1 to "IPv6=${Cfg.ipv6} · QUIC-block=${Cfg.blockQuic} · Hostlist=${Cfg.hostlist}")
    r.add(1 to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}) · ${Build.SUPPORTED_ABIS.firstOrNull() ?: "?"}")
    return r
}

@Composable
fun DiagScreen() {
    val ctx = LocalContext.current
    val cb = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val logs by Engine.logs.collectAsState()
    var checks by remember { mutableStateOf<List<Pair<Int, String>>>(emptyList()) }
    var probes by remember { mutableStateOf<List<ProbeRes>?>(null) }
    var probing by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        BoxCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(T("Система"), fontSize = 15.sp, modifier = Modifier.weight(1f))
                Button(onClick = { checks = systemChecks(ctx) }) { Text(T("Проверить")) }
            }
            for ((lvl, t) in checks) {
                Text((if (lvl == 1) "✓  " else if (lvl == 0) "✗  " else "!  ") + t, fontSize = 12.5.sp,
                    color = if (lvl == 1) C.Accent else if (lvl == 0) C.Err else C.Warn, modifier = Modifier.padding(top = 6.dp))
            }
        }
        BoxCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(T("Связь"), fontSize = 15.sp, modifier = Modifier.weight(1f))
                Button(enabled = !probing, onClick = {
                    probing = true
                    scope.launch { probes = AutoTune.probeCurrent(ctx); probing = false; Engine.log("проверка связи: ${probes?.count { it.ok } ?: 0}") }
                }) { Text(if (probing) T("Проверяю…") else T("Проверить")) }
            }
            val p = probes
            if (p == null) {
                Text(T("Проверка идёт через движок обхода с текущим профилем"), color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
            } else if (p.isEmpty()) {
                Text(T("Движок не запустился"), color = C.Err, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
            } else {
                for (x in p) {
                    val mark = if (x.ok) "✓  " else "✗  "
                    val tail = if (x.ok) "  ·  ${x.ms} ms" else "  ·  ${T("нет ответа")}"
                    Text(mark + x.url.removePrefix("https://") + tail,
                        fontSize = 12.5.sp, color = if (x.ok) C.Accent else C.Err, modifier = Modifier.padding(top = 6.dp))
                }
            }
        }
        BoxCard {
            Text(T("Последний автоподбор"), fontSize = 15.sp)
            if (Cfg.scanLast.isEmpty()) Text(T("Подбор ещё не запускался"), color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
            else {
                Text(Cfg.scanDate, color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
                for (l in Cfg.scanLast.lines()) {
                    val f = l.split("|")
                    if (f.size >= 4) Text("${f[0]}  ·  ${f[1]}/${f[2]}  ·  ${f[3]} ms", fontSize = 12.5.sp, modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
        BoxCard {
            Text(T("Статистика"), fontSize = 15.sp)
            val t = Cfg.totalSec
            Text("${Cfg.sessions}  ·  ${t / 3600} h ${t % 3600 / 60} m", color = C.Dim, fontSize = 12.5.sp, modifier = Modifier.padding(top = 6.dp))
            TextButton(onClick = { Cfg.sessions = 0; Cfg.totalSec = 0; Cfg.save() }) { Text(T("Сбросить")) }
        }
        BoxCard {
            Text(T("Журнал"), fontSize = 15.sp)
            Text(logs.takeLast(60).joinToString("\n").ifEmpty { T("пусто") }, fontSize = 10.5.sp, fontFamily = FontFamily.Monospace, color = C.Dim, modifier = Modifier.padding(top = 6.dp))
            Row {
                TextButton(onClick = { cb.setText(AnnotatedString(logs.joinToString("\n"))) }) { Text(T("Копировать")) }
                TextButton(onClick = { Engine.logs.value = emptyList() }) { Text(T("Очистить")) }
            }
        }
    }
}

@Composable
fun SwitchRow(title: String, sub: String = "", checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 14.sp)
            if (sub.isNotEmpty()) Text(sub, color = C.Dim, fontSize = 11.5.sp)
        }
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

@Composable
fun <T> ChipRow(title: String, options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    Text(title, fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp))
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        for ((v, n) in options) {
            val on = v == selected
            Box(
                Modifier.clip(RoundedCornerShape(10.dp)).background(if (on) C.Accent else C.Card)
                    .clickable { onSelect(v) }.padding(horizontal = 12.dp, vertical = 8.dp)
            ) { Text(n, fontSize = 13.sp, color = if (on) C.Bg else C.Text) }
        }
    }
}

@Composable
fun AccentPicker() {
    Text(T("Цвет акцента"), fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp))
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        for ((k, col, _) in ACCENTS) {
            val sel = Cfg.accent == k
            Box(
                Modifier.size(32.dp).clip(CircleShape).background(col)
                    .then(if (sel) Modifier.border(2.dp, Color.White, CircleShape) else Modifier)
                    .clickable { Cfg.accent = k; Cfg.save() }
            )
        }
    }
    Text(ACCENTS.firstOrNull { it.first == Cfg.accent }?.third ?: "", color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp))
}

@Composable
fun SettingsScreen() {
    var tab by rememberSaveable { mutableStateOf(0) }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(bottom = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for ((i, n) in listOf(T("Основные"), T("Оформление"), T("О приложении")).withIndex()) {
                val on = tab == i
                Box(
                    Modifier.clip(RoundedCornerShape(10.dp)).background(if (on) C.Accent else C.Card)
                        .clickable { tab = i }.padding(horizontal = 12.dp, vertical = 8.dp)
                ) { Text(n, fontSize = 13.sp, color = if (on) C.Bg else C.Text) }
            }
        }
        when (tab) { 0 -> SetMain(); 1 -> SetStyle(); else -> SetAbout() }
    }
}

@Composable
private fun SetMain() {
    val ctx = LocalContext.current
    var info by remember { mutableStateOf("") }
    var askReset by remember { mutableStateOf(false) }
    val exportL = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri: Uri? ->
        if (uri != null) {
            info = try {
                ctx.contentResolver.openOutputStream(uri)?.use { it.write(Cfg.exportJson().toByteArray(Charsets.UTF_8)) }
                "OK"
            } catch (e: Exception) { "${e.message}" }
        }
    }
    val importL = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            info = try {
                val txt = ctx.contentResolver.openInputStream(uri)?.use { String(it.readBytes(), Charsets.UTF_8) }
                if (txt != null && Cfg.importJson(txt)) { GenesysVpnService.instance?.restartDpi(); "OK" } else "Invalid JSON"
            } catch (e: Exception) { "${e.message}" }
        }
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        Section(T("ЯЗЫК"))
        ChipRow(T("Язык интерфейса"), LANG_OPTS.map { it.first to if (it.first == "auto") T("Авто") else it.second }, Cfg.lang) {
            Cfg.lang = it; Cfg.save(); Lang.reload()
        }

        Section(T("СЕТЬ И ОБХОД"))
        SwitchRow(T("Перехват IPv6"), T("Убирает утечку YouTube/Discord мимо обхода по IPv6"), Cfg.ipv6) {
            Cfg.ipv6 = it; Cfg.save(); rebuildVpnIfActive(ctx)
        }
        SwitchRow(T("Блокировать QUIC (UDP)"), T("Переводит Chrome и YouTube на TCP HTTPS, где работает обход"), Cfg.blockQuic) {
            Cfg.blockQuic = it; Cfg.save(); rebuildVpnIfActive(ctx)
        }
        SwitchRow(T("Режим списка доменов (Hostlist)"), T("Применять обход только к заблокированным сайтам (банки не ломаются)"), Cfg.hostlist) {
            Cfg.hostlist = it; Cfg.save(); GenesysVpnService.instance?.restartDpi()
        }
        if (Cfg.hostlist) {
            Field(T("Свои домены (по одному в строке)"), Cfg.customHosts, { Cfg.customHosts = it; Cfg.save() }, lines = 3)
        }

        Section(T("ЗАПУСК"))
        SwitchRow(T("Включать защиту при открытии приложения"), checked = Cfg.autoConnect, onChange = { Cfg.autoConnect = it; Cfg.save() })
        SwitchRow(T("Запускать при загрузке телефона"), T("Сначала один раз включите защиту вручную, чтобы выдать разрешение VPN"), Cfg.bootStart) { Cfg.bootStart = it; Cfg.save() }
        SwitchRow(T("Telegram-прокси вместе с защитой"), checked = Cfg.tgAuto, onChange = { Cfg.tgAuto = it; Cfg.save() })
        SwitchRow(T("Уведомления о событиях"), T("Подбор профиля, авария, таймер"), Cfg.notifyOn) { Cfg.notifyOn = it; Cfg.save() }

        Section(T("АВТОМАТИКА"))
        SwitchRow(T("Авто-восстановление"), T("Если сайты перестали открываться — запускает автоподбор"), Cfg.autoHeal) { Cfg.autoHeal = it; Cfg.save() }
        ChipRow(T("Проверять каждые"), listOf(5 to T("5 мин"), 15 to T("15 мин"), 30 to T("30 мин")), Cfg.healMin) { Cfg.healMin = it; Cfg.save() }
        ChipRow(T("Таймер отключения"), listOf(0 to T("Выкл"), 60 to T("1 ч"), 120 to T("2 ч"), 240 to T("4 ч")), Cfg.offTimer) { Cfg.offTimer = it; Cfg.save() }

        Section(T("ДВИЖОК"))
        Field(T("Свои аргументы ByeDPI"), Cfg.customArgs, { Cfg.customArgs = it; Cfg.save() }, lines = 2)
        Field(T("Адреса для проверки (по строке)"), Cfg.targets, { Cfg.targets = it; Cfg.save() }, lines = 4)
        TextButton(onClick = { Cfg.targets = DEFAULT_TARGETS; Cfg.save() }) { Text(T("Адреса по умолчанию")) }

        Section(T("СИСТЕМА"))
        TextButton(onClick = { try { ctx.startActivity(Intent(Settings.ACTION_VPN_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } catch (_: Exception) {} }) { Text(T("Постоянный VPN (Always-on) — настройки Android")) }
        TextButton(onClick = { try { ctx.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } catch (_: Exception) {} }) { Text(T("Экономия батареи — настройки Android")) }

        Section(T("ДАННЫЕ"))
        Row(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = { exportL.launch("genesys-settings.json") }) { Text(T("Сохранить в файл")) }
            Button(onClick = { importL.launch(arrayOf("*/*")) }) { Text(T("Загрузить из файла")) }
        }
        if (info.isNotEmpty()) Text(info, color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
        TextButton(onClick = { askReset = true }) { Text(T("Сбросить все настройки")) }
    }
    if (askReset) {
        AlertDialog(
            onDismissRequest = { askReset = false },
            title = { Text(T("Сбросить настройки?")) },
            text = { Text("Genesys 1.0") },
            confirmButton = { TextButton(onClick = { Cfg.resetSettings(); askReset = false; info = "OK" }) { Text(T("Сбросить")) } },
            dismissButton = { TextButton(onClick = { askReset = false }) { Text(T("Отмена")) } }
        )
    }
}

@Composable
private fun SetStyle() {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        Section(T("ЦВЕТА"))
        AccentPicker()
        ChipRow(T("Стиль космоса"), listOf("space" to T("Космос"), "min" to T("Минимал")), Cfg.scene) { Cfg.scene = it; Cfg.save() }
        ChipRow(T("Тон космоса"), listOf("night" to T("Ночь"), "deep" to T("Глубокий"), "black" to T("AMOLED")), Cfg.bg) { Cfg.bg = it; Cfg.save() }
        ChipRow(T("Яркость космоса"), listOf("dim" to T("Тускло"), "normal" to T("Норма"), "bright" to T("Ярко")), Cfg.bgBright) { Cfg.bgBright = it; Cfg.save() }
        ChipRow(T("Стиль карточек"), listOf("glass" to T("Стекло"), "dark" to T("Тёмные"), "clear" to T("Лёгкие")), Cfg.cardStyle) { Cfg.cardStyle = it; Cfg.save() }
        ChipRow(T("Рамка карточек"), listOf("normal" to T("Обычная"), "accent" to T("Акцент"), "none" to T("Нет")), Cfg.cardBorder) { Cfg.cardBorder = it; Cfg.save() }
        ChipRow(T("Туманности"), listOf("off" to T("Выкл"), "soft" to T("Мягкие"), "normal" to T("Обычные")), Cfg.neb) { Cfg.neb = it; Cfg.save() }

        Section(T("ГРАФИКА"))
        SwitchRow(T("Космос на фоне"), T("Звёзды, спутники, падающие звёзды"), Cfg.stars) { Cfg.stars = it; Cfg.save() }
        ChipRow(T("Количество звёзд"), listOf("low" to T("Мало"), "mid" to T("Средне"), "high" to T("Много")), Cfg.starCount) { Cfg.starCount = it; Cfg.save() }
        SwitchRow(T("Спутники"), checked = Cfg.sats, onChange = { Cfg.sats = it; Cfg.save() })
        SwitchRow(T("Падающие звёзды"), checked = Cfg.shoot, onChange = { Cfg.shoot = it; Cfg.save() })
        SwitchRow(T("Парение спутника"), T("Спутник на главной плавно покачивается"), Cfg.orbit) { Cfg.orbit = it; Cfg.save() }
        SwitchRow(T("Параллакс (наклон)"), T("Смещение слоёв космоса при наклоне телефона"), Cfg.parallax) { Cfg.parallax = it; Cfg.save() }
        SwitchRow(T("Плавные переходы между экранами"), checked = Cfg.pageAnim, onChange = { Cfg.pageAnim = it; Cfg.save() })
        ChipRow(T("Кадров в секунду"), listOf(15 to "15", 20 to "20", 30 to "30", 60 to "60"), Cfg.fps) { Cfg.fps = it; Cfg.save() }
        Text(T("Анимации автоматически ставятся на паузу (0% GPU), когда приложение свёрнуто."), color = C.Dim, fontSize = 11.5.sp, modifier = Modifier.padding(top = 6.dp))
    }
}

@Composable
private fun SetAbout() {
    val ctx = LocalContext.current
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        BoxCard {
            Text("Genesys 1.0 (v9g1) · ByeDPI", fontSize = 15.sp)
            Text("Android DPI bypass (ByeDPI + hev-socks5-tunnel) & built-in Telegram WebSocket proxy. No root required.", color = C.Dim, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
        }
        Section(T("ИСПОЛЬЗУЕМЫЕ РАБОТЫ"))
        GCard("🛡", "ByeDPI — hufrea", "DPI bypass engine (ciadpi)", onClick = { openUrl(ctx, "https://github.com/hufrea/byedpi") })
        GCard("🔗", "hev-socks5-tunnel — heiher", "TUN to SOCKS5 tunnel", onClick = { openUrl(ctx, "https://github.com/heiher/hev-socks5-tunnel") })
        GCard("🧱", "Flowseal", "zapret-discord-youtube 2.0 & TgWsProxy", onClick = { openUrl(ctx, "https://github.com/Flowseal") })
        GCard("⚙", "bol-van / zapret", "Original zapret2", onClick = { openUrl(ctx, "https://github.com/bol-van/zapret") })
        Section(T("ЧТО НОВОГО В 1.0 (v9g1)"))
        BoxCard {
            Text(
                "• Исправлен обход на телефонах: перехват IPv6 (нет утечек), блокировка QUIC UDP (YouTube/Chrome переходят на TCP HTTPS), динамический порт 10800–10820\n" +
                "• 18 актуальных профилей ByeDPI (убран нерабочий --md5sig, добавлены SMART AUTO / MOBILE AUTO с --auto=torst)\n" +
                "• Режим списка доменов (Hostlist) со встроенным list-general из Windows 1.0 + свои домены\n" +
                "• Переписан Telegram WS Proxy: все DC1–DC5 + DC203, исправлен таймаут WebSocket, авто-фолбэк через ByeDPI и TCP:443, тест DC1–DC5\n" +
                "• Автоподбор v2: 4 параллельных потока, честная SOCKS5-проба без DNS-утечки и фильтр заглушек провайдера\n" +
                "• Дизайн 1:1 с Windows 1.0: новый складной спутник (раскрывающиеся солнечные крылья, следящая тарелка, линза, плазменные факелы, сигнальные кольца и ударная волна)\n" +
                "• Живой космос с галактикой (space.jpg), слоями звёзд, 4 спрайтами спутников, параллаксом по наклону и живым переключателем «Космос / Минимал»\n" +
                "• 5 языков (RU/EN/TR/FA с RTL/中文), 9 цветов акцента, стиль и рамка карточек, яркость космоса, 0% GPU в фоне",
                color = C.Dim, fontSize = 12.sp
            )
        }
    }
}
