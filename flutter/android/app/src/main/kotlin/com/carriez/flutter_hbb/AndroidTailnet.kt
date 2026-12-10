package com.carriez.flutter_hbb

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import ffi.FFI
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.NetworkInterface
import java.util.Collections
import java.util.concurrent.Executors

class AndroidTailnet(private val context: Context) {
    private val prefs = context.getSharedPreferences("tailnet", Context.MODE_PRIVATE)
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var watching = false
    private var startupError: String? = null
    private val callback = object : ConnectivityManager.NetworkCallback() {
        private fun update() { worker.execute { if (watching) runCatching { network() } } }
        override fun onAvailable(network: Network) = update()
        override fun onLost(network: Network) = update()
        override fun onLinkPropertiesChanged(network: Network, props: LinkProperties) = update()
    }

    private fun request(op: String, data: JSONObject = JSONObject()): JSONObject {
        val r = JSONObject(FFI.tailnetCommand(data.put("op", op).toString()))
        if (r.has("error")) error(r.getString("error"))
        return r
    }

    private fun network() {
        val interfaces = JSONArray()
        for (i in Collections.list(NetworkInterface.getNetworkInterfaces())) {
            val addresses = JSONArray()
            for (a in i.interfaceAddresses) {
                val ip = a.address?.hostAddress?.substringBefore('%') ?: continue
                addresses.put("$ip/${a.networkPrefixLength}")
            }
            var flags = 0
            if (i.isUp) flags = flags or 1
            if (i.isLoopback) flags = flags or 4
            if (i.isPointToPoint) flags = flags or 8
            if (i.supportsMulticast()) flags = flags or 16
            interfaces.put(JSONObject().put("index", i.index).put("name", i.name)
                .put("mtu", runCatching { i.mtu }.getOrDefault(0)).put("flags", flags).put("addresses", addresses))
        }
        request("network", JSONObject().put("interfaces", interfaces)
            .put("default", cm.getLinkProperties(cm.activeNetwork)?.interfaceName ?: ""))
    }

    private fun start(control: String = prefs.getString("control", "").orEmpty(), authKey: String = "") {
        network()
        if (!watching) {
            cm.registerDefaultNetworkCallback(callback)
            watching = true
        }
        val model = Build.MODEL.lowercase().replace(Regex("[^a-z0-9]+"), "-").trim('-').take(48)
        val dir = File(context.noBackupFilesDir, "tailnet").absolutePath
        request("start", JSONObject().put("dir", dir).put("host", "t-rustdesk-${model.ifEmpty { "android" }}")
            .put("key", TailnetKey.load(context)).put("controlURL", control).put("authKey", authKey))
        startupError = null
    }

    fun restore() {
        val enabled = prefs.getBoolean("enabled", false)
        FFI.setTailnetEnabled(enabled)
        if (enabled) worker.execute { runCatching { start() }.onFailure { startupError = it.message } }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val op = call.argument<String>("op") ?: "status"
        worker.execute {
            try {
                when (op) {
                    "enable" -> {
                        val control = call.argument<String>("control").orEmpty().trim().trimEnd('/')
                        val authKey = call.argument<String>("authKey").orEmpty().trim()
                        start(control, authKey)
                        prefs.edit().putBoolean("enabled", true).putString("control", control).apply()
                        FFI.setTailnetEnabled(true)
                    }
                    "disable" -> {
                        request("stop")
                        if (watching) cm.unregisterNetworkCallback(callback)
                        watching = false
                        prefs.edit().putBoolean("enabled", false).apply()
                        FFI.setTailnetEnabled(false)
                        startupError = null
                    }
                    "login", "logout" -> request(op)
                    "status" -> {}
                    else -> error("Unknown Tailscale command")
                }
                val state = request("status").put("enabled", prefs.getBoolean("enabled", false))
                    .put("control", prefs.getString("control", ""))
                startupError?.let { state.put("error", it) }
                main.post { result.success(state.toString()) }
            } catch (e: Exception) {
                if (op == "enable") startupError = e.message
                main.post { result.error("TAILNET", e.localizedMessage, null) }
            }
        }
    }
}
