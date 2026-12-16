package app.genesys

import android.Manifest
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat

class MainActivity : ComponentActivity() {
    private val vpnLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        if (r.resultCode == RESULT_OK) startProtection(this) else Engine.log("разрешение на VPN не выдано")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 10)
        setContent { GenesysRoot(onToggle = { toggle() }) }
        if (savedInstanceState == null && Cfg.autoConnect && Engine.state.value == St.OFF) toggle()
    }

    override fun onResume() {
        super.onResume()
        Engine.uiVisible.value = true
    }

    override fun onPause() {
        Engine.uiVisible.value = false
        super.onPause()
    }

    private fun toggle() {
        val st = Engine.state.value
        if (st == St.ON || st == St.STARTING) { GenesysVpnService.instance?.stopAll(); return }
        val i = VpnService.prepare(this)
        if (i != null) vpnLauncher.launch(i) else startProtection(this)
    }
}
