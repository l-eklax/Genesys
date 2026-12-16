package app.genesys

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService

// запуск защиты после загрузки телефона (настройка «Запускать при загрузке»; нужно, чтобы разрешение VPN уже было выдано)
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent?) {
        if (intent?.action != Intent.ACTION_BOOT_COMPLETED) return
        if (!Cfg.bootStart) return
        try {
            if (VpnService.prepare(ctx) == null) startProtection(ctx) else Engine.log("загрузка: нет разрешения на VPN")
        } catch (e: Exception) { Engine.log("загрузка: ${e.message}") }
    }
}
