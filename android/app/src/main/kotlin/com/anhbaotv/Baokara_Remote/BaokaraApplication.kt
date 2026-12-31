package com.anhbaotv.Baokara_Remote

import android.content.Context
import androidx.multidex.MultiDex
import io.flutter.app.FlutterApplication

class BaokaraApplication : FlutterApplication() {
    override fun attachBaseContext(base: Context) {
        super.attachBaseContext(base)
        MultiDex.install(this)
    }
}
