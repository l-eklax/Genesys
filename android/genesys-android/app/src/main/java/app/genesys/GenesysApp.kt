package app.genesys

import android.app.Application

class GenesysApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Cfg.init(this)
        Lang.init(this)
    }
}
